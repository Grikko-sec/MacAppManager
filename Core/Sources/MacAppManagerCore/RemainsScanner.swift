import Foundation

/// 삭제된 앱이 남긴 파일 묶음 (추정 Bundle ID 기준)
public struct RemainsGroup: Identifiable, Sendable {
    /// 추정 Bundle ID (소문자, 예: com.example.app)
    public let id: String
    /// Bundle ID 두 번째 요소 (예: example)
    public let vendor: String
    /// 같은 제조사의 다른 앱이 설치되어 있음 — 공유 파일일 수 있어 기본 선택하지 않는다
    public let vendorInstalled: Bool
    public internal(set) var candidates: [FileCandidate]

    public var totalAllocated: Int64 { candidates.compactMap(\.size?.allocated).reduce(0, +) }
    public var defaultSelection: Set<FileCandidate.ID> { Set(candidates.filter(\.isDefaultSelected).map(\.id)) }
    public var lastModified: Date? {
        candidates.compactMap { try? $0.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }
}

public struct RemainsReport: Sendable {
    public let groups: [RemainsGroup]
    public let issues: [ScanIssue]
    public let date: Date

    public var totalAllocated: Int64 { groups.reduce(0) { $0 + $1.totalAllocated } }
}

/// 설치되지 않은 앱의 잔여 파일 탐지. 읽기 전용.
///
/// 판단 기준
/// - Library 각 위치의 역도메인 이름(예: com.vendor.app) 항목 중, 설치·실행·등록된 어떤 앱의 Bundle ID와도
///   (정확히 또는 접두사로) 이어지지 않는 항목 → "검토 필요" (기본 미선택)
/// - 실행 항목 plist(LaunchAgents/Daemons)가 가리키는 실행 파일이 없음 → "높음" (기본 선택)
/// - 같은 제조사의 앱이 설치되어 있음 → "공유 파일" (기본 미선택)
/// - Apple·시스템 구성요소, 제조사 공용 구성요소, 심볼릭 링크는 제외·보호
/// 이름만으로 판단해야 하는 항목(예: "Application Support/Slack")은 오탐 위험이 커서 다루지 않는다.
public struct RemainsScanner: Sendable {
    public let roots: ScanRoots

    public init(roots: ScanRoots) {
        self.roots = roots
    }

    /// - Parameters:
    ///   - apps: 설치된 앱 전체 (시스템 앱 포함)
    ///   - extraKnownIDs: 실행 중인 앱 등 추가로 "존재한다"고 볼 Bundle ID
    ///   - isRegistered: Bundle ID로 등록된 앱이 있는지 (LaunchServices 조회). 다른 위치에 설치된 앱을 놓치지 않기 위함.
    @concurrent
    public func scan(apps: [AppRecord], extraKnownIDs: Set<String> = [],
                     isRegistered: @escaping @Sendable (String) -> Bool = { _ in false },
                     options: ScanOptions = ScanOptions(),
                     progress: (@Sendable (String) -> Void)? = nil) async throws -> RemainsReport {
        let index = KnownIDIndex(apps: apps, extra: extraKnownIDs, isRegistered: isRegistered)
        var issues: [ScanIssue] = []
        var found: [String: [FileCandidate]] = [:]

        for location in FileScanner(roots: roots).locations {
            try Task.checkCancellation()
            progress?(location.directory.path)
            let entries: [URL]
            do {
                entries = try FileManager.default.contentsOfDirectory(
                    at: location.directory, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [])
            } catch {
                if !isNoSuchFileError(error) { issues.append(.from(error, at: location.directory)) }
                continue
            }
            for entry in entries {
                guard let id = Self.inferredID(entry.lastPathComponent, category: location.category),
                      !Self.isSystemID(id), !VendorRule.isSharedComponent(id) else { continue }

                var evidence: [MatchEvidence] = []
                let isLaunchItem = location.rule == .launchPlist
                if isLaunchItem {
                    switch Self.launchProgramState(entry) {
                    case .exists: continue                 // 실행 파일이 있으면 무언가 설치되어 있음
                    case .missing: evidence.append(.missingExecutable)
                    case .unknown: break
                    }
                }
                if index.owns(id) {
                    guard evidence.contains(.missingExecutable) else { continue }
                    // 앱은 있지만 실행 항목이 깨짐 — 앱 재설치로 남은 찌꺼기일 수 있어 검토로만 표시
                } else {
                    evidence.insert(.notInstalled, at: 0)
                }
                let vendorInstalled = index.vendorInstalled(id)
                if vendorInstalled { evidence.append(.vendorInstalled) }

                let isLink = (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
                var candidate = FileCandidate(url: entry, category: location.category, evidence: evidence,
                                              scope: location.scope, isSymbolicLink: isLink)
                Self.assess(&candidate, ownedByInstalledApp: index.owns(id), vendorInstalled: vendorInstalled)
                found[Self.groupKey(id), default: []].append(candidate)
            }
        }

        var groups: [RemainsGroup] = []
        for (key, items) in found {
            try Task.checkCancellation()
            var candidates = FileScanner.removingNested(items)
            for i in candidates.indices {
                if candidates[i].isSymbolicLink { candidates[i].size = .zero; continue }
                if !options.measureOtherAppContainers,
                   candidates[i].category == .containers || candidates[i].category == .groupContainers { continue }
                progress?(candidates[i].url.path)
                do {
                    candidates[i].size = try SizeCalculator.measure(candidates[i].url)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    issues.append(.from(error, at: candidates[i].url))
                }
            }
            candidates.sort { ($0.category, $0.url.path) < ($1.category, $1.url.path) }
            let parts = key.split(separator: ".")
            groups.append(RemainsGroup(id: key, vendor: parts.count > 1 ? String(parts[1]) : key,
                                       vendorInstalled: index.vendorInstalled(key), candidates: candidates))
        }
        groups.sort { $0.totalAllocated > $1.totalAllocated }
        return RemainsReport(groups: groups, issues: issues, date: Date())
    }

    // MARK: - 판단 규칙

    static func assess(_ candidate: inout FileCandidate, ownedByInstalledApp: Bool, vendorInstalled: Bool) {
        if candidate.isSymbolicLink {
            candidate.protection = .symbolicLink
            candidate.confidence = .protected
            return
        }
        if ownedByInstalledApp || vendorInstalled || candidate.category == .groupContainers {
            candidate.confidence = vendorInstalled || candidate.category == .groupContainers ? .shared : .review
        } else if candidate.evidence.contains(.missingExecutable) {
            candidate.confidence = .high
        } else {
            candidate.confidence = .review
        }
        candidate.requiresAdmin = !OwnershipValidator.canMoveWithUserPermission(candidate.url)
    }

    /// 항목 이름에서 Bundle ID 형태를 뽑는다. 역도메인(점 2개 이상) 형태가 아니면 nil.
    /// - group.com.x.y → com.x.y, TEAMID.com.x.y → com.x.y, com.x.y.plist → com.x.y
    /// - ByHost: com.x.y.<UUID>.plist → com.x.y
    static func inferredID(_ name: String, category: FileCategory) -> String? {
        let base = strippedName(name)
        var parts = base.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        // 팀 ID 접두사 (영문 대문자·숫자 10자) — TEAMID.group.com.x 형태도 있어 group. 보다 먼저 뗀다
        if let first = parts.first, first.count == 10, name.prefix(10).allSatisfy({ $0.isUppercase || $0.isNumber }),
           parts.count >= 3 {
            parts.removeFirst()
        }
        if let first = parts.first, ["group", "groups", "systemgroup"].contains(first) {
            parts.removeFirst()
        }
        // ByHost UUID 꼬리
        if let last = parts.last, last.count == 36, last.filter({ $0 == "-" }).count == 4 { parts.removeLast() }
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        guard parts.allSatisfy({ $0.unicodeScalars.allSatisfy(allowed.contains) }) else { return nil }
        // 첫 요소는 도메인 최상위 형태여야 함 (com, org, net, io, de 등 2~6자 영문)
        guard let tld = parts.first, (2...6).contains(tld.count), tld.allSatisfy(\.isLetter) else { return nil }
        return parts.joined(separator: ".")
    }

    /// 묶음 키: 앞 세 요소 (com.vendor.product)
    static func groupKey(_ id: String) -> String {
        id.split(separator: ".").prefix(3).joined(separator: ".")
    }

    /// Apple·macOS 기본 구성요소 (잔여 파일로 보지 않음)
    static func isSystemID(_ id: String) -> Bool {
        let prefixes = ["com.apple.", "org.cups.", "com.openssh.", "org.openbsd.", "org.postfix.", "com.vix.",
                        "org.ntp.", "org.isc.", "org.apache.", "com.oracle.java.",
                        "is.workflow.",   // 단축어 (Apple)
                        "regid."]         // 소프트웨어 식별 태그 (예: regid.1986-12.com.apple)
        return prefixes.contains { id.hasPrefix($0) } || id == "com.apple"
    }

    enum LaunchProgramState { case exists, missing, unknown }

    /// 실행 항목 plist가 가리키는 실행 파일 상태. 권한 문제로 확인할 수 없으면 unknown (없다고 단정하지 않음).
    static func launchProgramState(_ plistURL: URL) -> LaunchProgramState {
        guard plistURL.pathExtension.lowercased() == "plist",
              let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first,
              program.hasPrefix("/") else {
            return .unknown
        }
        // BundleProgram 등 상대 경로·시스템 경로는 판단하지 않음
        if program.hasPrefix("/System/") || program.hasPrefix("/usr/") || program.hasPrefix("/bin/") || program.hasPrefix("/sbin/") {
            return .exists
        }
        var info = stat()
        if lstat(program, &info) == 0 { return .exists }
        return errno == ENOENT || errno == ENOTDIR ? .missing : .unknown
    }
}

/// 설치·실행·등록된 앱의 Bundle ID 색인 (앱 안의 도우미·확장 번들 포함)
struct KnownIDIndex: Sendable {
    let ids: Set<String>
    let vendors: Set<String>
    let isRegistered: @Sendable (String) -> Bool

    init(apps: [AppRecord], extra: Set<String>, isRegistered: @escaping @Sendable (String) -> Bool) {
        var ids = Set(extra.map { $0.lowercased() })
        var vendors: Set<String> = []
        for app in apps {
            guard let id = app.bundleIdentifier?.lowercased() else { continue }
            ids.insert(id)
            vendors.insert(Self.vendorKey(id))
            ids.formUnion(Self.nestedBundleIDs(in: app.url))
        }
        self.ids = ids
        self.vendors = vendors
        self.isRegistered = isRegistered
    }

    /// 이름(id)이 알려진 ID와 같거나, 한쪽이 다른 쪽의 "." 경계 접두사이면 소유된 것으로 본다.
    /// 마지막으로 LaunchServices에 id 또는 그 상위(앞 세 요소 이상) ID로 등록된 앱이 있는지 확인한다.
    func owns(_ id: String) -> Bool {
        if ids.contains(id) { return true }
        if ids.contains(where: { id.hasPrefix($0 + ".") || $0.hasPrefix(id + ".") }) { return true }
        var parts = id.split(separator: ".").map(String.init)
        while parts.count >= 3 {
            if isRegistered(parts.joined(separator: ".")) { return true }
            parts.removeLast()
        }
        return false
    }

    func vendorInstalled(_ id: String) -> Bool {
        vendors.contains(Self.vendorKey(id))
    }

    static func vendorKey(_ id: String) -> String {
        id.split(separator: ".").prefix(2).joined(separator: ".")
    }

    /// 앱 번들 안의 도우미·확장·로그인 항목 Bundle ID
    static func nestedBundleIDs(in appURL: URL) -> Set<String> {
        let contents = appURL.appending(path: "Contents", directoryHint: .isDirectory)
        let folders = ["PlugIns", "Library/LoginItems", "Library/LaunchServices", "Library/SystemExtensions",
                       "Helpers", "XPCServices", "MacOS", "Frameworks"]
        var result: Set<String> = []
        let fm = FileManager.default
        for folder in folders {
            let directory = contents.appending(path: folder, directoryHint: .isDirectory)
            guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { continue }
            for entry in entries where ["app", "appex", "xpc", "systemextension", "framework"].contains(entry.pathExtension.lowercased()) {
                let plistURL = entry.pathExtension.lowercased() == "framework"
                    ? entry.appending(path: "Resources/Info.plist")
                    : entry.appending(path: "Contents/Info.plist")
                if let dict = NSDictionary(contentsOf: plistURL), let id = dict["CFBundleIdentifier"] as? String {
                    result.insert(id.lowercased())
                }
                // Frameworks 안의 도우미 앱 (예: Electron Helper)은 한 단계만 더 본다
                if entry.pathExtension.lowercased() == "framework" {
                    let helpers = entry.appending(path: "Versions/Current/Helpers", directoryHint: .isDirectory)
                    for helper in (try? fm.contentsOfDirectory(at: helpers, includingPropertiesForKeys: nil)) ?? []
                    where helper.pathExtension.lowercased() == "app" {
                        if let dict = NSDictionary(contentsOf: helper.appending(path: "Contents/Info.plist")),
                           let id = dict["CFBundleIdentifier"] as? String {
                            result.insert(id.lowercased())
                        }
                    }
                }
            }
        }
        return result
    }
}
