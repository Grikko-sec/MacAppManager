import Foundation
import Testing
@testable import MacAppManagerCore

struct StartupTests {
    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: url)
    }

    @Test func scanFindsAgentsDaemonsAndOwners() throws {
        let f = try Fixture()
        let app = try f.makeApp("Tool", bundleID: "com.tool.app")
        try writePlist(["Label": "com.tool.app.agent", "ProgramArguments": [app.path + "/Contents/MacOS/Tool"], "RunAtLoad": true],
                       to: f.userLibrary.appending(path: "LaunchAgents/com.tool.app.agent.plist"))
        try writePlist(["Label": "com.gone.daemon", "Program": f.root.appending(path: "missing/bin").path, "KeepAlive": true],
                       to: f.localLibrary.appending(path: "LaunchDaemons/com.gone.daemon.plist"))
        try writePlist(["Label": "com.apple.something", "Program": "/usr/bin/true"],
                       to: f.localLibrary.appending(path: "LaunchAgents/com.apple.something.plist"))

        let apps = AppInventoryService(roots: f.roots).loadApps().apps
        let items = StartupScanner.scan(roots: f.roots, apps: apps,
                                        disabled: [.daemon: ["com.gone.daemon"]], loaded: ["com.tool.app.agent"])
        #expect(items.count == 2)   // Apple 항목 제외
        let agent = try #require(items.first { $0.label == "com.tool.app.agent" })
        #expect(agent.kind == .userAgent && agent.runAtLoad && agent.ownerName == "Tool")
        #expect(agent.isLoaded == true && agent.isEnabled && !agent.requiresAdmin && !agent.isProgramMissing)
        let daemon = try #require(items.first { $0.label == "com.gone.daemon" })
        #expect(daemon.kind == .daemon && daemon.keepAlive && daemon.isProgramMissing)
        #expect(daemon.isDisabled == true && daemon.isLoaded == nil && daemon.requiresAdmin)
        #expect(daemon.serviceTarget(uid: 501) == "system/com.gone.daemon")
        #expect(agent.serviceTarget(uid: 501) == "gui/501/com.tool.app.agent")
    }

    @Test func appLoginItemsAreListed() throws {
        let f = try Fixture()
        let app = try f.makeApp("Host", bundleID: "com.host.app")
        try f.makeApp("Host Launcher", bundleID: "com.host.launcher", in: app.appending(path: "Contents/Library/LoginItems"))
        let apps = AppInventoryService(roots: f.roots).loadApps().apps
        let items = StartupScanner.scan(roots: f.roots, apps: apps)
        let item = try #require(items.first)
        #expect(item.kind == .appLoginItem && item.label == "com.host.launcher" && item.ownerName == "Host")
        #expect(throws: LaunchctlError.self) { try Launchctl.setEnabled(false, item: item) }
    }

    @Test func parsesPrintDisabled() {
        let output = """
        disabled services = {
        \t"com.example.one" => disabled
        \t"com.example.two" => enabled
        \t"com.example.three" => true
        }
        """
        #expect(StartupScanner.parseDisabled(output) == ["com.example.one", "com.example.three"])
    }

    @Test func parsesLaunchctlList() {
        let output = "PID\tStatus\tLabel\n123\t0\tcom.example.a\n-\t0\tcom.example.b\n"
        #expect(StartupScanner.parseList(output) == ["com.example.a", "com.example.b"])
    }
}
