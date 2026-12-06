import Foundation

/// 제조사별 공용 구성요소 규칙. 여러 앱이 공유하므로 기본 보호한다.
public struct VendorRule: Sendable {
    public let name: String
    let bundlePrefix: String
    /// 소문자 접두사. 이 이름으로 시작하는 항목은 공용 구성요소로 보고 보호한다.
    let sharedPrefixes: [String]
    /// 소문자 전체 이름. 제조사 공용 폴더 (예: "adobe")
    let sharedNames: [String]
    public let uninstallHint: String

    public static let all: [VendorRule] = [
        VendorRule(
            name: "Adobe", bundlePrefix: "com.adobe.",
            sharedPrefixes: ["com.adobe.acc", "com.adobe.adobecreativecloud", "com.adobe.creativecloud",
                             "com.adobe.ccxprocess", "com.adobe.ccd", "com.adobe.agsservice", "com.adobe.ags",
                             "com.adobe.arm", "com.adobe.adobeipcbroker", "com.adobe.ipcbroker",
                             "com.adobe.coresync", "com.adobe.oobe", "com.adobe.dunamis", "com.adobe.genuine",
                             "com.adobe.adobegcclient", "com.adobe.adobeinstaller"],
            sharedNames: ["adobe", "adobe creative cloud"],
            uninstallHint: "Adobe 제품은 Creative Cloud 앱의 '제거' 기능 사용을 권장합니다. 공용 구성요소는 보호됩니다."),
        VendorRule(
            name: "Microsoft", bundlePrefix: "com.microsoft.",
            sharedPrefixes: ["com.microsoft.autoupdate", "com.microsoft.office", "com.microsoft.errorreporting",
                             "com.microsoft.shared", "com.microsoft.mau", "ubf8t346g9.ms", "ubf8t346g9.office"],
            sharedNames: ["microsoft", "microsoft autoupdate"],
            uninstallHint: "Microsoft 앱은 AutoUpdate·라이선스 등 공용 구성요소를 공유합니다. 공용 구성요소는 보호됩니다."),
        VendorRule(
            name: "Google", bundlePrefix: "com.google.",
            sharedPrefixes: ["com.google.keystone", "com.google.googleupdater", "com.google.softwareupdate"],
            sharedNames: ["google", "googlesoftwareupdate"],
            uninstallHint: "Google 업데이트 구성요소(Keystone·GoogleUpdater)는 다른 Google 앱과 공유됩니다."),
        VendorRule(
            name: "JetBrains", bundlePrefix: "com.jetbrains.",
            sharedPrefixes: ["com.jetbrains.toolbox"],
            sharedNames: ["jetbrains"],
            uninstallHint: "JetBrains Toolbox로 설치했다면 Toolbox에서 제거하세요."),
    ]

    public static func rule(for app: AppRecord) -> VendorRule? {
        guard let id = app.bundleIdentifier?.lowercased() else { return nil }
        return all.first { id.hasPrefix($0.bundlePrefix) }
    }

    static func isSharedComponent(_ entryName: String) -> Bool {
        let name = strippedName(entryName)
        return all.contains { rule in
            rule.sharedNames.contains(name) || rule.sharedPrefixes.contains { name.hasPrefix($0) }
        }
    }
}

/// 탐지 근거를 결합해 신뢰도와 보호 여부를 결정한다.
public enum OwnershipValidator {
    static func assess(_ candidate: inout FileCandidate, app: AppRecord) {
        let evidence = Set(candidate.evidence)
        let base: Confidence
        if candidate.category == .groupContainers || evidence.contains(.groupContainer) {
            base = .shared
        } else if evidence.contains(.appBundle) || evidence.contains(.exactBundleID) {
            base = .confirmed
        } else if !evidence.isDisjoint(with: [.bundleIDPrefix, .launchProgramInBundle, .associatedBundleID]) {
            base = .high
        } else {
            base = .review
        }

        let protection: ProtectionReason?
        if app.isProtected {
            protection = .appleSystem
        } else if candidate.isSymbolicLink {
            protection = .symbolicLink
        } else if VendorRule.isSharedComponent(candidate.url.lastPathComponent)
                    || (candidate.category == .appBundle && VendorRule.isSharedComponent(app.bundleIdentifier ?? "")) {
            protection = .vendorShared
        } else {
            protection = nil
        }

        candidate.protection = protection
        candidate.confidence = protection == nil ? base : .protected
        candidate.requiresAdmin = protection == nil && !canMoveWithUserPermission(candidate.url)
    }

    /// 항목을 다른 폴더로 옮기려면 상위 폴더 쓰기 권한이 필요하고, 폴더라면 자기 자신의 쓰기 권한도 필요하다.
    static func canMoveWithUserPermission(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: url.deletingLastPathComponent().path) else { return false }
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return fm.isWritableFile(atPath: url.path)
        }
        return true
    }
}

/// 비교용 이름: 소문자 + 알려진 확장자 제거
func strippedName(_ entryName: String) -> String {
    var base = entryName.lowercased()
    for ext in [".plist", ".savedstate", ".binarycookies"] where base.hasSuffix(ext) {
        base.removeLast(ext.count)
        break
    }
    return base
}

/// 제조사 공식 제거 도구 찾기: 앱 번들 Resources와 제조사 폴더에서 "Uninstall"이 들어간 앱
public enum UninstallerFinder {
    public static func find(for app: AppRecord, roots: ScanRoots) -> [URL] {
        var directories = [app.url.appending(path: "Contents/Resources", directoryHint: .isDirectory)]
        let parent = app.url.deletingLastPathComponent().standardizedFileURL
        let appRoots = Set((roots.applicationDirectories + roots.systemApplicationDirectories).map(\.standardizedFileURL.path))
        if !appRoots.contains(parent.path) {
            directories.append(parent)   // 예: /Applications/Vendor Suite/
        }
        var found: [URL] = []
        for directory in directories {
            let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for entry in entries where entry.pathExtension.lowercased() == "app" {
                let name = entry.lastPathComponent.lowercased()
                if (name.contains("uninstall") || name.contains("제거")) && entry.standardizedFileURL != app.url.standardizedFileURL {
                    found.append(entry)
                }
            }
        }
        return found
    }
}
