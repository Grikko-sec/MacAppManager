import AppKit
import SwiftData
import SwiftUI

/// Dock 드롭·'다음으로 열기'·서비스 메뉴로 받은 앱을 넘긴다
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        state.reveal(urls)
    }

    /// 서비스 메뉴 "Mac App Manager로 제거" (Info.plist NSServices)
    @objc func uninstallApplication(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        state.reveal(urls)
    }
}

@main
struct MacAppManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let historyContainer = HistoryStore.makeContainer()
    private var state: AppState { delegate.state }
    @AppStorage(MenuBarSettings.showKey) private var showMenuBar = true

    var body: some Scene {
        Window("Mac App Manager", id: "main") {
            ContentView(state: state)
                .frame(minWidth: 1180, minHeight: 740)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 860)
        .modelContainer(historyContainer)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutMenuButton()
            }
        }

        Window("Mac App Manager 정보", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)

        MenuBarExtra("Mac App Manager", systemImage: "square.grid.2x2", isInserted: $showMenuBar) {
            MenuBarView(state: state)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct AboutMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Mac App Manager 정보") { openWindow(id: "about") }
    }
}
