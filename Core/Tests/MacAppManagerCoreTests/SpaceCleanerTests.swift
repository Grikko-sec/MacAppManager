import Foundation
import Testing
@testable import MacAppManagerCore

struct SpaceCleanerTests {
    @Test func findsCachesLogsAndClassifiesOwners() async throws {
        let f = try Fixture()
        let caches = f.userLibrary.appending(path: "Caches")
        try f.file("FieldOld/data.bin", in: caches, bytes: 5000)            // 지운 앱 "FieldOld Pro"
        try f.file("dev.fieldtest.running/x", in: caches, bytes: 100)       // 실행 중
        try f.file("dev.fieldtest.installed/x", in: caches, bytes: 100)     // 설치됨
        try f.file("FieldVendor/x", in: caches, bytes: 100)                 // com.fieldvendor.App 회사 이름
        try f.file("com.apple.Safari/x", in: caches, bytes: 100)            // Apple — 제외
        try f.file("SiriTTS/x", in: caches, bytes: 100)                     // Apple 음성 — 제외
        try f.file("mystery/x", in: caches, bytes: 100)
        try f.file("Logs/FieldLog/a.log", in: f.userLibrary, bytes: 300)
        try f.file("Developer/Xcode/DerivedData/Proj-abc/b", in: f.userLibrary, bytes: 300)
        try f.file("Application Support/MobileSync/Backup/0000-1111/m", in: f.userLibrary, bytes: 300)
        try f.file("Application Support/Keep/doc.txt", in: f.userLibrary)   // 사용자 데이터 — 대상 아님
        let before = f.treeSignature()

        let report = await SpaceCleaner(userLibrary: f.userLibrary).scan(
            installed: [.init(name: "Installed", bundleIdentifier: "dev.fieldtest.installed"),
                        .init(name: "Vendor App", bundleIdentifier: "com.fieldvendor.App")],
            running: [.init(name: "Runner", bundleIdentifier: "dev.fieldtest.running")],
            removedAppNames: ["FieldOld Pro"])

        #expect(f.treeSignature() == before)   // 읽기 전용
        let byName = Dictionary(uniqueKeysWithValues: report.items.map { ($0.name, $0) })
        #expect(byName["com.apple.Safari"] == nil && byName["SiriTTS"] == nil)
        #expect(byName["Keep"] == nil)
        #expect(byName["FieldOld"]?.owner == .removedApp(name: "FieldOld Pro"))
        #expect(byName["dev.fieldtest.running"]?.owner == .running(name: "Runner"))
        #expect(byName["dev.fieldtest.running"]?.isDefaultSelected == false)
        #expect(byName["dev.fieldtest.installed"]?.owner == .installed(name: "Installed"))
        // 기본 선택은 지운 앱의 남은 파일만
        #expect(report.items.filter(\.isDefaultSelected).map(\.name) == ["FieldOld"])
        #expect(byName["FieldVendor"]?.owner == .installed(name: "Vendor App"))
        #expect(byName["mystery"]?.owner == .unknown)
        #expect(byName["FieldLog"]?.kind == .logs)
        #expect(byName["Proj-abc"]?.kind == .developer)
        let backup = try #require(byName["0000-1111"])
        #expect(backup.kind == .deviceBackups && !backup.isDefaultSelected)
        #expect(report.items.first?.name == "FieldOld")   // 큰 순서
    }

    @Test func cleanupGoesThroughPlannerAndTrash() async throws {
        let f = try Fixture()
        let target = try f.file("Caches/FieldOld/data.bin", in: f.userLibrary, bytes: 2000).deletingLastPathComponent()
        let report = await SpaceCleaner(userLibrary: f.userLibrary).scan(installed: [], running: [], removedAppNames: [])
        let candidate = try #require(report.items.first?.removalCandidate)
        let plan = RemovalPlanner.plan(groups: [RemovalSelection(ownerName: "공간 정리", ownerBundleID: nil,
                                                                 candidates: [candidate], selected: [candidate.id])],
                                       roots: f.roots, extraAllowedParents: report.allowedParents)
        #expect(plan.items.count == 1 && plan.rejected.isEmpty)
        let result = await RemovalExecutor(roots: f.roots, trash: FakeTrash(directory: f.trash),
                                           privileged: FakePrivilegedMover()).execute(plan)
        #expect(result.trashed.count == 1)
        #expect(!f.fm.fileExists(atPath: target.path))
    }

    @Test func ownerMatchingIsNotTooLoose() {
        let app = SpaceCleaner.AppIdentity(name: "Go", bundleIdentifier: "com.example.go")
        #expect(!SpaceCleaner.matches("Google", app))
        #expect(!SpaceCleaner.matches("ab", .init(name: "ab", bundleIdentifier: nil)))
        #expect(SpaceCleaner.matches("com.example.go.helper", app))
    }

    @Test func parsesSnapshotDates() {
        let output = "Snapshot dates for disk /:\n2026-12-27-101010\n2026-12-26-090000\ngarbage\n"
        #expect(LocalSnapshots.parseDates(output) == ["2026-12-27-101010", "2026-12-26-090000"])
    }
}
