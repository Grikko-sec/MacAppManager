import AppKit
import Observation
import SwiftUI
import MacAppManagerCore

/// 설치 패키지(.pkg) 기록과 Homebrew cask
@MainActor @Observable
final class PackagesModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all, missing, apps
        var id: Self { self }
        var title: String {
            switch self {
            case .all: "전체"
            case .missing: "파일 없음"
            case .apps: "앱 포함"
            }
        }
    }

    private(set) var receipts: [PackageReceipt] = []
    private(set) var contents: [String: ReceiptContents] = [:]
    private(set) var casks: [HomebrewCask] = []
    private(set) var isLoading = false
    private(set) var isForgetting = false
    private(set) var loaded = false
    var errorMessage: String?
    var focusedID: PackageReceipt.ID?
    var searchText = ""
    var filter: Filter = .all

    func loadIfNeeded() {
        guard !loaded, !isLoading else { return }
        reload()
    }

    func reload() {
        isLoading = true
        Task {
            let receipts = await Task.detached { PackageReceipts.list() }.value
            let casks = await Task.detached { Homebrew.casks() }.value
            self.receipts = receipts
            self.casks = casks
            contents = await PackageReceipts.contents(of: receipts)
            if let focusedID, !receipts.contains(where: { $0.id == focusedID }) { self.focusedID = nil }
            isLoading = false
            loaded = true
        }
    }

    var visibleReceipts: [PackageReceipt] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return receipts.filter { receipt in
            switch filter {
            case .all: break
            case .missing: guard contents[receipt.id]?.status == .missing else { return false }
            case .apps: guard contents[receipt.id]?.bundles.contains(where: { $0.pathExtension == "app" }) == true else { return false }
            }
            return query.isEmpty || receipt.id.localizedCaseInsensitiveContains(query)
        }
    }

    var missingReceipts: [PackageReceipt] { receipts.filter { contents[$0.id]?.status == .missing } }

    func receipt(id: PackageReceipt.ID?) -> PackageReceipt? { receipts.first { $0.id == id } }

    /// 앱 번들을 설치한 기록
    func receipts(for app: AppRecord) -> [String] {
        PackageReceipts.receipts(containing: app.url, in: contents)
    }

    func cask(for app: AppRecord, roots: ScanRoots) -> HomebrewCask? {
        Homebrew.cask(for: app.url, in: casks, applicationDirectories: roots.applicationDirectories)
    }

    /// 기록만 지운다. 설치된 파일은 그대로 둔다. 지운 뒤 다시 읽어 실제로 사라졌는지 확인한다.
    func forget(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        isForgetting = true
        Task {
            let result: Result<Void, Error> = await Task.detached { Result { try PackageReceipts.forget(ids) } }.value
            let remaining = Set(await Task.detached { PackageReceipts.list(includeApple: true).map(\.id) }.value)
            isForgetting = false
            if case .failure(let error) = result, error as? PackageReceiptError == .cancelled {
                return
            }
            let failed = ids.filter { remaining.contains($0) }
            if !failed.isEmpty {
                errorMessage = "\(failed.count)개 기록을 지우지 못했습니다: " + failed.prefix(3).joined(separator: ", ")
            }
            reload()
        }
    }
}

extension ReceiptContents.Status {
    var title: String {
        switch self {
        case .installed: "설치됨"
        case .partial: "일부 남음"
        case .missing: "파일 없음"
        case .empty: "파일 기록 없음"
        }
    }

    var tone: Badge.Tone {
        switch self {
        case .installed: .positive
        case .partial: .neutral
        case .missing: .caution
        case .empty: .neutral
        }
    }
}

/// 설치 패키지: 목록 | 상세
struct PackagesView: View {
    @Bindable var model: PackagesModel
    @State private var isSearching = false
    @State private var confirmsBulkForget = false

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
                if let receipt = model.receipt(id: model.focusedID) {
                    PackageDetailView(receipt: receipt, contents: model.contents[receipt.id], model: model)
                        .id(receipt.id)
                } else {
                    IntroPanel(systemImage: "archivebox",
                               title: "설치 패키지",
                               message: ".pkg 설치 프로그램이 남긴 설치 기록입니다.\n앱을 지운 뒤에도 기록은 남습니다. 기록된 파일이 모두 없는 기록은 정리할 수 있습니다.") {
                        EmptyView()
                    }
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { model.loadIfNeeded() }
        .alert("설치 기록을 지우지 못했습니다",
               isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("확인") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .alert("파일 없는 설치 기록 \(model.missingReceipts.count)개를 지울까요?", isPresented: $confirmsBulkForget) {
            Button("기록 지우기", role: .destructive) { model.forget(model.missingReceipts.map(\.id)) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("기록된 위치에 파일이 하나도 없는 기록입니다. 설치 기록(pkgutil)만 지우며 파일은 건드리지 않습니다. 관리자 암호가 필요합니다.\n\n설치 후 파일을 다른 위치로 옮기는 패키지도 있어, 일부 업데이트 도구가 이 기록으로 설치 여부를 확인할 수 있습니다.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("설치 패키지").font(.system(size: 22, weight: .bold))
                Spacer()
                Button("새로 고침", systemImage: "arrow.clockwise") { model.reload() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(model.isLoading)
            }
            Picker("보기", selection: $model.filter) {
                ForEach(PackagesModel.Filter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            SearchField(text: $model.searchText, isSearching: $isSearching, prompt: "패키지 ID")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(model.visibleReceipts) { receipt in
                    PackageCard(receipt: receipt, contents: model.contents[receipt.id],
                                isFocused: model.focusedID == receipt.id)
                        .onTapGesture { model.focusedID = receipt.id }
                }
            }
            .padding(10)
        }
        .overlay {
            if model.isLoading && !model.loaded {
                ProgressView("설치 기록을 읽는 중…")
            } else if model.visibleReceipts.isEmpty && !model.isLoading {
                ContentUnavailableView("설치 기록 없음", systemImage: "archivebox")
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("전체 \(model.receipts.count)개 · 파일 없음 \(model.missingReceipts.count)개")
                .foregroundStyle(.secondary)
            Spacer()
            if model.isForgetting {
                ProgressView().controlSize(.small)
            } else if !model.missingReceipts.isEmpty {
                Button("파일 없는 기록 지우기…") { confirmsBulkForget = true }
                    .disabled(model.isLoading)
            }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct PackageIcon: View {
    let contents: ReceiptContents?
    let size: CGFloat

    var body: some View {
        if let app = contents?.bundles.first(where: { $0.pathExtension == "app" && FileManager.default.fileExists(atPath: $0.path) }) {
            AppIconView(url: app, size: size)
        } else {
            Image(systemName: "archivebox")
                .font(.system(size: size * 0.5, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

private struct PackageCard: View {
    let receipt: PackageReceipt
    let contents: ReceiptContents?
    let isFocused: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            PackageIcon(contents: contents, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(receipt.id)
                    .font(.system(size: 14.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text([receipt.version.map { "버전 \($0)" }, receipt.installDate?.formatted(date: .abbreviated, time: .omitted)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let status = contents?.status {
                Badge(text: status.title, tone: status.tone)
            }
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

private struct PackageDetailView: View {
    let receipt: PackageReceipt
    let contents: ReceiptContents?
    let model: PackagesModel
    @State private var confirmsForget = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 22) {
                        PackageIcon(contents: contents, size: 128)
                        VStack(alignment: .leading, spacing: 12) {
                            CopyableText(text: receipt.id, font: .system(size: 20, weight: .semibold))
                            Divider()
                            HStack {
                                Text("상태").foregroundStyle(.secondary)
                                Spacer()
                                if let status = contents?.status { Badge(text: status.title, tone: status.tone) }
                            }
                            .font(.system(size: 14.5))
                        }
                    }
                    .padding(22)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08)))

                    if contents?.status == .missing {
                        NoticeStrip(systemImage: "info.circle",
                                    text: "기록된 위치에 파일이 하나도 없습니다. 이미 제거되었거나, 설치 후 다른 위치로 옮겨진 패키지입니다.")
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        Text("일반").font(.system(size: 18, weight: .semibold)).padding(.bottom, 6)
                        row("버전", receipt.version ?? "확인 불가")
                        row("설치일", receipt.installDate?.shortText ?? "확인 불가")
                        row("설치 프로그램", receipt.installProcess ?? "확인 불가")
                        row("파일", contents.map { "\($0.totalFiles)개 중 \($0.existingFiles)개 남음" } ?? "확인 중")
                        HStack {
                            Text("설치 위치").foregroundStyle(.secondary)
                            Spacer(minLength: 20)
                            PathText(url: receipt.rootURL())
                        }
                        .font(.system(size: 14.5))
                        .padding(.vertical, 9)
                    }

                    if let bundles = contents?.bundles, !bundles.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("설치한 번들 \(bundles.count)개").font(.system(size: 18, weight: .semibold))
                            VStack(spacing: 0) {
                                ForEach(bundles, id: \.self) { url in
                                    let exists = FileManager.default.fileExists(atPath: url.path)
                                    HStack(spacing: 8) {
                                        Text(url.lastPathComponent).font(.system(size: 14)).lineLimit(1)
                                        if !exists { Badge(text: "없음", tone: .caution) }
                                        Spacer(minLength: 8)
                                        PathText(url: url.deletingLastPathComponent())
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .contextMenu {
                                        if exists {
                                            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                        }
                                        Button("경로 복사") { Clipboard.copy(url.path) }
                                    }
                                    Divider()
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
            Divider()
            HStack(spacing: 12) {
                Button("파일 목록 내보내기…") { exportFiles() }
                    .controlSize(.large)
                Spacer()
                Button {
                    confirmsForget = true
                } label: {
                    Text("설치 기록 지우기").font(.system(size: 17, weight: .semibold)).frame(minWidth: 170, minHeight: 30)
                }
                .controlSize(.extraLarge)
                .disabled(model.isForgetting)
                .help("pkgutil --forget — 기록만 지우고 설치된 파일은 그대로 둡니다")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .alert("\(receipt.id) 설치 기록을 지울까요?", isPresented: $confirmsForget) {
            Button("기록 지우기", role: .destructive) { model.forget([receipt.id]) }
            Button("취소", role: .cancel) {}
        } message: {
            Text(contents?.status == .missing
                 ? "설치 기록(pkgutil)만 지우며 파일은 건드리지 않습니다. 관리자 암호가 필요합니다."
                 : "아직 남아 있는 파일이 있습니다. 기록을 지워도 파일은 그대로 남고, 이후 이 패키지의 파일 목록을 확인할 수 없게 됩니다. 관리자 암호가 필요합니다.")
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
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

    private func exportFiles() {
        let receipt = receipt
        Task {
            guard let files = try? await Task.detached(operation: { try PackageReceipts.files(of: receipt.id) }).value else {
                model.errorMessage = "파일 목록을 읽지 못했습니다"
                return
            }
            let root = receipt.rootURL()
            let lines = files.map { root.appending(path: $0).path }
            let header = "# \(receipt.id) \(receipt.version ?? "") — 파일 \(files.count)개\n"
            TextExport.save(header + lines.joined(separator: "\n") + "\n", suggestedName: "\(receipt.id).txt")
        }
    }
}
