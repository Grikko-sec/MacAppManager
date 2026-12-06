import AppKit
import Observation
import SwiftUI
import MacAppManagerCore

/// 시작 프로그램 목록 상태
@MainActor @Observable
final class StartupModel {
    private(set) var items: [StartupItem] = []
    private(set) var isLoading = false
    private(set) var busyIDs: Set<StartupItem.ID> = []
    var errorMessage: String?
    var focusedID: StartupItem.ID?
    var searchText = ""

    func reload(apps: [AppRecord], roots: ScanRoots) {
        isLoading = true
        Task {
            let items = await Task.detached {
                let state = Launchctl.currentState()
                return StartupScanner.scan(roots: roots, apps: apps, disabled: state.disabled, loaded: state.loaded)
            }.value
            self.items = items
            isLoading = false
        }
    }

    var visibleItems: [StartupItem] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.label.localizedCaseInsensitiveContains(query) || ($0.ownerName?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    func item(id: StartupItem.ID?) -> StartupItem? {
        items.first { $0.id == id }
    }

    /// 켜기/끄기. 시스템 항목은 관리자 암호 창이 뜬다.
    func setEnabled(_ enabled: Bool, _ item: StartupItem, apps: [AppRecord], roots: ScanRoots) {
        busyIDs.insert(item.id)
        Task {
            let result: Result<Void, Error> = await Task.detached {
                Result { try Launchctl.setEnabled(enabled, item: item) }
            }.value
            busyIDs.remove(item.id)
            if case .failure(let error) = result, error as? LaunchctlError != .cancelled {
                errorMessage = error.localizedDescription
            }
            reload(apps: apps, roots: roots)
        }
    }
}

extension StartupItem.Kind {
    var title: String {
        switch self {
        case .userAgent: "사용자 실행 항목"
        case .globalAgent: "모든 사용자 실행 항목"
        case .daemon: "시스템 데몬"
        case .appLoginItem: "앱 로그인 항목"
        }
    }
}

extension StartupItem {
    /// 앱 로그인 항목은 도우미 앱 이름, 실행 항목은 연결된 앱 이름 (없으면 Label)
    var displayName: String {
        if kind == .appLoginItem { return plistURL.deletingPathExtension().lastPathComponent }
        return ownerName ?? label
    }

    /// 같은 앱의 항목이 여럿일 때 구분할 수 있도록 종류와 Label(또는 소속 앱)을 함께 보여준다
    var subtitle: String {
        if kind == .appLoginItem { return "\(kind.title) · \(ownerName ?? label)" }
        return ownerName == nil ? kind.title : "\(kind.title) · \(label)"
    }
}

/// 시작 프로그램: 목록 | 상세
struct StartupView: View {
    @Bindable var model: StartupModel
    let library: AppLibrary
    @Binding var removal: RemovalSession?
    @State private var isSearching = false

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

            Group {
                if let item = model.item(id: model.focusedID) {
                    StartupDetailView(item: item, model: model, library: library, removal: $removal)
                        .id(item.id)
                } else {
                    IntroPanel(systemImage: "power",
                               title: "시작 프로그램",
                               message: "Mac에 로그인할 때 자동으로 실행되는 프로그램과 프로세스입니다.\n항목을 선택해 상태를 바꾸거나 삭제하세요.") {
                        Button("로그인 항목 설정 열기") { Permissions.openLoginItemsSettings() }
                    }
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { if model.items.isEmpty { model.reload(apps: library.apps, roots: library.roots) } }
        .alert("상태를 바꾸지 못했습니다",
               isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("확인") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("시작 프로그램").font(.system(size: 22, weight: .bold))
                Spacer()
                Button("새로 고침", systemImage: "arrow.clockwise") {
                    model.reload(apps: library.apps, roots: library.roots)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(model.isLoading)
            }
            SearchField(text: $model.searchText, isSearching: $isSearching, prompt: "이름, Label")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(model.visibleItems) { item in
                    StartupCard(item: item, isFocused: model.focusedID == item.id,
                                isBusy: model.busyIDs.contains(item.id)) { enabled in
                        model.setEnabled(enabled, item, apps: library.apps, roots: library.roots)
                    }
                    .onTapGesture { model.focusedID = item.id }
                }
            }
            .padding(10)
        }
        .overlay {
            if model.isLoading && model.items.isEmpty {
                ProgressView("시작 프로그램을 읽는 중…")
            } else if model.visibleItems.isEmpty && !model.isLoading {
                ContentUnavailableView("시작 프로그램 없음", systemImage: "power")
            }
        }
    }

    private var footer: some View {
        let disabled = model.items.filter { $0.isDisabled == true }.count
        let missing = model.items.filter(\.isProgramMissing).count
        return HStack {
            Text("전체 \(model.items.count)개 · 꺼짐 \(disabled)개" + (missing > 0 ? " · 실행 파일 없음 \(missing)개" : ""))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct StartupCard: View {
    let item: StartupItem
    let isFocused: Bool
    let isBusy: Bool
    let setEnabled: (Bool) -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            StartupIcon(item: item, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayName)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    Text(item.subtitle).truncationMode(.middle)
                    if item.isProgramMissing { Text("· 실행 파일 없음").foregroundStyle(.orange) }
                }
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isBusy {
                ProgressView().controlSize(.small)
            } else if item.kind == .appLoginItem {
                Text("시스템 설정").font(.system(size: 12)).foregroundStyle(.tertiary)
            } else {
                Toggle("사용", isOn: Binding(get: { item.isEnabled }, set: { setEnabled($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help(item.requiresAdmin ? "관리자 암호가 필요합니다" : "켜기/끄기")
            }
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
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isFocused ? [.isSelected, .isButton] : .isButton)
    }
}

private struct StartupIcon: View {
    let item: StartupItem
    let size: CGFloat

    var body: some View {
        if let owner = item.ownerAppURL {
            AppIconView(url: owner, size: size)
        } else {
            Image(systemName: item.kind == .daemon ? "gearshape.2" : "power")
                .font(.system(size: size * 0.5, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

private struct StartupDetailView: View {
    let item: StartupItem
    let model: StartupModel
    let library: AppLibrary
    @Binding var removal: RemovalSession?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 22) {
                        StartupIcon(item: item, size: 128)
                        VStack(alignment: .leading, spacing: 12) {
                            Text(item.displayName).font(.system(size: 22, weight: .semibold)).lineLimit(2)
                            Divider()
                            HStack {
                                Text("상태").foregroundStyle(.secondary)
                                Spacer()
                                Text(stateText)
                            }
                            .font(.system(size: 14.5))
                        }
                    }
                    .padding(22)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08)))

                    if item.isProgramMissing {
                        NoticeStrip(systemImage: "exclamationmark.triangle",
                                    text: "실행 파일이 없습니다. 삭제된 앱이 남긴 항목일 가능성이 높습니다.")
                    }
                    if item.kind == .appLoginItem {
                        NoticeStrip(systemImage: "info.circle",
                                    text: "앱 안에 들어 있는 로그인 항목입니다. 켜고 끄는 것은 시스템 설정 > 일반 > 로그인 항목에서 합니다.")
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        Text("일반").font(.system(size: 18, weight: .semibold)).padding(.bottom, 6)
                        row("종류", item.kind.title)
                        row("Label", item.label)
                        row("연결된 앱", item.ownerName ?? "확인 불가")
                        row("실행 파일", item.program ?? "없음")
                        if item.kind != .appLoginItem {
                            row("로그인 시 실행", item.runAtLoad ? "예" : "아니요")
                            row("항상 유지", item.keepAlive ? "예" : "아니요")
                            row("권한", item.requiresAdmin ? "관리자 암호 필요" : "사용자")
                        }
                        HStack {
                            Text("위치").foregroundStyle(.secondary)
                            Spacer(minLength: 20)
                            PathText(url: item.plistURL)
                        }
                        .font(.system(size: 14.5))
                        .padding(.vertical, 9)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
            Divider()
            HStack(spacing: 12) {
                if item.kind == .appLoginItem {
                    Spacer()
                    Button("로그인 항목 설정 열기") { Permissions.openLoginItemsSettings() }
                        .controlSize(.large)
                } else {
                    Button(item.isEnabled ? "끄기" : "켜기") {
                        model.setEnabled(!item.isEnabled, item, apps: library.apps, roots: library.roots)
                    }
                    .controlSize(.large)
                    .disabled(model.busyIDs.contains(item.id))
                    Spacer()
                    Button {
                        guard let candidate = item.removalCandidate else { return }
                        removal = RemovalSession(
                            title: item.displayName,
                            groups: [RemovalSelection(ownerName: item.displayName, ownerBundleID: nil,
                                                      candidates: [candidate], selected: [candidate.id])],
                            roots: library.roots)
                    } label: {
                        Text("제거").font(.system(size: 19, weight: .semibold)).frame(minWidth: 190, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.extraLarge)
                    .help("실행 항목 파일(plist)을 휴지통으로 옮깁니다. 먼저 끄면 지금 실행 중인 것도 멈춥니다.")
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
    }

    private var stateText: String {
        if item.kind == .appLoginItem { return "시스템 설정에서 관리" }
        var parts = [item.isEnabled ? "켜짐" : "꺼짐"]
        if let loaded = item.isLoaded { parts.append(loaded ? "실행 중" : "대기") }
        return parts.joined(separator: " · ")
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 20)
                Text(value).multilineTextAlignment(.trailing).lineLimit(3).textSelection(.enabled)
            }
            .font(.system(size: 14.5))
            .padding(.vertical, 9)
            Divider()
        }
    }
}

/// 항목을 선택하지 않았을 때 오른쪽 안내
struct IntroPanel<Actions: View>: View {
    let systemImage: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.system(size: 30, weight: .bold))
            Text(message)
                .font(.system(size: 15))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Image(systemName: systemImage)
                .font(.system(size: 96, weight: .ultraLight))
                .foregroundStyle(Color.accentColor.opacity(0.8))
                .padding(.vertical, 40)
            actions
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.07)))
        .padding(20)
    }
}

/// 돋보기 버튼을 누르면 펼쳐지는 검색 칸
struct SearchField: View {
    @Binding var text: String
    @Binding var isSearching: Bool
    let prompt: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isSearching || !text.isEmpty {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onExitCommand { close() }
                Button("닫기") { close() }.buttonStyle(.link)
            } else {
                Button {
                    isSearching = true
                    isFocused = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("f", modifiers: .command)
                .help("검색 (⌘F)")
                Spacer()
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, isSearching || !text.isEmpty ? 10 : 0)
        .padding(.vertical, isSearching || !text.isEmpty ? 8 : 0)
        .background(RoundedRectangle(cornerRadius: 9).fill(isSearching || !text.isEmpty ? Color.primary.opacity(0.06) : .clear))
        .onChange(of: isSearching) { if isSearching { isFocused = true } }
    }

    private func close() {
        text = ""
        isSearching = false
    }
}
