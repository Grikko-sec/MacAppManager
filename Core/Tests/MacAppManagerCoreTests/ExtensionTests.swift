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

    @Test func systemAndKernelExtensionsAreReadOnly() async throws {
        let f = try Fixture()
        let home = f.root.appending(path: "home")
        let app = try f.makeApp("VPN", bundleID: "dev.fieldtest.vpn")
        try f.directory("Contents/Library/SystemExtensions/dev.fieldtest.vpn.ext.systemextension", in: app)
        try f.directory("Contents/Library/SystemExtensions/dev.fieldtest.driver.dext", in: app)
        let kext = try f.directory("Extensions/FieldTest.kext/Contents", in: f.localLibrary)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "dev.fieldtest.kext",
                                                                         "CFBundleShortVersionString": "3.0"], format: .xml, options: 0)
        try info.write(to: kext.appending(path: "Info.plist"))
        let output = """
        3 extension(s)
        --- com.apple.system_extension.network_extension (Go to 'System Settings')
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        *\t*\tABCDE12345\tdev.fieldtest.vpn.ext (1.2.3/45)\tField VPN\t[activated enabled]
        *\t*\tAPPLE\tcom.apple.something (1.0/1)\tApple Thing\t[activated enabled]
        --- com.apple.system_extension.driver_extension (Go to 'System Settings')
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
         \t \tZZZ\tdev.fieldtest.driver (2.0/2)\tField Driver\t[terminated waiting to uninstall on reboot]
        """
        let report = await ExtensionScanner(roots: f.roots, home: home).scan(pluginkitOutput: nil, systemExtensionsOutput: output)
        let system = report.items(of: .systemExtensions)
        #expect(system.map(\.name) == ["Field Driver", "Field VPN"])
        let vpn = try #require(system.first { $0.identifier == "dev.fieldtest.vpn.ext" })
        #expect(vpn.version == "1.2.3" && vpn.status == "activated enabled" && vpn.owner == "VPN")
        #expect(vpn.ownerURL?.lastPathComponent == "VPN.app")
        let driver = try #require(system.first { $0.identifier == "dev.fieldtest.driver" })
        #expect(driver.owner == "VPN" && driver.status == "terminated waiting to uninstall on reboot")
        let kexts = report.items(of: .kernelExtensions)
        #expect(kexts.map(\.identifier) == ["dev.fieldtest.kext"] && kexts.first?.version == "3.0")
        // 조회 전용 — 삭제 후보가 되지 않는다
        #expect((system + kexts).allSatisfy { $0.removalCandidate == nil })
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
