import AppKit
import SwiftData
import SwiftUI
import MacAppManagerCore

/// 삭제 기록: 작업 목록 | 작업 상세(항목·복구)
struct HistoryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, restorable, permanent
        var id: Self { self }
        var title: String {
            switch self {
            case .all: "전체"
            case .restorable: "복구 가능"
            case .permanent: "완전 삭제"
            }
        }
    }

    let onRestored: () -> Void
    @Query(sort: \OperationLog.date, order: .reverse) private var logs: [OperationLog]
    @Environment(\.modelContext) private var context
    @State private var selectedID: PersistentIdentifier?
    @State private var filter: Filter = .all
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var conflictEntry: OperationEntry?
    @State private var errorMessage: String?
    @State private var errorTitle = "복구하지 못했습니다"
    @State private var purgeTargets: [OperationEntry] = []
    @State private var restoringCount = 0
    @State private var refreshToken = 0

    private var isRestoring: Bool { restoringCount > 0 }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                header
                Divider()
                list
                Divider()
                footer
            }
            .frame(minWidth: 360, idealWidth: 430, maxWidth: 600)

            Group {
                if let log = logs.first(where: { $0.persistentModelID == selectedID }) {
                    HistoryDetail(log: log, isRestoring: isRestoring, refreshToken: refreshToken,
                                  restore: { restore($0, policy: .fail) },
                                  restoreAll: restoreAll,
                                  purge: { purgeTargets = $0 })
                } else {
                    IntroPanel(systemImage: "clock.arrow.circlepath", title: "삭제 기록",
                               message: "앱과 관련 파일을 지운 기록입니다.\n휴지통에 남아 있는 항목은 원래 위치로 되돌릴 수 있습니다.") {
                        if !logs.isEmpty {
                            Text("왼쪽에서 기록을 선택하세요.").font(.system(size: 14)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .confirmationDialog("원래 위치에 같은 이름의 항목이 있습니다",
                            isPresented: Binding(get: { conflictEntry != nil }, set: { if !$0 { conflictEntry = nil } }),
                            presenting: conflictEntry) { entry in
            Button("다른 이름으로 복구") { restore(entry, policy: .keepBoth) }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("기존 항목은 덮어쓰지 않습니다. \"(복구됨)\"을 붙인 이름으로 복구할 수 있습니다.")
        }
        .alert("휴지통에서 \(purgeTargets.count)개 항목을 완전히 삭제할까요?",
               isPresented: Binding(get: { !purgeTargets.isEmpty }, set: { if !$0 { purgeTargets = [] } })) {
            Button("완전히 삭제", role: .destructive) { purge(purgeTargets) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("\(purgeTargets.reduce(Int64(0)) { $0 + $1.bytes }.bytesText) · 삭제하면 복구할 수 없습니다. 이 기록으로 휴지통에 옮긴 항목 중 그대로 남아 있는 것만 지웁니다.")
        }
        .alert(errorTitle,
               isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - 목록

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("삭제 기록").font(.system(size: 22, weight: .bold))
                Spacer()
                Button("상태 새로 고침", systemImage: "arrow.clockwise") { refreshToken += 1 }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("휴지통 상태 다시 확인")
            }
            HStack(spacing: 10) {
                Picker("보기", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.large)
                .fixedSize()
                Spacer()
                SearchField(text: $searchText, isSearching: $isSearching, prompt: "앱·파일 이름")
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var list: some View {
        let _ = refreshToken
        let visible = visibleLogs
        if logs.isEmpty {
            ContentUnavailableView("삭제 기록 없음", systemImage: "clock.arrow.circlepath",
                                   description: Text("앱이나 관련 파일을 삭제하면 여기에서 확인하고 복구할 수 있습니다."))
                .frame(maxHeight: .infinity)
        } else if visible.isEmpty {
            ContentUnavailableView.search(text: searchText).frame(maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(sections(visible), id: \.title) { section in
                        Text(section.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.top, 8)
                        ForEach(section.logs) { log in
                            HistoryCard(log: log, isFocused: log.persistentModelID == selectedID)
                                .onTapGesture { selectedID = log.persistentModelID }
                        }
                    }
                }
                .padding(10)
            }
        }
    }

    private var footer: some View {
        let freed = logs.reduce(Int64(0)) { $0 + $1.freedBytes }
        let restorable = logs.flatMap(\.entries).filter { $0.restoreStatus == .restorable }.count
        return HStack {
            Text("기록 \(logs.count)건 · 정리 \(freed.bytesText)" + (restorable > 0 ? " · 복구 가능 \(restorable)개" : ""))
            Spacer()
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var visibleLogs: [OperationLog] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return logs.filter { log in
            switch filter {
            case .all: break
            case .restorable: guard log.entries.contains(where: { $0.restoreStatus == .restorable }) else { return false }
            case .permanent: guard log.entries.contains(where: { $0.outcome == "deleted" }) else { return false }
            }
            guard !query.isEmpty else { return true }
            return log.title.localizedCaseInsensitiveContains(query)
                || log.entries.contains { $0.appName.localizedCaseInsensitiveContains(query)
                    || $0.originalURL.lastPathComponent.localizedCaseInsensitiveContains(query) }
        }
    }

    /// 오늘 · 어제 · 최근 7일 · 이전
    private func sections(_ logs: [OperationLog]) -> [(title: String, logs: [OperationLog])] {
        let calendar = Calendar.current
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        let titles = ["오늘", "어제", "최근 7일", "이전"]
        let grouped = Dictionary(grouping: logs) { log -> String in
            if calendar.isDateInToday(log.date) { return titles[0] }
            if calendar.isDateInYesterday(log.date) { return titles[1] }
            return log.date > weekAgo ? titles[2] : titles[3]
        }
        return titles.compactMap { title in grouped[title].map { (title, $0) } }
    }

    // MARK: - 복구

    private func restore(_ entry: OperationEntry, policy: RestoreService.ConflictPolicy) {
        guard let trashURL = entry.trashURL else { return }
        let original = entry.originalURL
        let identity = entry.identity
        restoringCount += 1
        Task {
            // 관리자 암호 창이 뜰 수 있으므로 메인 스레드 밖에서 실행
            let result = await Task.detached {
                Result { try RestoreService.restore(original: original, trashURL: trashURL, identity: identity, policy: policy) }
            }.value
            restoringCount -= 1
            switch result {
            case .success(let url):
                entry.restoredAt = Date()
                entry.restoredPath = url.path
                try? context.save()
                onRestored()
            case .failure(let error as RestoreError) where error == .conflict:
                conflictEntry = entry
            case .failure(let error):
                errorTitle = "복구하지 못했습니다"
                errorMessage = error.localizedDescription
            }
            refreshToken += 1
        }
    }

    /// 휴지통에 그대로 남아 있는 항목만 완전히 지운다 (휴지통 폴더 안 + 볼륨·inode 일치 확인)
    private func purge(_ entries: [OperationEntry]) {
        let targets = entries.compactMap { entry in entry.trashURL.map { (entry, $0, entry.identity) } }
        guard !targets.isEmpty else { return }
        let trashDirectories = Self.trashDirectories(for: targets.map(\.1))
        restoringCount += 1
        Task {
            var failures: [String] = []
            for (entry, trashURL, identity) in targets {
                let result = await Task.detached {
                    Result { try RestoreService.purge(trashURL: trashURL, identity: identity, trashDirectories: trashDirectories) }
                }.value
                switch result {
                case .success:
                    entry.outcome = "deleted"
                    entry.trashPath = nil
                    entry.message = "휴지통에서 완전히 삭제함"
                case .failure(let error as PrivilegedMoveError) where error == .cancelled:
                    break
                case .failure(let error):
                    failures.append("\(entry.originalURL.lastPathComponent): \(error.localizedDescription)")
                }
            }
            try? context.save()
            restoringCount -= 1
            if !failures.isEmpty {
                errorTitle = "일부 항목을 삭제하지 못했습니다"
                errorMessage = failures.prefix(5).joined(separator: "\n")
            }
            refreshToken += 1
        }
    }

    /// 사용자 휴지통(~/.Trash)과 외장 볼륨의 사용자 휴지통(/Volumes/X/.Trashes/<uid>)
    private static func trashDirectories(for urls: [URL]) -> [URL] {
        let uid = String(getuid())
        let volumeTrashes = urls.map { $0.deletingLastPathComponent() }.filter {
            $0.lastPathComponent == uid && $0.deletingLastPathComponent().lastPathComponent == ".Trashes"
        }
        return [FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")] + volumeTrashes
    }

    private func restoreAll(_ entries: [OperationEntry]) {
        for entry in entries { restore(entry, policy: .fail) }
    }
}

// MARK: - 카드

/// 작업에서 앱 아이콘으로 쓸 번들 (휴지통·복구 위치·원래 위치 중 있는 곳)
private func iconURL(of log: OperationLog) -> URL? {
    guard let bundle = log.entries.first(where: { $0.category == .appBundle }) else { return nil }
    let candidates = [bundle.restoredPath.map { URL(filePath: $0) }, bundle.trashURL, bundle.originalURL].compactMap { $0 }
    return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
}

private struct LogIcon: View {
    let log: OperationLog
    let size: CGFloat

    var body: some View {
        if let url = iconURL(of: log) {
            AppIconView(url: url, size: size)
        } else {
            let permanent = log.entries.contains { $0.outcome == "deleted" }
            Image(systemName: permanent ? "xmark.bin" : "trash")
                .font(.system(size: size * 0.45, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.primary.opacity(0.06)))
        }
    }
}

/// 작업 상태 요약 배지
private struct LogStatusBadge: View {
    let log: OperationLog

    var body: some View {
        let entries = log.entries
        let restorable = entries.filter { $0.restoreStatus == .restorable }.count
        let restored = entries.filter { $0.restoredAt != nil }.count
        let deleted = entries.filter { $0.outcome == "deleted" }.count
        let failed = entries.filter { $0.outcome == "failed" }.count
        HStack(spacing: 4) {
            if deleted > 0 { Badge(text: "완전 삭제", tone: .protected) }
            if restorable > 0 { Badge(text: "복구 가능 \(restorable)", tone: .positive) }
            if restored > 0 && restored == entries.count { Badge(text: "모두 복구됨", tone: .positive) }
            if failed > 0 { Badge(text: "실패 \(failed)", tone: .caution) }
        }
    }
}

private struct HistoryCard: View {
    let log: OperationLog
    let isFocused: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            LogIcon(log: log, size: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(log.title).font(.system(size: 15, weight: .medium)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(log.date.formatted(date: .omitted, time: .shortened))
                    Text("· 항목 \(log.entries.count)개")
                }
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                LogStatusBadge(log: log)
            }
            Spacer(minLength: 4)
            Text(log.freedBytes.bytesText)
                .font(.system(size: 13.5).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isFocused ? Color.accentColor.opacity(0.16)
                      : isHovering ? Color.primary.opacity(0.06) : Color.primary.opacity(0.025))
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isFocused ? [.isSelected, .isButton] : .isButton)
    }
}

// MARK: - 상세

private struct HistoryDetail: View {
    let log: OperationLog
    let isRestoring: Bool
    let refreshToken: Int
    let restore: (OperationEntry) -> Void
    let restoreAll: ([OperationEntry]) -> Void
    let purge: ([OperationEntry]) -> Void

    var body: some View {
        let _ = refreshToken
        let entries = log.entries
        let restorable = entries.filter { $0.restoreStatus == .restorable }
        let purgeable = entries.filter(\.isPurgeable)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerCard(entries)
                    notices(entries)
                    let groups = Dictionary(grouping: entries, by: \.category)
                    ForEach(groups.keys.sorted(), id: \.self) { category in
                        categoryCard(category, entries: groups[category] ?? [])
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }
            Divider()
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("복구 가능 \(restorable.count)개").font(.system(size: 13)).foregroundStyle(.secondary)
                    Text(restorable.reduce(Int64(0)) { $0 + $1.bytes }.bytesText)
                        .font(.system(size: 19, weight: .semibold).monospacedDigit())
                }
                Spacer()
                Button("휴지통에서 완전히 삭제…", role: .destructive) { purge(purgeable) }
                    .controlSize(.large)
                    .disabled(purgeable.isEmpty || isRestoring)
                    .help("이 기록으로 휴지통에 옮긴 항목만 골라 영구히 지웁니다. 휴지통의 다른 항목은 건드리지 않습니다.")
                Button { restoreAll(restorable) } label: {
                    Text("모두 복구").font(.system(size: 19, weight: .semibold)).frame(minWidth: 190, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.extraLarge)
                .disabled(restorable.isEmpty || isRestoring)
                .help("휴지통에 있는 항목을 원래 위치로 되돌립니다. 같은 이름이 있으면 덮어쓰지 않습니다.")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
    }

    private func headerCard(_ entries: [OperationEntry]) -> some View {
        let moved = entries.filter { $0.outcome == "trashed" }.count
        let deleted = entries.filter { $0.outcome == "deleted" }.count
        let restored = entries.filter { $0.restoredAt != nil }.count
        let failed = entries.filter { $0.outcome == "failed" || $0.outcome == "skipped" }.count
        return HStack(alignment: .top, spacing: 20) {
            LogIcon(log: log, size: 96)
            VStack(alignment: .leading, spacing: 8) {
                Text(log.title).font(.system(size: 26, weight: .bold)).lineLimit(2)
                Text(log.freedBytes.bytesText)
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        Text("삭제한 때").foregroundStyle(.secondary)
                        Text(log.date.formatted(date: .long, time: .shortened))
                    }
                    GridRow {
                        Text("결과").foregroundStyle(.secondary)
                        Text([moved > 0 ? "휴지통 \(moved)" : nil, deleted > 0 ? "완전 삭제 \(deleted)" : nil,
                              restored > 0 ? "복구됨 \(restored)" : nil, failed > 0 ? "실패·건너뜀 \(failed)" : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                    }
                }
                .font(.system(size: 13.5))
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.primary.opacity(0.035)))
    }

    @ViewBuilder
    private func notices(_ entries: [OperationEntry]) -> some View {
        if entries.contains(where: { $0.outcome == "deleted" }) {
            NoticeStrip(systemImage: "xmark.bin", text: "완전히 삭제한 항목은 휴지통을 거치지 않아 복구할 수 없습니다.") { EmptyView() }
        }
        if entries.contains(where: { $0.restoreStatus == .trashMissing }) {
            NoticeStrip(systemImage: "trash.slash", text: "휴지통을 비워 일부 항목은 복구할 수 없습니다.") { EmptyView() }
        }
        if entries.contains(where: { $0.restoredAt != nil && $0.category.needsReregistrationAfterRestore }) {
            NoticeStrip(systemImage: "arrow.clockwise.circle",
                        text: "복구한 LaunchAgents·Daemons·Helper는 다시 로그인하거나 재시동해야 등록됩니다.") { EmptyView() }
        }
    }

    private func categoryCard(_ category: FileCategory, entries: [OperationEntry]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: category.systemImage).foregroundStyle(.secondary).frame(width: 16)
                Text(category.title).font(.system(size: 15, weight: .medium))
                Text("\(entries.count)").font(.system(size: 13)).foregroundStyle(.tertiary)
                Spacer()
                Text(entries.reduce(Int64(0)) { $0 + $1.bytes }.bytesText)
                    .font(.system(size: 13.5).monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            ForEach(entries.sorted { $0.originalPath < $1.originalPath }) { entry in
                EntryRow(entry: entry, isBusy: isRestoring, restore: { restore(entry) }, purge: { purge([entry]) })
                if entry.id != entries.last?.id { Divider().padding(.leading, 12) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
    }
}

private struct EntryRow: View {
    let entry: OperationEntry
    let isBusy: Bool
    let restore: () -> Void
    let purge: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.originalURL.lastPathComponent).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                PathText(url: entry.originalURL)
                if let message = entry.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text(entry.bytes.bytesText).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary)
            status
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .contextMenu {
            if let url = currentLocation {
                Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button("원래 경로 복사") { Clipboard.copy(entry.originalPath) }
            if entry.isPurgeable {
                Divider()
                Button("휴지통에서 완전히 삭제…", role: .destructive, action: purge).disabled(isBusy)
            }
        }
    }

    /// 지금 파일이 있는 곳 (복구된 위치 또는 휴지통)
    private var currentLocation: URL? {
        [entry.restoredPath.map { URL(filePath: $0) }, entry.trashURL].compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    @ViewBuilder
    private var status: some View {
        switch entry.outcome {
        case "failed": Badge(text: "실패", tone: .protected)
        case "skipped": Badge(text: "건너뜀")
        case "deleted": Badge(text: "완전 삭제됨", tone: .protected)
        default:
            if entry.restoredAt != nil {
                Badge(text: "복구됨", tone: .positive)
            } else {
                switch entry.restoreStatus {
                case .restorable?, .conflict?:
                    HStack(spacing: 6) {
                        if entry.restoreStatus == .conflict { Badge(text: "이름 충돌", tone: .caution) }
                        Button("복구", action: restore).disabled(isBusy)
                    }
                case .trashMissing?: Badge(text: "휴지통에 없음")
                case .changed?: Badge(text: "파일 변경됨", tone: .caution)
                case .inaccessible?: Badge(text: "확인 불가 (권한)", tone: .caution)
                case nil: EmptyView()
                }
            }
        }
    }
}
