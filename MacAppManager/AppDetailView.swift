import SwiftUI
import MacAppManagerCore

struct AppDetailView: View {
    let app: AppRecord
    let library: AppLibrary
    @Bindable var scanModel: AppScanModel
    let packages: PackagesModel
    @Binding var removal: RemovalSession?
    @State private var collapsed: Set<FileCategory> = []

    private var state: AppScanModel.State {
        scanModel.appID == app.id ? scanModel.state : .scanning
    }

    private var snapshot: ScanSnapshot? {
        if case .finished(let snapshot) = state { snapshot } else { nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerCard
                    notices
                    generalSection
                    filesSection
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 20)
            }
            Divider()
            actionBar
        }
        .task { packages.loadIfNeeded() }
    }

    // MARK: - 머리글

    private var topBar: some View {
        HStack(spacing: 8) {
            if library.isRunning(app) { Badge(text: "실행 중", tone: .positive) }
            if app.isProtected { Badge(text: "삭제 보호", tone: .protected) }
            if app.isAppStore { Badge(text: "App Store") }
            Spacer()
            Button("다시 스캔", systemImage: "arrow.clockwise") { rescan() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.system(size: 15))
                .help("관련 파일 다시 스캔")
                .disabled(isScanning)
        }
        .frame(height: 30)
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private var headerCard: some View {
        HStack(alignment: .center, spacing: 22) {
            AppIconView(url: app.url, size: 128)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(app.name)
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Text(totalText)
                        .font(.system(size: 22, weight: .semibold).monospacedDigit())
                }
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("제조사").foregroundStyle(.secondary)
                        Text(app.vendorName ?? "확인 불가")
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .lineLimit(1)
                    }
                    GridRow {
                        Text("Bundle ID").foregroundStyle(.secondary)
                        CopyableText(text: app.bundleIdentifier ?? "없음", font: .system(size: 13.5).monospaced())
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .font(.system(size: 14.5))
            }
        }
        .padding(22)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var totalText: String {
        if let snapshot { return snapshot.totalAllocated.bytesText }
        if let size = library.totalSize(of: app) { return size.bytesText }
        return "—"
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("일반").font(.system(size: 18, weight: .semibold)).padding(.bottom, 6)
            infoRow("버전", app.version.map { $0 + (app.buildVersion.map { " (\($0))" } ?? "") } ?? "확인 불가")
            infoRow("수정", app.modificationDate?.shortText ?? "확인 불가")
            infoRow("마지막 사용", app.lastUsedDate?.shortText ?? "확인 불가")
            infoRow("서명", app.signature.kind.title + (app.isAppStore ? " · App Store" : ""))
            infoRow("아키텍처", app.architectureKind.title)
            HStack {
                Text("위치").foregroundStyle(.secondary)
                Spacer(minLength: 20)
                PathText(url: app.url)
            }
            .font(.system(size: 14.5))
            .padding(.vertical, 9)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 20)
                Text(value).lineLimit(1).textSelection(.enabled)
            }
            .font(.system(size: 14.5))
            .padding(.vertical, 9)
            Divider()
        }
    }

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("관련 파일").font(.system(size: 18, weight: .semibold))
                if let snapshot {
                    Text("\(snapshot.candidates.count)개 · \(snapshot.totalAllocated.bytesText)")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("내보내기", systemImage: "square.and.arrow.up") { exportList() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("관련 파일 목록을 텍스트 파일로 저장")
                    .disabled(snapshot == nil)
                Menu("빠른 선택") {
                    ForEach(AppScanModel.QuickSelection.allCases) { quick in
                        Button(quick.title) { scanModel.apply(quick) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(snapshot == nil || app.isProtected)
            }
            content
        }
    }

    // MARK: - 안내

    @ViewBuilder
    private var notices: some View {
        if app.isProtected {
            NoticeStrip(systemImage: "lock", text: "시스템 앱은 macOS 보호 대상이라 삭제할 수 없습니다. 관련 파일은 조회만 가능합니다.")
        } else {
            let uninstallers = UninstallerFinder.find(for: app, roots: library.roots)
            let hint = VendorRule.rule(for: app)?.uninstallHint
            if hint != nil || !uninstallers.isEmpty {
                NoticeStrip(systemImage: "info.circle",
                            text: hint ?? "제조사 제거 도구가 있습니다. 공용 구성요소가 있다면 제조사 도구 사용을 권장합니다.") {
                    ForEach(uninstallers, id: \.self) { url in
                        Button("\(url.deletingPathExtension().lastPathComponent) 열기") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        if let cask = packages.cask(for: app, roots: library.roots) {
            NoticeStrip(systemImage: "mug",
                        text: "Homebrew로 설치한 앱입니다 (cask: \(cask.token)). 여기서 지우면 brew에는 계속 설치된 것으로 남으니, 터미널에서 brew uninstall --cask \(cask.token) 으로 지우는 것이 깔끔합니다.") {
                Button("명령 복사") { Clipboard.copy("brew uninstall --cask \(cask.token)") }
            }
        }
        let receipts = packages.receipts(for: app)
        if !receipts.isEmpty {
            NoticeStrip(systemImage: "archivebox",
                        text: ".pkg로 설치한 앱입니다 (\(receipts.joined(separator: ", "))). 앱을 지운 뒤 '설치 패키지'에서 남은 설치 기록을 정리할 수 있습니다.")
        }
    }

    // MARK: - 본문

    private var isScanning: Bool {
        if case .scanning = state { true } else { false }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .idle, .scanning:
            VStack(spacing: 10) {
                ProgressView()
                Text("관련 파일 분석 중…")
                if let location = scanModel.currentLocation {
                    Text(URL(filePath: location).abbreviatedPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 360)
                }
                Button("취소") { scanModel.cancel() }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        case .cancelled:
            ContentUnavailableView {
                Label("스캔이 취소되었습니다", systemImage: "xmark.circle")
            } actions: {
                Button("다시 스캔") { rescan() }
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("스캔 실패", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("다시 스캔") { rescan() }
            }
        case .finished(let snapshot):
            candidateGroups(snapshot)
        }
    }

    private func candidateGroups(_ snapshot: ScanSnapshot) -> some View {
        let groups = Dictionary(grouping: snapshot.candidates, by: \.category)
        return LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(groups.keys.sorted(), id: \.self) { category in
                groupCard(category, items: groups[category] ?? [])
            }
            if !snapshot.issues.isEmpty {
                issuesCard(snapshot.issues)
            }
        }
    }

    private func groupCard(_ category: FileCategory, items: [FileCandidate]) -> some View {
        let selectable = items.filter(\.isSelectable)
        let selectedCount = selectable.filter { scanModel.selection.contains($0.id) }.count
        let value: TriStateCheckbox.Value = selectedCount == 0 ? .off : selectedCount == selectable.count ? .on : .mixed
        let subtotal = items.compactMap(\.size?.allocated).reduce(0, +)
        let isExpanded = !collapsed.contains(category)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                TriStateCheckbox(value: value, isEnabled: !selectable.isEmpty) {
                    scanModel.setGroup(items, selected: value != .on)
                }
                Image(systemName: category.systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(category.title).font(.system(size: 15, weight: .medium))
                Text("\(items.count)").font(.system(size: 13)).foregroundStyle(.tertiary)
                if category.mayContainUserData { Badge(text: "사용자 데이터 가능", tone: .caution) }
                Spacer(minLength: 4)
                Text(subtotal.bytesText)
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if isExpanded { collapsed.insert(category) } else { collapsed.remove(category) }
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "접기" : "펼치기")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)

            if isExpanded {
                Divider().padding(.leading, 10)
                ForEach(items) { candidate in
                    CandidateRow(candidate: candidate,
                                 isSelected: scanModel.selection.contains(candidate.id)) {
                        scanModel.toggle(candidate)
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
    }

    private func issuesCard(_ issues: [ScanIssue]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("접근하지 못한 위치 \(issues.count)곳 — 측정에서 빠졌습니다", systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.medium))
                .foregroundStyle(.orange)
            ForEach(issues, id: \.self) { issue in
                VStack(alignment: .leading, spacing: 1) {
                    PathText(url: issue.url)
                    Text(issue.kind.title).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.06)))
    }

    // MARK: - 하단 작업 영역

    private var actionBar: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text("선택 \(scanModel.selection.count)개").font(.system(size: 13)).foregroundStyle(.secondary)
                Text(scanModel.selectedBytes.bytesText).font(.system(size: 19, weight: .semibold).monospacedDigit())
            }
            Spacer()
            Button {
                guard let snapshot else { return }
                scanModel.apply(.dataOnly)
                guard !scanModel.selection.isEmpty else { return }
                removal = RemovalSession(snapshot: snapshot, selection: scanModel.selection, roots: library.roots)
            } label: {
                Text("초기화").font(.system(size: 17, weight: .medium)).frame(minWidth: 110, minHeight: 34)
            }
            .controlSize(.extraLarge)
            .disabled(snapshot == nil || app.isProtected || !(snapshot?.candidates.contains { $0.isSelectable && $0.category != .appBundle } ?? false))
            .help("앱은 남기고 설정·캐시 등 관련 데이터만 검토 후 휴지통으로 옮깁니다 (처음 설치한 상태로)")
            Button {
                guard let snapshot else { return }
                removal = RemovalSession(snapshot: snapshot, selection: scanModel.selection, roots: library.roots)
            } label: {
                Text("제거")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(minWidth: 190, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .disabled(snapshot == nil || scanModel.selection.isEmpty)
            .keyboardShortcut(.delete, modifiers: .command)
            .help("선택한 항목을 검토 후 휴지통으로 옮깁니다 (⌘⌫)")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private func exportList() {
        guard let snapshot else { return }
        var lines = ["# \(app.name) \(app.version ?? "") — 관련 파일 \(snapshot.candidates.count)개 · \(snapshot.totalAllocated.bytesText)",
                     "# 분류\t신뢰도\t크기\t선택\t경로"]
        for candidate in snapshot.candidates.sorted(by: { ($0.category, $0.url.path) < ($1.category, $1.url.path) }) {
            lines.append([candidate.category.title, candidate.confidence.title, candidate.size?.text ?? "-",
                          scanModel.selection.contains(candidate.id) ? "예" : "아니요", candidate.url.path].joined(separator: "\t"))
        }
        TextExport.save(lines.joined(separator: "\n") + "\n", suggestedName: "\(app.name) 관련 파일.txt")
    }

    private func rescan() {
        scanModel.scan(app, measureContainers: Permissions.hasFullDiskAccess()) { library.update(from: $0) }
    }
}

struct CandidateRow: View {
    let candidate: FileCandidate
    let isSelected: Bool
    let toggle: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("삭제", isOn: Binding(get: { isSelected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!candidate.isSelectable)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(candidate.url.lastPathComponent)
                        .font(.system(size: 14))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Badge(text: candidate.confidence.title, tone: candidate.confidence.tone)
                    if let protection = candidate.protection {
                        Badge(text: protection.title, tone: .protected)
                    } else if candidate.requiresAdmin {
                        Badge(text: "관리자 암호 필요", tone: .caution)
                    }
                }
                PathText(url: candidate.url)
                Text(candidate.evidence.map(\.title).joined(separator: " + "))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            Text(candidate.size?.text ?? "측정 안 함")
                .font(.system(size: 13.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .help(candidate.size == nil ? "측정하지 않음 — 전체 디스크 접근 권한이 없거나 보호된 시스템 앱 데이터입니다" : "디스크 할당 용량")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isHovering ? Color.primary.opacity(0.04) : .clear)
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([candidate.url]) }
            Button("경로 복사") { Clipboard.copy(candidate.url.path) }
        }
    }
}

/// 상세 화면 상단의 한 줄 안내
struct NoticeStrip<Actions: View>: View {
    let systemImage: String
    let text: String
    @ViewBuilder var actions: Actions

    init(systemImage: String, text: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.systemImage = systemImage
        self.text = text
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            actions
        }
        .font(.system(size: 13))
        .buttonStyle(.link)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.045)))
    }
}
