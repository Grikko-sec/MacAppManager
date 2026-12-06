import AppKit
import SwiftUI
import MacAppManagerCore

enum MenuBarSettings {
    static let showKey = "showMenuBar"
}

/// 삭제 감지: 앱이 지워진 뒤 남은 파일을 보여주고 정리할지 묻는다
struct LeftoversSheet: View {
    @Bindable var state: AppState

    var body: some View {
        if let item = state.leftovers.first {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    AppIconView(url: item.app.url, size: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(item.app.name) 앱이 삭제되었습니다").font(.system(size: 19, weight: .semibold))
                        Text("남은 관련 파일 \(item.candidates.count)개를 찾았습니다. 검토한 뒤 휴지통으로 옮길 수 있습니다.")
                            .foregroundStyle(.secondary)
                        if state.leftovers.count > 1 {
                            Text("삭제된 앱 \(state.leftovers.count - 1)개가 더 있습니다.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(20)
                Divider()
                ScrollView {
                    CandidateGroupList(
                        candidates: item.candidates,
                        isSelected: { item.selection.contains($0.id) },
                        toggle: { candidate in update(item) { $0.formSymmetricDifference([candidate.id]) } },
                        setGroup: { candidates, on in
                            update(item) { on ? $0.formUnion(candidates.map(\.id)) : $0.subtract(candidates.map(\.id)) }
                        })
                        .padding(16)
                }
                Divider()
                HStack(spacing: 12) {
                    Text("선택 \(item.selection.count)개 · \(item.bytes.bytesText)")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button("무시") { state.leftovers.removeAll { $0.id == item.id } }
                        .keyboardShortcut(.cancelAction)
                    Button("검토 후 제거…") { state.reviewLeftovers(item) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(item.selection.isEmpty)
                }
                .padding(16)
            }
            .frame(width: 640, height: 560)
        }
    }

    private func update(_ item: AppState.Leftovers, _ change: (inout Set<FileCandidate.ID>) -> Void) {
        guard let index = state.leftovers.firstIndex(where: { $0.id == item.id }) else { return }
        change(&state.leftovers[index].selection)
    }
}

/// 메뉴 막대 창
struct MenuBarView: View {
    let state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26)
                Text("Mac App Manager").font(.headline)
                Spacer()
            }
            DiskSpaceView()
            Divider()
            row("잔여 파일", remainsText)
            row("업데이트", updatesText)
            row("앱 목록 확인", state.library.lastInventoryDate.map(relative) ?? "아직 안 함")
            Divider()
            Text("최근 설치·삭제").font(.subheadline.weight(.semibold))
            if state.recentChanges.isEmpty {
                Text(state.isWatching ? "감지된 변경이 없습니다" : "삭제 감지가 꺼져 있습니다 (설정)")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(state.recentChanges.prefix(5)) { recent in
                    HStack(spacing: 6) {
                        Image(systemName: icon(recent.change)).foregroundStyle(.secondary).frame(width: 16)
                        Text(recent.change.app.name).lineLimit(1)
                        Text(label(recent.change)).foregroundStyle(.secondary)
                        Spacer()
                        Text(relative(recent.date)).font(.caption).foregroundStyle(.tertiary)
                    }
                    .font(.callout)
                }
            }
            Divider()
            HStack {
                Button("빠른 스캔") { state.quickScan() }
                    .disabled(state.remains.isScanning || state.library.isLoading)
                    .help("앱 목록을 다시 읽고 잔여 파일을 찾습니다")
                Spacer()
                Button("메인 창 열기") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .buttonStyle(.borderedProminent)
            }
            Button("Mac App Manager 종료") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.callout)
        }
        .padding(14)
        .frame(width: 320)
    }

    private var remainsText: String {
        switch state.remains.state {
        case .scanning: "찾는 중…"
        case .finished(let report):
            "\(report.groups.count)묶음 · \(report.totalAllocated.bytesText) (\(relative(report.date)))"
        case .failed: "스캔 실패"
        case .idle: "아직 스캔 안 함"
        }
    }

    private var updatesText: String {
        if state.updates.isChecking { return "확인 중…" }
        guard let report = state.updates.report else { return "아직 확인 안 함" }
        return "새 버전 \(report.updates.count)개 (\(relative(report.date)))"
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }

    private func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    private func icon(_ change: AppChange) -> String {
        switch change {
        case .installed: "plus.circle"
        case .removed: "trash"
        case .updated: "arrow.up.circle"
        }
    }

    private func label(_ change: AppChange) -> String {
        switch change {
        case .installed: "설치"
        case .removed: "삭제"
        case .updated(let app, let from): "업데이트 \(from ?? "?") → \(app.version ?? "?")"
        }
    }
}

/// 시동 디스크 여유 공간 (macOS가 중요 작업에 쓸 수 있다고 보고하는 값)
private struct DiskSpaceView: View {
    @State private var space: (free: Int64, total: Int64)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("디스크 여유 공간").foregroundStyle(.secondary)
                Spacer()
                if let space {
                    Text("\(space.free.bytesText) / \(space.total.bytesText)").monospacedDigit()
                } else {
                    Text("확인 불가").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            if let space, space.total > 0 {
                ProgressView(value: Double(space.total - space.free), total: Double(space.total))
            }
        }
        .onAppear {
            let values = try? URL(filePath: "/").resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            if let free = values?.volumeAvailableCapacityForImportantUsage, let total = values?.volumeTotalCapacity {
                space = (free, Int64(total))
            }
        }
    }
}
