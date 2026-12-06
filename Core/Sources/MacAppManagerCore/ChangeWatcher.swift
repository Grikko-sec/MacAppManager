import CoreServices
import Foundation

/// 앱 목록 변화
public enum AppChange: Equatable, Sendable {
    case installed(AppRecord)
    case removed(AppRecord)
    case updated(AppRecord, from: String?)

    public var app: AppRecord {
        switch self {
        case .installed(let app), .removed(let app), .updated(let app, _): app
        }
    }
}

public enum AppChanges {
    /// 이전·이후 앱 목록을 비교한다.
    /// 같은 Bundle ID가 다른 위치에 남아 있으면 이동·이름 변경으로 보고 설치·삭제로 세지 않는다.
    public static func diff(before: [AppRecord], after: [AppRecord]) -> [AppChange] {
        let oldByPath = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newByPath = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let oldIDs = Set(before.compactMap(\.bundleIdentifier))
        let newIDs = Set(after.compactMap(\.bundleIdentifier))
        var changes: [AppChange] = []
        for old in before where newByPath[old.id] == nil {
            if let id = old.bundleIdentifier, newIDs.contains(id) { continue }
            changes.append(.removed(old))
        }
        for new in after {
            if let old = oldByPath[new.id] {
                if old.version != new.version || old.buildVersion != new.buildVersion {
                    changes.append(.updated(new, from: old.version))
                }
            } else if let id = new.bundleIdentifier, oldIDs.contains(id) {
                continue
            } else {
                changes.append(.installed(new))
            }
        }
        return changes
    }

    /// 앱 폴더 이벤트 중 목록에 영향을 주는 것만 고른다:
    /// 앱 폴더 자체, 그 바로 아래 폴더(제조사 폴더), 앱의 Contents (Info.plist 변경 = 업데이트).
    /// 앱 내부의 다른 변경은 무시해 불필요한 재검색을 막는다.
    public static func isRelevant(eventPath: String, appDirectories: [URL]) -> Bool {
        let path = eventPath.hasSuffix("/") ? String(eventPath.dropLast()) : eventPath
        // FSEvents는 실제 경로(/private/var/… 등 심볼릭 링크를 푼 경로)로 알려 준다
        for root in appDirectories {
            let rootPath = realPath(root) ?? root.standardizedFileURL.path
            guard path == rootPath || path.hasPrefix(rootPath + "/") else { continue }
            let rest = path.dropFirst(rootPath.count).split(separator: "/")
            if rest.isEmpty { return true }
            if let appIndex = rest.firstIndex(where: { $0.hasSuffix(".app") }) {
                // X.app 또는 X.app/Contents 까지만
                return rest.count == appIndex + 1 || (rest.count == appIndex + 2 && rest[appIndex + 1] == "Contents")
            }
            return rest.count == 1
        }
        return false
    }
}

/// FSEvents로 폴더 변화를 감시한다. 이벤트는 latency 동안 모아서 한 번에 전달된다.
/// 주기적으로 파일 시스템을 다시 훑지 않는다.
public final class DirectoryWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable ([String]) -> Void

    private var stream: FSEventStreamRef?
    private let paths: [String]
    private let latency: TimeInterval
    private let queue: DispatchQueue
    private let handler: Handler

    public init(directories: [URL], latency: TimeInterval = 2, queue: DispatchQueue = .main, handler: @escaping Handler) {
        self.paths = directories
            .filter { (try? $0.checkResourceIsReachable()) == true }
            .map(\.standardizedFileURL.path)
        self.latency = latency
        self.queue = queue
        self.handler = handler
    }

    deinit { stop() }

    public var isRunning: Bool { stream != nil }

    public func start() {
        guard stream == nil, !paths.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            watcher.handler(paths)
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
