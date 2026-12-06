import Foundation
import Testing
@testable import MacAppManagerCore

struct ChangeWatcherTests {
    @Test func diffFindsInstallRemoveUpdateAndIgnoresMove() throws {
        let f = try Fixture()
        try f.makeApp("Keep", bundleID: "com.keep", version: "1.0")
        try f.makeApp("Gone", bundleID: "com.gone")
        try f.makeApp("Moved", bundleID: "com.moved")
        let before = AppInventoryService(roots: f.roots).loadApps().apps

        try f.fm.removeItem(at: f.apps.appending(path: "Gone.app"))
        try f.fm.moveItem(at: f.apps.appending(path: "Moved.app"), to: f.apps.appending(path: "Moved 2.app"))
        try f.fm.removeItem(at: f.apps.appending(path: "Keep.app"))
        try f.makeApp("Keep", bundleID: "com.keep", version: "2.0")
        try f.makeApp("New", bundleID: "com.new")
        let after = AppInventoryService(roots: f.roots).loadApps().apps

        let changes = AppChanges.diff(before: before, after: after)
        #expect(changes.count == 3)
        #expect(changes.contains { if case .removed(let a) = $0 { a.bundleIdentifier == "com.gone" } else { false } })
        #expect(changes.contains { if case .installed(let a) = $0 { a.bundleIdentifier == "com.new" } else { false } })
        #expect(changes.contains {
            if case .updated(let a, let from) = $0 { a.version == "2.0" && from == "1.0" } else { false }
        })
    }

    @Test func relevantPathsOnly() {
        let roots = [URL(filePath: "/Applications"), URL(filePath: "/Users/me/Applications")]
        #expect(AppChanges.isRelevant(eventPath: "/Applications/", appDirectories: roots))
        #expect(AppChanges.isRelevant(eventPath: "/Applications/Adobe Acrobat DC", appDirectories: roots))
        #expect(AppChanges.isRelevant(eventPath: "/Applications/Foo.app/Contents/", appDirectories: roots))
        #expect(AppChanges.isRelevant(eventPath: "/Applications/Vendor/Foo.app", appDirectories: roots))
        #expect(AppChanges.isRelevant(eventPath: "/Users/me/Applications", appDirectories: roots))
        #expect(!AppChanges.isRelevant(eventPath: "/Applications/Foo.app/Contents/Resources", appDirectories: roots))
        #expect(!AppChanges.isRelevant(eventPath: "/Applications/Vendor/Sub/Deep", appDirectories: roots))
        #expect(!AppChanges.isRelevant(eventPath: "/Applicationsfoo", appDirectories: roots))
        #expect(!AppChanges.isRelevant(eventPath: "/Library/Caches", appDirectories: roots))
    }

    @Test func watcherReportsNewApp() async throws {
        let f = try Fixture()
        let received = Received()
        let watcher = DirectoryWatcher(directories: [f.apps], latency: 0.2, queue: DispatchQueue(label: "test")) { paths in
            received.add(paths)
        }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try f.makeApp("Fresh", bundleID: "com.fresh")
        for _ in 0..<50 where received.paths.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(received.paths.contains { AppChanges.isRelevant(eventPath: $0, appDirectories: [f.apps]) })
    }

    /// 앱이 지워진 뒤에도 기록만으로 남은 파일을 찾을 수 있어야 한다 (삭제 감지)
    @Test func leftoversFoundAfterBundleRemoved() async throws {
        let f = try Fixture()
        try f.makeApp("Tool", bundleID: "com.tool.app")
        try f.file("Caches/com.tool.app/data", in: f.userLibrary)
        try f.file("Preferences/com.tool.app.plist", in: f.userLibrary)
        let record = try #require(AppInventoryService(roots: f.roots).loadApps().apps.first)
        try f.fm.removeItem(at: record.url)

        let snapshot = try await FileScanner(roots: f.roots).scan(record)
        let leftovers = snapshot.candidates.filter { $0.category != .appBundle }
        #expect(leftovers.count == 2)
        #expect(leftovers.allSatisfy { snapshot.defaultSelection.contains($0.id) })
    }
}

private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var paths: [String] { lock.withLock { storage } }
    func add(_ new: [String]) { lock.withLock { storage += new } }
}
