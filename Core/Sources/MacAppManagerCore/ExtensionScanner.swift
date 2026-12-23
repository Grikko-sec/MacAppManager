import Foundation

/// 확장 프로그램 종류
public enum ExtensionKind: String, Sendable, CaseIterable, Identifiable {
    case installers       // 설치 파일 (.dmg/.pkg) — 다운로드·데스크탑
    case browser          // 웹 브라우저 확장 (Chrome·Edge·Brave·Firefox)
    case appExtensions    // 앱 확장 (위젯·공유·Finder·Safari 등, pluginkit)
    case screenSavers
    case prefPanes
    case internetPlugins
    case quickLook
    case spotlight
    case audioPlugins
    case inputMethods
    case services
    case systemExtensions // 시스템 확장 (네트워크·드라이버 등, systemextensionsctl) — 조회 전용
    case kernelExtensions // 커널 확장 (/Library/Extensions) — 조회 전용

    public var id: Self { self }

    /// 파일을 휴지통으로 옮겨 제거할 수 있는 종류.
    /// 앱 확장은 앱의 일부라 켜기/끄기만, 시스템·커널 확장은 macOS가 관리하므로 조회만 한다.
    public var isRemovable: Bool { ![.appExtensions, .systemExtensions, .kernelExtensions].contains(self) }

    /// pluginkit으로 켜고 끌 수 있는 종류
    public var isToggleable: Bool { self == .appExtensions }
}

public struct ExtensionItem: Identifiable, Sendable {
    public let kind: ExtensionKind
    public let name: String
    public let url: URL
    public let identifier: String?
    public let version: String?
    /// 소속 (브라우저 이름·부모 앱 이름)
    public let owner: String?
    public let ownerURL: URL?
    /// 앱 확장 사용 여부 (true 켜짐, false 꺼짐, nil 기본값)
    public let election: Bool?
    public let modified: Date?
    public internal(set) var size: ByteSize?
    public internal(set) var requiresAdmin = false
    /// 시스템 확장 상태 (예: activated enabled)
    public internal(set) var status: String? = nil

    public var id: String { url.path + "#" + (identifier ?? "") }

    /// 삭제 계획용 후보
    public var removalCandidate: FileCandidate? {
        guard kind.isRemovable else { return nil }
        var candidate = FileCandidate(url: url, category: .other, evidence: [], scope: requiresAdmin ? .system : .user,
                                      isSymbolicLink: false, size: size)
        candidate.confidence = .review
        candidate.requiresAdmin = requiresAdmin
        return candidate
    }
}

public struct ExtensionReport: Sendable {
    public let items: [ExtensionItem]
    /// 삭제 계획에서 허용할 상위 폴더
    public let allowedParents: [URL]

    public func items(of kind: ExtensionKind) -> [ExtensionItem] { items.filter { $0.kind == kind } }
}

/// 확장 프로그램·플러그인·설치 파일 탐색. 읽기 전용.
public struct ExtensionScanner: Sendable {
    public let roots: ScanRoots
    public let home: URL

    public init(roots: ScanRoots, home: URL) {
        self.roots = roots
        self.home = home
    }

    /// - Parameter pluginkitOutput: `pluginkit -mAvvv` 출력 (nil이면 앱 확장은 건너뜀)
    /// - Parameter systemExtensionsOutput: `systemextensionsctl list` 출력 (nil이면 시스템 확장은 건너뜀)
    @concurrent
    public func scan(pluginkitOutput: String?, systemExtensionsOutput: String? = nil) async -> ExtensionReport {
        var items: [ExtensionItem] = []
        var parents: Set<URL> = []
        let fm = FileManager.default
        let user = roots.userLibrary
        let local = roots.localLibrary

        func entries(_ directory: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
                                         options: [.skipsHiddenFiles])) ?? []
        }
        func modified(_ url: URL) -> Date? {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        func isLink(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
        }

        // 폴더형 플러그인
        let folders: [(ExtensionKind, String, [String])] = [
            (.screenSavers, "Screen Savers", ["saver", "qtz"]),
            (.prefPanes, "PreferencePanes", ["prefpane"]),
            (.internetPlugins, "Internet Plug-Ins", ["plugin", "webplugin"]),
            (.quickLook, "QuickLook", ["qlgenerator"]),
            (.spotlight, "Spotlight", ["mdimporter"]),
            (.audioPlugins, "Audio/Plug-Ins/Components", ["component"]),
            (.audioPlugins, "Audio/Plug-Ins/VST", ["vst"]),
            (.audioPlugins, "Audio/Plug-Ins/VST3", ["vst3"]),
            (.audioPlugins, "Audio/Plug-Ins/HAL", ["driver", "plugin"]),
            (.inputMethods, "Input Methods", ["app", "bundle", "inputmethod"]),
            (.services, "Services", ["workflow", "service"]),
        ]
        for (kind, path, extensions) in folders {
            for base in [user, local] {
                let directory = base.appending(path: path, directoryHint: .isDirectory)
                for url in entries(directory) where extensions.contains(url.pathExtension.lowercased()) && !isLink(url) {
                    let info = NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist"))
                    let id = info?["CFBundleIdentifier"] as? String
                    if id?.lowercased().hasPrefix("com.apple.") == true { continue }
                    items.append(ExtensionItem(kind: kind, name: url.deletingPathExtension().lastPathComponent, url: url,
                                               identifier: id, version: info?["CFBundleShortVersionString"] as? String,
                                               owner: base == local ? "모든 사용자" : nil, ownerURL: nil, election: nil,
                                               modified: modified(url)))
                    parents.insert(directory)
                }
            }
        }

        // 설치 파일
        for folder in ["Downloads", "Desktop"] {
            let directory = home.appending(path: folder, directoryHint: .isDirectory)
            for url in entries(directory) where ["dmg", "pkg", "mpkg", "xip"].contains(url.pathExtension.lowercased()) && !isLink(url) {
                items.append(ExtensionItem(kind: .installers, name: url.lastPathComponent, url: url, identifier: nil,
                                           version: nil, owner: folder == "Downloads" ? "다운로드" : "데스크탑", ownerURL: nil,
                                           election: nil, modified: modified(url)))
                parents.insert(directory)
            }
        }

        // 브라우저 확장
        let support = user.appending(path: "Application Support", directoryHint: .isDirectory)
        let chromium: [(String, String)] = [("Google Chrome", "Google/Chrome"), ("Microsoft Edge", "Microsoft Edge"),
                                            ("Brave", "BraveSoftware/Brave-Browser"), ("Vivaldi", "Vivaldi"),
                                            ("Arc", "Arc/User Data")]
        for (browser, path) in chromium {
            let root = support.appending(path: path, directoryHint: .isDirectory)
            for profile in entries(root) where profile.lastPathComponent == "Default" || profile.lastPathComponent.hasPrefix("Profile ") {
                let extensionsDir = profile.appending(path: "Extensions", directoryHint: .isDirectory)
                for ext in entries(extensionsDir) where !isLink(ext) {
                    guard let (name, version) = Self.chromiumExtensionInfo(ext) else { continue }
                    let profileName = profile.lastPathComponent == "Default" ? "" : " (\(profile.lastPathComponent))"
                    items.append(ExtensionItem(kind: .browser, name: name, url: ext, identifier: ext.lastPathComponent,
                                               version: version, owner: browser + profileName, ownerURL: nil,
                                               election: nil, modified: modified(ext)))
                    parents.insert(extensionsDir)
                }
            }
        }
        let firefox = support.appending(path: "Firefox/Profiles", directoryHint: .isDirectory)
        for profile in entries(firefox) {
            let extensionsDir = profile.appending(path: "extensions", directoryHint: .isDirectory)
            for ext in entries(extensionsDir) where ext.pathExtension.lowercased() == "xpi" && !isLink(ext) {
                items.append(ExtensionItem(kind: .browser, name: ext.deletingPathExtension().lastPathComponent, url: ext,
                                           identifier: ext.deletingPathExtension().lastPathComponent, version: nil,
                                           owner: "Firefox", ownerURL: nil, election: nil, modified: modified(ext)))
                parents.insert(extensionsDir)
            }
        }

        // 앱 확장 (Apple·시스템 제외)
        if let pluginkitOutput {
            for record in Self.parsePluginkit(pluginkitOutput) {
                guard !record.identifier.lowercased().hasPrefix("com.apple."),
                      !record.path.hasPrefix("/System/"), !record.path.hasPrefix("/Library/Apple/") else { continue }
                let url = URL(filePath: record.path)
                items.append(ExtensionItem(kind: .appExtensions, name: record.displayName ?? url.deletingPathExtension().lastPathComponent,
                                           url: url, identifier: record.identifier, version: record.version,
                                           owner: record.parentName, ownerURL: record.parentPath.map { URL(filePath: $0) },
                                           election: record.election, modified: nil))
            }
        }

        // 시스템 확장 — 앱 번들 안(Contents/Library/SystemExtensions)에서 소속 앱을 찾는다
        if let systemExtensionsOutput {
            var embedded: [String: (app: URL, ext: URL)] = [:]
            for directory in roots.applicationDirectories {
                for app in entries(directory) where app.pathExtension == "app" {
                    let folder = app.appending(path: "Contents/Library/SystemExtensions", directoryHint: .isDirectory)
                    for ext in entries(folder) where ["systemextension", "dext"].contains(ext.pathExtension) {
                        embedded[ext.deletingPathExtension().lastPathComponent] = (app, ext)
                    }
                }
            }
            for record in Self.parseSystemExtensions(systemExtensionsOutput) where !record.identifier.lowercased().hasPrefix("com.apple.") {
                let owner = embedded[record.identifier]
                items.append(ExtensionItem(kind: .systemExtensions, name: record.name, url: owner?.ext ?? URL(filePath: "/Library/SystemExtensions"),
                                           identifier: record.identifier, version: record.version,
                                           owner: owner?.app.deletingPathExtension().lastPathComponent ?? record.category,
                                           ownerURL: owner?.app, election: nil, modified: nil, status: record.state))
            }
        }

        // 커널 확장
        let kextDirectory = local.appending(path: "Extensions", directoryHint: .isDirectory)
        for url in entries(kextDirectory) where url.pathExtension.lowercased() == "kext" && !isLink(url) {
            let info = NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist"))
            let id = info?["CFBundleIdentifier"] as? String
            if id?.lowercased().hasPrefix("com.apple.") == true { continue }
            items.append(ExtensionItem(kind: .kernelExtensions, name: url.deletingPathExtension().lastPathComponent, url: url,
                                       identifier: id, version: info?["CFBundleShortVersionString"] as? String ?? info?["CFBundleVersion"] as? String,
                                       owner: "모든 사용자", ownerURL: nil, election: nil, modified: modified(url)))
        }

        // 용량·권한
        for index in items.indices where items[index].kind.isRemovable {
            items[index].size = try? SizeCalculator.measure(items[index].url)
            items[index].requiresAdmin = !OwnershipValidator.canMoveWithUserPermission(items[index].url)
        }
        items.sort { ($0.kind.rawValue, $0.name.lowercased()) < ($1.kind.rawValue, $1.name.lowercased()) }
        return ExtensionReport(items: items, allowedParents: Array(parents))
    }

    // MARK: - 해석

    /// Chromium 확장 폴더 (<id>/<버전>/manifest.json) → (이름, 버전). 이름이 __MSG_x__ 이면 기본 언어 메시지에서 찾는다.
    static func chromiumExtensionInfo(_ extensionDir: URL) -> (String, String)? {
        let versions = ((try? FileManager.default.contentsOfDirectory(at: extensionDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appending(path: "manifest.json").path) }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        guard let latest = versions.last,
              let data = try? Data(contentsOf: latest.appending(path: "manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var name = manifest["name"] as? String else { return nil }
        if name.hasPrefix("__MSG_"), name.hasSuffix("__") {
            let key = String(name.dropFirst(6).dropLast(2))
            let locale = manifest["default_locale"] as? String ?? "en"
            if let messagesData = try? Data(contentsOf: latest.appending(path: "_locales/\(locale)/messages.json")),
               let messages = try? JSONSerialization.jsonObject(with: messagesData) as? [String: Any],
               let entry = (messages[key] ?? messages.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value) as? [String: Any],
               let message = entry["message"] as? String {
                name = message
            } else {
                name = extensionDir.lastPathComponent
            }
        }
        return (name, manifest["version"] as? String ?? latest.lastPathComponent)
    }

    struct PluginkitRecord: Equatable {
        var identifier: String
        var version: String?
        var election: Bool?
        var path = ""
        var displayName: String?
        var parentName: String?
        var parentPath: String?
    }

    /// `pluginkit -mAvvv` 출력: 머리줄 `[+-= ]    id(version)` 다음에 `Key = Value` 줄들
    static func parsePluginkit(_ output: String) -> [PluginkitRecord] {
        var records: [PluginkitRecord] = []
        var current: PluginkitRecord?
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            // 속성 줄은 탭으로 시작한다
            if line.hasPrefix("\t"), let equals = line.range(of: " = ") {
                let key = line[..<equals.lowerBound].trimmingCharacters(in: .whitespaces)
                let value = String(line[equals.upperBound...]).trimmingCharacters(in: .whitespaces)
                switch key {
                case "Path": current?.path = value
                case "Display Name": current?.displayName = value
                case "Parent Name": current?.parentName = value
                case "Parent Bundle": current?.parentPath = value
                default: break
                }
                continue
            }
            // 머리줄
            if let record = current, !record.path.isEmpty { records.append(record) }
            let marker = line.first
            let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
            guard let open = body.firstIndex(of: "("), body.hasSuffix(")") else { current = nil; continue }
            let identifier = String(body[..<open])
            let version = String(body[body.index(after: open)..<body.index(before: body.endIndex)])
            current = PluginkitRecord(identifier: identifier, version: version == "(null)" || version.isEmpty ? nil : version,
                                      election: marker == "+" ? true : marker == "-" ? false : nil)
        }
        if let record = current, !record.path.isEmpty { records.append(record) }
        return records
    }

    struct SystemExtensionRecord: Equatable {
        var category: String
        var teamID: String
        var identifier: String
        var version: String?
        var name: String
        var state: String
    }

    /// `systemextensionsctl list` 출력 해석. 열: enabled active teamID bundleID (version) name [state]
    static func parseSystemExtensions(_ output: String) -> [SystemExtensionRecord] {
        var records: [SystemExtensionRecord] = []
        var category = ""
        for line in output.split(separator: "\n") {
            if line.hasPrefix("--- ") {
                // --- com.apple.system_extension.network_extension (...)
                let id = line.dropFirst(4).split(separator: " ").first.map(String.init) ?? ""
                category = switch id {
                case "com.apple.system_extension.network_extension": "네트워크 확장"
                case "com.apple.system_extension.driver_extension": "드라이버 확장"
                case "com.apple.system_extension.endpoint_security": "보안 확장"
                default: "시스템 확장"
                }
                continue
            }
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map { String($0) }
            guard columns.count >= 6, columns[0] != "enabled" else { continue }
            let idAndVersion = columns[3]
            guard let open = idAndVersion.firstIndex(of: "("), idAndVersion.hasSuffix(")") else { continue }
            let identifier = idAndVersion[..<open].trimmingCharacters(in: .whitespaces)
            let version = idAndVersion[idAndVersion.index(after: open)..<idAndVersion.index(before: idAndVersion.endIndex)]
                .split(separator: "/").first.map(String.init)
            let state = columns[5...].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            records.append(SystemExtensionRecord(category: category, teamID: columns[2], identifier: identifier,
                                                 version: version, name: columns[4], state: state))
        }
        return records
    }

    public static func systemExtensionsOutput() -> String? {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/systemextensionsctl")
        process.arguments = ["list"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// 앱 확장 사용 켜기/끄기 (`pluginkit -e use|ignore -i id`)
    public static func setExtension(_ identifier: String, enabled: Bool) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/pluginkit")
        process.arguments = ["-e", enabled ? "use" : "ignore", "-i", identifier]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    public static func pluginkitOutput() -> String? {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/pluginkit")
        process.arguments = ["-mAvvv"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
