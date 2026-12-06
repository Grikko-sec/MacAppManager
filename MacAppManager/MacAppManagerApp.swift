import SwiftData
import SwiftUI

@main
struct MacAppManagerApp: App {
    private let historyContainer = HistoryStore.makeContainer()
    @State private var state = AppState()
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
