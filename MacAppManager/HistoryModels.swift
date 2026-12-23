import Foundation
import SwiftData
import MacAppManagerCore

/// 삭제 작업 한 번의 기록
@Model
final class OperationLog {
    var date: Date
    var title: String
    var freedBytes: Int64
    @Relationship(deleteRule: .cascade, inverse: \OperationEntry.log)
    var entries: [OperationEntry] = []

    init(date: Date, title: String, freedBytes: Int64) {
        self.date = date
        self.title = title
        self.freedBytes = freedBytes
    }
}

/// 작업 안의 항목 하나 (원래 경로, 휴지통 위치, 결과, 복구 상태)
@Model
final class OperationEntry {
    var appName: String
    var categoryRaw: String
    var originalPath: String
    var trashPath: String?
    var bytes: Int64
    var device: Int64
    var inode: Int64
    /// trashed / deleted / skipped / failed
    var outcome: String
    var message: String?
    var requiredAdmin: Bool
    var restoredAt: Date?
    var restoredPath: String?
    var log: OperationLog?

    init(result: RemovalItemResult) {
        let item = result.item
        appName = item.appName
        categoryRaw = item.category.rawValue
        originalPath = item.url.path
        bytes = item.bytes
        device = Int64(bitPattern: item.identity.device)
        inode = Int64(bitPattern: item.identity.inode)
        requiredAdmin = item.requiresAdmin
        switch result.outcome {
        case .trashed(let url):
            outcome = "trashed"
            trashPath = url.path
        case .deleted:
            outcome = "deleted"
        case .skipped(let reason):
            outcome = "skipped"
            message = reason
        case .failed(let reason):
            outcome = "failed"
            message = reason
        }
    }

    var category: FileCategory { FileCategory(rawValue: categoryRaw) ?? .other }
    var identity: FileIdentity { FileIdentity(device: UInt64(bitPattern: device), inode: UInt64(bitPattern: inode)) }
    var originalURL: URL { URL(filePath: originalPath) }
    var trashURL: URL? { trashPath.map { URL(filePath: $0) } }

    /// 현재 파일 시스템 기준 복구 상태 (복구 완료·이동 안 된 항목은 nil)
    var restoreStatus: RestoreStatus? {
        guard outcome == "trashed", restoredAt == nil, let trashURL else { return nil }
        return RestoreService.status(original: originalURL, trashURL: trashURL, identity: identity)
    }

    /// 휴지통에 그대로 남아 있어 완전히 지울 수 있는 항목
    var isPurgeable: Bool { restoreStatus == .restorable || restoreStatus == .conflict }
}

enum HistoryStore {
    /// ~/Library/Application Support/MacAppManager/History.store
    static func makeContainer() -> ModelContainer {
        let directory = URL.applicationSupportDirectory.appending(path: "MacAppManager", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(url: directory.appending(path: "History.store"))
        do {
            return try ModelContainer(for: OperationLog.self, OperationEntry.self, configurations: configuration)
        } catch {
            fatalError("삭제 기록 저장소를 열 수 없습니다: \(error)")
        }
    }
}
