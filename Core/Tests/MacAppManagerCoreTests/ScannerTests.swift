import Foundation
import Testing
@testable import MacAppManagerCore

@Suite struct ScannerTests {
    private func app(_ fx: Fixture, name: String = "Example App", id: String? = "com.example.app") throws -> AppRecord {
        let url = try fx.makeApp(name, bundleID: id)
        return AppInventoryService.makeRecord(bundleURL: url, isSystem: false)
    }

    private func names(_ snapshot: ScanSnapshot) -> [String: MatchEvidence] {
        Dictionary(snapshot.candidates.map { ($0.url.lastPathComponent, $0.evidence.first!) }, uniquingKeysWith: { a, _ in a })
    }

    @Test func findsExactBundleIDFiles() async throws {
        let fx = try Fixture()
        let lib = fx.userLibrary
        try fx.file("Caches/com.example.app/cache.db", in: lib, bytes: 2000)
        try fx.file("Preferences/com.example.app.plist", in: lib)
        try fx.file("Saved Application State/com.example.app.savedState/data", in: lib)
        try fx.file("Containers/com.example.app/Data/x", in: lib)
        try fx.file("Cookies/com.example.app.binarycookies", in: lib)

        let snap = try await FileScanner(roots: fx.roots).scan(app(fx))
        let found = names(snap)

        #expect(found["Example App.app"] == .appBundle)
        #expect(found["com.example.app"] != nil)
        #expect(found["com.example.app.plist"] == .exactBundleID)
        #expect(found["com.example.app.savedState"] == .exactBundleID)
        #expect(found["com.example.app.binarycookies"] == .exactBundleID)
        #expect(snap.candidates.filter { $0.evidence == [.exactBundleID] }.count == 5)

        let cache = try #require(snap.candidates.first { $0.category == .caches })
        #expect(cache.size?.logical == 2000)
    }

    @Test func doesNotMatchLookalikeBundleIDs() async throws {
        let fx = try Fixture()
        try fx.file("Caches/com.example.application/x", in: fx.userLibrary)
        try fx.file("Caches/com.example.app2/x", in: fx.userLibrary)
        try fx.file("Preferences/com.example.plist", in: fx.userLibrary)
        try fx.file("Caches/xcom.example.app/x", in: fx.userLibrary)

        let snap = try await FileScanner(roots: fx.roots).scan(app(fx))
        #expect(snap.candidates.map(\.category) == [.appBundle])
    }

    @Test func prefixMatchesUseDotBoundary() async throws {
        let fx = try Fixture()
        try fx.file("Preferences/ByHost/com.example.app.1234-ABCD.plist", in: fx.userLibrary)
        try fx.file("Caches/com.example.app.helper/x", in: fx.userLibrary)

        let found = names(try await FileScanner(roots: fx.roots).scan(app(fx)))
        #expect(found["com.example.app.1234-ABCD.plist"] == .bundleIDPrefix)
        #expect(found["com.example.app.helper"] == .bundleIDPrefix)
    }

    @Test func nameMatchesOnlyWhereAllowed() async throws {
        let fx = try Fixture()
        try fx.file("Application Support/Example App/data", in: fx.userLibrary)
        try fx.file("Containers/Example App/x", in: fx.userLibrary)          // ID 전용 위치 → 이름 매칭 금지
        try fx.file("Preferences/Example App.plist", in: fx.userLibrary)     // ID 전용 위치

        let snap = try await FileScanner(roots: fx.roots).scan(app(fx))
        let matched = snap.candidates.filter { $0.evidence == [.appName] }
        #expect(matched.count == 1)
        #expect(matched.first?.category == .applicationSupport)
    }

    @Test func appWithoutBundleIDUsesNameOnly() async throws {
        let fx = try Fixture()
        try fx.file("Caches/Legacy/x", in: fx.userLibrary)
        let snap = try await FileScanner(roots: fx.roots).scan(app(fx, name: "Legacy", id: nil))
        #expect(snap.candidates.map(\.evidence) == [[.appBundle], [.appName]])
    }

    @Test func groupContainersMatchByIDSegment() async throws {
        let fx = try Fixture()
        try fx.file("Group Containers/TEAMID.com.example.app/x", in: fx.userLibrary)
        try fx.file("Group Containers/group.com.example.app.shared/x", in: fx.userLibrary)
        try fx.file("Group Containers/TEAMID.com.example/x", in: fx.userLibrary)  // 벤더 공용 → 제외

        let snap = try await FileScanner(roots: fx.roots).scan(app(fx))
        let groups = snap.candidates.filter { $0.category == .groupContainers }
        #expect(Set(groups.map(\.url.lastPathComponent)) == ["TEAMID.com.example.app", "group.com.example.app.shared"])
        #expect(groups.allSatisfy { $0.evidence.contains(.groupContainer) && $0.confidence == .shared })
    }

    @Test func localLibraryItemsAreSystemScope() async throws {
        let fx = try Fixture()
        try fx.file("LaunchDaemons/com.example.app.helper.plist", in: fx.localLibrary)
        try fx.file("PrivilegedHelperTools/com.example.app.helper", in: fx.localLibrary)

        let snap = try await FileScanner(roots: fx.roots).scan(app(fx))
        let system = snap.candidates.filter { $0.scope == .system }
        #expect(system.count == 2)
        #expect(Set(system.map(\.category)) == [.launchDaemons, .privilegedHelperTools])
    }

    @Test func symlinkCandidatesAreNotFollowed() async throws {
        let fx = try Fixture()
        let outside = try fx.file("outside/big.bin", in: fx.root, bytes: 50_000)
        try fx.directory("Caches", in: fx.userLibrary)
        try fx.fm.createSymbolicLink(at: fx.userLibrary.appending(path: "Caches/com.example.app"),
                                     withDestinationURL: outside.deletingLastPathComponent())

        let snap = try await FileScanner(roots: fx.roots).scan(app(fx))
        let link = try #require(snap.candidates.first { $0.category == .caches })
        #expect(link.isSymbolicLink)
        #expect(link.size == .zero)
    }

    @Test func skipsContainerSizesWhenNotAllowed() async throws {
        let fx = try Fixture()
        try fx.file("Containers/com.example.app/x", in: fx.userLibrary)
        try fx.file("Caches/com.example.app/x", in: fx.userLibrary)

        let snap = try await FileScanner(roots: fx.roots)
            .scan(app(fx), options: ScanOptions(measureOtherAppContainers: false))
        #expect(snap.candidates.first { $0.category == .containers }?.size == nil)
        #expect(snap.candidates.first { $0.category == .caches }?.size != nil)
    }

    @Test func removesNestedCandidates() {
        func c(_ path: String) -> FileCandidate {
            FileCandidate(url: URL(filePath: path), category: .caches, evidence: [.exactBundleID],
                          scope: .user, isSymbolicLink: false, size: nil)
        }
        let kept = FileScanner.removingNested([c("/a/b/c"), c("/a/b"), c("/a/bc"), c("/a/b")])
        #expect(kept.map(\.url.path) == ["/a/b", "/a/bc"])
    }

    @Test func reportsPermissionDenied() async throws {
        let fx = try Fixture()
        let caches = try fx.directory("Caches", in: fx.userLibrary)
        try fx.fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: caches.path)
        defer { try? fx.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }

        let snap = try await FileScanner(roots: fx.roots).scan(app(fx))
        #expect(snap.issues.contains { $0.url.lastPathComponent == "Caches" && $0.kind == .permissionDenied })
    }

    @Test func scanIsReadOnly() async throws {
        let fx = try Fixture()
        try fx.file("Caches/com.example.app/x", in: fx.userLibrary)
        try fx.file("Application Support/Example App/y", in: fx.userLibrary)
        try fx.file("LaunchAgents/com.example.app.plist", in: fx.localLibrary)
        let record = try app(fx)

        let before = fx.treeSignature()
        _ = try await FileScanner(roots: fx.roots).scan(record)
        _ = AppInventoryService(roots: fx.roots).loadApps()
        #expect(fx.treeSignature() == before)
    }

    @Test func cancellationStopsScan() async throws {
        let fx = try Fixture()
        let record = try app(fx)
        let task = Task { try await FileScanner(roots: fx.roots).scan(record) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
