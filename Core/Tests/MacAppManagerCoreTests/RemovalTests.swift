import Foundation
import Testing
@testable import MacAppManagerCore

@Suite struct RemovalTests {
    private func setup(_ fx: Fixture) async throws -> ScanSnapshot {
        let url = try fx.makeApp("Example App", bundleID: "com.example.app")
        try fx.file("Caches/com.example.app/cache.db", in: fx.userLibrary, bytes: 4000)
        try fx.file("Preferences/com.example.app.plist", in: fx.userLibrary)
        try fx.file("Application Support/com.example.app/user.db", in: fx.userLibrary)
        return try await FileScanner(roots: fx.roots).scan(AppInventoryService.makeRecord(bundleURL: url, isSystem: false))
    }

    private func executor(_ fx: Fixture, trash: (any TrashProvider)? = nil,
                          mover: FakePrivilegedMover = FakePrivilegedMover()) -> RemovalExecutor {
        RemovalExecutor(roots: fx.roots, trash: trash ?? FakeTrash(directory: fx.trash), privileged: mover)
    }

    @Test func planUsesSelectionAndRejectsProtectedItems() async throws {
        let fx = try Fixture()
        try fx.directory("Caches", in: fx.userLibrary)
        try fx.fm.createSymbolicLink(at: fx.userLibrary.appending(path: "Caches/com.example.app.link"),
                                     withDestinationURL: fx.root)
        let snap = try await setup(fx)

        let all = Set(snap.candidates.map(\.id))
        let plan = RemovalPlanner.plan([(snap, all)], roots: fx.roots)
        #expect(plan.items.count == 4)                       // 번들, 캐시, 환경설정, App Support
        #expect(plan.rejected.map(\.url.lastPathComponent) == ["com.example.app.link"])

        let defaults = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)
        #expect(!defaults.items.contains { $0.category == .applicationSupport })
    }

    @Test func planRejectsPathsOutsideAllowedLocations() async throws {
        let fx = try Fixture()
        let outside = try fx.file("Documents/report.txt", in: fx.root)
        let app = AppInventoryService.makeRecord(bundleURL: try fx.makeApp("X", bundleID: "com.x"), isSystem: false)
        let rogue = FileCandidate(url: outside, category: .caches, evidence: [.exactBundleID], scope: .user,
                                  isSymbolicLink: false, confidence: .confirmed)
        let snap = ScanSnapshot(app: app, candidates: [rogue], issues: [], date: Date())
        let plan = RemovalPlanner.plan([(snap, [rogue.id])], roots: fx.roots)
        #expect(plan.items.isEmpty)
        #expect(plan.rejected.first?.reason == "허용된 위치 밖의 경로")
    }

    @Test func movesItemsToTrashAndReportsFreedBytes() async throws {
        let fx = try Fixture()
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)

        let result = await executor(fx).execute(plan)
        #expect(result.trashed.count == plan.items.count)
        #expect(result.failed.isEmpty)
        #expect(result.freedBytes == plan.totalBytes)
        for item in plan.items { #expect(!fx.fm.fileExists(atPath: item.url.path)) }
        #expect(fx.fm.fileExists(atPath: fx.userLibrary.appending(path: "Application Support/com.example.app").path))
    }

    @Test func revalidationStopsChangedOrMissingFiles() async throws {
        let fx = try Fixture()
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)

        let cache = fx.userLibrary.appending(path: "Caches/com.example.app")
        try fx.fm.removeItem(at: cache)
        try fx.file("Caches/com.example.app/other", in: fx.userLibrary)          // 같은 이름, 다른 파일
        try fx.fm.removeItem(at: fx.userLibrary.appending(path: "Preferences/com.example.app.plist"))

        let result = await executor(fx).execute(plan)
        let byName = Dictionary(uniqueKeysWithValues: result.results.map { ($0.item.url.lastPathComponent, $0.outcome) })
        #expect(byName["com.example.app"] == .failed("검토 이후 파일이 바뀌어 중단했습니다"))
        #expect(byName["com.example.app.plist"] == .skipped("이미 없는 항목입니다"))
        #expect(fx.fm.fileExists(atPath: cache.path))
    }

    @Test func parentSwappedForSymlinkIsRefused() async throws {
        let fx = try Fixture()
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)

        let caches = fx.userLibrary.appending(path: "Caches")
        let moved = fx.root.appending(path: "elsewhere")
        try fx.fm.moveItem(at: caches, to: moved)
        try fx.fm.createSymbolicLink(at: caches, withDestinationURL: moved)

        let result = await executor(fx).execute(plan)
        let outcome = result.results.first { $0.item.category == .caches }?.outcome
        #expect(outcome == .failed("검토 이후 경로가 바뀌어 중단했습니다"))
        #expect(fx.fm.fileExists(atPath: moved.appending(path: "com.example.app").path))
    }

    @Test func trashFailureNeverFallsBackToDeletion() async throws {
        let fx = try Fixture()
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)

        let result = await executor(fx, trash: FailingTrash()).execute(plan)
        #expect(result.failed.count == plan.items.count)
        for item in plan.items { #expect(fx.fm.fileExists(atPath: item.url.path)) }
    }

    @Test func adminItemsUseOnePrivilegedRequest() async throws {
        let fx = try Fixture()
        try fx.file("LaunchDaemons/com.example.app.helper.plist", in: fx.localLibrary)
        try fx.file("PrivilegedHelperTools/com.example.app.helper", in: fx.localLibrary)
        try fx.lock(fx.localLibrary.appending(path: "LaunchDaemons"))
        try fx.lock(fx.localLibrary.appending(path: "PrivilegedHelperTools"))
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)
        #expect(plan.adminItems.count == 2)

        let mover = FakePrivilegedMover()
        let result = await executor(fx, mover: mover).execute(plan)
        #expect(mover.calls.count == 1)
        #expect(mover.calls.first?.count == 2)
        #expect(result.trashed.count == plan.items.count)
        #expect(result.trashed.filter(\.item.requiresAdmin).allSatisfy {
            if case .trashed(let url) = $0.outcome { url.deletingLastPathComponent().path == fx.trash.path } else { false }
        })
    }

    @Test func partialAdminFailureMarksOnlyFailedItems() async throws {
        let fx = try Fixture()
        try fx.file("LaunchDaemons/com.example.app.helper.plist", in: fx.localLibrary)
        try fx.file("PrivilegedHelperTools/com.example.app.helper", in: fx.localLibrary)
        try fx.lock(fx.localLibrary.appending(path: "LaunchDaemons"))
        try fx.lock(fx.localLibrary.appending(path: "PrivilegedHelperTools"))
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)

        let mover = FakePrivilegedMover()
        mover.failAfter = 1
        let result = await executor(fx, mover: mover).execute(plan)
        let admin = result.results.filter(\.item.requiresAdmin)
        #expect(admin.count == 2)
        #expect(admin.filter { if case .trashed = $0.outcome { true } else { false } }.count == 1)
        #expect(admin.filter { if case .failed = $0.outcome { true } else { false } }.count == 1)
    }

    @Test func permanentDeleteSkipsTrashAndKeepsRevalidation() async throws {
        let fx = try Fixture()
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)
        #expect(!plan.items.isEmpty)
        // 검토 이후 바뀐 파일은 지우지 않는다
        let changed = try #require(plan.items.first)
        try fx.fm.removeItem(at: changed.url)
        try fx.file(changed.url.lastPathComponent, in: changed.url.deletingLastPathComponent())

        let result = await executor(fx).execute(plan, permanently: true)
        #expect(result.trashed.isEmpty)
        #expect(result.deleted.count == plan.items.count - 1)
        #expect(result.results.first { $0.item.id == changed.id }?.outcome == .failed("검토 이후 파일이 바뀌어 중단했습니다"))
        #expect(fx.fm.fileExists(atPath: changed.url.path))
        for entry in result.deleted { #expect(!fx.fm.fileExists(atPath: entry.item.url.path)) }
        #expect((try? fx.fm.contentsOfDirectory(atPath: fx.trash.path))?.isEmpty ?? true)
        #expect(result.freedBytes > 0)
    }

    @Test func permanentDeleteOfAdminItemsUsesPrivilegedDelete() async throws {
        let fx = try Fixture()
        let daemon = try fx.file("LaunchDaemons/com.example.app.plist", in: fx.localLibrary)
        try fx.lock(daemon.deletingLastPathComponent())
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)
        #expect(plan.adminItems.count == 1)

        let mover = FakePrivilegedMover()
        let result = await executor(fx, mover: mover).execute(plan, permanently: true)
        #expect(mover.calls.isEmpty && mover.deleted.map(\.lastPathComponent) == ["com.example.app.plist"])
        #expect(result.results.first { $0.item.requiresAdmin }?.outcome == .deleted)
        #expect(!fx.fm.fileExists(atPath: daemon.path))
    }

    @Test func cancelledAdminApprovalLeavesFilesInPlace() async throws {
        let fx = try Fixture()
        let daemon = try fx.file("LaunchDaemons/com.example.app.plist", in: fx.localLibrary)
        try fx.lock(daemon.deletingLastPathComponent())
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)

        let mover = FakePrivilegedMover()
        mover.cancel = true
        let result = await executor(fx, mover: mover).execute(plan)
        let outcome = result.results.first { $0.item.requiresAdmin }?.outcome
        #expect(outcome == .skipped("관리자 승인이 취소되었습니다"))
        #expect(fx.fm.fileExists(atPath: daemon.path))
    }

    @Test func restoreReturnsFilesAndHandlesConflicts() async throws {
        let fx = try Fixture()
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)
        let result = await executor(fx).execute(plan)

        let prefs = try #require(result.results.first { $0.item.category == .preferences })
        guard case .trashed(let trashURL) = prefs.outcome else { Issue.record("not trashed"); return }
        let original = prefs.item.url

        #expect(RestoreService.status(original: original, trashURL: trashURL, identity: prefs.item.identity) == .restorable)
        try RestoreService.restore(original: original, trashURL: trashURL, identity: prefs.item.identity)
        #expect(FileIdentity.of(original) == prefs.item.identity)

        // 충돌: 원래 위치에 새 파일이 생긴 경우
        let cache = try #require(result.results.first { $0.item.category == .caches })
        guard case .trashed(let cacheTrash) = cache.outcome else { Issue.record("not trashed"); return }
        try fx.file("x", in: cache.item.url)
        #expect(RestoreService.status(original: cache.item.url, trashURL: cacheTrash, identity: cache.item.identity) == .conflict)
        #expect(throws: RestoreError.conflict) {
            try RestoreService.restore(original: cache.item.url, trashURL: cacheTrash, identity: cache.item.identity)
        }
        let restored = try RestoreService.restore(original: cache.item.url, trashURL: cacheTrash,
                                                  identity: cache.item.identity, policy: .keepBoth)
        #expect(restored.lastPathComponent == "com.example.app (복구됨)")
        #expect(fx.fm.fileExists(atPath: cache.item.url.appending(path: "x").path))   // 기존 파일 보존
    }

    @Test func restoreReportsEmptiedTrash() async throws {
        let fx = try Fixture()
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)
        let result = await executor(fx).execute(plan)
        let item = try #require(result.trashed.first)
        guard case .trashed(let trashURL) = item.outcome else { return }
        try fx.fm.removeItem(at: trashURL)
        #expect(RestoreService.status(original: item.item.url, trashURL: trashURL, identity: item.item.identity) == .trashMissing)
        #expect(throws: RestoreError.trashMissing) {
            try RestoreService.restore(original: item.item.url, trashURL: trashURL, identity: item.item.identity)
        }
    }

    @Test func restoreIntoLockedFolderUsesPrivilegedMover() async throws {
        let fx = try Fixture()
        let daemon = try fx.file("LaunchDaemons/com.example.app.plist", in: fx.localLibrary)
        try fx.lock(daemon.deletingLastPathComponent())
        let snap = try await setup(fx)
        let plan = RemovalPlanner.plan([(snap, snap.defaultSelection)], roots: fx.roots)
        let mover = FakePrivilegedMover()
        let result = await executor(fx, mover: mover).execute(plan)
        let item = try #require(result.trashed.first { $0.item.requiresAdmin })
        guard case .trashed(let trashURL) = item.outcome else { return }
        try fx.lock(daemon.deletingLastPathComponent())

        let restoreMover = FakePrivilegedMover()
        try RestoreService.restore(original: daemon, trashURL: trashURL, identity: item.item.identity, privileged: restoreMover)
        #expect(restoreMover.calls.count == 1)
        #expect(FileIdentity.of(daemon) == item.item.identity)
    }
}

@Suite struct RestoreAccessTests {
    @Test func unreadableTrashIsNotReportedAsEmptied() throws {
        let fx = try Fixture()
        let file = try fx.file("x.bin", in: fx.trash)
        let identity = try #require(FileIdentity.of(file))
        try fx.fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fx.trash.path)
        defer { try? fx.unlock(fx.trash) }
        #expect(RestoreService.status(original: fx.root.appending(path: "x.bin"), trashURL: file, identity: identity) == .inaccessible)
    }
}

@Suite struct NamingTests {
    @Test func numberedNamesRespectBundlesFilesAndDottedFolders() throws {
        let fx = try Fixture()
        let bundle = try fx.makeApp("Foo", bundleID: "com.foo")
        let file = try fx.file("a.plist", in: fx.root)
        let folder = try fx.directory("com.example.app", in: fx.root)
        #expect(numberedName(bundle, suffix: "2") == "Foo 2.app")
        #expect(numberedName(file, suffix: "2") == "a 2.plist")
        #expect(numberedName(folder, suffix: "2") == "com.example.app 2")
    }
}
