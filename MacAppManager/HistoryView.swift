import SwiftData
import SwiftUI
import MacAppManagerCore

/// 삭제 기록과 복구
struct HistoryView: View {
    let onRestored: () -> Void
    @Query(sort: \OperationLog.date, order: .reverse) private var logs: [OperationLog]
    @Environment(\.modelContext) private var context
    @State private var conflictEntry: OperationEntry?
    @State private var errorMessage: String?
    @State private var isRestoring = false
    @State private var refreshToken = 0

    var body: some View {
        Group {
            if logs.isEmpty {
                ContentUnavailableView("삭제 기록 없음", systemImage: "clock.arrow.circlepath",
                                       description: Text("앱이나 관련 파일을 삭제하면 여기에서 확인하고 복구할 수 있습니다."))
            } else {
                list
            }
        }
        .safeAreaInset(edge: .top) {
            PaneHeader(title: "삭제 기록") {
                Button("상태 새로 고침", systemImage: "arrow.clockwise") { refreshToken += 1 }
                    .labelStyle(.iconOnly)
                    .help("휴지통 상태 다시 확인")
            }
        }
        .confirmationDialog("원래 위치에 같은 이름의 항목이 있습니다",
                            isPresented: Binding(get: { conflictEntry != nil }, set: { if !$0 { conflictEntry = nil } }),
                            presenting: conflictEntry) { entry in
            Button("다른 이름으로 복구") { restore(entry, policy: .keepBoth) }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("기존 항목은 덮어쓰지 않습니다. \"(복구됨)\"을 붙인 이름으로 복구할 수 있습니다.")
        }
        .alert("복구하지 못했습니다",
               isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var list: some View {
        let _ = refreshToken
        return List {
            ForEach(logs) { log in
                Section {
                    ForEach(log.entries.sorted { $0.originalPath < $1.originalPath }) { entry in
                        EntryRow(entry: entry, isBusy: isRestoring) { restore(entry, policy: .fail) }
                    }
                } header: {
                    HStack {
                        Text(log.title).font(.headline)
                        Text(log.date.shortText).foregroundStyle(.secondary)
                        Spacer()
                        let moved = log.entries.filter { $0.outcome == "trashed" }.count
                        let deleted = log.entries.filter { $0.outcome == "deleted" }.count
                        let failed = log.entries.filter { $0.outcome == "failed" }.count
                        Text("\(log.freedBytes.bytesText) · " + (deleted > 0 ? "완전 삭제 \(deleted)" : "이동 \(moved)") + " · 실패 \(failed)")
                            .foregroundStyle(.secondary)
                        let restorable = log.entries.filter { $0.restoreStatus == .restorable }
                        if !restorable.isEmpty {
                            Button("모두 복구") { restoreAll(restorable) }
                                .buttonStyle(.link)
                                .disabled(isRestoring)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private func restore(_ entry: OperationEntry, policy: RestoreService.ConflictPolicy) {
        guard let trashURL = entry.trashURL else { return }
        let original = entry.originalURL
        let identity = entry.identity
        isRestoring = true
        Task {
            // 관리자 암호 창이 뜰 수 있으므로 메인 스레드 밖에서 실행
            let result = await Task.detached {
                Result { try RestoreService.restore(original: original, trashURL: trashURL, identity: identity, policy: policy) }
            }.value
            isRestoring = false
            switch result {
            case .success(let url):
                entry.restoredAt = Date()
                entry.restoredPath = url.path
                try? context.save()
                onRestored()
            case .failure(let error as RestoreError) where error == .conflict:
                conflictEntry = entry
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
            refreshToken += 1
        }
    }

    private func restoreAll(_ entries: [OperationEntry]) {
        for entry in entries { restore(entry, policy: .fail) }
    }
}

private struct EntryRow: View {
    let entry: OperationEntry
    let isBusy: Bool
    let restore: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.category.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(entry.originalURL.lastPathComponent).lineLimit(1)
                    Text(entry.appName).font(.caption).foregroundStyle(.tertiary)
                }
                PathText(url: entry.originalURL)
                if let message = entry.message {
                    Text(message).font(.caption2).foregroundStyle(.secondary)
                }
                if entry.restoredAt != nil, entry.category.needsReregistrationAfterRestore {
                    Text("파일은 복구됐지만 서비스는 다시 로그인하거나 재시동해야 등록됩니다.")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 4)
            Text(entry.bytes.bytesText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            status
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var status: some View {
        switch entry.outcome {
        case "failed": Badge(text: "실패", tone: .protected)
        case "skipped": Badge(text: "건너뜀")
        case "deleted": Badge(text: "완전 삭제됨 · 복구 불가")
        default:
            if entry.restoredAt != nil {
                Badge(text: "복구됨", tone: .positive)
            } else {
                switch entry.restoreStatus {
                case .restorable?, .conflict?:
                    HStack(spacing: 6) {
                        if entry.restoreStatus == .conflict { Badge(text: "이름 충돌", tone: .caution) }
                        Button("복구", action: restore).disabled(isBusy)
                    }
                case .trashMissing?: Badge(text: "휴지통에 없음 · 복구 불가")
                case .changed?: Badge(text: "파일 변경됨 · 복구 불가", tone: .caution)
                case .inaccessible?: Badge(text: "확인 불가 (권한)", tone: .caution)
                case nil: EmptyView()
                }
            }
        }
    }
}
