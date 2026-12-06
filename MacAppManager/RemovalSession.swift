import AppKit
import Observation
import SwiftData
import MacAppManagerCore

/// 삭제 흐름: 준비(일괄 스캔) → 검토 → 실행 → 결과
@MainActor @Observable
final class RemovalSession: Identifiable {
    enum Phase {
        case preparing
        case review
        case executing
        case finished(RemovalResult)
    }

    let id = UUID()
    let title: String
    private(set) var phase: Phase
    private(set) var plan: RemovalPlan?
    private(set) var progressDone = 0
    private(set) var progressTotal = 0
    private(set) var currentItem = ""
    private(set) var runningApps: [NSRunningApplication] = []

    private let roots: ScanRoots
    private var task: Task<Void, Never>?

    /// 단일 앱: 상세 화면에서 선택한 항목으로 바로 검토
    init(snapshot: ScanSnapshot, selection: Set<FileCandidate.ID>, roots: ScanRoots) {
        self.title = snapshot.app.name
        self.roots = roots
        self.plan = RemovalPlanner.plan([(snapshot, selection)], roots: roots)
        self.phase = .review
        refreshRunning()
    }

    /// 잔여 파일·캐시 등 설치된 앱이 아닌 묶음
    init(title: String, groups: [RemovalSelection], roots: ScanRoots, extraAllowedParents: [URL] = []) {
        self.title = title
        self.roots = roots
        self.plan = RemovalPlanner.plan(groups: groups, roots: roots, extraAllowedParents: extraAllowedParents)
        self.phase = .review
        refreshRunning()
    }

    /// 여러 앱: 각 앱을 스캔해 권장 항목으로 계획을 만든다
    init(apps: [AppRecord], measureContainers: Bool, roots: ScanRoots) {
        self.title = apps.count == 1 ? apps[0].name : "\(apps.count)개 앱"
        self.roots = roots
        self.phase = .preparing
        progressTotal = apps.count
        task = Task {
            var selections: [(snapshot: ScanSnapshot, selected: Set<FileCandidate.ID>)] = []
            for app in apps {
                if Task.isCancelled { return }
                currentItem = app.name
                if let snapshot = try? await FileScanner(roots: roots)
                    .scan(app, options: ScanOptions(measureOtherAppContainers: measureContainers)) {
                    selections.append((snapshot, snapshot.defaultSelection))
                }
                progressDone += 1
            }
            plan = RemovalPlanner.plan(selections, roots: roots)
            phase = .review
            refreshRunning()
        }
    }

    var canExecute: Bool {
        guard case .review = phase, let plan else { return false }
        return !plan.items.isEmpty && runningApps.isEmpty
    }

    func refreshRunning() {
        guard let ids = plan?.appBundleIDs, !ids.isEmpty else { runningApps = []; return }
        runningApps = NSWorkspace.shared.runningApplications.filter {
            guard let id = $0.bundleIdentifier else { return false }
            return ids.contains(id) && $0 != NSRunningApplication.current
        }
    }

    func quitRunningApps() {
        runningApps.forEach { $0.terminate() }
    }

    /// 완전히 삭제 중인지 (진행 화면 문구용)
    private(set) var isPermanent = false

    /// - Parameter permanently: 휴지통을 거치지 않고 완전히 삭제 (사용자가 확인창에서 고른 경우만)
    func execute(context: ModelContext, permanently: Bool = false, onFinish: @escaping () -> Void) {
        guard canExecute, let plan else { return }
        isPermanent = permanently
        phase = .executing
        progressDone = 0
        progressTotal = plan.items.count
        let executor = RemovalExecutor(roots: roots)
        task = Task {
            let result = await executor.execute(plan, permanently: permanently) { done, item in
                Task { @MainActor in
                    self.progressDone = done
                    self.currentItem = item.url.abbreviatedPath
                }
            }
            save(result, context: context)
            phase = .finished(result)
            onFinish()
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func save(_ result: RemovalResult, context: ModelContext) {
        let log = OperationLog(date: Date(), title: title, freedBytes: result.freedBytes)
        context.insert(log)
        for itemResult in result.results {
            let entry = OperationEntry(result: itemResult)
            context.insert(entry)
            entry.log = log
        }
        try? context.save()
    }
}
