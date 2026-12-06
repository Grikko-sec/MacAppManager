import Foundation
import Testing
@testable import MacAppManagerCore

@Suite struct SizeCalculatorTests {
    @Test func sumsFilesRecursively() throws {
        let fx = try Fixture()
        let dir = try fx.directory("data", in: fx.root)
        try fx.file("a.bin", in: dir, bytes: 1000)
        try fx.file("sub/b.bin", in: dir, bytes: 3000)
        try fx.file("sub/.hidden", in: dir, bytes: 500)

        let size = try SizeCalculator.measure(dir)
        #expect(size.logical == 4500)
        #expect(size.allocated >= size.logical)
        #expect(size.isComplete)
    }

    @Test func singleFile() throws {
        let fx = try Fixture()
        let file = try fx.file("one.bin", in: fx.root, bytes: 1234)
        #expect(try SizeCalculator.measure(file).logical == 1234)
    }

    @Test func doesNotFollowSymlinkedDirectories() throws {
        let fx = try Fixture()
        let outside = try fx.directory("outside", in: fx.root)
        try fx.file("big.bin", in: outside, bytes: 100_000)
        let dir = try fx.directory("data", in: fx.root)
        try fx.file("small.bin", in: dir, bytes: 10)
        try fx.fm.createSymbolicLink(at: dir.appending(path: "link"), withDestinationURL: outside)

        #expect(try SizeCalculator.measure(dir).logical < 1000)
    }

    @Test func marksUnreadableSubfoldersIncomplete() throws {
        let fx = try Fixture()
        let dir = try fx.directory("data", in: fx.root)
        let locked = try fx.directory("locked", in: dir)
        try fx.file("x", in: locked)
        try fx.fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fx.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        #expect(try SizeCalculator.measure(dir).isComplete == false)
    }
}
