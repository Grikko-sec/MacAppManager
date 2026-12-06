import Foundation

public struct ScanOptions: Sendable {
    /// false면 Containers / Group Containers 내부 용량을 측정하지 않는다.
    /// 전체 디스크 접근 권한이 없을 때 macOS 14+ 의 "다른 앱 데이터 접근" 확인창이 반복되는 것을 막는다.
    public var measureOtherAppContainers: Bool

    public init(measureOtherAppContainers: Bool = true) {
        self.measureOtherAppContainers = measureOtherAppContainers
    }
}

/// 앱과 관련된 파일 후보를 찾고 신뢰도·보호 여부를 평가한다. 읽기 전용이며 파일을 변경하지 않는다.
public struct FileScanner: Sendable {
    public let roots: ScanRoots

    public init(roots: ScanRoots) {
        self.roots = roots
    }

    enum MatchRule {
        case bundleIDOrName
        case bundleIDOnly
        case groupContainer
        case launchPlist   // Bundle ID 매칭 + plist 내용(실행 파일 경로·연관 Bundle ID) 확인
    }

    struct SearchLocation {
        let directory: URL
        let category: FileCategory
        let scope: FileScope
        let rule: MatchRule
    }

    var locations: [SearchLocation] {
        let user = roots.userLibrary
        let local = roots.localLibrary
        func u(_ path: String, _ category: FileCategory, _ rule: MatchRule) -> SearchLocation {
            SearchLocation(directory: user.appending(path: path, directoryHint: .isDirectory),
                           category: category, scope: .user, rule: rule)
        }
        func s(_ path: String, _ category: FileCategory, _ rule: MatchRule) -> SearchLocation {
            SearchLocation(directory: local.appending(path: path, directoryHint: .isDirectory),
                           category: category, scope: .system, rule: rule)
        }
        return [
            u("Application Support", .applicationSupport, .bundleIDOrName),
            u("Caches", .caches, .bundleIDOrName),
            u("Preferences", .preferences, .bundleIDOnly),
            u("Preferences/ByHost", .preferences, .bundleIDOnly),
            u("Containers", .containers, .bundleIDOnly),
            u("Group Containers", .groupContainers, .groupContainer),
            u("Logs", .logs, .bundleIDOrName),
            u("Cookies", .cookies, .bundleIDOnly),
            u("Saved Application State", .savedState, .bundleIDOnly),
            u("LaunchAgents", .launchAgents, .launchPlist),
            u("HTTPStorages", .httpStorages, .bundleIDOnly),
            u("WebKit", .webKit, .bundleIDOnly),
            u("Application Scripts", .other, .bundleIDOnly),
            s("Application Support", .applicationSupport, .bundleIDOrName),
            s("Caches", .caches, .bundleIDOnly),
            s("Preferences", .preferences, .bundleIDOnly),
            s("Logs", .logs, .bundleIDOrName),
            s("LaunchAgents", .launchAgents, .launchPlist),
            s("LaunchDaemons", .launchDaemons, .launchPlist),
            s("PrivilegedHelperTools", .privilegedHelperTools, .bundleIDOnly),
        ]
    }

    /// 삭제 계획에서 허용하는 상위 폴더 (탐색 위치 + 앱 폴더)
    var allowedParentDirectories: [URL] {
        locations.map(\.directory) + roots.applicationDirectories
    }

    /// - Parameter progress: 현재 탐색 중인 위치를 알린다 (UI 표시용)
    @concurrent
    public func scan(_ app: AppRecord, options: ScanOptions = ScanOptions(),
                     progress: (@Sendable (String) -> Void)? = nil) async throws -> ScanSnapshot {
        var candidates = [FileCandidate(url: app.url, category: .appBundle, evidence: [.appBundle],
                                        scope: app.isSystemApp ? .system : .user, isSymbolicLink: false)]
        var issues: [ScanIssue] = []

        for location in locations {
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
                let evidence = Self.evidence(for: entry, app: app, rule: location.rule)
                guard !evidence.isEmpty else { continue }
                let isLink = (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
                candidates.append(FileCandidate(url: entry, category: location.category, evidence: evidence,
                                                scope: location.scope, isSymbolicLink: isLink == true))
            }
        }

        candidates = Self.removingNested(candidates)

        for index in candidates.indices {
            try Task.checkCancellation()
            OwnershipValidator.assess(&candidates[index], app: app)
            let candidate = candidates[index]
            if candidate.isSymbolicLink {
                candidates[index].size = .zero   // 링크 대상은 추적하지 않음
                continue
            }
            if !options.measureOtherAppContainers,
               candidate.category == .containers || candidate.category == .groupContainers {
                continue
            }
            // 시스템·Apple 앱 데이터는 삭제 대상이 아니고, 측정 시 개인정보 확인창(미디어 보관함 등)을 띄울 수 있어 측정하지 않는다
            if app.isProtected, candidate.category != .appBundle {
                continue
            }
            progress?(candidate.url.path)
            do {
                candidates[index].size = try SizeCalculator.measure(candidate.url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                issues.append(.from(error, at: candidate.url))
            }
        }

        candidates.sort {
            ($0.category, $0.url.path) < ($1.category, $1.url.path)
        }
        return ScanSnapshot(app: app, candidates: candidates, issues: issues, date: Date())
    }

    // MARK: - 매칭 규칙

    static func evidence(for entry: URL, app: AppRecord, rule: MatchRule) -> [MatchEvidence] {
        let lower = entry.lastPathComponent.lowercased()
        let base = strippedName(entry.lastPathComponent)
        var result: [MatchEvidence] = []

        if let id = app.bundleIdentifier?.lowercased(), !id.isEmpty {
            switch rule {
            case .groupContainer:
                // 예: group.com.example.app, TEAMID.com.example.app, group.com.example.app.shared
                if base == id || base.hasSuffix("." + id) || base.contains("." + id + ".") {
                    result.append(.groupContainer)
                    if let team = app.signature.teamIdentifier?.lowercased(), base.hasPrefix(team + ".") {
                        result.append(.teamIdentifier)
                    }
                }
                return result
            case .bundleIDOrName, .bundleIDOnly, .launchPlist:
                if base == id {
                    result.append(.exactBundleID)
                } else if base.hasPrefix(id + ".") {
                    // "com.example.app" 은 "com.example.appx" 와 매칭되지 않도록 점(.)을 경계로 사용
                    result.append(.bundleIDPrefix)
                }
            }
        }

        if rule == .launchPlist, lower.hasSuffix(".plist") {
            result.append(contentsOf: launchPlistEvidence(entry, app: app))
        }

        if result.isEmpty, rule == .bundleIDOrName, app.matchNames.contains(lower) {
            result.append(.appName)
        }
        return result
    }

    /// LaunchAgent/Daemon plist의 실행 파일 경로와 AssociatedBundleIdentifiers로 연결 근거를 찾는다.
    static func launchPlistEvidence(_ plistURL: URL, app: AppRecord) -> [MatchEvidence] {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return []
        }
        var result: [MatchEvidence] = []
        let program = (plist["Program"] as? String)
            ?? (plist["ProgramArguments"] as? [String])?.first
            ?? (plist["BundleProgram"] as? String)
        let bundlePath = app.url.standardizedFileURL.path + "/"
        if let program, program.hasPrefix(bundlePath) {
            result.append(.launchProgramInBundle)
        }
        let associated: [String] = {
            if let list = plist["AssociatedBundleIdentifiers"] as? [String] { return list }
            if let single = plist["AssociatedBundleIdentifiers"] as? String { return [single] }
            return []
        }()
        if let id = app.bundleIdentifier, associated.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) {
            result.append(.associatedBundleID)
        }
        return result
    }

    /// 다른 후보의 하위 경로인 후보는 제거한다 (용량 중복 계산 방지).
    static func removingNested(_ candidates: [FileCandidate]) -> [FileCandidate] {
        var kept: [FileCandidate] = []
        for candidate in candidates.sorted(by: { $0.url.path.count < $1.url.path.count }) {
            let path = candidate.url.standardizedFileURL.path
            let isNested = kept.contains { parent in
                let parentPath = parent.url.standardizedFileURL.path
                return path == parentPath || path.hasPrefix(parentPath + "/")
            }
            if !isNested { kept.append(candidate) }
        }
        return kept
    }
}
