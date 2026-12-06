import Foundation
import Testing
@testable import MacAppManagerCore

struct ExtensionTests {
    @Test func parsesPluginkitOutput() {
        let output = """
        +    com.example.share(2.1)
        \t            Path = /Applications/Example.app/Contents/PlugIns/Share.appex
        \t             SDK = com.apple.share-services
        \t   Parent Bundle = /Applications/Example.app
        \t    Display Name = Example Share
        \t     Parent Name = Example

        -    com.example.widget((null))
        \t            Path = /Applications/Example.app/Contents/PlugIns/Widget.appex
        \t    Display Name = Example Widget

             com.example.nopath(1.0)
        \t    Display Name = No Path
        """
        let records = ExtensionScanner.parsePluginkit(output)
        #expect(records.count == 2)
        #expect(records[0] == .init(identifier: "com.example.share", version: "2.1", election: true,
                                    path: "/Applications/Example.app/Contents/PlugIns/Share.appex",
                                    displayName: "Example Share", parentName: "Example", parentPath: "/Applications/Example.app"))
        #expect(records[1].election == false && records[1].version == nil && records[1].displayName == "Example Widget")
    }

    @Test func findsPluginsInstallersAndBrowserExtensions() async throws {
        let f = try Fixture()
        let home = f.root.appending(path: "home")
        try f.directory("QuickLook/Foo.qlgenerator", in: f.userLibrary)
        try f.directory("Screen Savers/Waves.saver", in: f.localLibrary)
        try f.file("Downloads/Setup.dmg", in: home, bytes: 2000)
        try f.file("Downloads/notes.txt", in: home)
        let ext = try f.directory("Application Support/Google/Chrome/Default/Extensions/abcdef/1.2_0", in: f.userLibrary)
        try Data(#"{"name":"__MSG_appName__","version":"1.2","default_locale":"en"}"#.utf8).write(to: ext.appending(path: "manifest.json"))
        try f.file("_locales/en/messages.json", in: ext)
        try Data(#"{"appName":{"message":"Ad Blocker"}}"#.utf8).write(to: ext.appending(path: "_locales/en/messages.json"))

        let report = await ExtensionScanner(roots: f.roots, home: home).scan(pluginkitOutput: nil)
        #expect(report.items(of: .quickLook).map(\.name) == ["Foo"])
        #expect(report.items(of: .screenSavers).first?.owner == "모든 사용자")
        #expect(report.items(of: .installers).map(\.name) == ["Setup.dmg"])
        let browser = try #require(report.items(of: .browser).first)
        #expect(browser.name == "Ad Blocker" && browser.version == "1.2" && browser.owner == "Google Chrome")
        #expect(browser.removalCandidate != nil)
    }

    @Test func removalOfExtensionGoesThroughPlanner() async throws {
        let f = try Fixture()
        let home = f.root.appending(path: "home")
        let installer = try f.file("Downloads/Setup.pkg", in: home, bytes: 3000)
        let report = await ExtensionScanner(roots: f.roots, home: home).scan(pluginkitOutput: nil)
        let candidate = try #require(report.items.first?.removalCandidate)
        // 허용 폴더를 주지 않으면 거부, 주면 허용
        let rejected = RemovalPlanner.plan(groups: [RemovalSelection(ownerName: "설치 파일", ownerBundleID: nil,
                                                                     candidates: [candidate], selected: [candidate.id])],
                                           roots: f.roots)
        #expect(rejected.items.isEmpty && rejected.rejected.count == 1)
        let plan = RemovalPlanner.plan(groups: [RemovalSelection(ownerName: "설치 파일", ownerBundleID: nil,
                                                                 candidates: [candidate], selected: [candidate.id])],
                                       roots: f.roots, extraAllowedParents: report.allowedParents)
        let result = await RemovalExecutor(roots: f.roots, trash: FakeTrash(directory: f.trash),
                                           privileged: FakePrivilegedMover()).execute(plan)
        #expect(result.trashed.count == 1)
        #expect(!FileManager.default.fileExists(atPath: installer.path))
    }

    @Test func appExtensionsAreNotRemovableAndAppleIsSkipped() async throws {
        let f = try Fixture()
        let output = """
        +    com.apple.share.Mail(1.0)
        \t            Path = /System/Applications/Mail.app/Contents/PlugIns/Share.appex
        +    com.example.share(2.1)
        \t            Path = /Applications/Example.app/Contents/PlugIns/Share.appex
        """
        let report = await ExtensionScanner(roots: f.roots, home: f.root).scan(pluginkitOutput: output)
        let items = report.items(of: .appExtensions)
        #expect(items.map(\.identifier) == ["com.example.share"])
        #expect(items.first?.removalCandidate == nil)
    }
}
