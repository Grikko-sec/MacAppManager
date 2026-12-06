import SwiftUI
import MacAppManagerCore

/// 잔여 파일 목록 (Apps/Remains 의 Remains)
struct RemainsListView: View {
    let model: RemainsModel
    let library: AppLibrary
    @Binding var removal: RemovalSession?

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            footer
        }
        .task {
            if case .idle = model.state, !library.apps.isEmpty { rescan() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            ContentUnavailableView {
                Label("잔여 파일", systemImage: "tray.full")
            } description: {
                Text("삭제된 앱이 남긴 파일을 찾습니다.")
            } actions: {
                Button("스캔") { rescan() }.disabled(library.apps.isEmpty)
            }
            .frame(maxHeight: .infinity)
        case .scanning:
            VStack(spacing: 10) {
                ProgressView()
                Text("잔여 파일 찾는 중…")
                if let location = model.currentLocation {
                    Text(URL(filePath: location).abbreviatedPath)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 320)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("스캔 실패", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("다시 스캔") { rescan() }
            }
            .frame(maxHeight: .infinity)
        case .finished(let report):
            if report.groups.isEmpty {
                ContentUnavailableView("잔여 파일 없음", systemImage: "checkmark.circle",
                                       description: Text("설치되지 않은 앱이 남긴 파일을 찾지 못했습니다."))
                    .frame(maxHeight: .infinity)
            } else {
                list(report)
            }
        }
    }

    private func list(_ report: RemainsReport) -> some View {
        let query = library.searchText.trimmingCharacters(in: .whitespaces)
        let groups = query.isEmpty ? report.groups : report.groups.filter { $0.id.localizedCaseInsensitiveContains(query) }
        return ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(groups) { group in
                    RemainsCard(group: group,
                                selectedCount: model.selection[group.id]?.count ?? 0,
                                isFocused: model.focusedID == group.id,
                                isChecked: Binding {
                                    !(model.selection[group.id]?.isEmpty ?? true)
                                } set: { checked in
                                    model.setCandidates(checked ? group.candidates.filter(\.isDefaultSelected).nonEmptyOr(group.candidates)
                                                        : group.candidates, in: group, selected: checked)
                                })
                        .onTapGesture { model.focusedID = group.id }
                }
            }
            .padding(10)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                if let report = model.report {
                    Text("잔여 묶음 \(report.groups.count)개 · \(report.totalAllocated.bytesText)")
                    Text("선택 \(model.totalSelectedCount)개 · \(model.totalSelectedBytes.bytesText)")
                } else {
                    Text("설치된 앱 \(library.apps.count)개 기준으로 탐색")
                }
            }
            .foregroundStyle(.secondary)
            Spacer()
            Button("다시 스캔", systemImage: "arrow.clockwise") { rescan() }
                .labelStyle(.iconOnly)
                .disabled(model.isScanning || library.apps.isEmpty)
                .help("잔여 파일 다시 스캔")
            Button("선택 항목 제거…") {
                removal = RemovalSession(title: "잔여 파일", groups: model.removalGroups(), roots: library.roots)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.totalSelectedCount == 0)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func rescan() {
        model.scan(apps: library.apps, measureContainers: library.hasFullDiskAccess)
    }
}

private extension Array {
    func nonEmptyOr(_ other: [Element]) -> [Element] { isEmpty ? other : self }
}

private struct RemainsCard: View {
    let group: RemainsGroup
    let selectedCount: Int
    let isFocused: Bool
    @Binding var isChecked: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Toggle("삭제 대상", isOn: $isChecked)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!group.candidates.contains(where: \.isSelectable))
            Image(systemName: "shippingbox")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.id)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    Text("파일 \(group.candidates.count)개")
                    if selectedCount > 0 { Text("· \(selectedCount)개 선택") }
                    if group.vendorInstalled { Text("· 같은 제조사 앱 있음").foregroundStyle(.orange) }
                }
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(group.totalAllocated.bytesText)
                .font(.system(size: 13.5).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isFocused ? Color.accentColor.opacity(0.16)
                      : isHovering ? Color.primary.opacity(0.06) : Color.primary.opacity(0.025))
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isFocused ? [.isSelected, .isButton] : .isButton)
    }
}

/// 잔여 파일 묶음 상세
struct RemainsDetailView: View {
    let group: RemainsGroup
    let model: RemainsModel
    let roots: ScanRoots
    @Binding var removal: RemovalSession?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    NoticeStrip(systemImage: "info.circle", text: noticeText)
                    CandidateGroupList(candidates: group.candidates,
                                       isSelected: { model.isSelected($0, in: group) },
                                       toggle: { model.toggle($0, in: group) },
                                       setGroup: { model.setCandidates($0, in: group, selected: $1) })
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
            Divider()
            BottomRemoveBar(count: model.selection[group.id]?.count ?? 0,
                            bytes: model.selectedBytes(in: group)) {
                removal = RemovalSession(title: group.id, groups: model.removalGroups(only: group), roots: roots)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 22) {
            Image(systemName: "shippingbox")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 128, height: 128)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(group.id)
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    Text(group.totalAllocated.bytesText)
                        .font(.system(size: 22, weight: .semibold).monospacedDigit())
                }
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("상태").foregroundStyle(.secondary)
                        Text("설치된 앱 없음").frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    GridRow {
                        Text("마지막 수정").foregroundStyle(.secondary)
                        Text(group.lastModified?.shortText ?? "확인 불가").frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .font(.system(size: 14.5))
            }
        }
        .padding(22)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var noticeText: String {
        if group.vendorInstalled {
            return "같은 제조사(\(group.vendor))의 다른 앱이 설치되어 있어 공유 파일일 수 있습니다. 기본 선택하지 않았습니다."
        }
        return "이 ID를 가진 앱이 설치·실행·등록되어 있지 않습니다. 실행 파일이 사라진 실행 항목만 기본 선택하며, 나머지는 검토 후 선택하세요."
    }
}

/// 유형별로 묶은 후보 목록 (체크박스 + 접기)
struct CandidateGroupList: View {
    let candidates: [FileCandidate]
    let isSelected: (FileCandidate) -> Bool
    let toggle: (FileCandidate) -> Void
    let setGroup: ([FileCandidate], Bool) -> Void
    @State private var collapsed: Set<FileCategory> = []

    var body: some View {
        let groups = Dictionary(grouping: candidates, by: \.category)
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(groups.keys.sorted(), id: \.self) { category in
                card(category, items: groups[category] ?? [])
            }
        }
    }

    private func card(_ category: FileCategory, items: [FileCandidate]) -> some View {
        let selectable = items.filter(\.isSelectable)
        let selectedCount = selectable.filter(isSelected).count
        let value: TriStateCheckbox.Value = selectedCount == 0 ? .off : selectedCount == selectable.count ? .on : .mixed
        let subtotal = items.compactMap(\.size?.allocated).reduce(0, +)
        let isExpanded = !collapsed.contains(category)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                TriStateCheckbox(value: value, isEnabled: !selectable.isEmpty) { setGroup(items, value != .on) }
                Image(systemName: category.systemImage).foregroundStyle(.secondary).frame(width: 16)
                Text(category.title).font(.system(size: 15, weight: .medium))
                Text("\(items.count)").font(.system(size: 13)).foregroundStyle(.tertiary)
                if category.mayContainUserData { Badge(text: "사용자 데이터 가능", tone: .caution) }
                Spacer(minLength: 4)
                Text(subtotal.bytesText).font(.system(size: 14).monospacedDigit()).foregroundStyle(.secondary)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if isExpanded { collapsed.insert(category) } else { collapsed.remove(category) }
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "접기" : "펼치기")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            if isExpanded {
                Divider().padding(.leading, 10)
                ForEach(items) { candidate in
                    CandidateRow(candidate: candidate, isSelected: isSelected(candidate)) { toggle(candidate) }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
    }
}

/// 상세 화면 하단: 선택 용량 + 큰 제거 버튼
struct BottomRemoveBar: View {
    let count: Int
    let bytes: Int64
    var title = "제거"
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text("선택 \(count)개").font(.system(size: 13)).foregroundStyle(.secondary)
                Text(bytes.bytesText).font(.system(size: 19, weight: .semibold).monospacedDigit())
            }
            Spacer()
            Button(action: action) {
                Text(title)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(minWidth: 190, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .disabled(count == 0)
            .keyboardShortcut(.delete, modifiers: .command)
            .help("선택한 항목을 검토 후 휴지통으로 옮깁니다 (⌘⌫)")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }
}
