import Foundation

/// 공간 정리 대상 종류. 사용자 데이터(Application Support·Containers 등)와 macOS가 관리하는 임시 파일·가상 메모리는 넣지 않는다.
public enum CleanupKind: String, Sendable, CaseIterable, Identifiable {
    case appCaches       // ~/Library/Caches/* (Apple 제외)
    case logs            // ~/Library/Logs/*
    case developer       // Xcode DerivedData·기기 지원 파일·시뮬레이터 캐시
    case deviceBackups   // iPhone·iPad 백업 (사용자 데이터 — 기본 미선택)

    public var id: Self { self }

    /// 삭제 기록에 남길 분류
    public var fileCategory: FileCategory {
        switch self {
        case .appCaches: .caches
        case .logs: .logs
        case .developer, .deviceBackups: .other
        }
    }
}

public struct CleanupItem: Identifiable, Hashable, Sendable {
    public enum Owner: Hashable, Sendable {
        case installed(name: String)
        case running(name: String)
        /// 삭제 기록에 있는 앱 이름과 맞고 지금 설치된 앱과는 맞지 않음
        case removedApp(name: String)
        case unknown
    }

    public let kind: CleanupKind
    public let url: URL
    public let owner: Owner
    public let size: ByteSize?
    public let modified: Date?

    public var id: String { url.path }
    public var name: String { url.lastPathComponent }

    /// 기본 선택: 지운 앱이 남긴 캐시, 실행 중이 아닌 앱의 캐시·로그, 개발 도구 찌꺼기. 백업은 고르지 않는다.
    public var isDefaultSelected: Bool {
        if kind == .deviceBackups { return false }
        if case .running = owner { return false }
        return true
    }

    public var removalCandidate: FileCandidate {
        var candidate = FileCandidate(url: url, category: kind.fileCategory, evidence: [], scope: .user,
                                      isSymbolicLink: false, size: size)
        candidate.confidence = .review
        return candidate
    }
}

public struct CleanupReport: Sendable {
    public let items: [CleanupItem]
    /// 삭제 계획에서 허용할 상위 폴더
    public let allowedParents: [URL]

    public func items(of kind: CleanupKind) -> [CleanupItem] { items.filter { $0.kind == kind } }
}

/// 공간 정리 대상 찾기. 읽기 전용.
public struct SpaceCleaner: Sendable {
    public struct AppIdentity: Sendable, Hashable {
        public let name: String
        public let bundleIdentifier: String?
        public init(name: String, bundleIdentifier: String?) {
            self.name = name
            self.bundleIdentifier = bundleIdentifier
        }
    }

    public let userLibrary: URL

    public init(userLibrary: URL) {
        self.userLibrary = userLibrary
    }

    /// 폴더(목록) → 종류
    var sources: [(CleanupKind, URL)] {
        let dev = userLibrary.appending(path: "Developer", directoryHint: .isDirectory)
        return [
            (.appCaches, userLibrary.appending(path: "Caches", directoryHint: .isDirectory)),
            (.logs, userLibrary.appending(path: "Logs", directoryHint: .isDirectory)),
            (.developer, dev.appending(path: "Xcode/DerivedData", directoryHint: .isDirectory)),
            (.developer, dev.appending(path: "Xcode/iOS DeviceSupport", directoryHint: .isDirectory)),
            (.developer, dev.appending(path: "Xcode/macOS DeviceSupport", directoryHint: .isDirectory)),
            (.developer, dev.appending(path: "CoreSimulator/Caches", directoryHint: .isDirectory)),
            (.deviceBackups, userLibrary.appending(path: "Application Support/MobileSync/Backup", directoryHint: .isDirectory)),
        ]
    }

    /// - Parameters:
    ///   - installed: 설치된 앱
    ///   - running: 실행 중인 앱
    ///   - removedAppNames: 삭제 기록에 있는 앱 이름 (지운 앱이 남긴 이름형 캐시 찾기)
    @concurrent
    public func scan(installed: [AppIdentity], running: [AppIdentity], removedAppNames: [String],
                     progress: (@Sendable (Int, Int) -> Void)? = nil) async -> CleanupReport {
        let fm = FileManager.default
        var entries: [(CleanupKind, URL)] = []
        var parents: [URL] = []
        for (kind, directory) in sources {
            let children = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                        options: [.skipsHiddenFiles])) ?? []
            let usable = children.filter { url in
                let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
                return !isLink && !(kind == .appCaches && Self.isAppleOwned(url.lastPathComponent))
            }
            if !usable.isEmpty { parents.append(directory) }
            entries += usable.map { (kind, $0) }
        }

        var items: [CleanupItem] = []
        for (index, (kind, url)) in entries.enumerated() {
            if Task.isCancelled { break }
            progress?(index, entries.count)
            let owner: CleanupItem.Owner = kind == .appCaches || kind == .logs
                ? Self.owner(of: url.lastPathComponent, installed: installed, running: running, removedAppNames: removedAppNames)
                : .unknown
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            items.append(CleanupItem(kind: kind, url: url, owner: owner,
                                     size: try? SizeCalculator.measure(url), modified: modified))
        }
        items.sort { ($0.size?.allocated ?? 0) > ($1.size?.allocated ?? 0) }
        return CleanupReport(items: items, allowedParents: parents)
    }

    static func isAppleOwned(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("com.apple.") || lower == "apple" || lower.hasPrefix("cloudkit")
            || ["familycircle", "geoservices", "siritts", "com.crashlytics.data"].contains(lower)
    }

    static func normalized(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 폴더 이름이 앱과 이어지는지. Bundle ID(또는 그 접두사), 이름, Bundle ID의 회사 부분(com.google.Chrome → google)
    static func matches(_ entry: String, _ app: AppIdentity) -> Bool {
        let lower = entry.lowercased()
        if let id = app.bundleIdentifier?.lowercased() {
            if lower == id || lower.hasPrefix(id + ".") || id.hasPrefix(lower + ".") { return true }
            let components = id.split(separator: ".").map(String.init)
            if components.count >= 2, normalized(entry) == normalized(components[1]), normalized(entry).count >= 3 { return true }
        }
        let key = normalized(entry)
        guard key.count >= 3 else { return false }
        let name = normalized(app.name)
        return name == key || (key.count >= 4 && name.hasPrefix(key))
    }

    static func owner(of entry: String, installed: [AppIdentity], running: [AppIdentity],
                      removedAppNames: [String]) -> CleanupItem.Owner {
        if let app = running.first(where: { matches(entry, $0) }) { return .running(name: app.name) }
        if let app = installed.first(where: { matches(entry, $0) }) { return .installed(name: app.name) }
        if let name = removedAppNames.first(where: { matches(entry, AppIdentity(name: $0, bundleIdentifier: nil)) }) {
            return .removedApp(name: name)
        }
        return .unknown
    }
}

/// Time Machine 로컬 스냅샷 (`tmutil`). 시스템 데이터가 크게 늘어나는 흔한 원인.
public enum LocalSnapshots {
    /// `tmutil listlocalsnapshotdates /` 출력 → 날짜 문자열 (예: 2026-12-27-101010)
    public static func parseDates(_ output: String) -> [String] {
        output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                let parts = line.split(separator: "-")
                return parts.count == 4 && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
            }
    }

    public static func list() -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/tmutil")
        process.arguments = ["listlocalsnapshotdates", "/"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parseDates(String(decoding: data, as: UTF8.self))
    }

    /// 스냅샷 삭제 (관리자 승인). 날짜는 인자로 넘겨 quoted form으로 인용한다.
    public static func delete(_ dates: [String]) throws {
        let valid = dates.filter { !parseDates($0).isEmpty }
        guard !valid.isEmpty else { return }
        let script = [
            "on run argv",
            "set cmd to \"\"",
            "repeat with arg in argv",
            "set cmd to cmd & \"/usr/bin/tmutil deletelocalsnapshots \" & quoted form of (arg as text) & \"; \"",
            "end repeat",
            "do shell script cmd with administrator privileges",
            "end run",
        ]
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = script.flatMap { ["-e", $0] } + valid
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
