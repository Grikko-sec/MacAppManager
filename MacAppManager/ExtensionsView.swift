import AppKit
import Observation
import SwiftUI
import MacAppManagerCore

@MainActor @Observable
final class ExtensionsModel {
    private(set) var report: ExtensionReport?
    private(set) var isLoading = false
    var focusedKind: ExtensionKind?
    var selection: Set<ExtensionItem.ID> = []
    var searchText = ""

    func reload(roots: ScanRoots) {
        isLoading = true
        Task {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let output = await Task.detached { ExtensionScanner.pluginkitOutput() }.value
            let system = await Task.detached { ExtensionScanner.systemExtensionsOutput() }.value
            let report = await ExtensionScanner(roots: roots, home: home).scan(pluginkitOutput: output,
                                                                               systemExtensionsOutput: system)
            self.report = report
            selection = selection.filter { id in report.items.contains { $0.id == id } }
            isLoading = false
        }
    }

    func items(of kind: ExtensionKind) -> [ExtensionItem] {
        let items = report?.items(of: kind) ?? []
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return items }
        return items.filter { $0.name.localizedCaseInsensitiveContains(query) || ($0.owner?.localizedCaseInsensitiveContains(query) ?? false) }
    }

    func setEnabled(_ enabled: Bool, _ item: ExtensionItem, roots: ScanRoots) {
        guard let id = item.identifier else { return }
        Task {
            _ = await Task.detached { ExtensionScanner.setExtension(id, enabled: enabled) }.value
            reload(roots: roots)
        }
    }
}

extension ExtensionKind {
    var title: String {
        switch self {
        case .installers: "설치 파일"
        case .browser: "웹 브라우저 확장"
        case .appExtensions: "앱 확장 (위젯·공유·Finder)"
        case .screenSavers: "화면 보호기"
        case .prefPanes: "설정 패널"
        case .internetPlugins: "인터넷 플러그인"
        case .quickLook: "빠른 보기 플러그인"
        case .spotlight: "Spotlight 플러그인"
        case .audioPlugins: "오디오 플러그인"
        case .inputMethods: "입력기"
        case .services: "서비스"
        case .systemExtensions: "시스템 확장"
        case .kernelExtensions: "커널 확장"
        }
    }

    var systemImage: String {
        switch self {
        case .installers: "shippingbox"
        case .browser: "puzzlepiece.extension"
        case .appExtensions: "square.on.square"
        case .screenSavers: "photo.on.rectangle"
        case .prefPanes: "gearshape"
        case .internetPlugins: "globe"
        case .quickLook: "eye"
        case .spotlight: "magnifyingglass"
        case .audioPlugins: "waveform"
        case .inputMethods: "keyboard"
        case .services: "gearshape.2"
        case .systemExtensions: "cpu"
        case .kernelExtensions: "memorychip"
        }
    }

    var detail: String {
        switch self {
        case .installers: "다운로드·데스크탑 폴더에 남은 설치 파일(.dmg, .pkg)입니다. 설치가 끝났다면 지워도 됩니다."
        case .browser: "Chrome·Edge·Brave·Firefox 등에 설치된 확장입니다. 브라우저를 종료한 뒤 제거하세요. 동기화를 켜 두었다면 다시 설치될 수 있으니 브라우저에서 제거하는 것이 가장 확실합니다."
        case .appExtensions: "앱 안에 들어 있는 확장입니다. 파일로 지울 수 없고 켜고 끌 수만 있습니다. 완전히 없애려면 앱을 삭제하세요."
        case .screenSavers: "설치된 화면 보호기입니다."
        case .prefPanes: "시스템 설정에 추가된 설정 패널입니다."
        case .internetPlugins: "브라우저용 플러그인입니다. 최근 브라우저는 대부분 사용하지 않습니다."
        case .quickLook: "Finder에서 스페이스 바로 미리 보기를 제공하는 플러그인입니다."
        case .spotlight: "Spotlight가 파일 내용을 색인할 때 쓰는 플러그인입니다."
        case .audioPlugins: "오디오 앱에서 쓰는 플러그인(AU·VST)과 오디오 장치 드라이버입니다. 쓰는 음악 앱이 있다면 주의하세요."
        case .inputMethods: "추가 설치한 입력기입니다."
        case .services: "서비스 메뉴에 추가된 작업입니다."
        case .systemExtensions: "네트워크·드라이버·보안 기능을 위해 앱이 설치한 시스템 확장입니다. macOS가 관리하므로 여기서 지울 수 없습니다. 앱을 삭제하거나 시스템 설정 > 일반 > 로그인 항목 및 확장 프로그램에서 끄세요."
        case .kernelExtensions: "/Library/Extensions에 설치된 커널 확장(kext)입니다. 시스템 구성요소라 여기서는 조회만 합니다. 제조사 제거 도구로 지우는 것이 안전합니다."
        }
    }
}

struct ExtensionsView: View {
    @Bindable var model: ExtensionsModel
    let roots: ScanRoots
    @Binding var removal: RemovalSession?
    @State private var isSearching = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                header
                Divider()
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(ExtensionKind.allCases) { kind in
                            let items = model.items(of: kind)
                            CategoryCard(kind: kind, count: items.count,
                                         bytes: items.compactMap(\.size?.allocated).reduce(0, +),
                                         selected: items.filter { model.selection.contains($0.id) }.count,
                                         isFocused: model.focusedKind == kind)
                                .onTapGesture { model.focusedKind = kind }
                        }
                    }
                    .padding(10)
                }
                .overlay { if model.isLoading && model.report == nil { ProgressView("확장 프로그램을 찾는 중…") } }
            }
            .frame(minWidth: 360, idealWidth: 430, maxWidth: 600)

            Group {
                if let kind = model.focusedKind {
                    ExtensionKindDetail(kind: kind, model: model, roots: roots, removal: $removal)
                        .id(kind)
                } else {
                    IntroPanel(systemImage: "puzzlepiece.extension", title: "확장 프로그램",
                               message: "브라우저·앱·시스템에 기능을 더하는 프로그램입니다.\n왼쪽에서 종류를 선택해 관리하세요.") { EmptyView() }
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { if model.report == nil { model.reload(roots: roots) } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("확장 프로그램").font(.system(size: 22, weight: .bold))
                Spacer()
                Button("새로 고침", systemImage: "arrow.clockwise") { model.reload(roots: roots) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(model.isLoading)
            }
            SearchField(text: $model.searchText, isSearching: $isSearching, prompt: "이름, 소속")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }
}

private struct CategoryCard: View {
    let kind: ExtensionKind
    let count: Int
    let bytes: Int64
    let selected: Int
    let isFocused: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: kind.systemImage)
                .font(.system(size: 20))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(Circle().fill(Color.accentColor.gradient))
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.title).font(.system(size: 15, weight: .medium)).lineLimit(1)
                Text("\(count)개" + (selected > 0 ? " · \(selected)개 선택" : ""))
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(count == 0 || !kind.isRemovable ? "–" : bytes.bytesText)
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
        .opacity(count == 0 ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isFocused ? [.isSelected, .isButton] : .isButton)
    }
}

private struct ExtensionKindDetail: View {
    let kind: ExtensionKind
    @Bindable var model: ExtensionsModel
    let roots: ScanRoots
    @Binding var removal: RemovalSession?

    private var items: [ExtensionItem] { model.items(of: kind) }
    private var selectedItems: [ExtensionItem] { items.filter { model.selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(kind.title).font(.system(size: 24, weight: .semibold))
                        Text(kind.detail).font(.system(size: 14)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if kind == .systemExtensions {
                            Button("시스템 설정에서 관리") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                    }
                    if items.isEmpty {
                        Text("항목이 없습니다.").foregroundStyle(.secondary).padding(.vertical, 30)
                            .frame(maxWidth: .infinity)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in
                                ExtensionRow(item: item, isSelected: model.selection.contains(item.id),
                                             toggleSelection: {
                                                 if model.selection.contains(item.id) { model.selection.remove(item.id) }
                                                 else { model.selection.insert(item.id) }
                                             },
                                             setEnabled: { model.setEnabled($0, item, roots: roots) })
                                Divider()
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
            if kind.isRemovable {
                Divider()
                BottomRemoveBar(count: selectedItems.count,
                                bytes: selectedItems.compactMap(\.size?.allocated).reduce(0, +)) {
                    let candidates = selectedItems.compactMap(\.removalCandidate)
                    removal = RemovalSession(
                        title: kind.title,
                        groups: [RemovalSelection(ownerName: kind.title, ownerBundleID: nil, candidates: candidates,
                                                  selected: Set(candidates.map(\.id)))],
                        roots: roots, extraAllowedParents: model.report?.allowedParents ?? [])
                }
            }
        }
    }
}

private struct ExtensionRow: View {
    let item: ExtensionItem
    let isSelected: Bool
    let toggleSelection: () -> Void
    let setEnabled: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            if item.kind.isRemovable {
                Toggle("선택", isOn: Binding(get: { isSelected }, set: { _ in toggleSelection() }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
            }
            AppIconView(url: item.ownerURL ?? item.url, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.name).font(.system(size: 14.5, weight: .medium)).lineLimit(1)
                    if item.requiresAdmin { Badge(text: "관리자 암호 필요", tone: .caution) }
                }
                Text([item.owner, item.version.map { "버전 \($0)" }, item.modified?.shortText].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                PathText(url: item.url)
            }
            Spacer(minLength: 4)
            if item.kind.isRemovable {
                Text(item.size?.text ?? "—")
                    .font(.system(size: 13.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if !item.kind.isToggleable {
                if let status = item.status {
                    Badge(text: SystemExtensionState.title(status), tone: SystemExtensionState.isActive(status) ? .positive : .caution)
                        .help(status)
                }
            } else {
                Toggle("사용", isOn: Binding(get: { item.election != false }, set: { setEnabled($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help("pluginkit으로 켜기/끄기")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("경로 복사") { Clipboard.copy(item.url.path) }
        }
    }
}

/// systemextensionsctl 상태 문자열 → 표시
enum SystemExtensionState {
    static func isActive(_ status: String) -> Bool { status == "activated enabled" }

    static func title(_ status: String) -> String {
        switch status {
        case "activated enabled": "사용 중"
        case "activated disabled": "꺼짐"
        case let s where s.contains("waiting for user"): "승인 대기"
        case let s where s.contains("uninstall"): "재시동 후 제거"
        case let s where s.hasPrefix("terminated"): "종료됨"
        default: status
        }
    }
}
