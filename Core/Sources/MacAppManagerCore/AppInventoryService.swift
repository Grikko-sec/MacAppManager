import Foundation

public struct InventoryResult: Sendable {
    public let apps: [AppRecord]
    public let issues: [ScanIssue]

    /// 같은 Bundle ID가 두 곳 이상 설치된 앱의 id
    public var duplicateAppIDs: Set<AppRecord.ID> {
        let groups = Dictionary(grouping: apps.filter { $0.bundleIdentifier != nil }, by: { $0.bundleIdentifier! })
        return Set(groups.values.filter { $0.count > 1 }.flatMap { $0.map(\.id) })
    }
}

/// 앱 폴더에서 .app 번들을 찾아 Info.plist·서명·아키텍처를 읽는다. 읽기 전용.
public struct AppInventoryService: Sendable {
    public let roots: ScanRoots
    /// 앱 폴더 아래로 내려가는 깊이 (0 = 최상위만). 1이면 /Applications/Utilities 같은 하위 폴더까지.
    public var maxDepth = 1

    public init(roots: ScanRoots) {
        self.roots = roots
    }

    @concurrent
    public func loadAppsAsync() async -> InventoryResult {
        loadApps()
    }

    public func loadApps() -> InventoryResult {
        var seen = Set<String>()
        var bundles: [(URL, Bool)] = []
        var issues: [ScanIssue] = []
        let directories = roots.applicationDirectories.map { ($0, false) }
            + roots.systemApplicationDirectories.map { ($0, true) }
        for (directory, isSystem) in directories {
            collect(in: directory, depth: 0, isSystem: isSystem, seen: &seen, bundles: &bundles, issues: &issues)
        }
        // 서명·Spotlight 조회는 앱마다 시간이 걸리므로 병렬로 처리
        let targets = bundles
        var apps = [AppRecord?](repeating: nil, count: targets.count)
        apps.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            let pointer = UnsafeMutableSendablePointer(base)
            DispatchQueue.concurrentPerform(iterations: targets.count) { index in
                pointer.base[index] = Self.makeRecord(bundleURL: targets[index].0, isSystem: targets[index].1)
            }
        }
        let result = apps.compactMap { $0 }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return InventoryResult(apps: result, issues: issues)
    }

    private func collect(in directory: URL, depth: Int, isSystem: Bool, seen: inout Set<String>,
                         bundles: inout [(URL, Bool)], issues: inout [ScanIssue]) {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        } catch {
            if !isNoSuchFileError(error) { issues.append(.from(error, at: directory)) }
            return
        }
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: Set(keys))
            // 심볼릭 링크는 따라가지 않는다 (허용 루트 밖으로 벗어나는 것을 막기 위함)
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
            if entry.pathExtension.lowercased() == "app" {
                if seen.insert(entry.standardizedFileURL.path).inserted {
                    bundles.append((entry, isSystem))
                }
            } else if depth < maxDepth {
                collect(in: entry, depth: depth + 1, isSystem: isSystem, seen: &seen, bundles: &bundles, issues: &issues)
            }
        }
    }

    public static func makeRecord(bundleURL: URL, isSystem: Bool) -> AppRecord {
        let contents = bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
        var info: [String: Any] = [:]
        if let data = try? Data(contentsOf: contents.appending(path: "Info.plist")),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            info = plist
        }
        func string(_ key: String) -> String? {
            guard let value = info[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        let executable = string("CFBundleExecutable")
        let architectures = executable.map {
            MachO.architectures(ofExecutable: contents.appending(path: "MacOS/\($0)"))
        } ?? []
        let receipt = contents.appending(path: "_MASReceipt/receipt").path
        let modified = (try? bundleURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate

        return AppRecord(
            url: bundleURL,
            name: bundleURL.deletingPathExtension().lastPathComponent,
            bundleIdentifier: string("CFBundleIdentifier"),
            bundleName: string("CFBundleName"),
            version: string("CFBundleShortVersionString"),
            buildVersion: string("CFBundleVersion"),
            executableName: executable,
            isSystemApp: isSystem,
            architectures: architectures,
            isAppStore: FileManager.default.fileExists(atPath: receipt),
            modificationDate: modified,
            lastUsedDate: SpotlightMetadata.lastUsedDate(bundleURL),
            signature: CodeSignatureInspector.inspect(bundleURL)
        )
    }
}

/// concurrentPerform에서 서로 다른 인덱스에만 쓰기 위한 포인터 래퍼
private struct UnsafeMutableSendablePointer<T>: @unchecked Sendable {
    let base: UnsafeMutablePointer<T>
    init(_ base: UnsafeMutablePointer<T>) { self.base = base }
}
