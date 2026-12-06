import SwiftUI
import MacAppManagerCore

struct AppListView: View {
    @Bindable var library: AppLibrary
    let remains: RemainsModel
    @Binding var mode: AppsView.Mode
    @Binding var removal: RemovalSession?
    @FocusState private var isListFocused: Bool
    @FocusState private var isSearchFocused: Bool
    @State private var isSearching = false
    @State private var collapsedFolders: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            header
            if !library.hasFullDiskAccess {
                PermissionStrip { library.refreshPermissions() }
            }
            Divider()
            if mode == .apps {
                list
                Divider()
                footer
            } else {
                RemainsListView(model: remains, library: library, removal: $removal)
            }
        }
    }

    // MARK: - 머리글

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("응용 프로그램").font(.system(size: 22, weight: .bold))
                Spacer()
                Button("새로 고침", systemImage: "arrow.clockwise") {
                    Task { await library.reload() }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(library.isLoading)
                .help("앱 목록 다시 읽기")
            }

            HStack(spacing: 10) {
                Picker("보기", selection: $mode) {
                    Text("Apps").tag(AppsView.Mode.apps)
                    Text("Remains").tag(AppsView.Mode.remains)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.large)
                .fixedSize()

                Spacer(minLength: 4)

                Button {
                    toggleSearch()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(isSearching || !library.searchText.isEmpty ? Color.accentColor : .primary)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("f", modifiers: .command)
                .help("검색 (⌘F)")
                .accessibilityLabel("검색")

                Menu {
                    Picker("필터", selection: $library.filter) {
                        ForEach(AppLibrary.Filter.allCases) { filter in
                            Text("\(filter.title) (\(library.count(for: filter)))").tag(filter)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: library.filter == .all
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("필터: \(library.filter.title)")

                Menu {
                    Picker("정렬", selection: $library.sortOrder) {
                        ForEach(AppLibrary.SortOrder.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("\(library.sortOrder.title) \(Image(systemName: "chevron.down"))")
                        .fontWeight(.medium)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("정렬 기준")
            }

            if isSearching || !library.searchText.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("이름, Bundle ID, 제조사", text: $library.searchText)
                        .textFieldStyle(.plain)
                        .focused($isSearchFocused)
                        .onSubmit { isListFocused = true }
                        .onExitCommand { closeSearch() }
                    if !library.searchText.isEmpty {
                        Button("지우기", systemImage: "xmark.circle.fill") { library.searchText = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                    Button("닫기") { closeSearch() }
                        .buttonStyle(.link)
                }
                .font(.system(size: 14))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06)))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private func toggleSearch() {
        withAnimation(.easeInOut(duration: 0.15)) {
            if isSearching && library.searchText.isEmpty {
                isSearching = false
            } else {
                isSearching = true
            }
        }
        if isSearching { isSearchFocused = true }
    }

    private func closeSearch() {
        withAnimation(.easeInOut(duration: 0.15)) {
            library.searchText = ""
            isSearching = false
        }
        isListFocused = true
    }

    // MARK: - 목록

    private var list: some View {
        // 키보드 이동은 화면 순서(폴더 묶음 포함, 접힌 폴더 제외)를 따른다
        let apps = library.visibleRows.flatMap { row -> [AppRecord] in
            switch row {
            case .app(let app): [app]
            case .folder(let url, let children): collapsedFolders.contains(url.path) ? [] : children
            }
        }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    if library.filter != .all {
                        HStack {
                            Text("\(library.filter.title) · \(apps.count)개")
                            Spacer()
                            Button("필터 해제") { library.filter = .all }.buttonStyle(.link)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                    }
                    ForEach(library.visibleRows) { row in
                        switch row {
                        case .app(let app):
                            appCard(app)
                        case .folder(let url, let children):
                            FolderCard(url: url, apps: children,
                                       size: children.compactMap(library.totalSize(of:)).reduce(0, +),
                                       isExpanded: !collapsedFolders.contains(url.path),
                                       isChecked: folderCheckedBinding(children),
                                       toggleExpanded: {
                                           withAnimation(.easeInOut(duration: 0.15)) {
                                               if collapsedFolders.contains(url.path) { collapsedFolders.remove(url.path) }
                                               else { collapsedFolders.insert(url.path) }
                                           }
                                       }) {
                                ForEach(children) { appCard($0, nested: true) }
                            }
                        }
                    }
                }
                .padding(10)
            }
            .focusable()
            .focused($isListFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { moveFocus(by: 1, in: apps, proxy: proxy) }
            .onKeyPress(.upArrow) { moveFocus(by: -1, in: apps, proxy: proxy) }
            .onKeyPress(.space) {
                guard let app = library.app(id: library.focusedID), !app.isProtected else { return .ignored }
                checkedBinding(app).wrappedValue.toggle()
                return .handled
            }
            .overlay {
                if library.isLoading && library.apps.isEmpty {
                    ProgressView("앱 목록을 불러오는 중…")
                } else if library.visibleApps.isEmpty && !library.searchText.isEmpty {
                    ContentUnavailableView.search(text: library.searchText)
                } else if library.visibleApps.isEmpty && !library.isLoading {
                    ContentUnavailableView("해당하는 앱 없음", systemImage: "app.dashed",
                                           description: Text(library.filter.title))
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, let id = library.addDropped(url) else { return false }
            library.focusedID = id
            return true
        }
    }

    private func appCard(_ app: AppRecord, nested: Bool = false) -> some View {
        AppCard(app: app,
                size: library.totalSize(of: app),
                isRunning: library.isRunning(app),
                isDuplicate: library.duplicateIDs.contains(app.id),
                isFocused: library.focusedID == app.id,
                isNested: nested,
                isChecked: checkedBinding(app))
            .id(app.id)
            .onTapGesture {
                library.focusedID = app.id
                isListFocused = true
            }
    }

    private func folderCheckedBinding(_ apps: [AppRecord]) -> Binding<Bool> {
        let removable = apps.filter { !$0.isProtected }
        return Binding {
            !removable.isEmpty && removable.allSatisfy { library.checkedIDs.contains($0.id) }
        } set: { checked in
            for app in removable {
                if checked { library.checkedIDs.insert(app.id) } else { library.checkedIDs.remove(app.id) }
            }
        }
    }

    private func checkedBinding(_ app: AppRecord) -> Binding<Bool> {
        Binding {
            library.checkedIDs.contains(app.id)
        } set: { checked in
            if checked { library.checkedIDs.insert(app.id) } else { library.checkedIDs.remove(app.id) }
        }
    }

    private func moveFocus(by offset: Int, in apps: [AppRecord], proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !apps.isEmpty else { return .ignored }
        let current = apps.firstIndex { $0.id == library.focusedID } ?? (offset > 0 ? -1 : apps.count)
        let next = min(max(current + offset, 0), apps.count - 1)
        library.focusedID = apps[next].id
        proxy.scrollTo(apps[next].id)
        return .handled
    }

    // MARK: - 바닥글

    private var footer: some View {
        HStack(spacing: 8) {
            if !library.checkedIDs.isEmpty {
                let checked = library.checkedApps
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(checked.count)개 앱 선택").font(.callout.weight(.medium))
                    Text(checked.compactMap(library.totalSize(of:)).reduce(0, +).bytesText)
                        .foregroundStyle(.secondary)
                }
                Button("해제") { library.checkedIDs = [] }.buttonStyle(.link)
                Spacer()
                Button("검토 후 제거…") {
                    removal = RemovalSession(apps: checked, measureContainers: library.hasFullDiskAccess,
                                             roots: library.roots)
                }
                .buttonStyle(.borderedProminent)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("전체 \(library.apps.count)개 · \(library.totalSize.bytesText)")
                    if library.isAnalyzing {
                        Text("분석 중 \(library.analysisCurrent ?? "앱 번들") · \(library.analysisDone)/\(library.analysisTotal)")
                            .lineLimit(1)
                    } else if let date = library.lastInventoryDate {
                        Text("최근 스캔 \(date.formatted(date: .omitted, time: .shortened))")
                    }
                }
                .foregroundStyle(.secondary)
                Spacer()
                if library.isAnalyzing {
                    ProgressView(value: Double(library.analysisDone), total: Double(max(library.analysisTotal, 1)))
                        .frame(width: 70)
                        .controlSize(.small)
                }
            }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct AppCard: View {
    let app: AppRecord
    let size: Int64?
    let isRunning: Bool
    let isDuplicate: Bool
    let isFocused: Bool
    var isNested = false
    @Binding var isChecked: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Toggle("삭제 대상", isOn: $isChecked)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(app.isProtected)
                .help(app.isProtected ? "시스템 앱은 삭제할 수 없습니다" : "일괄 삭제 대상으로 선택")
            AppIconView(url: app.url, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(app.version ?? "버전 정보 없음")
                    if isRunning { Text("· 실행 중").foregroundStyle(.green) }
                    if app.isProtected { Text("· 보호") }
                    if isDuplicate { Text("· 중복 설치").foregroundStyle(.orange) }
                }
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let size {
                Text(size.bytesText)
                    .font(.system(size: 13.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.mini)
                    .accessibilityLabel("용량 계산 중")
            }
        }
        .padding(.leading, isNested ? 30 : 12)
        .padding(.trailing, 12)
        .padding(.vertical, isNested ? 9 : 11)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isFocused ? Color.accentColor.opacity(0.16)
                      : isHovering ? Color.primary.opacity(0.06) : Color.primary.opacity(isNested ? 0 : 0.025))
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isFocused ? [.isSelected, .isButton] : .isButton)
    }
}

/// 제조사 폴더 카드: 폴더 머리글 + 펼치면 안의 앱들
private struct FolderCard<Children: View>: View {
    let url: URL
    let apps: [AppRecord]
    let size: Int64
    let isExpanded: Bool
    @Binding var isChecked: Bool
    let toggleExpanded: () -> Void
    @ViewBuilder var children: Children
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                Toggle("폴더 전체 선택", isOn: $isChecked)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(apps.allSatisfy(\.isProtected))
                    .help("폴더 안의 앱 전체를 일괄 삭제 대상으로 선택")
                AppIconView(url: url, size: 42)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                VStack(alignment: .leading, spacing: 3) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(1)
                    Text("폴더 · 앱 \(apps.count)개")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(size.bytesText)
                    .font(.system(size: 13.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggleExpanded)
            .onHover { isHovering = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(isExpanded ? "접기" : "펼치기")

            if isExpanded {
                children
            }
        }
        .padding(.bottom, isExpanded ? 4 : 0)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isHovering ? Color.primary.opacity(0.05) : Color.primary.opacity(0.025))
        )
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.06)))
    }
}
