import Foundation
import Observation
import MacAppManagerCore

/// 선택한 앱의 관련 파일 스캔 상태와 삭제 선택
@MainActor @Observable
final class AppScanModel {
    enum State {
        case idle
        case scanning
        case finished(ScanSnapshot)
        case cancelled
        case failed(String)
    }

    /// 빠른 선택 — 삭제 모드
    enum QuickSelection: String, CaseIterable, Identifiable {
        case recommended     // 앱 완전 삭제 (권장 항목)
        case allSelectable   // 보호 항목을 제외한 전체
        case dataOnly        // 앱 유지, 관련 데이터만 (앱 초기화)
        case cachesOnly      // 캐시만
        case preferences     // 환경설정 초기화
        case none
        var id: Self { self }
    }

    private(set) var state: State = .idle
    private(set) var appID: AppRecord.ID?
    private(set) var currentLocation: String?
    var selection: Set<FileCandidate.ID> = []

    let roots: ScanRoots
    private var task: Task<Void, Never>?
    private var token = UUID()

    init(roots: ScanRoots = .live()) {
        self.roots = roots
    }

    var snapshot: ScanSnapshot? {
        if case .finished(let snapshot) = state { snapshot } else { nil }
    }

    var selectedCandidates: [FileCandidate] {
        snapshot?.candidates.filter { selection.contains($0.id) } ?? []
    }

    var selectedBytes: Int64 { selectedCandidates.compactMap(\.size?.allocated).reduce(0, +) }

    func scan(_ app: AppRecord, measureContainers: Bool, onFinish: ((ScanSnapshot) -> Void)? = nil) {
        task?.cancel()
        let token = UUID()
        self.token = token
        appID = app.id
        state = .scanning
        currentLocation = nil
        selection = []
        let scanner = FileScanner(roots: roots)
        task = Task {
            let result: State
            do {
                let snapshot = try await scanner.scan(
                    app, options: ScanOptions(measureOtherAppContainers: measureContainers),
                    progress: { location in
                        Task { @MainActor in
                            guard self.token == token else { return }
                            self.currentLocation = location
                        }
                    })
                result = .finished(snapshot)
            } catch is CancellationError {
                result = .cancelled
            } catch {
                result = .failed(error.localizedDescription)
            }
            // 이전 스캔 결과가 늦게 도착해 새 결과를 덮어쓰지 않도록 한다
            guard self.token == token else { return }
            state = result
            if case .finished(let snapshot) = result {
                selection = snapshot.defaultSelection
                onFinish?(snapshot)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        token = UUID()
        state = .cancelled
    }

    // MARK: - 선택

    func toggle(_ candidate: FileCandidate) {
        guard candidate.isSelectable else { return }
        if selection.contains(candidate.id) { selection.remove(candidate.id) } else { selection.insert(candidate.id) }
    }

    /// 그룹 전체 선택/해제. 보호 항목은 제외된다.
    func setGroup(_ candidates: [FileCandidate], selected: Bool) {
        for candidate in candidates where candidate.isSelectable {
            if selected { selection.insert(candidate.id) } else { selection.remove(candidate.id) }
        }
    }

    func apply(_ quick: QuickSelection) {
        guard let snapshot else { return }
        let selectable = snapshot.candidates.filter(\.isSelectable)
        let chosen: [FileCandidate]
        switch quick {
        case .recommended: chosen = snapshot.candidates.filter(\.isDefaultSelected)
        case .allSelectable: chosen = selectable
        case .dataOnly: chosen = selectable.filter { $0.category != .appBundle }
        case .cachesOnly: chosen = selectable.filter { $0.category == .caches }
        case .preferences: chosen = selectable.filter { $0.category == .preferences || $0.category == .savedState }
        case .none: chosen = []
        }
        selection = Set(chosen.map(\.id))
    }
}
