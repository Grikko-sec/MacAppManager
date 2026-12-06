import Foundation

/// 파일·폴더 용량 계산. 심볼릭 링크는 링크 자체만 계산하고 대상은 따라가지 않는다.
public enum SizeCalculator {
    private static let keys: [URLResourceKey] = [
        .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey,
        .totalFileSizeKey, .totalFileAllocatedSizeKey,
    ]

    @concurrent
    public static func measureAsync(_ url: URL) async throws -> ByteSize {
        try measure(url)
    }

    /// 취소되면 CancellationError를 던진다.
    public static func measure(_ url: URL) throws -> ByteSize {
        let values = try url.resourceValues(forKeys: Set(keys))
        if values.isSymbolicLink == true || values.isDirectory != true {
            return ByteSize(logical: Int64(values.totalFileSize ?? 0),
                            allocated: Int64(values.totalFileAllocatedSize ?? 0))
        }

        let incomplete = Flag()
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [],
            errorHandler: { _, _ in incomplete.value = true; return true }
        ) else {
            return ByteSize(logical: 0, allocated: 0, isComplete: false)
        }

        var size = ByteSize.zero
        var count = 0
        for case let item as URL in enumerator {
            count += 1
            if count % 500 == 0, Task.isCancelled { throw CancellationError() }
            guard let v = try? item.resourceValues(forKeys: Set(keys)) else {
                incomplete.value = true
                continue
            }
            // 폴더 항목 자체는 제외하고 파일과 링크만 합산
            guard v.isRegularFile == true || v.isSymbolicLink == true else { continue }
            size.logical += Int64(v.totalFileSize ?? 0)
            size.allocated += Int64(v.totalFileAllocatedSize ?? 0)
        }
        size.isComplete = !incomplete.value
        return size
    }

    private final class Flag: @unchecked Sendable {
        var value = false
    }
}
