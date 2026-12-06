import AppKit
import Observation
import MacAppManagerCore

/// 앱 목록 상태. 목록을 먼저 보여주고 번들 용량 → 관련 파일 용량 순으로 점진 계산한다.
@MainActor @Observable
final class AppLibrary {
    enum SortOrder: String, CaseIterable, Identifiable {
        case name, size, modified, lastUsed
        var id: Self { self }
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all, user, system, appStore, web, appleSilicon, intel, universal, running, unused, large, duplicates, protected
        var id: Self { self }
    }

    private(set) var apps: [AppRecord] = []
    private(set) var bundleSizes: [AppRecord.ID: ByteSize] = [:]
    private(set) var relatedSizes: [AppRecord.ID: Int64] = [:]
    private(set) var duplicateIDs: Set<AppRecord.ID> = []
    private(set) var runningPaths: Set<String> = []
    private(set) var issues: [ScanIssue] = []
    private(set) var isLoading = false
    private(set) var lastInventoryDate: Date?
    private(set) var hasFullDiskAccess = Permissions.hasFullDiskAccess()
    /// 백그라운드 분석 진행 상태
    private(set) var analysisDone = 0
    private(set) var analysisTotal = 0
    private(set) var analysisCurrent: String?

    var searchText = ""
    var sortOrder: SortOrder = .name
    var filter: Filter = .all
    /// 상세 정보를 보고 있는 앱
    var focusedID: AppRecord.ID?
    /// 일괄 삭제용 체크
    var checkedIDs: Set<AppRecord.ID> = []

    let roots: ScanRoots
    private var sizeTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    static let largeAppThreshold: Int64 = 1_000_000_000
    static let unusedInterval: TimeInterval = 180 * 24 * 3600

    init(roots: ScanRoots = .live()) {
        self.roots = roots
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunning() }
            })
        }
    }

    isolated deinit {
        sizeTask?.cancel()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    // MARK: - 조회

    /// 목록 행: 단일 앱 또는 제조사 폴더(예: /Applications/Adobe Acrobat DC/) 안의 앱 묶음
    enum ListRow: Identifiable {
        case app(AppRecord)
        case folder(URL, [AppRecord])

        var title: String {
            switch self {
            case .app(let app): app.name
            case .folder(let url, _): url.lastPathComponent
            }
        }

        var id: String {
            switch self {
            case .app(let app): app.id
            case .folder(let url, _): "folder:" + url.path
            }
        }
    }

    /// 보이는 앱을 정렬 순서대로 묶는다. 폴더는 처음 나오는 자식 위치에 놓는다.
    var visibleRows: [ListRow] {
        let rootPaths = Set((roots.applicationDirectories + roots.systemApplicationDirectories).map(\.standardizedFileURL.path))
        let apps = visibleApps
        var folders: [String: [AppRecord]] = [:]
        for app in apps {
            let parent = app.url.deletingLastPathComponent().standardizedFileURL
            if !rootPaths.contains(parent.path) { folders[parent.path, default: []].append(app) }
        }
        var rows: [ListRow] = []
        var placed: Set<String> = []
        for app in apps {
            let parent = app.url.deletingLastPathComponent().standardizedFileURL
            if let children = folders[parent.path] {
                if placed.insert(parent.path).inserted { rows.append(.folder(parent, children)) }
            } else {
                rows.append(.app(app))
            }
        }
        if sortOrder == .name {
            rows.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return rows
    }

    var visibleApps: [AppRecord] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        var result = apps.filter { matches($0, filter) }
        if !query.isEmpty {
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || ($0.bundleIdentifier?.localizedCaseInsensitiveContains(query) ?? false)
                    || ($0.vendorName?.localizedCaseInsensitiveContains(query) ?? false)
            }
        }
        switch sortOrder {
        case .name:
            return result
        case .size:
            return result.sorted { (totalSize(of: $0) ?? -1) > (totalSize(of: $1) ?? -1) }
        case .modified:
            return result.sorted { ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast) }
        case .lastUsed:
            return result.sorted { ($0.lastUsedDate ?? .distantPast) > ($1.lastUsedDate ?? .distantPast) }
        }
    }

    func matches(_ app: AppRecord, _ filter: Filter) -> Bool {
        switch filter {
        case .all: true
        case .user: !app.isSystemApp && !app.isAppleApp
        case .system: app.isSystemApp || app.isAppleApp
        case .appStore: app.isAppStore
        case .web: app.isWebApp
        case .appleSilicon: app.architectureKind == .appleSilicon
        case .intel: app.architectureKind == .intel
        case .universal: app.architectureKind == .universal
        case .running: isRunning(app)
        case .unused: app.lastUsedDate.map { Date().timeIntervalSince($0) > Self.unusedInterval } ?? false
        case .large: (totalSize(of: app) ?? 0) >= Self.largeAppThreshold
        case .duplicates: duplicateIDs.contains(app.id)
        case .protected: app.isProtected
        }
    }

    func count(for filter: Filter) -> Int { apps.filter { matches($0, filter) }.count }

    /// 번들 + 관련 파일. 관련 파일을 아직 분석하지 않았으면 번들 용량만.
    func totalSize(of app: AppRecord) -> Int64? {
        guard let bundle = bundleSizes[app.id]?.allocated else { return nil }
        return bundle + (relatedSizes[app.id] ?? 0)
    }

    var totalSize: Int64 { apps.compactMap(totalSize(of:)).reduce(0, +) }

    var checkedApps: [AppRecord] { apps.filter { checkedIDs.contains($0.id) } }

    var isAnalyzing: Bool { analysisTotal > 0 && analysisDone < analysisTotal }

    func app(id: AppRecord.ID?) -> AppRecord? {
        guard let id else { return nil }
        return apps.first { $0.id == id }
    }

    func isRunning(_ app: AppRecord) -> Bool {
        runningPaths.contains(app.url.standardizedFileURL.path)
    }

    // MARK: - 갱신

    func reload() async {
        isLoading = true
        hasFullDiskAccess = Permissions.hasFullDiskAccess()
        let result = await AppInventoryService(roots: roots).loadAppsAsync()
        apply(result, analyzing: nil)
    }

    /// 변경 감지 후: 목록을 다시 읽고 바뀐 앱만 다시 분석한다 (증분)
    func refreshInventory() async -> [AppChange] {
        let result = await AppInventoryService(roots: roots).loadAppsAsync()
        let changes = AppChanges.diff(before: apps, after: result.apps)
        guard !changes.isEmpty || Set(apps.map(\.id)) != Set(result.apps.map(\.id)) else { return [] }
        let changed = Set(changes.compactMap { change -> AppRecord.ID? in
            if case .removed = change { nil } else { change.app.id }
        })
        // 분석이 아직 끝나지 않았으면 전체를 이어서, 아니면 바뀐 앱과 새 위치의 앱만
        let targets = isAnalyzing ? nil : changed.union(result.apps.map(\.id).filter { bundleSizes[$0] == nil })
        apply(result, analyzing: targets)
        return changes
    }

    private func apply(_ result: InventoryResult, analyzing targets: Set<AppRecord.ID>?) {
        sizeTask?.cancel()
        apps = result.apps
        issues = result.issues
        duplicateIDs = result.duplicateAppIDs
        lastInventoryDate = Date()
        let ids = Set(apps.map(\.id))
        bundleSizes = bundleSizes.filter { ids.contains($0.key) }
        relatedSizes = relatedSizes.filter { ids.contains($0.key) }
        checkedIDs.formIntersection(ids)
        if let focusedID, !ids.contains(focusedID) { self.focusedID = nil }
        if let targets {
            bundleSizes = bundleSizes.filter { !targets.contains($0.key) }
            relatedSizes = relatedSizes.filter { !targets.contains($0.key) }
        }
        refreshRunning()
        isLoading = false
        analyze(only: targets)
    }

    func refreshPermissions() {
        hasFullDiskAccess = Permissions.hasFullDiskAccess()
    }

    /// 상세 스캔 결과로 관련 파일 용량을 갱신
    func update(from snapshot: ScanSnapshot) {
        relatedSizes[snapshot.app.id] = snapshot.relatedAllocated
    }

    /// 드래그 앤 드롭한 .app을 목록에서 찾거나 추가하고 id를 돌려준다
    func addDropped(_ url: URL) -> AppRecord.ID? {
        guard url.pathExtension.lowercased() == "app" else { return nil }
        let path = url.standardizedFileURL.path
        if let existing = apps.first(where: { $0.url.standardizedFileURL.path == path }) { return existing.id }
        let record = AppInventoryService.makeRecord(bundleURL: url.standardizedFileURL, isSystem: false)
        apps.append(record)
        return record.id
    }

    private func refreshRunning() {
        runningPaths = Set(NSWorkspace.shared.runningApplications.compactMap {
            $0.bundleURL?.standardizedFileURL.path
        })
    }

    /// 1단계: 번들 용량(동시 4개), 2단계: 관련 파일 분석(동시 2개)
    private func analyze(only ids: Set<AppRecord.ID>? = nil) {
        let targets = ids.map { ids in apps.filter { ids.contains($0.id) } } ?? apps
        guard !targets.isEmpty else { analysisDone = 0; analysisTotal = 0; return }
        let roots = roots
        let options = ScanOptions(measureOtherAppContainers: hasFullDiskAccess)
        analysisDone = 0
        analysisTotal = targets.count * 2
        sizeTask = Task {
            await withTaskGroup(of: (AppRecord.ID, ByteSize?).self) { group in
                var next = 0
                func enqueue(_ app: AppRecord) {
                    group.addTask { (app.id, try? await SizeCalculator.measureAsync(app.url)) }
                }
                while next < min(4, targets.count) { enqueue(targets[next]); next += 1 }
                for await (id, size) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    if let size { bundleSizes[id] = size }
                    analysisDone += 1
                    if next < targets.count { enqueue(targets[next]); next += 1 }
                }
            }
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: (AppRecord.ID, Int64?).self) { group in
                var next = 0
                func enqueue(_ app: AppRecord) {
                    group.addTask {
                        let snapshot = try? await FileScanner(roots: roots).scan(app, options: options)
                        return (app.id, snapshot?.relatedAllocated)
                    }
                }
                while next < min(2, targets.count) { enqueue(targets[next]); next += 1 }
                analysisCurrent = targets.first?.name
                for await (id, related) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    if let related { relatedSizes[id] = related }
                    analysisDone += 1
                    if next < targets.count {
                        enqueue(targets[next])
                        analysisCurrent = targets[next].name
                        next += 1
                    }
                }
            }
            analysisCurrent = nil
        }
    }
}
