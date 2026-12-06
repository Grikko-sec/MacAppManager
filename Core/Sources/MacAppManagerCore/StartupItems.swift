import Foundation

/// 자동 실행 항목 (LaunchAgent / LaunchDaemon)
public struct StartupItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case userAgent     // ~/Library/LaunchAgents — 로그인한 사용자 권한
        case globalAgent   // /Library/LaunchAgents — 모든 사용자, 사용자 권한
        case daemon        // /Library/LaunchDaemons — root 권한
        case appLoginItem  // 앱 안의 로그인 항목 (Contents/Library/LoginItems) — 시스템 설정에서 관리
    }

    public let plistURL: URL
    public let label: String
    public let kind: Kind
    public let program: String?
    public let runAtLoad: Bool
    public let keepAlive: Bool
    /// launchctl 사용 중지 목록에 있는지 (nil: 확인 불가)
    public var isDisabled: Bool?
    /// 현재 로드되어 있는지 (nil: 확인 불가)
    public var isLoaded: Bool?
    /// 연결된 앱 (실행 파일 경로·AssociatedBundleIdentifiers·Label로 추정)
    public var ownerAppURL: URL?
    public var ownerName: String?
    /// 실행 파일이 사라짐 — 삭제된 앱의 잔여 항목
    public let isProgramMissing: Bool

    public var id: String { plistURL.path }
    public var requiresAdmin: Bool { kind == .globalAgent || kind == .daemon }
    public var isEnabled: Bool { !(isDisabled ?? false) }

    /// launchctl 도메인 대상 (예: gui/501/com.x.agent, system/com.x.daemon)
    public func serviceTarget(uid: uid_t) -> String {
        kind == .daemon ? "system/\(label)" : "gui/\(uid)/\(label)"
    }

    public var domainTarget: String { kind == .daemon ? "system" : "gui/\(getuid())" }

    /// 삭제 계획용 후보 (plist를 휴지통으로). 앱 로그인 항목은 앱의 일부라 삭제 대상이 아니다.
    public var removalCandidate: FileCandidate? {
        guard kind != .appLoginItem else { return nil }
        var candidate = FileCandidate(url: plistURL, category: kind == .daemon ? .launchDaemons : .launchAgents,
                                      evidence: isProgramMissing ? [.missingExecutable] : [],
                                      scope: kind == .userAgent ? .user : .system, isSymbolicLink: false,
                                      size: (try? SizeCalculator.measure(plistURL)) ?? .zero)
        candidate.confidence = isProgramMissing ? .high : .review
        candidate.requiresAdmin = !OwnershipValidator.canMoveWithUserPermission(plistURL)
        return candidate
    }
}

public enum StartupScanner {
    public static func directories(roots: ScanRoots) -> [(URL, StartupItem.Kind)] {
        [(roots.userLibrary.appending(path: "LaunchAgents", directoryHint: .isDirectory), .userAgent),
         (roots.localLibrary.appending(path: "LaunchAgents", directoryHint: .isDirectory), .globalAgent),
         (roots.localLibrary.appending(path: "LaunchDaemons", directoryHint: .isDirectory), .daemon)]
    }

    /// plist를 읽어 항목을 만든다. Apple 항목은 제외한다.
    /// - Parameters:
    ///   - disabled: 도메인별 사용 중지 Label (launchctl print-disabled 결과)
    ///   - loaded: 로드된 Label (사용자 도메인만 확인 가능, nil이면 확인 불가)
    public static func scan(roots: ScanRoots, apps: [AppRecord],
                            disabled: [StartupItem.Kind: Set<String>] = [:],
                            loaded: Set<String>? = nil) -> [StartupItem] {
        var items: [StartupItem] = []
        for (directory, kind) in directories(roots: roots) {
            let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for url in entries where url.pathExtension.lowercased() == "plist" {
                guard var item = parse(url, kind: kind), !item.label.lowercased().hasPrefix("com.apple.") else { continue }
                item.isDisabled = disabled[kind].map { $0.contains(item.label) }
                item.isLoaded = kind == .daemon ? nil : loaded.map { $0.contains(item.label) }
                if let owner = owner(of: item, plistURL: url, apps: apps) {
                    item.ownerAppURL = owner.url
                    item.ownerName = owner.name
                }
                items.append(item)
            }
        }
        // 앱 번들 안의 로그인 항목 (SMAppService/SMLoginItem). 켜짐 여부는 macOS가 공개하지 않아 표시하지 않는다.
        for app in apps where !app.isProtected {
            let folder = app.url.appending(path: "Contents/Library/LoginItems", directoryHint: .isDirectory)
            for helper in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where helper.pathExtension.lowercased() == "app" {
                let id = (NSDictionary(contentsOf: helper.appending(path: "Contents/Info.plist"))?["CFBundleIdentifier"] as? String)
                    ?? helper.deletingPathExtension().lastPathComponent
                items.append(StartupItem(plistURL: helper, label: id, kind: .appLoginItem, program: helper.path,
                                         runAtLoad: false, keepAlive: false, isDisabled: nil, isLoaded: nil,
                                         ownerAppURL: app.url, ownerName: app.name, isProgramMissing: false))
            }
        }
        return items.sorted { ($0.ownerName ?? $0.label).localizedStandardCompare($1.ownerName ?? $1.label) == .orderedAscending }
    }

    static func parse(_ url: URL, kind: StartupItem.Kind) -> StartupItem? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let label = (plist["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
        let keepAlive: Bool = {
            if let value = plist["KeepAlive"] as? Bool { return value }
            return plist["KeepAlive"] is [String: Any]
        }()
        return StartupItem(plistURL: url, label: label, kind: kind, program: program,
                           runAtLoad: plist["RunAtLoad"] as? Bool ?? false, keepAlive: keepAlive,
                           isDisabled: nil, isLoaded: nil, ownerAppURL: nil, ownerName: nil,
                           isProgramMissing: RemainsScanner.launchProgramState(url) == .missing)
    }

    static func owner(of item: StartupItem, plistURL: URL, apps: [AppRecord]) -> AppRecord? {
        for app in apps where !app.isProtected {
            let evidence = FileScanner.evidence(for: plistURL, app: app, rule: .launchPlist)
            if !evidence.isEmpty, evidence != [.appName] { return app }
        }
        return nil
    }

    // MARK: - launchctl 출력 해석

    /// `launchctl print-disabled <domain>` → 사용 중지된 Label
    /// 형식: `"com.example.agent" => disabled` (버전에 따라 `=> true`)
    public static func parseDisabled(_ output: String) -> Set<String> {
        var result: Set<String> = []
        for line in output.split(separator: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            guard value == "disabled" || value == "true" else { continue }
            let label = parts[0].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !label.isEmpty { result.insert(label) }
        }
        return result
    }

    /// `launchctl list` → 로드된 Label (세 번째 열)
    public static func parseList(_ output: String) -> Set<String> {
        var result: Set<String> = []
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: "\t")
            if columns.count >= 3 { result.insert(String(columns[2])) }
        }
        return result
    }
}

// MARK: - launchctl 실행

public enum LaunchctlError: Error, LocalizedError, Equatable {
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: "관리자 승인이 취소되었습니다"
        case .failed(let message): "launchctl 실패: \(message)"
        }
    }
}

/// launchctl 명령만 실행한다. 시스템 도메인은 macOS 관리자 암호 창으로 승인받는다.
public enum Launchctl {
    @discardableResult
    public static func run(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// 여러 launchctl 명령을 관리자 권한으로 한 번에 실행 (인자는 quoted form으로 인용)
    public static func runAsAdmin(_ commands: [[String]]) throws {
        let script = [
            "on run argv",
            "set cmd to \"\"",
            "set current to \"/bin/launchctl\"",
            "repeat with arg in argv",
            "if (arg as text) is \";\" then",
            "set cmd to cmd & current & \"; \"",
            "set current to \"/bin/launchctl\"",
            "else",
            "set current to current & \" \" & quoted form of (arg as text)",
            "end if",
            "end repeat",
            "do shell script cmd with administrator privileges",
            "end run",
        ]
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = script.flatMap { ["-e", $0] } + commands.flatMap { $0 + [";"] }
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if message.contains("-128") { throw LaunchctlError.cancelled }
            throw LaunchctlError.failed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// 사용 켜기/끄기. 끌 때는 지금 실행 중인 것도 멈추고(bootout), 켤 때는 다시 등록(bootstrap)한다.
    /// bootout·bootstrap 실패(이미 내려가 있음 등)는 무시하고, 결과는 사용 중지 목록을 다시 읽어 확인한다.
    public static func setEnabled(_ enabled: Bool, item: StartupItem) throws {
        guard item.kind != .appLoginItem else { throw LaunchctlError.failed("앱 로그인 항목은 시스템 설정에서 관리합니다") }
        let target = item.serviceTarget(uid: getuid())
        let commands: [[String]] = enabled
            ? [["enable", target], ["bootstrap", item.domainTarget, item.plistURL.path]]
            : [["disable", target], ["bootout", target]]
        if item.requiresAdmin {
            do {
                try runAsAdmin(commands)
            } catch LaunchctlError.cancelled {
                throw LaunchctlError.cancelled
            } catch {
                // 두 번째 명령 실패는 무시 — 아래에서 실제 상태로 판단
            }
        } else {
            let result = run(commands[0])
            guard result.status == 0 else { throw LaunchctlError.failed(result.output) }
            run(commands[1])
        }
        let disabledNow = currentState().disabled[item.kind]?.contains(item.label) ?? false
        guard disabledNow == !enabled else { throw LaunchctlError.failed("상태가 바뀌지 않았습니다") }
    }

    /// 삭제 전에 실행 중인 항목을 내린다 (실패는 무시)
    public static func bootout(_ item: StartupItem) {
        if item.requiresAdmin {
            _ = try? runAsAdmin([["bootout", item.serviceTarget(uid: getuid())]])
        } else {
            run(["bootout", item.serviceTarget(uid: getuid())])
        }
    }

    public static func currentState() -> (disabled: [StartupItem.Kind: Set<String>], loaded: Set<String>) {
        let user = StartupScanner.parseDisabled(run(["print-disabled", "gui/\(getuid())"]).output)
        let system = StartupScanner.parseDisabled(run(["print-disabled", "system"]).output)
        let loaded = StartupScanner.parseList(run(["list"]).output)
        return ([.userAgent: user, .globalAgent: user, .daemon: system], loaded)
    }
}
