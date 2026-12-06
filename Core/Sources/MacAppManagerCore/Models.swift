import Foundation

public enum CPUArchitecture: String, Sendable, Hashable, Codable {
    case arm64, x86_64, other
}

public enum ArchitectureKind: Sendable {
    case appleSilicon, intel, universal, unknown
}

/// 설치된 앱 한 개. id는 번들 경로이므로 이름이 같아도 위치·Bundle ID가 다르면 별개로 취급한다.
public struct AppRecord: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    public let bundleIdentifier: String?
    public let bundleName: String?
    public let version: String?
    public let buildVersion: String?
    public let executableName: String?
    /// /System/Applications 등 조회 전용 위치의 앱
    public let isSystemApp: Bool
    /// 실행 파일 Mach-O 헤더에서 읽은 아키텍처. 비어 있으면 확인 불가.
    public let architectures: Set<CPUArchitecture>
    /// Contents/_MASReceipt/receipt 존재 여부
    public let isAppStore: Bool
    public let modificationDate: Date?
    /// Spotlight 메타데이터. 색인이 없으면 nil (확인 불가)
    public let lastUsedDate: Date?
    public let signature: CodeSignatureInfo

    public var id: String { url.path }

    public init(url: URL, name: String, bundleIdentifier: String?, bundleName: String?,
                version: String?, buildVersion: String?, executableName: String?, isSystemApp: Bool,
                architectures: Set<CPUArchitecture> = [], isAppStore: Bool = false,
                modificationDate: Date? = nil, lastUsedDate: Date? = nil,
                signature: CodeSignatureInfo = CodeSignatureInfo(kind: .unknown)) {
        self.url = url
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.bundleName = bundleName
        self.version = version
        self.buildVersion = buildVersion
        self.executableName = executableName
        self.isSystemApp = isSystemApp
        self.architectures = architectures
        self.isAppStore = isAppStore
        self.modificationDate = modificationDate
        self.lastUsedDate = lastUsedDate
        self.signature = signature
    }

    public var isWebApp: Bool {
        guard let id = bundleIdentifier else { return false }
        return id.hasPrefix("com.apple.Safari.WebApp.") || id.hasPrefix("com.google.Chrome.app.")
    }

    public var isAppleApp: Bool {
        (bundleIdentifier?.hasPrefix("com.apple.") ?? false) && !isWebApp
    }

    /// 시스템 위치 또는 Apple 앱 — 삭제 금지
    public var isProtected: Bool { isSystemApp || isAppleApp }

    /// 코드 서명 인증서에서 확인한 제조사. 확인할 수 없으면 nil.
    public var vendorName: String? {
        if let signer = signature.signerName { return signer }
        if signature.kind == .appleSystem { return "Apple" }
        return nil
    }

    public var architectureKind: ArchitectureKind {
        let arm = architectures.contains(.arm64)
        let intel = architectures.contains(.x86_64)
        switch (arm, intel) {
        case (true, true): return .universal
        case (true, false): return .appleSilicon
        case (false, true): return .intel
        default: return .unknown
        }
    }

    /// 이름 기반 매칭에 쓰는 이름(소문자). 너무 짧은 이름은 오탐 위험이 커서 제외한다.
    var matchNames: Set<String> {
        var names: Set<String> = [name.lowercased()]
        if let bundleName { names.insert(bundleName.lowercased()) }
        return names.filter { $0.count >= 3 }
    }
}

public enum FileCategory: String, CaseIterable, Sendable, Comparable, Codable {
    case appBundle
    case applicationSupport
    case caches
    case preferences
    case containers
    case groupContainers
    case logs
    case cookies
    case savedState
    case launchAgents
    case launchDaemons
    case privilegedHelperTools
    case httpStorages
    case webKit
    case other

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// 사용자가 만든 데이터가 들어 있을 수 있는 유형 — 기본 선택하지 않는다
    public var mayContainUserData: Bool {
        self == .applicationSupport || self == .containers || self == .groupContainers
    }

    /// 파일 복구만으로 원래 상태가 되지 않는 유형 (서비스 재등록 필요)
    public var needsReregistrationAfterRestore: Bool {
        self == .launchAgents || self == .launchDaemons || self == .privilegedHelperTools
    }
}

/// 파일을 앱과 연결한 근거. 한 파일에 여러 근거가 붙을 수 있다.
public enum MatchEvidence: String, Sendable, Hashable, CaseIterable {
    case appBundle              // 앱 번들 자체
    case exactBundleID          // 이름이 Bundle ID와 정확히 일치
    case bundleIDPrefix         // Bundle ID + "." 으로 시작
    case launchProgramInBundle  // 실행 항목 plist의 실행 파일이 앱 번들 안에 있음
    case associatedBundleID     // 실행 항목 plist의 AssociatedBundleIdentifiers에 포함
    case groupContainer         // 그룹 컨테이너 이름에 Bundle ID 포함
    case teamIdentifier         // 그룹 컨테이너 접두사가 앱의 Team ID와 일치
    case appName                // 앱 이름과 일치 (약한 근거)
    case notInstalled           // 잔여 파일: 이 ID를 가진 앱이 설치·실행·등록되어 있지 않음
    case missingExecutable      // 잔여 파일: 실행 항목 plist가 가리키는 실행 파일이 없음
    case vendorInstalled        // 잔여 파일: 같은 제조사의 다른 앱이 설치되어 있음 (공유 가능성)
}

/// 탐지 신뢰도 등급
public enum Confidence: String, Sendable, Hashable, CaseIterable, Codable {
    case confirmed   // 확정: 앱 전용 파일임을 강하게 확인
    case high        // 높음
    case review      // 검토 필요: 일부 정보만 일치
    case shared      // 공유 파일: 다른 앱에서도 사용 가능
    case protected   // 보호: 삭제 금지
}

public enum ProtectionReason: String, Sendable, Hashable, Codable {
    case appleSystem      // 시스템·Apple 앱
    case vendorShared     // 제조사 공용 구성요소
    case symbolicLink     // 심볼릭 링크 — 대상 범위로 확장 방지
}

public enum FileScope: String, Sendable {
    case user     // 사용자 홈 영역
    case system   // /Library 등 시스템 영역
}

public struct ByteSize: Hashable, Sendable {
    public var logical: Int64
    public var allocated: Int64
    /// 읽지 못한 하위 항목이 있으면 false
    public var isComplete: Bool

    public init(logical: Int64, allocated: Int64, isComplete: Bool = true) {
        self.logical = logical
        self.allocated = allocated
        self.isComplete = isComplete
    }

    public static let zero = ByteSize(logical: 0, allocated: 0)
}

public struct FileCandidate: Identifiable, Hashable, Sendable {
    public let url: URL
    public let category: FileCategory
    public internal(set) var evidence: [MatchEvidence]
    public let scope: FileScope
    public let isSymbolicLink: Bool
    /// nil이면 측정하지 않음(권한 정책 등)
    public var size: ByteSize?
    public internal(set) var confidence: Confidence = .review
    public internal(set) var protection: ProtectionReason?
    /// 사용자 권한으로 휴지통 이동이 불가 — 관리자 암호 승인 후 처리
    public internal(set) var requiresAdmin = false

    public var id: String { url.path }

    public init(url: URL, category: FileCategory, evidence: [MatchEvidence], scope: FileScope,
                isSymbolicLink: Bool, size: ByteSize? = nil,
                confidence: Confidence = .review, protection: ProtectionReason? = nil) {
        self.url = url
        self.category = category
        self.evidence = evidence
        self.scope = scope
        self.isSymbolicLink = isSymbolicLink
        self.size = size
        self.confidence = confidence
        self.protection = protection
    }

    /// 사용자가 선택할 수 있는지 (보호 항목은 선택 불가)
    public var isSelectable: Bool { protection == nil }

    /// 기본 삭제 후보: 확정·높음 등급이고, 보호되지 않았고, 사용자 데이터 유형이 아닌 항목
    public var isDefaultSelected: Bool {
        isSelectable && (confidence == .confirmed || confidence == .high) && !category.mayContainUserData
    }
}

public struct ScanIssue: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case permissionDenied
        case unreadable(String)
    }

    public let url: URL
    public let kind: Kind

    public init(url: URL, kind: Kind) {
        self.url = url
        self.kind = kind
    }

    static func from(_ error: Error, at url: URL) -> ScanIssue {
        ScanIssue(url: url, kind: isPermissionError(error) ? .permissionDenied : .unreadable(error.localizedDescription))
    }
}

public struct ScanSnapshot: Sendable {
    public let app: AppRecord
    public let candidates: [FileCandidate]
    public let issues: [ScanIssue]
    public let date: Date

    public var totalAllocated: Int64 {
        candidates.compactMap(\.size?.allocated).reduce(0, +)
    }

    /// 앱 번들을 제외한 관련 파일 용량
    public var relatedAllocated: Int64 {
        candidates.filter { $0.category != .appBundle }.compactMap(\.size?.allocated).reduce(0, +)
    }

    public var defaultSelection: Set<FileCandidate.ID> {
        Set(candidates.filter(\.isDefaultSelected).map(\.id))
    }
}

// MARK: - 오류 분류

func isPermissionError(_ error: Error) -> Bool {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain &&
        (ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError) { return true }
    if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES)) { return true }
    if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionError(underlying) }
    return false
}

func isNoSuchFileError(_ error: Error) -> Bool {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError) { return true }
    if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT) { return true }
    return false
}

/// 심볼릭 링크를 모두 해석한 실제 경로 (POSIX realpath)
func realPath(_ url: URL) -> String? {
    guard let resolved = realpath(url.path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}
