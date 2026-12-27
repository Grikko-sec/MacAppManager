import AppKit
import Observation
import SwiftData
import SwiftUI
import MacAppManagerCore

/// 공간 정리: 캐시·로그·개발 도구 찌꺼기·기기 백업·Time Machine 로컬 스냅샷
@MainActor @Observable
final class SpaceCleanupModel {
    private(set) var report: CleanupReport?
    private(set) var snapshots: [String] = []
    private(set) var isLoading = false
    private(set) var isDeletingSnapshots = false
    private(set) var progress: (done: Int, total: Int) = (0, 0)
    var selection: Set<CleanupItem.ID> = []
    var errorMessage: String?
    private var task: Task<Void, Never>?

    func reload(apps: [AppRecord], removedAppNames: [String], userLibrary: URL) {
        task?.cancel()
        isLoading = true
        progress = (0, 0)
        let installed = apps.map { SpaceCleaner.AppIdentity(name: $0.name, bundleIdentifier: $0.bundleIdentifier) }
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> SpaceCleaner.AppIdentity? in
            guard let name = app.localizedName else { return nil }
            return SpaceCleaner.AppIdentity(name: name, bundleIdentifier: app.bundleIdentifier)
        }
        task = Task {
            let snapshots = await Task.detached { LocalSnapshots.list() }.value
            let report = await SpaceCleaner(userLibrary: userLibrary).scan(
                installed: installed, running: running, removedAppNames: removedAppNames,
                progress: { done, total in Task { @MainActor in self.progress = (done, total) } })
            guard !Task.isCancelled else { return }
            self.snapshots = snapshots
            self.report = report
            selection = Set(report.items.filter(\.isDefaultSelected).map(\.id))
            isLoading = false
        }
    }

    func items(of kind: CleanupKind) -> [CleanupItem] { report?.items(of: kind) ?? [] }

    var selectedItems: [CleanupItem] { report?.items.filter { selection.contains($0.id) } ?? [] }

    func toggle(_ item: CleanupItem) {
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func setGroup(_ items: [CleanupItem], selected: Bool) {
        for item in items { if selected { selection.insert(item.id) } else { selection.remove(item.id) } }
    }

    /// 확인창에서 사용자가 삭제를 누른 뒤에만 호출된다
    func deleteSnapshots(onDone: @escaping () -> Void) {
        let dates = snapshots
        isDeletingSnapshots = true
        Task {
            let result: Result<Void, Error> = await Task.detached { Result { try LocalSnapshots.delete(dates) } }.value
            let remaining = await Task.detached { LocalSnapshots.list() }.value
            isDeletingSnapshots = false
            snapshots = remaining
            if case .failure(let error) = result, error as? PackageReceiptError != .cancelled {
                errorMessage = error.localizedDescription
            } else if case .success = result, !remaining.isEmpty {
                errorMessage = "스냅샷 \(remaining.count)개가 지워지지 않았습니다. macOS가 사용 중인 스냅샷일 수 있습니다."
            }
            onDone()
        }
    }
}

extension CleanupKind {
    var title: String {
        switch self {
        case .appCaches: "앱 캐시"
        case .logs: "로그"
        case .developer: "개발 도구 찌꺼기"
        case .deviceBackups: "iPhone·iPad 백업"
        }
    }

    var systemImage: String {
        switch self {
        case .appCaches: "archivebox"
        case .logs: "doc.text.magnifyingglass"
        case .developer: "hammer"
        case .deviceBackups: "iphone"
        }
    }

    var detail: String {
        switch self {
        case .appCaches: "앱이 다시 만드는 임시 데이터입니다. 실행 중인 앱의 캐시는 지우지 않는 것이 좋습니다."
        case .logs: "앱이 남긴 기록 파일입니다."
        case .developer: "Xcode 빌드 폴더(DerivedData), 기기 지원 파일, 시뮬레이터 캐시입니다. 다음 빌드 때 다시 만들어집니다."
        case .deviceBackups: "Finder로 만든 iPhone·iPad 백업입니다. 지우면 그 백업으로 복원할 수 없습니다."
        }
    }
}

struct SpaceCleanupView: View {
    @Bindable var model: SpaceCleanupModel
    let library: AppLibrary
    @Binding var removal: RemovalSession?
    @Query private var logs: [OperationLog]
    @State private var collapsed: Set<CleanupKind> = []
    @State private var confirmsSnapshots = false

    private var removedAppNames: [String] {
        Array(Set(logs.flatMap(\.entries).filter { $0.category == .appBundle }.map(\.appName)))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    NoticeStrip(systemImage: "info.circle",
                                text: "처음에는 삭제한 앱의 남은 파일만 선택됩니다. 지울 항목을 직접 고르면 검토 창에서 한 번 더 확인한 뒤 지웁니다. 앱 설정·문서(Application Support·Containers)와 macOS 임시 파일·가상 메모리는 목록에 넣지 않습니다.")
                    snapshotCard
                    if let report = model.report {
                        ForEach(CleanupKind.allCases) { kind in
                            let items = report.items(of: kind)
                            if !items.isEmpty { groupCard(kind, items: items) }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
            .overlay {
                if model.isLoading && model.report == nil {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text(model.progress.total > 0 ? "용량 측정 중… \(model.progress.done)/\(model.progress.total)" : "찾는 중…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            BottomRemoveBar(count: model.selectedItems.count,
                            bytes: model.selectedItems.compactMap(\.size?.allocated).reduce(0, +),
                            title: "검토 후 삭제") {
                let candidates = model.selectedItems.map(\.removalCandidate)
                guard !candidates.isEmpty else { return }
                removal = RemovalSession(
                    title: "공간 정리",
                    groups: [RemovalSelection(ownerName: "공간 정리", ownerBundleID: nil, candidates: candidates,
                                              selected: Set(candidates.map(\.id)))],
                    roots: library.roots, extraAllowedParents: model.report?.allowedParents ?? [])
            }
        }
        .task { if model.report == nil { reload() } }
        // 삭제 검토 창이 닫히면 다시 측정
        .onChange(of: removal == nil) { _, closed in if closed { reload() } }
        .alert("Time Machine 로컬 스냅샷 \(model.snapshots.count)개를 삭제할까요?", isPresented: $confirmsSnapshots) {
            Button("삭제", role: .destructive) { model.deleteSnapshots {} }
            Button("취소", role: .cancel) {}
        } message: {
            Text("이 Mac에 임시로 보관된 백업입니다. Time Machine 백업 디스크에 있는 백업은 지워지지 않습니다. 관리자 암호가 필요하며 되돌릴 수 없습니다.")
        }
        .alert("정리하지 못했습니다",
               isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("확인") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func reload() {
        model.reload(apps: library.apps, removedAppNames: removedAppNames, userLibrary: library.roots.userLibrary)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("공간 정리").font(.system(size: 22, weight: .bold))
                let total = model.report?.items.compactMap(\.size?.allocated).reduce(0, +) ?? 0
                Text(model.report == nil ? "시스템 데이터를 늘리는 캐시·로그·백업을 찾습니다" : "정리할 수 있는 항목 \(model.report?.items.count ?? 0)개 · \(total.bytesText)")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isLoading { ProgressView().controlSize(.small) }
            Button("다시 찾기", systemImage: "arrow.clockwise") { reload() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(model.isLoading)
        }
        .font(.system(size: 15))
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private var snapshotCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.2.circlepath").foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text("Time Machine 로컬 스냅샷").font(.system(size: 15, weight: .medium))
                Text(model.snapshots.isEmpty ? "없음" : "\(model.snapshots.count)개 · 용량은 macOS가 알려주지 않습니다")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isDeletingSnapshots {
                ProgressView().controlSize(.small)
            } else {
                Button("스냅샷 삭제…") { confirmsSnapshots = true }
                    .disabled(model.snapshots.isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
    }

    private func groupCard(_ kind: CleanupKind, items: [CleanupItem]) -> some View {
        let selectedCount = items.filter { model.selection.contains($0.id) }.count
        let value: TriStateCheckbox.Value = selectedCount == 0 ? .off : selectedCount == items.count ? .on : .mixed
        let isExpanded = !collapsed.contains(kind)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                TriStateCheckbox(value: value) { model.setGroup(items, selected: value != .on) }
                Image(systemName: kind.systemImage).foregroundStyle(.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(kind.title).font(.system(size: 15, weight: .medium))
                        Text("\(items.count)").font(.system(size: 13)).foregroundStyle(.tertiary)
                        if selectedCount > 0 {
                            Badge(text: "\(selectedCount)개 선택", tone: .caution)
                        }
                    }
                    Text(kind.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Text(items.compactMap(\.size?.allocated).reduce(0, +).bytesText)
                    .font(.system(size: 14).monospacedDigit()).foregroundStyle(.secondary)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if isExpanded { collapsed.insert(kind) } else { collapsed.remove(kind) }
                    }
                } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(isExpanded ? 90 : 0)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "접기" : "펼치기")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            if isExpanded {
                Divider().padding(.leading, 10)
                ForEach(items) { item in
                    CleanupRow(item: item, isSelected: model.selection.contains(item.id)) { model.toggle(item) }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
    }
}

private struct CleanupRow: View {
    let item: CleanupItem
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle("선택", isOn: Binding(get: { isSelected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.name).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                    ownerBadge
                }
                PathText(url: item.url)
            }
            Spacer(minLength: 4)
            Text(item.size?.text ?? "—").font(.system(size: 13.5).monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("경로 복사") { Clipboard.copy(item.url.path) }
        }
    }

    @ViewBuilder
    private var ownerBadge: some View {
        switch item.owner {
        case .running(let name): Badge(text: "\(name) 실행 중", tone: .caution)
        case .installed(let name): Badge(text: name)
        case .removedApp(let name): Badge(text: "삭제한 앱(\(name))의 남은 파일", tone: .positive)
        case .unknown: EmptyView()
        }
    }
}
