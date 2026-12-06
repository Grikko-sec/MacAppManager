import Foundation
import Testing
@testable import MacAppManagerCore

@Suite struct OwnershipTests {
    private func scan(_ fx: Fixture, name: String = "Example App", id: String = "com.example.app",
                      in dir: URL? = nil) async throws -> ScanSnapshot {
        let url = try fx.makeApp(name, bundleID: id, in: dir)
        return try await FileScanner(roots: fx.roots).scan(AppInventoryService.makeRecord(bundleURL: url, isSystem: false))
    }

    private func candidate(_ snap: ScanSnapshot, _ name: String) throws -> FileCandidate {
        try #require(snap.candidates.first { $0.url.lastPathComponent == name })
    }

    @Test func confidenceGradesAndDefaultSelection() async throws {
        let fx = try Fixture()
        try fx.file("Caches/com.example.app/x", in: fx.userLibrary)
        try fx.file("Caches/com.example.app.helper/x", in: fx.userLibrary)
        try fx.file("Logs/Example App/x", in: fx.userLibrary)
        try fx.file("Application Support/com.example.app/x", in: fx.userLibrary)
        try fx.file("Group Containers/group.com.example.app/x", in: fx.userLibrary)
        let snap = try await scan(fx)

        let bundle = try candidate(snap, "Example App.app")
        #expect(bundle.confidence == .confirmed && bundle.isDefaultSelected)

        let exact = snap.candidates.first { $0.category == .caches && $0.evidence == [.exactBundleID] }
        #expect(exact?.confidence == .confirmed && exact?.isDefaultSelected == true)

        let prefix = try candidate(snap, "com.example.app.helper")
        #expect(prefix.confidence == .high && prefix.isDefaultSelected)

        let byName = try candidate(snap, "Example App")
        #expect(byName.confidence == .review && !byName.isDefaultSelected && byName.isSelectable)

        let support = snap.candidates.first { $0.category == .applicationSupport }
        #expect(support?.confidence == .confirmed)
        #expect(support?.isDefaultSelected == false)   // 사용자 데이터 가능 → 기본 미선택

        let group = try candidate(snap, "group.com.example.app")
        #expect(group.confidence == .shared && !group.isDefaultSelected)
    }

    @Test func appleAppsAreProtected() async throws {
        let fx = try Fixture()
        try fx.file("Caches/com.apple.Notes/x", in: fx.userLibrary)
        let snap = try await scan(fx, name: "Notes", id: "com.apple.Notes")
        #expect(snap.app.isProtected)
        #expect(snap.candidates.allSatisfy { $0.protection == .appleSystem && $0.confidence == .protected && !$0.isSelectable })
        #expect(snap.candidates.first { $0.category == .caches }?.size == nil)   // 개인정보 확인창 방지: 측정 안 함
    }

    @Test func safariWebAppsAreNotTreatedAsAppleSystemApps() throws {
        let fx = try Fixture()
        let url = try fx.makeApp("Docs", bundleID: "com.apple.Safari.WebApp.1234")
        let app = AppInventoryService.makeRecord(bundleURL: url, isSystem: false)
        #expect(app.isWebApp)
        #expect(!app.isProtected)
    }

    @Test func vendorSharedComponentsAreProtected() async throws {
        let fx = try Fixture()
        try fx.file("Caches/com.adobe.acc.AdobeCreativeCloud/x", in: fx.userLibrary)
        let cc = try await scan(fx, name: "Creative Cloud", id: "com.adobe.acc.AdobeCreativeCloud")
        #expect(cc.candidates.allSatisfy { $0.protection == .vendorShared })

        try fx.file("Caches/com.adobe.Photoshop/x", in: fx.userLibrary)
        let ps = try await scan(fx, name: "Photoshop", id: "com.adobe.Photoshop")
        #expect(ps.candidates.allSatisfy { $0.protection == nil })
        #expect(VendorRule.rule(for: ps.app)?.name == "Adobe")
    }

    @Test func launchPlistProgramPathIsEvidence() async throws {
        let fx = try Fixture()
        let bundle = try fx.makeApp("Example App", bundleID: "com.example.app")
        let plist: [String: Any] = ["Label": "com.vendor.updater",
                                    "ProgramArguments": [bundle.path + "/Contents/MacOS/updater"]]
        let other: [String: Any] = ["Label": "com.vendor.agent", "AssociatedBundleIdentifiers": ["com.example.app"],
                                    "Program": "/usr/local/bin/agent"]
        let unrelated: [String: Any] = ["Label": "com.unrelated", "Program": "/usr/bin/true"]
        for (name, value) in [("com.vendor.updater.plist", plist), ("com.vendor.agent.plist", other), ("com.unrelated.plist", unrelated)] {
            let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
            try data.write(to: try fx.directory("LaunchAgents", in: fx.userLibrary).appending(path: name))
        }

        let snap = try await FileScanner(roots: fx.roots).scan(AppInventoryService.makeRecord(bundleURL: bundle, isSystem: false))
        let updater = try candidate(snap, "com.vendor.updater.plist")
        #expect(updater.evidence == [.launchProgramInBundle] && updater.confidence == .high)
        #expect(try candidate(snap, "com.vendor.agent.plist").evidence == [.associatedBundleID])
        #expect(!snap.candidates.contains { $0.url.lastPathComponent == "com.unrelated.plist" })
    }

    @Test func teamIdentifierStrengthensGroupContainerEvidence() {
        let app = AppRecord(url: URL(filePath: "/Applications/X.app"), name: "X", bundleIdentifier: "com.example.x",
                            bundleName: nil, version: nil, buildVersion: nil, executableName: nil, isSystemApp: false,
                            signature: CodeSignatureInfo(kind: .developerID, teamIdentifier: "ABCDE12345"))
        let evidence = FileScanner.evidence(for: URL(filePath: "/g/ABCDE12345.com.example.x"), app: app, rule: .groupContainer)
        #expect(evidence == [.groupContainer, .teamIdentifier])
    }

    @Test func itemsInLockedFoldersRequireAdmin() async throws {
        let fx = try Fixture()
        let caches = try fx.directory("Caches", in: fx.userLibrary)
        try fx.file("com.example.app/x", in: caches)
        try fx.lock(caches)

        let snap = try await scan(fx)
        let item = try #require(snap.candidates.first { $0.category == .caches })
        #expect(item.requiresAdmin)
        #expect(item.protection == nil && item.isSelectable)
        #expect(snap.candidates.first { $0.category == .appBundle }?.requiresAdmin == false)
    }

    @Test func symlinksAreProtected() async throws {
        let fx = try Fixture()
        let target = try fx.directory("outside", in: fx.root)
        try fx.directory("Caches", in: fx.userLibrary)
        try fx.fm.createSymbolicLink(at: fx.userLibrary.appending(path: "Caches/com.example.app"), withDestinationURL: target)
        let snap = try await scan(fx)
        #expect(snap.candidates.first { $0.category == .caches }?.protection == .symbolicLink)
    }

    @Test func findsVendorUninstaller() throws {
        let fx = try Fixture()
        let suite = try fx.directory("Vendor Suite", in: fx.apps)
        let app = try fx.makeApp("Vendor App", bundleID: "com.vendor.app", in: suite)
        try fx.makeApp("Vendor Uninstaller", bundleID: "com.vendor.uninstaller", in: suite)
        try fx.makeApp("Uninstall Helper", bundleID: "com.vendor.uh", in: fx.directory("Vendor App.app/Contents/Resources", in: suite))

        let found = UninstallerFinder.find(for: AppInventoryService.makeRecord(bundleURL: app, isSystem: false), roots: fx.roots)
        #expect(Set(found.map(\.lastPathComponent)) == ["Vendor Uninstaller.app", "Uninstall Helper.app"])
        #expect(UninstallerFinder.find(for: AppInventoryService.makeRecord(bundleURL: try fx.makeApp("Solo", bundleID: "s"), isSystem: false), roots: fx.roots).isEmpty)
    }
}

@Suite struct MetadataTests {
    @Test func parsesThinAndFatMachOHeaders() {
        func le(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        func be(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }

        let thinARM = Data(le(0xFEED_FACF) + le(0x0100_000C) + [UInt8](repeating: 0, count: 24))
        #expect(MachO.architectures(header: thinARM) == [.arm64])

        var fat = be(0xCAFE_BABE) + be(2)
        fat += be(0x0100_0007) + [UInt8](repeating: 0, count: 16)
        fat += be(0x0100_000C) + [UInt8](repeating: 0, count: 16)
        #expect(MachO.architectures(header: Data(fat)) == [.x86_64, .arm64])

        let javaClass = Data(be(0xCAFE_BABE) + be(0x0000_0034))
        #expect(MachO.architectures(header: javaClass).isEmpty)
        #expect(MachO.architectures(header: Data([1, 2, 3])).isEmpty)
    }

    @Test func architectureKind() {
        func app(_ archs: Set<CPUArchitecture>) -> AppRecord {
            AppRecord(url: URL(filePath: "/A.app"), name: "A", bundleIdentifier: nil, bundleName: nil, version: nil,
                      buildVersion: nil, executableName: nil, isSystemApp: false, architectures: archs)
        }
        #expect(app([.arm64, .x86_64]).architectureKind == .universal)
        #expect(app([.arm64]).architectureKind == .appleSilicon)
        #expect(app([.x86_64]).architectureKind == .intel)
        #expect(app([]).architectureKind == .unknown)
    }

    @Test func parsesSignerName() {
        let info = CodeSignatureInspector.classify(summary: "Developer ID Application: Adobe Inc. (JQ525L2MZD)", team: "JQ525L2MZD")
        #expect(info.kind == .developerID && info.signerName == "Adobe Inc." && info.teamIdentifier == "JQ525L2MZD")
        #expect(CodeSignatureInspector.classify(summary: "Apple Mac OS Application Signing", team: nil).kind == .appStore)
        #expect(CodeSignatureInspector.classify(summary: "Software Signing", team: nil).signerName == "Apple")
    }

    @Test func unsignedFixtureAndAppStoreReceipt() throws {
        let fx = try Fixture()
        let url = try fx.makeApp("Store App", bundleID: "com.example.store")
        try fx.file("Contents/_MASReceipt/receipt", in: url)
        let app = AppInventoryService.makeRecord(bundleURL: url, isSystem: false)
        #expect(app.isAppStore)
        #expect(app.signature.kind == .unsigned)
        #expect(app.vendorName == nil)          // 확인 불가 — 임의로 채우지 않음
        #expect(app.modificationDate != nil)
    }

    @Test func detectsDuplicateInstalls() throws {
        let fx = try Fixture()
        try fx.makeApp("Tool", bundleID: "com.example.tool")
        try fx.makeApp("Tool", bundleID: "com.example.tool", in: fx.directory("Old", in: fx.apps))
        try fx.makeApp("Other", bundleID: "com.example.other")
        let result = AppInventoryService(roots: fx.roots).loadApps()
        #expect(result.duplicateAppIDs.count == 2)
    }
}
