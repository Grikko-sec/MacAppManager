import Foundation
import Testing
@testable import MacAppManagerCore

struct PackageReceiptTests {
    private func writeReceipt(_ id: String, location: String, in dir: URL) throws {
        let plist: [String: Any] = ["PackageIdentifier": id, "PackageVersion": "2.1",
                                    "InstallPrefixPath": location, "InstallDate": Date(timeIntervalSince1970: 1_700_000_000),
                                    "InstallProcessName": "installer"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: dir.appending(path: "\(id).plist"))
        try Data().write(to: dir.appending(path: "\(id).bom"))
    }

    @Test func listsReceiptsAndHidesAppleByDefault() throws {
        let f = try Fixture()
        let dir = try f.directory("receipts", in: f.root)
        try writeReceipt("dev.fieldtest.tool", location: "Applications", in: dir)
        try writeReceipt("com.apple.pkg.Something", location: "/", in: dir)
        try Data("garbage".utf8).write(to: dir.appending(path: "broken.plist"))

        let receipts = PackageReceipts.list(in: dir)
        #expect(receipts.map(\.id) == ["dev.fieldtest.tool"])
        #expect(receipts[0].version == "2.1")
        #expect(receipts[0].location == "Applications")
        #expect(receipts[0].installDate == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(PackageReceipts.list(in: dir, includeApple: true).count == 2)
        // 루트 설치("/")는 빈 위치로 정규화
        #expect(PackageReceipts.list(in: dir, includeApple: true).first { $0.isApple }?.location == "")
    }

    @Test func contentsCountsExistingFilesAndFindsOuterBundle() throws {
        let f = try Fixture()
        let app = try f.makeApp("Tool", bundleID: "dev.fieldtest.tool")
        let receipt = PackageReceipt(id: "dev.fieldtest.tool", version: nil, installDate: nil,
                                     location: f.apps.lastPathComponent, installProcess: nil)
        let files = ["Tool.app/Contents/Info.plist", "Tool.app/Contents/MacOS/Tool",
                     "Tool.app/Contents/PlugIns/Inner.plugin/Contents/Info.plist", "Tool.app/Contents/Gone.txt"]
        let contents = PackageReceipts.contents(of: receipt, files: files, volume: f.root)
        #expect(contents.totalFiles == 4)
        #expect(contents.existingFiles == 2)
        #expect(contents.status == .partial)
        #expect(contents.bundles.map(\.lastPathComponent) == ["Tool.app"])
        #expect(PackageReceipts.receipts(containing: app, in: ["dev.fieldtest.tool": contents]) == ["dev.fieldtest.tool"])

        try f.fm.removeItem(at: app)
        let after = PackageReceipts.contents(of: receipt, files: files, volume: f.root)
        #expect(after.status == .missing)
        #expect(PackageReceipts.contents(of: receipt, files: [], volume: f.root).status == .empty)
    }
}

struct HomebrewTests {
    @Test func readsCaskReceiptsAndMatchesOnlyAppDirectories() throws {
        let f = try Fixture()
        let room = try f.directory("Caskroom", in: f.root)
        let meta = try f.directory("fieldtest/.metadata", in: room)
        let json = #"{"uninstall_artifacts":[{"app":["FieldTest.app"]},{"zap":[{"trash":["~/Library/Caches/x"]}]}]}"#
        try Data(json.utf8).write(to: meta.appending(path: "INSTALL_RECEIPT.json"))
        try f.directory("nometa", in: room)

        let casks = Homebrew.casks(caskrooms: [room, f.root.appending(path: "missing")])
        #expect(casks == [HomebrewCask(token: "fieldtest", apps: ["FieldTest.app"])])

        let app = try f.makeApp("FieldTest", bundleID: "dev.fieldtest.brew")
        #expect(Homebrew.cask(for: app, in: casks, applicationDirectories: [f.apps])?.token == "fieldtest")
        let elsewhere = try f.makeApp("FieldTest", bundleID: "dev.fieldtest.brew", in: try f.directory("Other", in: f.root))
        #expect(Homebrew.cask(for: elsewhere, in: casks, applicationDirectories: [f.apps]) == nil)
    }
}

struct PurgeTests {
    @Test func purgesOnlyMatchingItemInTrash() throws {
        let f = try Fixture()
        let trashed = try f.file("old.txt", in: f.trash)
        let identity = try #require(FileIdentity.of(trashed))
        let fake = FakePrivilegedMover()

        // 기록과 다른 파일이면 지우지 않는다
        let other = try f.file("other.txt", in: f.trash)
        #expect(throws: RestoreError.changed) {
            try RestoreService.purge(trashURL: other, identity: identity, trashDirectories: [f.trash], privileged: fake)
        }
        #expect(f.fm.fileExists(atPath: other.path))

        // 휴지통 밖의 경로는 지우지 않는다
        let outside = try f.file("keep.txt", in: f.apps)
        #expect(throws: PurgeError.notInTrash) {
            try RestoreService.purge(trashURL: outside, identity: try #require(FileIdentity.of(outside)),
                                     trashDirectories: [f.trash], privileged: fake)
        }
        #expect(f.fm.fileExists(atPath: outside.path))

        try RestoreService.purge(trashURL: trashed, identity: identity, trashDirectories: [f.trash], privileged: fake)
        #expect(!f.fm.fileExists(atPath: trashed.path))
        #expect(fake.deleted.isEmpty)

        #expect(throws: RestoreError.trashMissing) {
            try RestoreService.purge(trashURL: trashed, identity: identity, trashDirectories: [f.trash], privileged: fake)
        }
    }

    @Test func purgeFallsBackToPrivilegedDelete() throws {
        let f = try Fixture()
        let folder = try f.directory("Locked", in: f.trash)
        try f.file("inner.txt", in: folder)
        let identity = try #require(FileIdentity.of(folder))
        try f.lock(folder)   // 사용자 권한으로 지울 수 없는 상태 재현
        let fake = FakePrivilegedMover()
        try RestoreService.purge(trashURL: folder, identity: identity, trashDirectories: [f.trash], privileged: fake)
        #expect(fake.deleted.map(\.lastPathComponent) == ["Locked"])
        #expect(!f.fm.fileExists(atPath: folder.path))
    }
}
