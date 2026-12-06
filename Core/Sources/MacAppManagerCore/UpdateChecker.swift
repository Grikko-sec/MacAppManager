import Foundation

/// 새 버전 정보
public struct AppUpdate: Identifiable, Sendable {
    public enum Source: String, Sendable {
        case appStore     // Mac App Store
        case developer    // 개발자 사이트 (Sparkle 업데이트 피드)
    }

    public let app: AppRecord
    public let source: Source
    public let installedVersion: String
    public let latestVersion: String
    /// App Store 페이지 또는 내려받기 주소
    public let downloadURL: URL?
    public let releaseNotesURL: URL?

    public var id: String { app.id }
}

public struct UpdateReport: Sendable {
    public let updates: [AppUpdate]
    /// 확인한 앱 수 (App Store + Sparkle 피드가 있는 앱)
    public let checkedCount: Int
    /// 업데이트 정보를 알 수 없는 앱 수 (자체 업데이터·피드 없음)
    public let unsupportedCount: Int
    public let failures: [String]
    public let date: Date
}

/// App Store 조회와 Sparkle 피드로 새 버전을 확인한다.
/// 사용자가 확인을 누를 때만 실행하며, 보내는 정보는 Bundle ID(App Store 조회)와 피드 주소 요청뿐이다.
public struct UpdateChecker: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    let fetch: Fetch
    let country: String

    public init(country: String = Locale.current.region?.identifier.lowercased() ?? "us", fetch: Fetch? = nil) {
        self.country = country
        self.fetch = fetch ?? { url in
            let session = URLSession(configuration: .ephemeral)
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue("MacAppManager", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            return data
        }
    }

    @concurrent
    public func check(_ apps: [AppRecord], progress: (@Sendable (Int, Int) -> Void)? = nil) async -> UpdateReport {
        enum Target { case store(AppRecord), feed(AppRecord, URL) }
        var targets: [Target] = []
        var unsupported = 0
        for app in apps where !app.isProtected && !app.isWebApp {
            if app.isAppStore, app.bundleIdentifier != nil {
                targets.append(.store(app))
            } else if let feed = Self.feedURL(of: app) {
                targets.append(.feed(app, feed))
            } else {
                unsupported += 1
            }
        }

        var updates: [AppUpdate] = []
        var failures: [String] = []
        var done = 0
        let total = targets.count
        await withTaskGroup(of: Result<AppUpdate?, Error>?.self) { group in
            var iterator = targets.makeIterator()
            func addNext() {
                guard let target = iterator.next() else { return }
                group.addTask {
                    do {
                        switch target {
                        case .store(let app): return .success(try await self.checkStore(app))
                        case .feed(let app, let url): return .success(try await self.checkFeed(app, url: url))
                        }
                    } catch {
                        return .failure(error)
                    }
                }
            }
            for _ in 0..<8 { addNext() }   // 동시 요청 8개로 제한
            while let result = await group.next() {
                done += 1
                progress?(done, total)
                switch result {
                case .success(let update?): updates.append(update)
                case .failure(let error): failures.append(error.localizedDescription)
                default: break
                }
                addNext()
            }
        }
        updates.sort { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
        return UpdateReport(updates: updates, checkedCount: total, unsupportedCount: unsupported,
                            failures: failures, date: Date())
    }

    // MARK: - App Store

    func checkStore(_ app: AppRecord) async throws -> AppUpdate? {
        guard let id = app.bundleIdentifier, let installed = app.version,
              var components = URLComponents(string: "https://itunes.apple.com/lookup") else { return nil }
        components.queryItems = [URLQueryItem(name: "bundleId", value: id), URLQueryItem(name: "country", value: country),
                                 URLQueryItem(name: "entity", value: "macSoftware")]
        guard let url = components.url else { return nil }
        guard let info = Self.parseLookup(try await fetch(url)), Self.isNewer(info.version, than: installed) else { return nil }
        let storeURL = info.trackID.flatMap { URL(string: "macappstore://apps.apple.com/app/id\($0)") } ?? info.pageURL
        return AppUpdate(app: app, source: .appStore, installedVersion: installed, latestVersion: info.version,
                         downloadURL: storeURL, releaseNotesURL: info.pageURL)
    }

    static func parseLookup(_ data: Data) -> (version: String, trackID: Int?, pageURL: URL?)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["results"] as? [[String: Any]])?.first,
              let version = first["version"] as? String else { return nil }
        return (version, first["trackId"] as? Int, webURL(first["trackViewUrl"] as? String))
    }

    /// 인터넷에서 받은 주소는 https만 연다 (file:, 다른 앱 스킴 등으로 로컬 파일이나 앱이 실행되는 것을 막는다)
    static func webURL(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host() != nil else { return nil }
        return url
    }

    // MARK: - Sparkle

    static func feedURL(of app: AppRecord) -> URL? {
        guard let info = NSDictionary(contentsOf: app.url.appending(path: "Contents/Info.plist")),
              let string = info["SUFeedURL"] as? String,
              let url = URL(string: string.trimmingCharacters(in: .whitespaces)),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    func checkFeed(_ app: AppRecord, url: URL) async throws -> AppUpdate? {
        let items = AppcastParser.parse(try await fetch(url)).filter(\.isInstallable)
        guard let latest = items.max(by: { Self.compare($0.comparable, $1.comparable) == .orderedAscending }) else { return nil }
        // 짧은 버전이 있으면 짧은 버전끼리, 없으면 빌드 번호끼리 비교
        let isNewer: Bool
        if let short = latest.shortVersion, let installed = app.version {
            isNewer = Self.isNewer(short, than: installed)
                || (Self.compare(short, installed) == .orderedSame && latest.version != nil && app.buildVersion != nil
                    && Self.isNewer(latest.version!, than: app.buildVersion!))
        } else if let build = latest.version, let installed = app.buildVersion {
            isNewer = Self.isNewer(build, than: installed)
        } else {
            isNewer = false
        }
        guard isNewer else { return nil }
        return AppUpdate(app: app, source: .developer, installedVersion: app.version ?? app.buildVersion ?? "?",
                         latestVersion: latest.shortVersion ?? latest.version ?? "?",
                         downloadURL: latest.downloadURL, releaseNotesURL: latest.releaseNotesURL)
    }

    // MARK: - 버전 비교

    /// 숫자 단위로 비교한다 ("1.10" > "1.9", "2.0" == "2")
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] {
            s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        compare(candidate, installed) == .orderedDescending
    }
}

/// Sparkle appcast(RSS) 해석
public struct AppcastItem: Equatable, Sendable {
    public var shortVersion: String?
    public var version: String?
    public var downloadURL: URL?
    public var releaseNotesURL: URL?
    /// 베타 등 별도 채널. 없거나 stable이면 정식 버전
    public var channel: String?
    /// 이 버전이 요구하는 최소 macOS
    public var minimumSystemVersion: String?
    var comparable: String { shortVersion ?? version ?? "0" }

    /// 정식 채널이고 지금 macOS에서 설치할 수 있는 항목만 업데이트로 본다
    var isInstallable: Bool {
        if let channel, channel.lowercased() != "stable" { return false }
        if let minimum = minimumSystemVersion {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let current = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            if UpdateChecker.isNewer(minimum, than: current) { return false }
        }
        return true
    }
}

enum AppcastParser {
    static func parse(_ data: Data) -> [AppcastItem] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [AppcastItem] = []
        private var current: AppcastItem?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            text = ""
            switch name {
            case "item":
                current = AppcastItem()
            case "enclosure":
                if let url = UpdateChecker.webURL(attributes["url"]) { current?.downloadURL = url }
                if let short = attributes["sparkle:shortVersionString"] { current?.shortVersion = short }
                if let version = attributes["sparkle:version"] { current?.version = version }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "sparkle:shortVersionString": if !value.isEmpty { current?.shortVersion = value }
            case "sparkle:version": if !value.isEmpty { current?.version = value }
            case "sparkle:channel": if !value.isEmpty { current?.channel = value }
            case "sparkle:minimumSystemVersion": if !value.isEmpty { current?.minimumSystemVersion = value }
            case "sparkle:releaseNotesLink", "sparkle:fullReleaseNotesLink":
                if current?.releaseNotesURL == nil { current?.releaseNotesURL = UpdateChecker.webURL(value) }
            case "item":
                if let item = current, item.shortVersion != nil || item.version != nil { items.append(item) }
                current = nil
            default:
                break
            }
            text = ""
        }
    }
}
