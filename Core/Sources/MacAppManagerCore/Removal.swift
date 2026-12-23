import Foundation

/// 파일 식별자 (볼륨 + inode). 계획 수립 후 파일이 바뀌었는지 확인하는 데 쓴다.
public struct FileIdentity: Hashable, Sendable, Codable {
    public let device: UInt64
    public let inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    /// 심볼릭 링크를 따라가지 않는다 (lstat)
    public static func of(_ url: URL) -> FileIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }
}

// MARK: - 계획

public struct RemovalItem: Identifiable, Hashable, Sendable {
    public let url: URL
    public let appName: String
    public let appBundleID: String?
    public let category: FileCategory
    public let bytes: Int64
    public let identity: FileIdentity
    public let parentRealPath: String
    public let requiresAdmin: Bool

    public var id: String { url.path }
}

public struct RejectedItem: Hashable, Sendable {
    public let url: URL
    public let reason: String
}

public struct RemovalPlan: Sendable {
    public let items: [RemovalItem]
    public let rejected: [RejectedItem]

    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    public var adminItems: [RemovalItem] { items.filter(\.requiresAdmin) }
    public var appBundleIDs: Set<String> { Set(items.compactMap(\.appBundleID)) }
}

/// 삭제 계획 입력 단위: 앱 하나(또는 잔여 파일·캐시 묶음 하나)의 후보와 사용자 선택
public struct RemovalSelection: Sendable {
    public let ownerName: String
    /// 실행 중 확인에 쓰는 Bundle ID. 설치된 앱이 아니면 nil.
    public let ownerBundleID: String?
    public let candidates: [FileCandidate]
    public let selected: Set<FileCandidate.ID>

    public init(ownerName: String, ownerBundleID: String?, candidates: [FileCandidate], selected: Set<FileCandidate.ID>) {
        self.ownerName = ownerName
        self.ownerBundleID = ownerBundleID
        self.candidates = candidates
        self.selected = selected
    }
}

public enum RemovalPlanner {
    /// 선택된 후보로 삭제 계획을 만든다. 보호 항목·허용 범위 밖 항목은 거부 목록에 넣는다.
    public static func plan(_ selections: [(snapshot: ScanSnapshot, selected: Set<FileCandidate.ID>)],
                            roots: ScanRoots) -> RemovalPlan {
        plan(groups: selections.map {
            RemovalSelection(ownerName: $0.snapshot.app.name, ownerBundleID: $0.snapshot.app.bundleIdentifier,
                             candidates: $0.snapshot.candidates, selected: $0.selected)
        }, roots: roots)
    }

    /// - Parameter extraAllowedParents: 탐색 위치 외에 허용할 상위 폴더 (예: 캐시 정리 대상 폴더)
    public static func plan(groups: [RemovalSelection], roots: ScanRoots, extraAllowedParents: [URL] = []) -> RemovalPlan {
        let scanner = FileScanner(roots: roots)
        let allowedParents = Set((scanner.allowedParentDirectories + extraAllowedParents).compactMap(realPath))
        let appRoots = Set(roots.applicationDirectories.compactMap(realPath))

        var items: [RemovalItem] = []
        var rejected: [RejectedItem] = []
        for group in groups {
            for candidate in group.candidates where group.selected.contains(candidate.id) {
                if let protection = candidate.protection {
                    rejected.append(RejectedItem(url: candidate.url, reason: "보호 항목 (\(protection.rawValue))"))
                    continue
                }
                guard let identity = FileIdentity.of(candidate.url),
                      let parentReal = realPath(candidate.url.deletingLastPathComponent()) else {
                    rejected.append(RejectedItem(url: candidate.url, reason: "파일이 없습니다"))
                    continue
                }
                // 실제 경로 기준으로 허용된 위치의 바로 아래 항목만 허용 (앱은 제조사 폴더 한 단계 허용)
                let grandParent = (parentReal as NSString).deletingLastPathComponent
                let isAppInVendorFolder = candidate.category == .appBundle && appRoots.contains(grandParent)
                guard allowedParents.contains(parentReal) || isAppInVendorFolder else {
                    rejected.append(RejectedItem(url: candidate.url, reason: "허용된 위치 밖의 경로"))
                    continue
                }
                items.append(RemovalItem(
                    url: candidate.url, appName: group.ownerName, appBundleID: group.ownerBundleID,
                    category: candidate.category, bytes: candidate.size?.allocated ?? 0,
                    identity: identity, parentRealPath: parentReal, requiresAdmin: candidate.requiresAdmin))
            }
        }
        // 중복·중첩 제거
        var kept: [RemovalItem] = []
        for item in items.sorted(by: { $0.url.path.count < $1.url.path.count }) {
            let path = item.url.path
            if !kept.contains(where: { path == $0.url.path || path.hasPrefix($0.url.path + "/") }) {
                kept.append(item)
            }
        }
        return RemovalPlan(items: kept.sorted { ($0.appName, $0.category, $0.url.path) < ($1.appName, $1.category, $1.url.path) },
                           rejected: rejected)
    }
}

// MARK: - 이동 수단

public protocol TrashProvider: Sendable {
    /// 휴지통으로 옮기고 실제 이동된 위치를 돌려준다. 영구 삭제하지 않는다.
    func moveToTrash(_ url: URL) throws -> URL
}

public struct SystemTrash: TrashProvider {
    public init() {}

    public func moveToTrash(_ url: URL) throws -> URL {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        guard let resulting else { throw CocoaError(.fileWriteUnknown) }
        return resulting as URL
    }
}

public enum PrivilegedMoveError: Error, LocalizedError, Equatable {
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: "관리자 승인이 취소되었습니다"
        case .failed(let message): "관리자 권한 이동 실패: \(message)"
        }
    }
}

public protocol PrivilegedMover: Sendable {
    /// (원본, 대상) 쌍을 관리자 권한으로 이동한다. 덮어쓰지 않는다. 결과는 호출자가 파일 시스템으로 확인한다.
    func move(_ pairs: [(from: URL, to: URL)]) throws
    /// 관리자 권한으로 완전히 삭제한다 (사용자가 "완전히 삭제"를 고른 경우만). 결과는 호출자가 확인한다.
    func delete(_ urls: [URL]) throws
}

/// macOS 표준 관리자 암호 창으로 승인받아 `mv -n`만 실행한다. 경로는 인자로 넘기고 quoted form으로 인용한다.
/// 대상 위치에 무엇이든(심볼릭 링크 포함) 이미 있으면 옮기지 않는다 — 링크를 따라 다른 폴더로 옮겨지는 것을 막는다.
public struct AppleScriptPrivilegedMover: PrivilegedMover {
    public init() {}

    public func move(_ pairs: [(from: URL, to: URL)]) throws {
        guard !pairs.isEmpty else { return }
        let script = [
            "on run argv",
            "set cmd to \"\"",
            "repeat with i from 1 to (count of argv) by 2",
            "set src to quoted form of (item i of argv)",
            "set dst to quoted form of (item (i + 1) of argv)",
            "set cmd to cmd & \"[ ! -e \" & dst & \" ] && [ ! -L \" & dst & \" ] && /bin/mv -n -- \" & src & \" \" & dst & \"; \"",
            "end repeat",
            "do shell script cmd with administrator privileges",
            "end run",
        ]
        try run(script: script, arguments: pairs.flatMap { [$0.from.path, $0.to.path] })
    }

    /// 재검증을 통과한 경로만 지운다. 경로는 인자로 넘겨 quoted form으로 인용한다.
    /// 경로가 심볼릭 링크면 링크만 지워진다 (rm은 마지막 링크를 따라가지 않는다).
    public func delete(_ urls: [URL]) throws {
        guard !urls.isEmpty else { return }
        try run(script: [
            "on run argv",
            "set cmd to \"\"",
            "repeat with p in argv",
            "set q to quoted form of (p as text)",
            "set cmd to cmd & \"if [ -e \" & q & \" ] || [ -L \" & q & \" ]; then /bin/rm -rf -- \" & q & \"; fi; \"",
            "end repeat",
            "do shell script cmd with administrator privileges",
            "end run",
        ], arguments: urls.map(\.path))
    }

    private func run(script: [String], arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = script.flatMap { ["-e", $0] } + arguments
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if message.contains("-128") { throw PrivilegedMoveError.cancelled }
            throw PrivilegedMoveError.failed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

// MARK: - 실행

public enum RemovalOutcome: Hashable, Sendable {
    case trashed(URL)
    /// 완전히 삭제됨 (복구 불가)
    case deleted
    case skipped(String)
    case failed(String)
}

public struct RemovalItemResult: Hashable, Sendable {
    public let item: RemovalItem
    public let outcome: RemovalOutcome
}

public struct RemovalResult: Sendable {
    public let results: [RemovalItemResult]

    public var trashed: [RemovalItemResult] { results.filter { if case .trashed = $0.outcome { true } else { false } } }
    public var failed: [RemovalItemResult] { results.filter { if case .failed = $0.outcome { true } else { false } } }
    public var skipped: [RemovalItemResult] { results.filter { if case .skipped = $0.outcome { true } else { false } } }
    public var deleted: [RemovalItemResult] { results.filter { $0.outcome == .deleted } }
    /// 휴지통으로 옮기거나 지운 항목의 할당 용량 합계. 휴지통으로 옮긴 것은 비워야 실제로 확보된다 (예상치).
    public var freedBytes: Int64 { (trashed + deleted).reduce(0) { $0 + $1.item.bytes } }
}

public struct RemovalExecutor: Sendable {
    let roots: ScanRoots
    let trash: any TrashProvider
    let privileged: any PrivilegedMover

    public init(roots: ScanRoots, trash: any TrashProvider = SystemTrash(),
                privileged: any PrivilegedMover = AppleScriptPrivilegedMover()) {
        self.roots = roots
        self.trash = trash
        self.privileged = privileged
    }

    /// - Parameters:
    ///   - permanently: true면 휴지통을 거치지 않고 완전히 삭제한다 (사용자가 따로 확인한 경우만). 재검증은 똑같이 한다.
    ///   - progress: (처리한 개수, 현재 항목)
    @concurrent
    public func execute(_ plan: RemovalPlan, permanently: Bool = false,
                        progress: (@Sendable (Int, RemovalItem) -> Void)? = nil) async -> RemovalResult {
        var outcomes: [RemovalItem.ID: RemovalOutcome] = [:]
        var done = 0

        // 1. 사용자 권한 항목: 하나씩 재검증 후 휴지통 이동
        for item in plan.items where !item.requiresAdmin {
            progress?(done, item)
            if Task.isCancelled {
                outcomes[item.id] = .skipped("사용자가 취소했습니다")
            } else if let failure = Self.revalidate(item) {
                outcomes[item.id] = failure
            } else {
                do {
                    if permanently {
                        try FileManager.default.removeItem(at: item.url)
                        outcomes[item.id] = .deleted
                    } else {
                        outcomes[item.id] = .trashed(try trash.moveToTrash(item.url))
                    }
                } catch {
                    // 영구 삭제로 우회하지 않는다
                    outcomes[item.id] = .failed(isPermissionError(error)
                        ? "권한 없음 — 시스템 설정 > 개인정보 보호 및 보안 > 앱 관리 / 전체 디스크 접근 권한을 확인하세요"
                        : error.localizedDescription)
                }
            }
            done += 1
        }

        // 2. 관리자 권한 항목: 재검증 후 한 번의 암호 승인으로 일괄 이동, 이동 결과는 파일 시스템으로 확인
        var pairs: [(item: RemovalItem, destination: URL)] = []
        for item in plan.items where item.requiresAdmin {
            if Task.isCancelled {
                outcomes[item.id] = .skipped("사용자가 취소했습니다")
            } else if let failure = Self.revalidate(item) {
                outcomes[item.id] = failure
            } else {
                pairs.append((item, Self.uniqueDestination(for: item.url, in: roots.userTrash)))
            }
        }
        if !pairs.isEmpty {
            progress?(done, pairs[0].item)
            var moveError: Error?
            do {
                if permanently {
                    try privileged.delete(pairs.map(\.item.url))
                } else {
                    try privileged.move(pairs.map { ($0.item.url, $0.destination) })
                }
            } catch {
                moveError = error
            }
            for (item, destination) in pairs {
                if moveError as? PrivilegedMoveError == .cancelled {
                    outcomes[item.id] = .skipped("관리자 승인이 취소되었습니다")
                    continue
                }
                // 일부만 실패할 수 있으므로 항목마다 파일 시스템에서 결과를 확인한다
                let gone = FileIdentity.of(item.url) == nil
                if permanently {
                    outcomes[item.id] = gone ? .deleted
                        : .failed(moveError?.localizedDescription ?? "관리자 권한 삭제를 확인하지 못했습니다")
                } else {
                    let moved = FileIdentity.of(destination) == item.identity && gone
                    outcomes[item.id] = moved ? .trashed(destination)
                        : .failed(moveError?.localizedDescription ?? "관리자 권한 이동을 확인하지 못했습니다")
                }
            }
            done += pairs.count
        }

        return RemovalResult(results: plan.items.map { RemovalItemResult(item: $0, outcome: outcomes[$0.id] ?? .skipped("처리되지 않음")) })
    }

    /// 삭제 직전 재검증: 존재, 동일 파일(inode), 상위 경로 불변(심볼릭 링크 교체 방지)
    static func revalidate(_ item: RemovalItem) -> RemovalOutcome? {
        guard let current = FileIdentity.of(item.url) else {
            return .skipped("이미 없는 항목입니다")
        }
        guard current == item.identity else {
            return .failed("검토 이후 파일이 바뀌어 중단했습니다")
        }
        guard realPath(item.url.deletingLastPathComponent()) == item.parentRealPath else {
            return .failed("검토 이후 경로가 바뀌어 중단했습니다")
        }
        return nil
    }

    static func uniqueDestination(for url: URL, in directory: URL) -> URL {
        var candidate = directory.appending(path: url.lastPathComponent)
        var index = 2
        while FileIdentity.of(candidate) != nil {
            candidate = directory.appending(path: numberedName(url, suffix: "\(index)"))
            index += 1
        }
        return candidate
    }
}

/// "Foo.app" + "2" → "Foo 2.app", "a.plist" → "a 2.plist", 폴더 "com.example.app" → "com.example.app 2"
/// - Parameter typeSource: 파일·폴더·번들 여부를 판단할 실제 항목 (기본값: url)
func numberedName(_ url: URL, suffix: String, typeSource: URL? = nil) -> String {
    let source = typeSource ?? url
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory)
    let isBundle = FileManager.default.fileExists(atPath: source.appending(path: "Contents").path)
    let keepExtension = !url.pathExtension.isEmpty && (!(exists && isDirectory.boolValue) || isBundle)
    guard keepExtension else { return "\(url.lastPathComponent) \(suffix)" }
    return "\(url.deletingPathExtension().lastPathComponent) \(suffix).\(url.pathExtension)"
}

// MARK: - 복구

public enum RestoreStatus: Sendable, Equatable {
    case restorable
    /// 원래 위치에 같은 이름의 항목이 있음
    case conflict
    /// 휴지통이 비워졌거나 파일이 사라짐
    case trashMissing
    /// 휴지통의 항목이 원래 파일과 다름
    case changed
    /// 권한 부족으로 휴지통 항목을 확인할 수 없음 (전체 디스크 접근 필요)
    case inaccessible
}

public enum RestoreError: Error, LocalizedError, Equatable {
    case trashMissing, changed, conflict, inaccessible

    public var errorDescription: String? {
        switch self {
        case .inaccessible: "휴지통 항목에 접근할 권한이 없습니다 (전체 디스크 접근 권한 필요)"
        case .trashMissing: "휴지통에 파일이 없어 복구할 수 없습니다"
        case .changed: "휴지통의 파일이 원래 파일과 달라 복구하지 않았습니다"
        case .conflict: "원래 위치에 같은 이름의 항목이 있습니다"
        }
    }
}

public enum RestoreService {
    public enum ConflictPolicy: Sendable {
        case fail
        case keepBoth   // "이름 (복구됨)" 으로 복구
    }

    public static func status(original: URL, trashURL: URL, identity: FileIdentity) -> RestoreStatus {
        guard let current = FileIdentity.of(trashURL) else {
            return errno == ENOENT || errno == ENOTDIR ? .trashMissing : .inaccessible
        }
        guard current == identity else { return .changed }
        return FileIdentity.of(original) != nil ? .conflict : .restorable
    }

    /// 원래 위치로 되돌린다. 덮어쓰지 않는다. 상위 폴더에 쓰기 권한이 없으면 관리자 승인을 받는다.
    @discardableResult
    public static func restore(original: URL, trashURL: URL, identity: FileIdentity,
                               policy: ConflictPolicy = .fail,
                               privileged: any PrivilegedMover = AppleScriptPrivilegedMover()) throws -> URL {
        var destination = original
        switch status(original: original, trashURL: trashURL, identity: identity) {
        case .trashMissing: throw RestoreError.trashMissing
        case .changed: throw RestoreError.changed
        case .inaccessible: throw RestoreError.inaccessible
        case .conflict:
            guard policy == .keepBoth else { throw RestoreError.conflict }
            destination = original.deletingLastPathComponent().appending(path: numberedName(original, suffix: "(복구됨)", typeSource: trashURL))
            var index = 2
            while FileIdentity.of(destination) != nil {
                destination = original.deletingLastPathComponent().appending(path: numberedName(original, suffix: "(복구됨 \(index))", typeSource: trashURL))
                index += 1
            }
        case .restorable:
            break
        }

        let parent = destination.deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        if fm.isWritableFile(atPath: parent.path) {
            try fm.moveItem(at: trashURL, to: destination)
        } else {
            try privileged.move([(trashURL, destination)])
            guard FileIdentity.of(destination) == identity else {
                throw PrivilegedMoveError.failed("복구 위치에서 파일을 확인하지 못했습니다")
            }
        }
        return destination
    }

    /// 휴지통에 있는 항목을 완전히 지운다 (복구 불가).
    /// 휴지통 폴더 안의 경로이고, 옮길 때 기록한 파일(볼륨+inode)과 같을 때만 지운다.
    public static func purge(trashURL: URL, identity: FileIdentity, trashDirectories: [URL],
                             privileged: any PrivilegedMover = AppleScriptPrivilegedMover()) throws {
        guard let parent = realPath(trashURL.deletingLastPathComponent()),
              trashDirectories.contains(where: { realPath($0) == parent }) else {
            throw PurgeError.notInTrash
        }
        guard let current = FileIdentity.of(trashURL) else {
            throw errno == ENOENT || errno == ENOTDIR ? RestoreError.trashMissing : RestoreError.inaccessible
        }
        guard current == identity else { throw RestoreError.changed }
        do {
            try FileManager.default.removeItem(at: trashURL)
        } catch {
            // 관리자 권한으로 옮긴 항목은 root 소유일 수 있다
            guard FileIdentity.of(trashURL) != nil else { return }
            try privileged.delete([trashURL])
        }
        guard FileIdentity.of(trashURL) == nil else {
            throw PrivilegedMoveError.failed("휴지통 항목이 지워지지 않았습니다")
        }
    }
}

public enum PurgeError: Error, LocalizedError, Equatable {
    case notInTrash

    public var errorDescription: String? { "휴지통 폴더 안의 항목이 아니어서 지우지 않았습니다" }
}
