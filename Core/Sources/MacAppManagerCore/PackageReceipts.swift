import Foundation

/// .pkg 설치 프로그램이 남긴 설치 기록 (/var/db/receipts). 기록을 지워도 설치된 파일은 지워지지 않는다.
public struct PackageReceipt: Identifiable, Hashable, Sendable {
    public let id: String
    public let version: String?
    public let installDate: Date?
    /// 설치 위치 (볼륨 기준 상대 경로, 빈 문자열이면 볼륨 루트)
    public let location: String
    public let installProcess: String?

    public init(id: String, version: String?, installDate: Date?, location: String, installProcess: String?) {
        self.id = id
        self.version = version
        self.installDate = installDate
        self.location = location
        self.installProcess = installProcess
    }

    public var isApple: Bool { id.hasPrefix("com.apple.") }

    /// 설치 위치의 절대 경로
    public func rootURL(volume: URL = URL(filePath: "/")) -> URL {
        location.isEmpty ? volume : volume.appending(path: location)
    }
}

/// 설치 기록에 적힌 파일이 지금 얼마나 남아 있는지
public struct ReceiptContents: Hashable, Sendable {
    public enum Status: Sendable { case installed, partial, missing, empty }

    public let totalFiles: Int
    public let existingFiles: Int
    /// 기록에 들어 있는 최상위 번들 (.app, .plugin 등) 경로
    public let bundles: [URL]

    public var status: Status {
        if totalFiles == 0 { return .empty }
        if existingFiles == 0 { return .missing }
        return existingFiles == totalFiles ? .installed : .partial
    }
}

public enum PackageReceiptError: Error, LocalizedError, Equatable {
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: "관리자 승인이 취소되었습니다"
        case .failed(let message): message
        }
    }
}

public enum PackageReceipts {
    public static let receiptsDirectory = URL(filePath: "/var/db/receipts")

    /// 설치 기록 목록. 기록 plist만 읽는다.
    public static func list(in directory: URL = receiptsDirectory, includeApple: Bool = false) -> [PackageReceipt] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".plist") }.compactMap { name in
            guard let data = FileManager.default.contents(atPath: directory.appending(path: name).path),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let id = plist["PackageIdentifier"] as? String else { return nil }
            return PackageReceipt(id: id,
                                  version: plist["PackageVersion"] as? String,
                                  installDate: plist["InstallDate"] as? Date,
                                  location: (plist["InstallPrefixPath"] as? String ?? "")
                                      .trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                                  installProcess: plist["InstallProcessName"] as? String)
        }
        .filter { includeApple || !$0.isApple }
        .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// 기록에 적힌 파일 목록 (설치 위치 기준 상대 경로, 디렉터리 제외)
    public static func files(of id: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/pkgutil")
        process.arguments = ["--files", id, "--only-files"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PackageReceiptError.failed("파일 목록을 읽지 못했습니다") }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    static let bundleExtensions: Set<String> = ["app", "plugin", "bundle", "component", "vst", "vst3",
                                                "kext", "prefPane", "framework", "qlgenerator", "mdimporter",
                                                "aaxplugin", "driver", "saver"]

    /// 파일이 지금 남아 있는지 확인한다. 파일 시스템을 읽기만 한다.
    public static func contents(of receipt: PackageReceipt, files: [String], volume: URL = URL(filePath: "/")) -> ReceiptContents {
        var root = receipt.rootURL(volume: volume).path
        if !root.hasSuffix("/") { root += "/" }
        var existing = 0
        var bundles: Set<String> = []
        var info = stat()
        for file in files {
            if lstat(root + file, &info) == 0 { existing += 1 }
            // 가장 바깥 번들 하나만 기록한다
            var offset = file.startIndex
            for component in file.split(separator: "/") {
                offset = component.endIndex
                if let dot = component.lastIndex(of: "."),
                   bundleExtensions.contains(String(component[component.index(after: dot)...])) {
                    bundles.insert(root + file[..<offset])
                    break
                }
            }
        }
        return ReceiptContents(totalFiles: files.count, existingFiles: existing,
                               bundles: bundles.sorted().map { URL(filePath: $0) })
    }

    /// 모든 기록의 파일 상태를 병렬로 확인한다
    public static func contents(of receipts: [PackageReceipt]) async -> [String: ReceiptContents] {
        await withTaskGroup(of: (String, ReceiptContents?).self) { group in
            var iterator = receipts.makeIterator()
            func addNext() -> Bool {
                guard let receipt = iterator.next() else { return false }
                group.addTask {
                    guard let files = try? files(of: receipt.id) else { return (receipt.id, nil) }
                    return (receipt.id, contents(of: receipt, files: files))
                }
                return true
            }
            for _ in 0..<8 where addNext() {}
            var result: [String: ReceiptContents] = [:]
            while let (id, contents) = await group.next() {
                if let contents { result[id] = contents }
                _ = addNext()
            }
            return result
        }
    }

    /// 앱 번들이 들어 있는 설치 기록
    public static func receipts(containing app: URL, in contents: [String: ReceiptContents]) -> [String] {
        guard let path = realPath(app) else { return [] }
        return contents.filter { $0.value.bundles.contains { realPath($0) == path } }.map(\.key).sorted()
    }

    /// 설치 기록을 지운다 (pkgutil --forget). 관리자 승인이 필요하다. 설치된 파일은 그대로 둔다.
    public static func forget(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        let script = [
            "on run argv",
            "set cmd to \"\"",
            "repeat with arg in argv",
            "set cmd to cmd & \"/usr/sbin/pkgutil --forget \" & quoted form of (arg as text) & \"; \"",
            "end repeat",
            "do shell script cmd with administrator privileges",
            "end run",
        ]
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = script.flatMap { ["-e", $0] } + ids
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if message.contains("-128") { throw PackageReceiptError.cancelled }
            throw PackageReceiptError.failed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
