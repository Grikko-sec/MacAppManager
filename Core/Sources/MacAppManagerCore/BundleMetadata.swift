import CoreServices
import Foundation
import Security

// MARK: - 코드 서명

public struct CodeSignatureInfo: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case appleSystem   // Apple 소프트웨어 서명
        case appStore      // Mac App Store 서명
        case developerID   // Developer ID
        case development   // 개발용 인증서
        case adHoc         // 인증서 없는 ad-hoc 서명
        case unsigned      // 서명 없음
        case unknown       // 확인 불가
    }

    public let kind: Kind
    public let teamIdentifier: String?
    /// 인증서에서 읽은 서명 주체 (예: "Adobe Inc.")
    public let signerName: String?

    public init(kind: Kind, teamIdentifier: String? = nil, signerName: String? = nil) {
        self.kind = kind
        self.teamIdentifier = teamIdentifier
        self.signerName = signerName
    }
}

/// 서명 정보만 읽는다. 전체 해시 검증(유효성 검사)은 비용이 커서 하지 않는다.
public enum CodeSignatureInspector {
    public static func inspect(_ url: URL) -> CodeSignatureInfo {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return CodeSignatureInfo(kind: .unknown)
        }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return CodeSignatureInfo(kind: .unknown)
        }
        guard dict[kSecCodeInfoIdentifier as String] != nil else {
            return CodeSignatureInfo(kind: .unsigned)
        }
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        guard let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else {
            return CodeSignatureInfo(kind: .adHoc, teamIdentifier: team)
        }
        let summary = (SecCertificateCopySubjectSummary(leaf) as String?) ?? ""
        return classify(summary: summary, team: team)
    }

    static func classify(summary: String, team: String?) -> CodeSignatureInfo {
        if summary.hasPrefix("Developer ID Application:") {
            return CodeSignatureInfo(kind: .developerID, teamIdentifier: team, signerName: signerName(from: summary))
        }
        if summary.hasPrefix("Apple Development:") || summary.hasPrefix("Mac Developer:") {
            return CodeSignatureInfo(kind: .development, teamIdentifier: team, signerName: signerName(from: summary))
        }
        if summary == "Apple Mac OS Application Signing" {
            return CodeSignatureInfo(kind: .appStore, teamIdentifier: team)
        }
        if summary == "Software Signing" {
            return CodeSignatureInfo(kind: .appleSystem, teamIdentifier: team, signerName: "Apple")
        }
        return CodeSignatureInfo(kind: .unknown, teamIdentifier: team)
    }

    /// "Developer ID Application: Adobe Inc. (JQ525L2MZD)" → "Adobe Inc."
    static func signerName(from summary: String) -> String? {
        guard let colon = summary.firstIndex(of: ":") else { return nil }
        var name = summary[summary.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if let paren = name.range(of: " (", options: .backwards), name.hasSuffix(")") {
            name = String(name[..<paren.lowerBound])
        }
        return name.isEmpty ? nil : name
    }
}

// MARK: - Mach-O 아키텍처

enum MachO {
    private static let cpuARM64: UInt32 = 0x0100_000C
    private static let cpuX86_64: UInt32 = 0x0100_0007

    static func architectures(ofExecutable url: URL) -> Set<CPUArchitecture> {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096) else { return [] }
        return architectures(header: data)
    }

    static func architectures(header data: Data) -> Set<CPUArchitecture> {
        guard data.count >= 8 else { return [] }
        let magicBE = read(data, 0, bigEndian: true)
        if magicBE == 0xCAFE_BABE || magicBE == 0xCAFE_BABF {
            let count = Int(read(data, 4, bigEndian: true))
            // Java class 파일도 CAFEBABE로 시작하지만 이 자리에 큰 버전 번호가 온다
            guard count > 0, count <= 16 else { return [] }
            let entrySize = magicBE == 0xCAFE_BABE ? 20 : 32
            var result = Set<CPUArchitecture>()
            for index in 0..<count {
                let offset = 8 + index * entrySize
                guard offset + 4 <= data.count else { break }
                result.insert(arch(read(data, offset, bigEndian: true)))
            }
            return result
        }
        let magicLE = read(data, 0, bigEndian: false)
        if magicLE == 0xFEED_FACF || magicLE == 0xFEED_FACE {
            return [arch(read(data, 4, bigEndian: false))]
        }
        return []
    }

    private static func arch(_ cpuType: UInt32) -> CPUArchitecture {
        switch cpuType {
        case cpuARM64: .arm64
        case cpuX86_64: .x86_64
        default: .other
        }
    }

    private static func read(_ data: Data, _ offset: Int, bigEndian: Bool) -> UInt32 {
        let start = data.startIndex + offset
        let value = data[start..<start + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return bigEndian ? UInt32(bigEndian: value) : UInt32(littleEndian: value)
    }
}

// MARK: - Spotlight

enum SpotlightMetadata {
    static func lastUsedDate(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}
