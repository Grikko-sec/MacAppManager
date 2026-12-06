import Foundation

/// 스캔 기준 경로. 테스트에서는 임시 디렉터리를 주입해 실제 사용자 Library를 건드리지 않는다.
public struct ScanRoots: Sendable {
    /// 사용자가 설치한 앱 위치
    public var applicationDirectories: [URL]
    /// 조회 전용 시스템 앱 위치
    public var systemApplicationDirectories: [URL]
    /// ~/Library
    public var userLibrary: URL
    /// /Library
    public var localLibrary: URL
    /// ~/.Trash — 관리자 권한 항목을 옮길 휴지통
    public var userTrash: URL

    public init(applicationDirectories: [URL], systemApplicationDirectories: [URL],
                userLibrary: URL, localLibrary: URL, userTrash: URL) {
        self.applicationDirectories = applicationDirectories
        self.systemApplicationDirectories = systemApplicationDirectories
        self.userLibrary = userLibrary
        self.localLibrary = localLibrary
        self.userTrash = userTrash
    }

    public static func live(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> ScanRoots {
        ScanRoots(
            applicationDirectories: [
                URL(filePath: "/Applications", directoryHint: .isDirectory),
                home.appending(path: "Applications", directoryHint: .isDirectory),
            ],
            systemApplicationDirectories: [
                URL(filePath: "/System/Applications", directoryHint: .isDirectory),
                // Safari 등은 Cryptex에 있고 /Applications에는 심볼릭 링크만 있다
                URL(filePath: "/System/Cryptexes/App/System/Applications", directoryHint: .isDirectory),
            ],
            userLibrary: home.appending(path: "Library", directoryHint: .isDirectory),
            localLibrary: URL(filePath: "/Library", directoryHint: .isDirectory),
            userTrash: home.appending(path: ".Trash", directoryHint: .isDirectory)
        )
    }
}
