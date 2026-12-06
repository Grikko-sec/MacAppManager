import AppKit
import Observation
import SwiftUI
import MacAppManagerCore

@MainActor @Observable
final class UpdatesModel {
    private(set) var report: UpdateReport?
    private(set) var isChecking = false
    private(set) var progress = (done: 0, total: 0)
    var selection: Set<AppUpdate.ID> = []
    var searchText = ""

    func check(apps: [AppRecord]) {
        isChecking = true
        progress = (0, 0)
        Task {
            let report = await UpdateChecker().check(apps) { done, total in
                Task { @MainActor in self.progress = (done, total) }
            }
            self.report = report
            selection = selection.filter { id in report.updates.contains { $0.id == id } }
            isChecking = false
        }
    }

    func updates(from source: AppUpdate.Source) -> [AppUpdate] {
        let updates = report?.updates.filter { $0.source == source } ?? []
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? updates : updates.filter { $0.app.name.localizedCaseInsensitiveContains(query) }
    }

    var selectedUpdates: [AppUpdate] { report?.updates.filter { selection.contains($0.id) } ?? [] }

    /// App Store 페이지 또는 내려받기 주소를 연다. 설치는 사용자가 진행한다.
    func openSelected() {
        for update in selectedUpdates {
            if let url = update.downloadURL {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.open(update.app.url)
            }
        }
    }
}

struct UpdatesView: View {
    @Bindable var model: UpdatesModel
    let library: AppLibrary
    @State private var isSearching = false
    @State private var collapsed: Set<AppUpdate.Source> = []

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                header
                Divider()
                list
                Divider()
                footer
            }
            .frame(minWidth: 360, idealWidth: 430, maxWidth: 600)

            VStack(spacing: 0) {
                IntroPanel(systemImage: "arrow.triangle.2.circlepath", title: "업데이트",
                           message: "앱을 최신 버전으로 유지하세요.\nApp Store와 개발자 업데이트 피드(Sparkle)에서 새 버전을 확인합니다.") {
                    VStack(spacing: 10) {
                        if model.report != nil {
                            Toggle("업데이트할 앱 모두 선택", isOn: Binding(
                                get: { !(model.report?.updates.isEmpty ?? true) && model.selection.count == model.report?.updates.count },
                                set: { model.selection = $0 ? Set(model.report?.updates.map(\.id) ?? []) : [] }))
                                .toggleStyle(.checkbox)
                                .font(.system(size: 15, weight: .medium))
                        }
                        Text("확인 버튼을 누를 때만 인터넷에 접속합니다. App Store 조회에는 Bundle ID만 보냅니다.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                HStack {
                    Text("App Store 페이지 또는 내려받기 주소를 엽니다. 설치는 직접 진행합니다.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.openSelected()
                    } label: {
                        Text("업데이트").font(.system(size: 19, weight: .semibold)).frame(minWidth: 190, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.extraLarge)
                    .disabled(model.selection.isEmpty)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("업데이트").font(.system(size: 22, weight: .bold))
                Spacer()
                Button(model.report == nil ? "업데이트 확인" : "다시 확인") { model.check(apps: library.apps) }
                    .disabled(model.isChecking || library.apps.isEmpty)
            }
            SearchField(text: $model.searchText, isSearching: $isSearching, prompt: "앱 이름")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var list: some View {
        if model.isChecking {
            VStack(spacing: 10) {
                ProgressView(value: Double(model.progress.done), total: Double(max(model.progress.total, 1)))
                    .frame(width: 200)
                Text("새 버전 확인 중… \(model.progress.done)/\(model.progress.total)")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let report = model.report {
            if report.updates.isEmpty {
                ContentUnavailableView("모두 최신 버전입니다", systemImage: "checkmark.circle",
                                       description: Text("확인한 앱 \(report.checkedCount)개"))
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        section(.appStore, title: "Mac App Store 업데이트")
                        section(.developer, title: "개발자 사이트 업데이트")
                    }
                    .padding(10)
                }
            }
        } else {
            ContentUnavailableView {
                Label("업데이트를 확인하지 않았습니다", systemImage: "arrow.down.circle")
            } description: {
                Text("App Store 앱과 Sparkle 업데이트 피드가 있는 앱의 새 버전을 확인합니다.")
            } actions: {
                Button("업데이트 확인") { model.check(apps: library.apps) }
                    .buttonStyle(.borderedProminent)
                    .disabled(library.apps.isEmpty)
            }
            .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func section(_ source: AppUpdate.Source, title: String) -> some View {
        let updates = model.updates(from: source)
        if !updates.isEmpty {
            let selectedCount = updates.filter { model.selection.contains($0.id) }.count
            let isExpanded = !collapsed.contains(source)
            HStack(spacing: 10) {
                TriStateCheckbox(value: selectedCount == 0 ? .off : selectedCount == updates.count ? .on : .mixed) {
                    let ids = updates.map(\.id)
                    if selectedCount == updates.count { model.selection.subtract(ids) } else { model.selection.formUnion(ids) }
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .foregroundStyle(.secondary)
                Text("\(title) (\(updates.count))").font(.system(size: 15, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isExpanded { collapsed.insert(source) } else { collapsed.remove(source) }
                }
            }
            if isExpanded {
                ForEach(updates) { update in
                    UpdateCard(update: update, isChecked: Binding(
                        get: { model.selection.contains(update.id) },
                        set: { if $0 { model.selection.insert(update.id) } else { model.selection.remove(update.id) } }))
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            if let report = model.report {
                Text("새 버전 \(report.updates.count)개 · 확인 \(report.checkedCount)개 · 확인 불가 \(report.unsupportedCount)개"
                     + (report.failures.isEmpty ? "" : " · 실패 \(report.failures.count)개"))
                    .help("확인 불가: App Store 앱이 아니고 Sparkle 업데이트 피드도 없는 앱 (자체 업데이터 사용)")
            } else {
                Text("설치된 앱 \(library.apps.count)개")
            }
            Spacer()
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct UpdateCard: View {
    let update: AppUpdate
    @Binding var isChecked: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            Toggle("업데이트 선택", isOn: $isChecked).toggleStyle(.checkbox).labelsHidden()
            AppIconView(url: update.app.url, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(update.app.name).font(.system(size: 15, weight: .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(update.installedVersion).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(update.latestVersion).foregroundStyle(.green).fontWeight(.medium)
                }
                .font(.system(size: 13).monospacedDigit())
            }
            Spacer(minLength: 4)
            if let notes = update.releaseNotesURL {
                Button("변경 사항", systemImage: "doc.text") { NSWorkspace.shared.open(notes) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("변경 사항 보기")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isHovering ? Color.primary.opacity(0.06) : Color.primary.opacity(0.025))
        )
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("앱 열기 (앱 자체 업데이트 사용)") { NSWorkspace.shared.open(update.app.url) }
            if let url = update.downloadURL { Button("내려받기 주소 열기") { NSWorkspace.shared.open(url) } }
        }
    }
}
