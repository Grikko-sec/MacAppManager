import Foundation
import Testing
@testable import MacAppManagerCore

@Suite struct InventoryTests {
    @Test func readsMetadataFromTopLevelAndSubfolders() throws {
        let fx = try Fixture()
        try fx.makeApp("Alpha", bundleID: "com.example.alpha", version: "3.2.0")
        try fx.makeApp("Beta", bundleID: "com.example.beta", in: fx.directory("Vendor Suite", in: fx.apps))

        let result = AppInventoryService(roots: fx.roots).loadApps()

        #expect(result.apps.map(\.name) == ["Alpha", "Beta"])
        let alpha = try #require(result.apps.first)
        #expect(alpha.bundleIdentifier == "com.example.alpha")
        #expect(alpha.version == "3.2.0")
        #expect(alpha.buildVersion == "100")
        #expect(alpha.executableName == "Alpha")
        #expect(alpha.isSystemApp == false)
        #expect(result.issues.isEmpty)
    }

    @Test func doesNotDescendBeyondMaxDepth() throws {
        let fx = try Fixture()
        try fx.makeApp("Deep", bundleID: "com.example.deep", in: fx.directory("a/b", in: fx.apps))
        #expect(AppInventoryService(roots: fx.roots).loadApps().apps.isEmpty)
    }

    @Test func marksSystemAppsAsReadOnly() throws {
        let fx = try Fixture()
        try fx.makeApp("Notes", bundleID: "com.apple.Notes", in: fx.systemApps)
        let app = try #require(AppInventoryService(roots: fx.roots).loadApps().apps.first)
        #expect(app.isSystemApp)
    }

    @Test func keepsSameNameWithDifferentBundleIDsSeparate() throws {
        let fx = try Fixture()
        try fx.makeApp("Tool", bundleID: "com.vendor-a.tool")
        try fx.makeApp("Tool", bundleID: "com.vendor-b.tool", in: fx.directory("Other", in: fx.apps))

        let apps = AppInventoryService(roots: fx.roots).loadApps().apps
        #expect(apps.count == 2)
        #expect(Set(apps.compactMap(\.bundleIdentifier)) == ["com.vendor-a.tool", "com.vendor-b.tool"])
        #expect(Set(apps.map(\.id)).count == 2)
    }

    @Test func skipsSymlinkedBundles() throws {
        let fx = try Fixture()
        let real = try fx.makeApp("Real", bundleID: "com.example.real", in: fx.directory("outside", in: fx.root))
        try fx.fm.createSymbolicLink(at: fx.apps.appending(path: "Real.app"), withDestinationURL: real)
        #expect(AppInventoryService(roots: fx.roots).loadApps().apps.isEmpty)
    }

    @Test func handlesBundleWithoutInfoPlist() throws {
        let fx = try Fixture()
        try fx.directory("Broken.app/Contents", in: fx.apps)
        let app = try #require(AppInventoryService(roots: fx.roots).loadApps().apps.first)
        #expect(app.name == "Broken")
        #expect(app.bundleIdentifier == nil)
    }

    @Test func missingDirectoriesAreNotIssues() throws {
        let fx = try Fixture()
        var roots = fx.roots
        roots.applicationDirectories.append(fx.root.appending(path: "does-not-exist"))
        #expect(AppInventoryService(roots: roots).loadApps().issues.isEmpty)
    }
}
