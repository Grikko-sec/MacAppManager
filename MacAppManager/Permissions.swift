import AppKit

enum Permissions {
    /// 전체 디스크 접근 권한이 있어야 읽을 수 있는 위치를 실제로 열어 본다. 확인창을 띄우지 않는다.
    /// - 시스템 TCC 데이터베이스는 항상 존재한다. (사용자 TCC.db는 macOS 버전에 따라 없을 수 있어 단독으로 쓰지 않는다)
    /// - 권한이 없을 때 이 접근 시도가 거부로 기록되면서 macOS가 이 앱을 목록에 (꺼진 상태로) 자동 추가한다.
    /// - 권한을 켠 뒤에는 앱을 다시 열어야 적용된다.
    static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let files = [
            URL(filePath: "/Library/Application Support/com.apple.TCC/TCC.db"),
            home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db"),
            home.appending(path: "Library/Safari/Bookmarks.plist"),
            home.appending(path: "Library/Messages/chat.db"),
        ]
        for file in files {
            if let handle = try? FileHandle(forReadingFrom: file) {
                try? handle.close()
                return true
            }
        }
        return false
    }

    static func openAppManagementSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 보호된 파일 접근을 시도해 목록에 자동 등록한 뒤 설정 화면을 연다. 사용자는 스위치만 켜면 된다.
    static func requestFullDiskAccess() {
        _ = hasFullDiskAccess()
        openFullDiskAccessSettings()
    }

    /// 목록에 보이지 않을 때의 대안: Finder에서 이 앱을 보여줘 목록에 끌어다 놓게 한다
    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// 빌드 폴더·임시 폴더에서 실행 중이면 권한이 유지되지 않는다 (빌드마다 서명이 바뀌고 경로가 사라질 수 있음)
    static var isRunningFromBuildFolder: Bool {
        let path = Bundle.main.bundleURL.path
        return path.contains("/DerivedData/") || path.hasPrefix("/private/tmp/") || path.hasPrefix("/tmp/")
            || path.contains("/Build/Products/")
    }

    /// DMG 안에서 바로 실행했거나, 옮기지 않은 다운로드 앱이라 macOS가 임시 위치(App Translocation)에서 실행 중이면
    /// 권한을 줘도 다음 실행 때 유지되지 않는다. 응용 프로그램 폴더로 옮겨야 한다.
    static var isRunningFromTemporaryLocation: Bool {
        let path = Bundle.main.bundleURL.path
        return path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    /// 전체 디스크 접근은 다시 실행해야 적용된다: 새로 실행한 뒤 지금 것을 종료한다
    static func relaunch() {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/open")
        process.arguments = ["-n", Bundle.main.bundleURL.path]
        guard (try? process.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    static func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
