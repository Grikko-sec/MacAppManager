import AppKit
import Observation
import MacAppManagerCore

/// 메인 창과 메뉴 막대가 함께 쓰는 상태, 변경 감지(앱 설치·삭제·업데이트, 시작 프로그램)
@MainActor @Observable
final class AppState {
    struct RecentChange: Identifiable {
        let id = UUID()
        let change: AppChange
        let date: Date
    }

    /// 앱이 지워진 뒤 남은 파일 (삭제 감지)
    struct Leftovers: Identifiable {
        let id = UUID()
        let app: AppRecord
        let candidates: [FileCandidate]
        var selection: Set<FileCandidate.ID>
        var bytes: Int64 { candidates.filter { selection.contains($0.id) }.compactMap(\.size?.allocated).reduce(0, +) }
    }

    static let watchKey = "watchChanges"

    let library = AppLibrary()
    let scanModel = AppScanModel()
    let remains = RemainsModel()
    let startup = StartupModel()
    let extensions = ExtensionsModel()
    let updates = UpdatesModel()
    let packages = PackagesModel()
    let defaultApps = DefaultAppsModel()
    let cleanup = SpaceCleanupModel()

    var section: SidebarSection = .applications
    var removal: RemovalSession?
    /// 남은 파일 창에서 "검토 후 제거"를 누르면 창이 닫힌 뒤 삭제 검토를 연다
    var pendingRemoval: RemovalSession?
    var leftovers: [Leftovers] = []
    private(set) var recentChanges: [RecentChange] = []
    private(set) var isWatching = false
    /// 메인 창 열기 (SwiftUI openWindow를 가진 뷰가 채운다)
    var openMainWindow: (() -> Void)?

    private var started = false
    private var appWatcher: DirectoryWatcher?
    private var startupWatcher: DirectoryWatcher?
    private var refreshTask: Task<Void, Never>?
    /// 이 앱으로 삭제한 직후에는 남은 파일 안내를 띄우지 않는다
    private var quietUntil = Date.distantPast

    var showsLeftovers: Bool { !leftovers.isEmpty && removal == nil && pendingRemoval == nil }

    /// 처음 한 번: 앱 목록을 읽고 설정에 따라 감시를 시작한다
    func start() {
        guard !started else { return }
        started = true
        UserDefaults.standard.register(defaults: [Self.watchKey: true])
        Task { await library.reload() }
        setWatching(UserDefaults.standard.bool(forKey: Self.watchKey))
    }

    func setWatching(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.watchKey)
        appWatcher?.stop()
        startupWatcher?.stop()
        appWatcher = nil
        startupWatcher = nil
        isWatching = on
        guard on else { return }

        let appDirectories = library.roots.applicationDirectories
        appWatcher = DirectoryWatcher(directories: appDirectories) { [weak self] paths in
            guard paths.contains(where: { AppChanges.isRelevant(eventPath: $0, appDirectories: appDirectories) }) else { return }
            Task { @MainActor in self?.appsChanged() }
        }
        appWatcher?.start()

        startupWatcher = DirectoryWatcher(directories: StartupScanner.directories(roots: library.roots).map { $0.0 }) { [weak self] _ in
            Task { @MainActor in self?.startupChanged() }
        }
        startupWatcher?.start()
    }

    // MARK: - 변경 처리

    private func appsChanged() {
        refreshTask?.cancel()
        refreshTask = Task {
            let changes = await library.refreshInventory()
            guard !Task.isCancelled, !changes.isEmpty else { return }
            record(changes)
            let suggest = removal == nil && Date() > quietUntil
            await findLeftovers(changes.compactMap { if case .removed(let app) = $0 { app } else { nil } },
                                suggest: suggest)
        }
    }

    private func startupChanged() {
        guard !startup.items.isEmpty, !startup.isLoading else { return }
        startup.reload(apps: library.apps, roots: library.roots)
    }

    private func record(_ changes: [AppChange]) {
        let now = Date()
        recentChanges.insert(contentsOf: changes.map { RecentChange(change: $0, date: now) }, at: 0)
        recentChanges = Array(recentChanges.prefix(30))
    }

    /// 지워진 앱의 기록으로 관련 파일을 찾는다. 앱 번들은 이미 없으므로 제외한다.
    private func findLeftovers(_ removed: [AppRecord], suggest: Bool) async {
        guard suggest else { return }
        let scanner = FileScanner(roots: library.roots)
        let options = ScanOptions(measureOtherAppContainers: library.hasFullDiskAccess)
        var found: [Leftovers] = []
        for app in removed where !app.isProtected && app.bundleIdentifier != nil {
            guard let snapshot = try? await scanner.scan(app, options: options) else { continue }
            let candidates = snapshot.candidates.filter { $0.category != .appBundle && $0.isSelectable }
            guard !candidates.isEmpty else { continue }
            found.append(Leftovers(app: app, candidates: candidates,
                                   selection: snapshot.defaultSelection.intersection(candidates.map(\.id))))
        }
        guard !found.isEmpty else { return }
        leftovers.append(contentsOf: found)
        NSApp.activate()
        openMainWindow?()
    }

    // MARK: - Finder·Dock에서 받은 앱

    /// Dock 아이콘에 끌어다 놓거나 Finder의 '다음으로 열기'·서비스 메뉴로 받은 앱.
    /// 바로 지우지 않고 응용 프로그램 화면에서 선택해 관련 파일을 보여준다 (제거는 사용자가 검토 후).
    func reveal(_ urls: [URL]) {
        guard let url = urls.first(where: { $0.pathExtension.lowercased() == "app" }) else { return }
        NSApp.activate()
        openMainWindow?()
        section = .applications
        Task {
            // 처음 목록을 읽는 중이면 끝난 뒤 선택한다 (목록이 바뀌며 선택이 사라지지 않도록)
            for _ in 0..<150 where library.isLoading || library.apps.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if let id = library.addDropped(url) { library.focusedID = id }
        }
    }

    // MARK: - 삭제

    func reviewLeftovers(_ item: Leftovers) {
        leftovers.removeAll { $0.id == item.id }
        pendingRemoval = RemovalSession(
            title: "\(item.app.name) 남은 파일",
            groups: [RemovalSelection(ownerName: item.app.name, ownerBundleID: nil,
                                      candidates: item.candidates, selected: item.selection)],
            roots: library.roots)
    }

    func presentPendingRemoval() {
        guard let pending = pendingRemoval else { return }
        pendingRemoval = nil
        removal = pending
    }

    /// 삭제 후 목록을 다시 읽고, 보고 있던 앱이 남아 있으면 다시 스캔한다
    func finishRemoval() {
        quietUntil = Date().addingTimeInterval(15)
        Task {
            let changes = await library.refreshInventory()
            record(changes)
            if let app = library.app(id: library.focusedID) {
                scanModel.scan(app, measureContainers: library.hasFullDiskAccess) { [library] in library.update(from: $0) }
            }
            if extensions.report != nil { extensions.reload(roots: library.roots) }
            if !startup.items.isEmpty { startup.reload(apps: library.apps, roots: library.roots) }
            if remains.report != nil {
                remains.scan(apps: library.apps, measureContainers: library.hasFullDiskAccess)
            }
        }
    }

    /// 메뉴 막대의 빠른 스캔: 앱 목록 갱신 + 잔여 파일 스캔
    func quickScan() {
        Task {
            record(await library.refreshInventory())
            remains.scan(apps: library.apps, measureContainers: library.hasFullDiskAccess)
        }
    }
}
