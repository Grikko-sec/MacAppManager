import Foundation
import Testing
@testable import MacAppManagerCore

struct RemainsTests {
    private func installedApps(_ f: Fixture) throws -> [AppRecord] {
        AppInventoryService(roots: f.roots).loadApps().apps
    }

    @Test func orphanEntriesAreFoundAndInstalledOnesAreNot() async throws {
        let f = try Fixture()
        try f.makeApp("Kept", bundleID: "com.kept.app")
        try f.directory("Application Support/com.gone.app", in: f.userLibrary)
        try f.file("Preferences/com.gone.app.plist", in: f.userLibrary)
        try f.directory("Caches/com.kept.app", in: f.userLibrary)          // 설치된 앱 소유
        try f.file("Preferences/com.kept.app.helper.plist", in: f.userLibrary) // 접두사로 소유
        try f.directory("Caches/com.apple.Safari", in: f.userLibrary)       // Apple 제외
        try f.directory("Application Support/Slack", in: f.userLibrary)     // 이름만 — 다루지 않음

        let report = try await RemainsScanner(roots: f.roots).scan(apps: try installedApps(f))
        #expect(report.groups.map(\.id) == ["com.gone.app"])
        let group = try #require(report.groups.first)
        #expect(group.candidates.count == 2)
        #expect(group.candidates.allSatisfy { $0.confidence == .review && $0.evidence.contains(.notInstalled) })
        #expect(group.defaultSelection.isEmpty)   // 검토 필요 항목은 기본 미선택
    }

    @Test func runningAndRegisteredAppsAreTreatedAsInstalled() async throws {
        let f = try Fixture()
        try f.directory("Caches/com.running.app", in: f.userLibrary)
        try f.directory("Caches/com.elsewhere.tool", in: f.userLibrary)
        let report = try await RemainsScanner(roots: f.roots).scan(
            apps: [], extraKnownIDs: ["com.running.app"], isRegistered: { $0 == "com.elsewhere.tool" })
        #expect(report.groups.isEmpty)
    }

    @Test func nestedHelperBundleIDsCountAsInstalled() async throws {
        let f = try Fixture()
        let app = try f.makeApp("Host", bundleID: "com.host.main")
        let helper = app.appending(path: "Contents/Library/LoginItems")
        try f.makeApp("Launcher", bundleID: "com.otherid.launcher", in: helper)
        try f.file("Preferences/com.otherid.launcher.plist", in: f.userLibrary)
        let report = try await RemainsScanner(roots: f.roots).scan(apps: try installedApps(f))
        #expect(report.groups.isEmpty)
    }

    @Test func launchAgentWithMissingExecutableIsHighAndSelected() async throws {
        let f = try Fixture()
        let plist: [String: Any] = ["Label": "com.gone.agent", "Program": f.root.appending(path: "nope/agent").path]
        let url = f.userLibrary.appending(path: "LaunchAgents/com.gone.agent.plist")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)

        let existing = try f.file("bin/tool", in: f.root)
        let alive: [String: Any] = ["Label": "com.alive.agent", "Program": existing.path]
        try PropertyListSerialization.data(fromPropertyList: alive, format: .xml, options: 0)
            .write(to: f.userLibrary.appending(path: "LaunchAgents/com.alive.agent.plist"))

        let report = try await RemainsScanner(roots: f.roots).scan(apps: [])
        #expect(report.groups.map(\.id) == ["com.gone.agent"])
        let candidate = try #require(report.groups.first?.candidates.first)
        #expect(candidate.confidence == .high)
        #expect(candidate.evidence.contains(.missingExecutable))
        #expect(report.groups.first?.defaultSelection == [candidate.id])
    }

    @Test func sameVendorInstalledIsShared() async throws {
        let f = try Fixture()
        try f.makeApp("Word", bundleID: "com.bigco.word")
        try f.directory("Application Support/com.bigco.oldtool", in: f.userLibrary)
        let report = try await RemainsScanner(roots: f.roots).scan(apps: try installedApps(f))
        let group = try #require(report.groups.first)
        #expect(group.vendorInstalled)
        #expect(group.candidates.allSatisfy { $0.confidence == .shared })
        #expect(group.defaultSelection.isEmpty)
    }

    @Test func vendorSharedComponentsAndSymlinksAreNotRemovable() async throws {
        let f = try Fixture()
        try f.directory("Application Support/com.adobe.acc.something", in: f.userLibrary)
        let target = try f.directory("elsewhere", in: f.root)
        try f.directory("Caches", in: f.userLibrary)
        try FileManager.default.createSymbolicLink(at: f.userLibrary.appending(path: "Caches/com.linked.app"),
                                                   withDestinationURL: target)
        let report = try await RemainsScanner(roots: f.roots).scan(apps: [])
        #expect(!report.groups.contains { $0.id.hasPrefix("com.adobe") })
        let linked = try #require(report.groups.first { $0.id == "com.linked.app" }?.candidates.first)
        #expect(linked.protection == .symbolicLink)
    }

    @Test func scanIsReadOnly() async throws {
        let f = try Fixture()
        try f.directory("Application Support/com.gone.app", in: f.userLibrary)
        let before = f.treeSignature()
        _ = try await RemainsScanner(roots: f.roots).scan(apps: [])
        #expect(f.treeSignature() == before)
    }

    @Test func remainsRemovalGoesThroughPlannerAndTrash() async throws {
        let f = try Fixture()
        let dir = try f.directory("Application Support/com.gone.app", in: f.userLibrary)
        try f.file("data.bin", in: dir, bytes: 5000)
        let report = try await RemainsScanner(roots: f.roots).scan(apps: [])
        let group = try #require(report.groups.first)
        let plan = RemovalPlanner.plan(groups: [RemovalSelection(ownerName: group.id, ownerBundleID: nil,
                                                                 candidates: group.candidates,
                                                                 selected: Set(group.candidates.map(\.id)))],
                                       roots: f.roots)
        #expect(plan.items.count == 1 && plan.rejected.isEmpty)
        let result = await RemovalExecutor(roots: f.roots, trash: FakeTrash(directory: f.trash),
                                           privileged: FakePrivilegedMover()).execute(plan)
        #expect(result.trashed.count == 1)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test(arguments: [
        ("com.example.app.plist", "com.example.app"),
        ("group.com.example.shared", "com.example.shared"),
        ("ABCDE12345.com.example.app", "com.example.app"),
        ("UBF8T346G9.group.com.example.office", "com.example.office"),
        ("com.example.app.0A1B2C3D-1111-2222-3333-444455556666.plist", "com.example.app"),
    ])
    func inferredIDs(_ name: String, _ expected: String) {
        #expect(RemainsScanner.inferredID(name, category: .preferences) == expected)
    }

    @Test(arguments: ["Slack", "Google", "com.example", ".GlobalPreferences.plist", "loginwindow.plist", "1.2.3", "group.com.example"])
    func nonReverseDNSNamesAreIgnored(_ name: String) {
        #expect(RemainsScanner.inferredID(name, category: .preferences) == nil)
    }
}
