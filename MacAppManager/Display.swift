import Foundation
import MacAppManagerCore

extension FileCategory {
    var title: String {
        switch self {
        case .appBundle: "앱 번들"
        case .applicationSupport: "Application Support"
        case .caches: "캐시"
        case .preferences: "환경설정"
        case .containers: "컨테이너"
        case .groupContainers: "그룹 컨테이너"
        case .logs: "로그"
        case .cookies: "쿠키"
        case .savedState: "저장된 앱 상태"
        case .launchAgents: "LaunchAgents"
        case .launchDaemons: "LaunchDaemons"
        case .privilegedHelperTools: "Privileged Helper Tools"
        case .httpStorages: "HTTP Storages"
        case .webKit: "WebKit 데이터"
        case .other: "기타 관련 파일"
        }
    }

    var systemImage: String {
        switch self {
        case .appBundle: "macwindow"
        case .applicationSupport: "folder"
        case .caches: "internaldrive"
        case .preferences: "slider.horizontal.3"
        case .containers: "shippingbox"
        case .groupContainers: "square.stack.3d.up"
        case .logs: "doc.text"
        case .cookies: "circle.grid.cross"
        case .savedState: "rectangle.on.rectangle"
        case .launchAgents, .launchDaemons: "power"
        case .privilegedHelperTools: "lock.shield"
        case .httpStorages, .webKit: "globe"
        case .other: "doc"
        }
    }
}

extension MatchEvidence {
    var title: String {
        switch self {
        case .appBundle: "앱 번들"
        case .exactBundleID: "Bundle ID 일치"
        case .bundleIDPrefix: "Bundle ID 접두사"
        case .launchProgramInBundle: "실행 파일이 앱 안에 있음"
        case .associatedBundleID: "연관 Bundle ID"
        case .groupContainer: "그룹 ID 포함"
        case .teamIdentifier: "Team ID 일치"
        case .appName: "이름만 일치"
        case .notInstalled: "설치된 앱 없음"
        case .missingExecutable: "실행 파일 없음"
        case .vendorInstalled: "같은 제조사 앱 설치됨"
        }
    }
}

extension Confidence {
    var title: String {
        switch self {
        case .confirmed: "확정"
        case .high: "높음"
        case .review: "검토 필요"
        case .shared: "공유 파일"
        case .protected: "보호"
        }
    }
}

extension ProtectionReason {
    var title: String {
        switch self {
        case .appleSystem: "시스템 앱 — 삭제 불가"
        case .vendorShared: "제조사 공용 구성요소 — 보호"
        case .symbolicLink: "심볼릭 링크 — 대상 미추적"
        }
    }
}

extension ScanIssue.Kind {
    var title: String {
        switch self {
        case .permissionDenied: "권한 없음 — 전체 디스크 접근 권한이 필요할 수 있습니다"
        case .unreadable(let message): message
        }
    }
}

extension ArchitectureKind {
    var title: String {
        switch self {
        case .appleSilicon: "Apple Silicon"
        case .intel: "Intel"
        case .universal: "Universal"
        case .unknown: "확인 불가"
        }
    }
}

extension CodeSignatureInfo.Kind {
    var title: String {
        switch self {
        case .appleSystem: "Apple 서명"
        case .appStore: "App Store 서명"
        case .developerID: "Developer ID 서명"
        case .development: "개발용 서명"
        case .adHoc: "Ad-hoc 서명"
        case .unsigned: "서명 없음"
        case .unknown: "확인 불가"
        }
    }
}

extension AppLibrary.SortOrder {
    var title: String {
        switch self {
        case .name: "이름"
        case .size: "크기"
        case .modified: "수정 시각"
        case .lastUsed: "마지막 사용"
        }
    }
}

extension AppLibrary.Filter {
    var title: String {
        switch self {
        case .all: "전체 앱"
        case .user: "사용자 설치 앱"
        case .system: "시스템 앱"
        case .appStore: "App Store 앱"
        case .web: "웹 앱"
        case .appleSilicon: "Apple Silicon 앱"
        case .intel: "Intel 앱"
        case .universal: "Universal 앱"
        case .running: "실행 중인 앱"
        case .unused: "180일 이상 미사용"
        case .large: "대용량 앱 (1GB 이상)"
        case .duplicates: "중복 설치 앱"
        case .protected: "삭제 보호 앱"
        }
    }
}

extension AppScanModel.QuickSelection {
    var title: String {
        switch self {
        case .recommended: "앱 완전 삭제 (권장 항목)"
        case .allSelectable: "보호 항목 제외 전체 선택"
        case .dataOnly: "앱 유지, 관련 데이터만 삭제 (앱 초기화)"
        case .cachesOnly: "캐시만 삭제"
        case .preferences: "환경설정 초기화"
        case .none: "선택 해제"
        }
    }
}

extension Int64 {
    var bytesText: String { formatted(.byteCount(style: .file)) }
}

extension ByteSize {
    /// 디스크 할당 용량 기준. 일부를 읽지 못했으면 "이상"을 붙인다.
    var text: String { allocated.bytesText + (isComplete ? "" : " 이상") }
}

extension URL {
    var abbreviatedPath: String { (path as NSString).abbreviatingWithTildeInPath }
}

extension Date {
    var shortText: String { formatted(date: .abbreviated, time: .shortened) }
}
