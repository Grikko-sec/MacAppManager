import Foundation

/// Homebrew cask로 설치된 앱. 앱만 휴지통으로 옮기면 brew 목록에는 계속 설치된 것으로 남는다.
public struct HomebrewCask: Hashable, Sendable {
    public let token: String
    /// cask가 설치한 앱 이름 (예: iTerm.app)
    public let apps: [String]
}

public enum Homebrew {
    public static let caskrooms = [URL(filePath: "/opt/homebrew/Caskroom"), URL(filePath: "/usr/local/Caskroom")]

    /// 설치된 cask 목록. Caskroom의 설치 기록(INSTALL_RECEIPT.json)만 읽는다.
    public static func casks(caskrooms: [URL] = caskrooms) -> [HomebrewCask] {
        let fm = FileManager.default
        return caskrooms.flatMap { room -> [HomebrewCask] in
            let tokens = (try? fm.contentsOfDirectory(atPath: room.path)) ?? []
            return tokens.filter { !$0.hasPrefix(".") }.compactMap { token in
                let receipt = room.appending(path: token).appending(path: ".metadata/INSTALL_RECEIPT.json")
                guard let data = fm.contents(atPath: receipt.path),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let artifacts = json["uninstall_artifacts"] as? [[String: Any]] else { return nil }
                let apps = artifacts.compactMap { $0["app"] as? [Any] }.flatMap { $0 }.compactMap { $0 as? String }
                return HomebrewCask(token: token, apps: apps.map { URL(filePath: $0).lastPathComponent })
            }
        }
    }

    /// 앱을 설치한 cask. brew 기본 설치 위치(/Applications, ~/Applications)의 앱만 맞춘다.
    public static func cask(for app: URL, in casks: [HomebrewCask], applicationDirectories: [URL]) -> HomebrewCask? {
        let parent = realPath(app.deletingLastPathComponent())
        guard applicationDirectories.contains(where: { realPath($0) == parent }) else { return nil }
        return casks.first { $0.apps.contains(app.lastPathComponent) }
    }
}
