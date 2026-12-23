import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// 파일 형식·링크를 열 기본 앱 (Launch Services)
@MainActor @Observable
final class DefaultAppsModel {
    struct Entry: Identifiable, Hashable {
        enum Target: Hashable {
            case type(UTType)
            case scheme(String)
        }

        let id: String
        let title: String
        let detail: String
        let target: Target
    }

    struct Group: Identifiable {
        let id: String
        let title: String
        let systemImage: String
        let entries: [Entry]
    }

    static func type(_ title: String, _ type: UTType, _ extensions: String) -> Entry {
        Entry(id: "type:" + type.identifier, title: title, detail: extensions, target: .type(type))
    }

    static let groups: [Group] = [
        Group(id: "web", title: "웹·메일", systemImage: "globe", entries: [
            Entry(id: "scheme:https", title: "웹 브라우저", detail: "http, https 링크", target: .scheme("https")),
            Entry(id: "scheme:mailto", title: "메일", detail: "mailto 링크", target: .scheme("mailto")),
            type("웹 페이지", .html, ".html .htm"),
        ]),
        Group(id: "documents", title: "문서", systemImage: "doc.text", entries: [
            type("PDF", .pdf, ".pdf"),
            type("텍스트", .plainText, ".txt"),
            type("서식 있는 텍스트", .rtf, ".rtf"),
            type("마크다운", UTType("net.daringfireball.markdown") ?? .plainText, ".md"),
            type("CSV", .commaSeparatedText, ".csv"),
            type("JSON", .json, ".json"),
            type("Word 문서", UTType("org.openxmlformats.wordprocessingml.document") ?? .data, ".docx"),
            type("Excel 문서", UTType("org.openxmlformats.spreadsheetml.sheet") ?? .data, ".xlsx"),
            type("PowerPoint 문서", UTType("org.openxmlformats.presentationml.presentation") ?? .data, ".pptx"),
        ]),
        Group(id: "images", title: "이미지", systemImage: "photo", entries: [
            type("JPEG", .jpeg, ".jpg .jpeg"),
            type("PNG", .png, ".png"),
            type("HEIC", .heic, ".heic"),
            type("GIF", .gif, ".gif"),
            type("WebP", .webP, ".webp"),
            type("SVG", .svg, ".svg"),
        ]),
        Group(id: "media", title: "동영상·음악", systemImage: "play.rectangle", entries: [
            type("MPEG-4 동영상", .mpeg4Movie, ".mp4"),
            type("QuickTime 동영상", .quickTimeMovie, ".mov"),
            type("MKV 동영상", UTType(filenameExtension: "mkv") ?? .movie, ".mkv"),
            type("MP3 음악", .mp3, ".mp3"),
            type("AAC·M4A 음악", .mpeg4Audio, ".m4a"),
            type("WAV 오디오", .wav, ".wav"),
        ]),
        Group(id: "archives", title: "압축·코드", systemImage: "doc.zipper", entries: [
            type("ZIP 압축", .zip, ".zip"),
            type("디스크 이미지", .diskImage, ".dmg"),
            type("Swift 소스", .swiftSource, ".swift"),
            type("Python 스크립트", .pythonScript, ".py"),
            type("셸 스크립트", .shellScript, ".sh"),
        ]),
    ]

    /// 사용자가 확장자로 추가한 형식
    private(set) var customEntries: [Entry] = []
    private(set) var revision = 0
    var errorMessage: String?

    func addCustom(extension raw: String) -> Bool {
        let ext = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard !ext.isEmpty, !ext.contains("/"), let type = UTType(filenameExtension: ext) else { return false }
        let entry = Self.type(type.localizedDescription ?? ".\(ext)", type, ".\(ext)")
        if !customEntries.contains(entry) { customEntries.insert(entry, at: 0) }
        return true
    }

    func defaultApp(for entry: Entry) -> URL? {
        _ = revision
        switch entry.target {
        case .type(let type): return NSWorkspace.shared.urlForApplication(toOpen: type)
        case .scheme(let scheme): return URL(string: "\(scheme):").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        }
    }

    /// 열 수 있는 앱 (중복 경로 제거, 이름순)
    func candidates(for entry: Entry) -> [URL] {
        let urls: [URL] = switch entry.target {
        case .type(let type): NSWorkspace.shared.urlsForApplications(toOpen: type)
        case .scheme(let scheme): URL(string: "\(scheme):").map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? []
        }
        var seen: Set<String> = []
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    func setDefault(_ app: URL, for entry: Entry) {
        Task {
            do {
                switch entry.target {
                case .type(let type): try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
                case .scheme(let scheme): try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
                }
            } catch {
                // 사용자가 시스템 확인 창에서 취소한 경우도 여기로 온다
                if (error as NSError).code != NSUserCancelledError {
                    errorMessage = error.localizedDescription
                }
            }
            revision += 1
        }
    }
}

extension URL {
    /// 앱 표시 이름 (.app 제외)
    var displayName: String { FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "") }
}

struct DefaultAppsView: View {
    @Bindable var model: DefaultAppsModel
    @State private var newExtension = ""
    @State private var invalidExtension = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !model.customEntries.isEmpty {
                        section(DefaultAppsModel.Group(id: "custom", title: "추가한 형식", systemImage: "plus.circle",
                                                       entries: model.customEntries))
                    }
                    ForEach(DefaultAppsModel.groups) { section($0) }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
        }
        .alert("기본 앱을 바꾸지 못했습니다",
               isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("확인") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("기본 앱").font(.system(size: 22, weight: .bold))
                Text("파일을 두 번 클릭하거나 링크를 열 때 사용할 앱입니다. 웹 브라우저·메일은 macOS가 한 번 더 확인합니다.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer()
            TextField("확장자 (예: epub)", text: $newExtension)
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
                .onSubmit(addExtension)
            Button("형식 추가", action: addExtension)
                .disabled(newExtension.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .alert("알 수 없는 확장자입니다", isPresented: $invalidExtension) { Button("확인") {} }
    }

    private func addExtension() {
        if model.addCustom(extension: newExtension) { newExtension = "" } else { invalidExtension = true }
    }

    private func section(_ group: DefaultAppsModel.Group) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(group.title, systemImage: group.systemImage).font(.system(size: 16, weight: .semibold))
            VStack(spacing: 0) {
                ForEach(group.entries) { entry in
                    DefaultAppRow(entry: entry, model: model)
                    if entry.id != group.entries.last?.id { Divider().padding(.leading, 12) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
        }
    }
}

private struct DefaultAppRow: View {
    let entry: DefaultAppsModel.Entry
    let model: DefaultAppsModel

    var body: some View {
        let current = model.defaultApp(for: entry)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.system(size: 14.5, weight: .medium))
                Text(entry.detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Menu {
                ForEach(model.candidates(for: entry), id: \.self) { app in
                    Button {
                        model.setDefault(app, for: entry)
                    } label: {
                        Text(app.displayName + (app.standardizedFileURL == current?.standardizedFileURL ? "  ✓" : ""))
                    }
                }
                Divider()
                Button("다른 앱 선택…") {
                    let panel = NSOpenPanel()
                    panel.directoryURL = URL(filePath: "/Applications")
                    panel.allowedContentTypes = [.applicationBundle]
                    panel.prompt = "기본 앱으로 지정"
                    if panel.runModal() == .OK, let app = panel.url { model.setDefault(app, for: entry) }
                }
            } label: {
                HStack(spacing: 6) {
                    if let current { AppIconView(url: current, size: 18) }
                    Text(current?.displayName ?? "지정 안 됨")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}
