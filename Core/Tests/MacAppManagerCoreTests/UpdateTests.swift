import Foundation
import Testing
@testable import MacAppManagerCore

struct UpdateTests {
    @Test(arguments: [("1.10", "1.9", true), ("2.0", "2", false), ("2.0.1", "2", true), ("26.003.22182", "26.003.22110", true),
                      ("1.0", "1.0.1", false), ("7.40", "7.39", true)])
    func versionComparison(_ a: String, _ b: String, _ newer: Bool) {
        #expect(UpdateChecker.isNewer(a, than: b) == newer)
    }

    @Test func parsesAppcast() {
        let xml = """
        <?xml version="1.0"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel>
        <item><title>1.2</title><sparkle:version>120</sparkle:version><sparkle:shortVersionString>1.2</sparkle:shortVersionString>
          <sparkle:releaseNotesLink>https://example.com/notes</sparkle:releaseNotesLink>
          <enclosure url="https://example.com/App-1.2.zip" length="1"/></item>
        <item><title>1.10</title><enclosure url="https://example.com/App-1.10.zip" sparkle:version="1100" sparkle:shortVersionString="1.10"/></item>
        </channel></rss>
        """
        let items = AppcastParser.parse(Data(xml.utf8))
        #expect(items.count == 2)
        #expect(items[0] == AppcastItem(shortVersion: "1.2", version: "120", downloadURL: URL(string: "https://example.com/App-1.2.zip"),
                                        releaseNotesURL: URL(string: "https://example.com/notes")))
        #expect(items[1].shortVersion == "1.10" && items[1].version == "1100")
    }

    @Test func checksFeedAndStoreWithFakeNetwork() async throws {
        let f = try Fixture()
        // Sparkle 앱
        let sparkleApp = try f.makeApp("Sparkly", bundleID: "com.example.sparkly", version: "1.2")
        let infoURL = sparkleApp.appending(path: "Contents/Info.plist")
        var info = try #require(NSDictionary(contentsOf: infoURL) as? [String: Any])
        info["SUFeedURL"] = "https://example.com/appcast.xml"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: infoURL)
        // 피드 없는 앱
        try f.makeApp("Plain", bundleID: "com.example.plain")

        let apps = AppInventoryService(roots: f.roots).loadApps().apps
        let appcast = #"<rss xmlns:sparkle="x"><channel><item><enclosure url="https://example.com/a.zip" sparkle:shortVersionString="1.10" sparkle:version="1100"/></item></channel></rss>"#
        let checker = UpdateChecker(country: "kr") { url in
            #expect(url.host() == "example.com")
            return Data(appcast.utf8)
        }
        let report = await checker.check(apps)
        #expect(report.checkedCount == 1 && report.unsupportedCount == 1)
        let update = try #require(report.updates.first)
        #expect(update.source == .developer && update.installedVersion == "1.2" && update.latestVersion == "1.10")
        #expect(update.downloadURL == URL(string: "https://example.com/a.zip"))
    }

    @Test func parsesStoreLookup() {
        let json = #"{"resultCount":1,"results":[{"version":"7.40","trackId":123,"trackViewUrl":"https://apps.apple.com/app/id123"}]}"#
        let info = UpdateChecker.parseLookup(Data(json.utf8))
        #expect(info?.version == "7.40" && info?.trackID == 123)
        #expect(UpdateChecker.parseLookup(Data(#"{"resultCount":0,"results":[]}"#.utf8)) == nil)
    }

    /// 피드가 조작돼도 https 외의 주소(file:, 앱 스킴)는 열지 않는다
    @Test func onlyHTTPSLinksFromFeed() {
        let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><sparkle:releaseNotesLink>file:///Applications/Calculator.app</sparkle:releaseNotesLink>
        <enclosure url="file:///tmp/evil.command" sparkle:shortVersionString="9.0" sparkle:version="900"/></item>
        <item><sparkle:releaseNotesLink>https://example.com/notes</sparkle:releaseNotesLink>
        <enclosure url="http://example.com/app.zip" sparkle:shortVersionString="9.1" sparkle:version="910"/></item>
        </channel></rss>
        """
        let items = AppcastParser.parse(Data(xml.utf8))
        #expect(items.count == 2)
        #expect(items[0].downloadURL == nil && items[0].releaseNotesURL == nil)
        #expect(items[1].downloadURL == nil)   // http도 거부
        #expect(items[1].releaseNotesURL?.absoluteString == "https://example.com/notes")
        #expect(UpdateChecker.webURL("javascript:alert(1)") == nil)
        #expect(UpdateChecker.webURL("macappstore://apps.apple.com/app/id1") == nil)
    }

    /// 베타 채널과 이 macOS에서 설치할 수 없는 버전은 업데이트로 보지 않는다
    @Test func ignoresBetaChannelAndUnsupportedOS() async throws {
        let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><sparkle:channel>beta</sparkle:channel><sparkle:shortVersionString>3.1.0</sparkle:shortVersionString><sparkle:version>310</sparkle:version></item>
        <item><sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion><sparkle:shortVersionString>4.0</sparkle:shortVersionString><sparkle:version>400</sparkle:version></item>
        <item><sparkle:channel>stable</sparkle:channel><sparkle:shortVersionString>3.0.3</sparkle:shortVersionString><sparkle:version>303</sparkle:version>
        <enclosure url="https://example.com/a.dmg"/></item>
        <item><sparkle:shortVersionString>3.0.2</sparkle:shortVersionString><sparkle:version>302</sparkle:version></item>
        </channel></rss>
        """
        let items = AppcastParser.parse(Data(xml.utf8))
        #expect(items.count == 4)
        #expect(items.filter(\.isInstallable).map(\.shortVersion) == ["3.0.3", "3.0.2"])

        let f = try Fixture()
        let bundle = try f.makeApp("Obs", bundleID: "com.obs", version: "3.0.0")
        let info = bundle.appending(path: "Contents/Info.plist")
        var dict = try #require(NSDictionary(contentsOf: info) as? [String: Any])
        dict["SUFeedURL"] = "https://example.com/appcast.xml"
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: info)
        let app = try #require(AppInventoryService(roots: f.roots).loadApps().apps.first)
        let report = await UpdateChecker(fetch: { _ in Data(xml.utf8) }).check([app])
        #expect(report.updates.first?.latestVersion == "3.0.3")
    }
}
