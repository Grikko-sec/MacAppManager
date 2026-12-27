import AppKit
import SwiftUI
import MacAppManagerCore

struct ContentView: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow
    @AppStorage(FullDiskAccessSheet.skipKey) private var skipFullDiskAccessPrompt = false
    @State private var fullDiskAccessPromptClosed = false

    /// 권한이 없으면 실행할 때 한 번 안내한다 (빌드 폴더에서 실행 중인 개발용 앱은 제외)
    private var showsFullDiskAccessPrompt: Bool {
        !state.library.hasFullDiskAccess && !skipFullDiskAccessPrompt && !fullDiskAccessPromptClosed
            && !Permissions.isRunningFromBuildFolder && state.removal == nil && !state.showsLeftovers
    }

    var body: some View {
        HStack(spacing: 0) {
            IconSidebar(selection: $state.section)
                .sheet(isPresented: Binding(get: { showsFullDiskAccessPrompt },
                                            set: { if !$0 { fullDiskAccessPromptClosed = true } })) {
                    FullDiskAccessSheet(library: state.library) { fullDiskAccessPromptClosed = true }
                }
            Group {
                switch state.section {
                case .applications:
                    AppsView(library: state.library, scanModel: state.scanModel, remains: state.remains, packages: state.packages, removal: $state.removal)
                case .cleanup:
                    SpaceCleanupView(model: state.cleanup, library: state.library, removal: $state.removal)
                case .startup:
                    StartupView(model: state.startup, library: state.library, removal: $state.removal)
                case .updates:
                    UpdatesView(model: state.updates, library: state.library)
                case .extensions:
                    ExtensionsView(model: state.extensions, roots: state.library.roots, removal: $state.removal)
                case .packages:
                    PackagesView(model: state.packages)
                case .defaultApps:
                    DefaultAppsView(model: state.defaultApps)
                case .history:
                    HistoryView { Task { await state.library.reload() } }
                case .settings:
                    SettingsView(state: state)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            // 삭제 감지: 지워진 앱의 남은 파일
            .sheet(isPresented: Binding(get: { state.showsLeftovers }, set: { if !$0 && state.pendingRemoval == nil { state.leftovers = [] } }),
                   onDismiss: { state.presentPendingRemoval() }) {
                LeftoversSheet(state: state)
            }
        }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            state.openMainWindow = { openWindow(id: "main") }
            state.start()
        }
        // 창을 닫으면 Dock에서 빼고 백그라운드(메뉴 막대·삭제 감지)로 계속 실행
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
        // 시스템 설정에서 권한을 바꾸고 돌아오면 다시 확인
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.library.refreshPermissions()
        }
        .sheet(item: $state.removal) { session in
            RemovalSheet(session: session) { state.finishRemoval() }
        }
    }
}

/// 응용 프로그램: 목록 | 상세 (너비 조절 가능)
struct AppsView: View {
    enum Mode { case apps, remains }

    @Bindable var library: AppLibrary
    let scanModel: AppScanModel
    let remains: RemainsModel
    let packages: PackagesModel
    @Binding var removal: RemovalSession?
    @State private var mode: Mode = .apps

    var body: some View {
        HSplitView {
            AppListView(library: library, remains: remains, mode: $mode, removal: $removal)
                .frame(minWidth: 360, idealWidth: 430, maxWidth: 600)
            detail
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if mode == .remains {
            if let group = remains.group(id: remains.focusedID) {
                RemainsDetailView(group: group, model: remains, roots: library.roots, removal: $removal)
                    .id(group.id)
            } else {
                ContentUnavailableView("묶음을 선택하세요", systemImage: "shippingbox",
                                       description: Text("왼쪽에서 잔여 파일 묶음을 선택하면 파일과 근거를 확인할 수 있습니다."))
            }
        } else if let app = library.app(id: library.focusedID) {
            AppDetailView(app: app, library: library, scanModel: scanModel, packages: packages, removal: $removal)
                .id(app.id)
                .task(id: app.id) {
                    scanModel.scan(app, measureContainers: library.hasFullDiskAccess) { library.update(from: $0) }
                }
        } else {
            DropZoneView { url in
                if let id = library.addDropped(url) { library.focusedID = id }
            }
        }
    }
}

/// 앱을 선택하지 않았을 때: 안내 + 드래그 앤 드롭 영역
struct DropZoneView: View {
    let onDrop: (URL) -> Void
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.app")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(isTargeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            Text("앱을 선택하거나 여기로 끌어다 놓으세요")
                .font(.title2.weight(.medium))
            Text("관련 파일을 찾아 검토한 뒤 휴지통으로 옮깁니다.\n휴지통에서 언제든 복구할 수 있습니다.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                .foregroundStyle(isTargeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.secondary.opacity(0.3)))
                .padding(28)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.pathExtension.lowercased() == "app" else { return false }
            onDrop(url)
            return true
        } isTargeted: { isTargeted = $0 }
    }
}
