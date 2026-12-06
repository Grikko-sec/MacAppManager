import AppKit
import Observation
import MacAppManagerCore

/// 잔여 파일 스캔 상태와 선택
@MainActor @Observable
final class RemainsModel {
    enum State {
        case idle
        case scanning
        case finished(RemainsReport)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var currentLocation: String?
    var focusedID: RemainsGroup.ID?
    /// 묶음별 선택 (묶음 ID → 후보 ID)
    var selection: [RemainsGroup.ID: Set<FileCandidate.ID>] = [:]

    let roots: ScanRoots
    private var task: Task<Void, Never>?

    init(roots: ScanRoots = .live()) {
        self.roots = roots
    }

    var report: RemainsReport? {
        if case .finished(let report) = state { report } else { nil }
    }

    var groups: [RemainsGroup] { report?.groups ?? [] }

    func group(id: RemainsGroup.ID?) -> RemainsGroup? {
        guard let id else { return nil }
        return groups.first { $0.id == id }
    }

    var isScanning: Bool {
        if case .scanning = state { true } else { false }
    }

    func scan(apps: [AppRecord], measureContainers: Bool) {
        task?.cancel()
        state = .scanning
        currentLocation = nil
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let scanner = RemainsScanner(roots: roots)
        task = Task {
            do {
                let report = try await scanner.scan(
                    apps: apps, extraKnownIDs: running,
                    isRegistered: { !NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0).isEmpty },
                    options: ScanOptions(measureOtherAppContainers: measureContainers),
                    progress: { location in Task { @MainActor in self.currentLocation = location } })
                selection = Dictionary(uniqueKeysWithValues: report.groups.map { ($0.id, $0.defaultSelection) })
                if group(id: focusedID) == nil { focusedID = nil }
                state = .finished(report)
            } catch is CancellationError {
                state = .idle
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - 선택

    func isSelected(_ candidate: FileCandidate, in group: RemainsGroup) -> Bool {
        selection[group.id]?.contains(candidate.id) ?? false
    }

    func toggle(_ candidate: FileCandidate, in group: RemainsGroup) {
        guard candidate.isSelectable else { return }
        var set = selection[group.id] ?? []
        if set.contains(candidate.id) { set.remove(candidate.id) } else { set.insert(candidate.id) }
        selection[group.id] = set
    }

    func setCandidates(_ candidates: [FileCandidate], in group: RemainsGroup, selected: Bool) {
        var set = selection[group.id] ?? []
        for candidate in candidates where candidate.isSelectable {
            if selected { set.insert(candidate.id) } else { set.remove(candidate.id) }
        }
        selection[group.id] = set
    }

    func selectedBytes(in group: RemainsGroup) -> Int64 {
        let set = selection[group.id] ?? []
        return group.candidates.filter { set.contains($0.id) }.compactMap(\.size?.allocated).reduce(0, +)
    }

    var totalSelectedBytes: Int64 { groups.reduce(0) { $0 + selectedBytes(in: $1) } }
    var totalSelectedCount: Int { selection.values.reduce(0) { $0 + $1.count } }

    func removalGroups(only group: RemainsGroup? = nil) -> [RemovalSelection] {
        (group.map { [$0] } ?? groups).compactMap { group in
            let selected = selection[group.id] ?? []
            guard !selected.isEmpty else { return nil }
            return RemovalSelection(ownerName: group.id, ownerBundleID: nil,
                                    candidates: group.candidates, selected: selected)
        }
    }
}
