import Foundation
@testable import MacAppManagerCore

/// 임시 디렉터리에 가짜 앱 폴더와 Library를 만든다. 실제 사용자 환경은 건드리지 않는다.
final class Fixture {
    let root: URL
    let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appending(path: "MacAppManagerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        for dir in [apps, systemApps, userLibrary, localLibrary, trash] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    deinit {
        // 테스트 중 잠근 폴더가 있어도 정리되도록 권한 복원
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in e { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        }
        try? fm.removeItem(at: root)
    }

    func lock(_ url: URL) throws { try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path) }
    func unlock(_ url: URL) throws { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }

    var apps: URL { root.appending(path: "Applications", directoryHint: .isDirectory) }
    var systemApps: URL { root.appending(path: "System/Applications", directoryHint: .isDirectory) }
    var userLibrary: URL { root.appending(path: "home/Library", directoryHint: .isDirectory) }
    var localLibrary: URL { root.appending(path: "Library", directoryHint: .isDirectory) }
    var trash: URL { root.appending(path: "home/.Trash", directoryHint: .isDirectory) }

    var roots: ScanRoots {
        ScanRoots(applicationDirectories: [apps], systemApplicationDirectories: [systemApps],
                  userLibrary: userLibrary, localLibrary: localLibrary, userTrash: trash)
    }

    @discardableResult
    func makeApp(_ name: String, bundleID: String?, version: String = "1.0", in directory: URL? = nil) throws -> URL {
        let bundle = (directory ?? apps).appending(path: "\(name).app", directoryHint: .isDirectory)
        let contents = bundle.appending(path: "Contents", directoryHint: .isDirectory)
        try fm.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleName": name, "CFBundleShortVersionString": version,
                                   "CFBundleVersion": "100", "CFBundleExecutable": name]
        if let bundleID { info["CFBundleIdentifier"] = bundleID }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        try Data(count: 1000).write(to: contents.appending(path: "MacOS/\(name)"))
        return bundle
    }

    /// base 아래 relativePath에 bytes 크기의 파일을 만든다.
    @discardableResult
    func file(_ relativePath: String, in base: URL, bytes: Int = 100) throws -> URL {
        let url = base.appending(path: relativePath)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        return url
    }

    @discardableResult
    func directory(_ relativePath: String, in base: URL) throws -> URL {
        let url = base.appending(path: relativePath, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 트리 전체의 경로·크기·수정 시각. 스캔 전후 비교로 읽기 전용임을 검증한다.
    func treeSignature() -> [String: String] {
        var result: [String: String] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: keys) else { return result }
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: Set(keys))
            result[url.path] = "\(v?.fileSize ?? -1)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return result
    }
}

/// 실제 휴지통 대신 임시 폴더로 옮긴다
struct FakeTrash: TrashProvider {
    let directory: URL
    func moveToTrash(_ url: URL) throws -> URL {
        let destination = RemovalExecutor.uniqueDestination(for: url, in: directory)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

struct FailingTrash: TrashProvider {
    func moveToTrash(_ url: URL) throws -> URL { throw CocoaError(.fileWriteNoPermission) }
}

/// 관리자 이동 대역: 잠긴 상위 폴더를 잠시 열고 이동한다. 호출 기록을 남긴다.
final class FakePrivilegedMover: PrivilegedMover, @unchecked Sendable {
    var calls: [[(from: URL, to: URL)]] = []
    var cancel = false
    /// 이 개수만큼 옮긴 뒤 실패한다 (부분 실패 재현)
    var failAfter: Int?

    func move(_ pairs: [(from: URL, to: URL)]) throws {
        calls.append(pairs)
        if cancel { throw PrivilegedMoveError.cancelled }
        let fm = FileManager.default
        for (index, (from, to)) in pairs.enumerated() {
            if let failAfter, index >= failAfter { throw PrivilegedMoveError.failed("mv 실패") }
            let dirs = [from.deletingLastPathComponent(), to.deletingLastPathComponent(), from]
            for dir in dirs { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
            if !fm.fileExists(atPath: to.path) { try? fm.moveItem(at: from, to: to) }
        }
    }

    var deleted: [URL] = []
    func delete(_ urls: [URL]) throws {
        if cancel { throw PrivilegedMoveError.cancelled }
        let fm = FileManager.default
        for url in urls {
            // 관리자 rm -rf 처럼 잠긴 폴더도 지운다
            for dir in [url.deletingLastPathComponent(), url] {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            }
            try? fm.removeItem(at: url)
            deleted.append(url)
        }
    }
}
