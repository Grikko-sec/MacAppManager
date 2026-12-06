import SwiftData
import SwiftUI
import MacAppManagerCore

/// 삭제 검토 → 진행 → 결과
struct RemovalSheet: View {
    let session: RemovalSession
    let onFinish: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsPermanent = false

    var body: some View {
        Group {
            switch session.phase {
            case .preparing:
                progressView(title: "삭제할 항목을 분석하는 중", detail: session.currentItem) {
                    Button("취소") { session.cancel(); dismiss() }
                }
            case .review:
                review
            case .executing:
                progressView(title: session.isPermanent ? "완전히 삭제하는 중" : "휴지통으로 옮기는 중",
                             detail: session.currentItem,
                             note: (session.plan?.adminItems.isEmpty ?? true) ? nil : "macOS 암호 창이 표시되면 관리자 암호를 입력하세요.") {
                    EmptyView()
                }
            case .finished(let result):
                ResultView(result: result) { dismiss() }
            }
        }
        .frame(width: 640, height: 540)
        .interactiveDismissDisabled(isExecuting)
    }

    private var isExecuting: Bool {
        if case .executing = session.phase { true } else { false }
    }

    private func progressView<Actions: View>(title: String, detail: String, note: String? = nil,
                                             @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 14) {
            Text(title).font(.title3.weight(.semibold))
            ProgressView(value: Double(session.progressDone), total: Double(max(session.progressTotal, 1)))
                .frame(width: 360)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 480)
            if let note {
                Label(note, systemImage: "lock").font(.callout)
            }
            actions()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    // MARK: - 검토

    @ViewBuilder
    private var review: some View {
        let plan = session.plan
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("삭제 검토 — \(session.title)").font(.title3.weight(.semibold))
                Text("선택한 \(plan?.items.count ?? 0)개 항목(\((plan?.totalBytes ?? 0).bytesText))을 휴지통으로 옮깁니다. 휴지통에서 복구할 수 있습니다.")
                    .foregroundStyle(.secondary)
            }
            .padding(16)

            VStack(spacing: 6) {
                if !session.runningApps.isEmpty {
                    warning(systemImage: "exclamationmark.triangle", tone: .orange,
                            text: "실행 중: \(session.runningApps.compactMap(\.localizedName).joined(separator: ", ")) — 종료해야 진행할 수 있습니다.") {
                        Button("앱 종료") { session.quitRunningApps() }
                    }
                }
                if let adminCount = plan?.adminItems.count, adminCount > 0 {
                    warning(systemImage: "lock", tone: .secondary,
                            text: "관리자 권한이 필요한 항목 \(adminCount)개 — 진행하면 macOS 암호 창이 한 번 표시됩니다.") { EmptyView() }
                }
                if let rejected = plan?.rejected, !rejected.isEmpty {
                    warning(systemImage: "shield", tone: .secondary,
                            text: "보호·확인 실패로 제외된 항목 \(rejected.count)개") { EmptyView() }
                }
            }
            .padding(.horizontal, 16)

            List {
                let groups = Dictionary(grouping: plan?.items ?? [], by: \.appName)
                ForEach(groups.keys.sorted(), id: \.self) { appName in
                    Section(appName) {
                        ForEach(groups[appName] ?? []) { item in
                            HStack(spacing: 8) {
                                Image(systemName: item.category.systemImage)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 5) {
                                        Text(item.url.lastPathComponent).lineLimit(1)
                                        if item.requiresAdmin { Badge(text: "관리자", tone: .caution) }
                                    }
                                    Text(item.url.deletingLastPathComponent().abbreviatedPath)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(item.bytes.bytesText).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let rejected = plan?.rejected, !rejected.isEmpty {
                    Section("제외된 항목") {
                        ForEach(rejected, id: \.self) { item in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.url.abbreviatedPath).lineLimit(1).truncationMode(.middle)
                                Text(item.reason).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)

            HStack {
                Button("완전히 삭제…", role: .destructive) { confirmsPermanent = true }
                    .disabled(!session.canExecute)
                    .help("휴지통을 거치지 않고 바로 지웁니다. 되돌릴 수 없습니다.")
                Spacer()
                Button("취소") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("휴지통으로 이동") {
                    session.execute(context: context, onFinish: onFinish)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!session.canExecute)
            }
            .padding(16)
        }
        .alert("완전히 삭제할까요?", isPresented: $confirmsPermanent) {
            Button("완전히 삭제", role: .destructive) {
                session.execute(context: context, permanently: true, onFinish: onFinish)
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("선택한 \(plan?.items.count ?? 0)개 항목(\((plan?.totalBytes ?? 0).bytesText))을 휴지통을 거치지 않고 바로 지웁니다. 되돌릴 수 없고 삭제 기록에서도 복구할 수 없습니다.")
        }
        .task {
            // 검토 중 실행 상태를 주기적으로 갱신 (종료 요청 후 반영)
            while !Task.isCancelled {
                session.refreshRunning()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func warning<Actions: View>(systemImage: String, tone: Color, text: String,
                                        @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(tone)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            actions()
        }
        .font(.callout)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }
}

private struct ResultView: View {
    let result: RemovalResult
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Image(systemName: result.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(result.failed.isEmpty ? .green : .orange)
                Text("\(result.freedBytes.bytesText) 정리됨")
                    .font(.title2.weight(.semibold))
                Text(result.trashed.isEmpty ? "완전히 삭제했습니다 (예상치)." : "휴지통을 비우면 디스크 공간이 실제로 확보됩니다 (예상치).")
                    .foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    if result.deleted.isEmpty {
                        Label("이동 \(result.trashed.count)", systemImage: "trash")
                    } else {
                        Label("완전 삭제 \(result.deleted.count)", systemImage: "xmark.bin")
                    }
                    Label("건너뜀 \(result.skipped.count)", systemImage: "forward")
                    Label("실패 \(result.failed.count)", systemImage: "xmark.octagon")
                }
                .font(.callout)
                .padding(.top, 4)
                if (result.trashed + result.deleted).contains(where: { $0.item.category.needsReregistrationAfterRestore }) {
                    Text("LaunchAgents·Daemons·Helper는 다시 로그인하거나 재시동해야 완전히 해제됩니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)

            let problems = result.failed + result.skipped
            if !problems.isEmpty {
                List(problems, id: \.item.id) { entry in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.item.url.abbreviatedPath).lineLimit(1).truncationMode(.middle)
                        Text(reason(entry.outcome)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
            } else {
                Spacer()
            }

            HStack {
                Text(result.trashed.isEmpty ? "완전히 삭제한 항목은 복구할 수 없습니다." : "삭제 기록에서 복구할 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("닫기", action: close)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }

    private func reason(_ outcome: RemovalOutcome) -> String {
        switch outcome {
        case .trashed: "이동됨"
        case .deleted: "완전히 삭제됨"
        case .skipped(let reason): "건너뜀: \(reason)"
        case .failed(let reason): "실패: \(reason)"
        }
    }
}
