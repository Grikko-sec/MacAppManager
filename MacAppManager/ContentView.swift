import AppKit
import SwiftUI
import MacAppManagerCore

struct ContentView: View {
    @State private var section: SidebarSection = .applications
    @State private var library = AppLibrary()
    @State private var scanModel = AppScanModel()
    @State private var remains = RemainsModel()
    @State private var startup = StartupModel()
    @State private var extensions = ExtensionsModel()
    @State private var updates = UpdatesModel()
    @State private var removal: RemovalSession?

    var body: some View {
        HStack(spacing: 0) {
            IconSidebar(selection: $section)
            Group {
                switch section {
                case .applications:
                    AppsView(library: library, scanModel: scanModel, remains: remains, removal: $removal)
                case .startup:
                    StartupView(model: startup, library: library, removal: $removal)
                case .updates:
                    UpdatesView(model: updates, library: library)
                case .extensions:
                    ExtensionsView(model: extensions, roots: library.roots, removal: $removal)
                case .history:
                    HistoryView { Task { await library.reload() } }
                case .settings:
                    SettingsView(library: library)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
        .task { await library.reload() }
        // 시스템 설정에서 권한을 바꾸고 돌아오면 다시 확인
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            library.refreshPermissions()
        }
        .sheet(item: $removal) { session in
            RemovalSheet(session: session) { finishRemoval() }
        }
    }

    /// 삭제 후 목록을 다시 읽고, 보고 있던 앱이 남아 있으면 다시 스캔한다
    private func finishRemoval() {
        Task {
            await library.reload()
            if let app = library.app(id: library.focusedID) {
                scanModel.scan(app, measureContainers: library.hasFullDiskAccess) { library.update(from: $0) }
            }
            if extensions.report != nil { extensions.reload(roots: library.roots) }
            if !startup.items.isEmpty { startup.reload(apps: library.apps, roots: library.roots) }
            if remains.report != nil {
                remains.scan(apps: library.apps, measureContainers: library.hasFullDiskAccess)
            }
        }
    }
}

/// 응용 프로그램: 목록 | 상세 (너비 조절 가능)
struct AppsView: View {
    enum Mode { case apps, remains }

    @Bindable var library: AppLibrary
    let scanModel: AppScanModel
    let remains: RemainsModel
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
            AppDetailView(app: app, library: library, scanModel: scanModel, removal: $removal)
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
