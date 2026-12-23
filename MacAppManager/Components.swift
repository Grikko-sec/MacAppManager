import AppKit
import SwiftUI
import MacAppManagerCore

/// 작은 상태 표시. 색만으로 의미를 전달하지 않도록 항상 텍스트를 쓴다.
struct Badge: View {
    enum Tone { case neutral, caution, protected, positive }

    let text: String
    var tone: Tone = .neutral

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(background, in: .capsule)
            .foregroundStyle(foreground)
    }

    private var background: Color {
        switch tone {
        case .neutral: Color.primary.opacity(0.08)
        case .caution: Color.orange.opacity(0.16)
        case .protected: Color.red.opacity(0.13)
        case .positive: Color.green.opacity(0.15)
        }
    }

    private var foreground: Color {
        switch tone {
        case .neutral: .secondary
        case .caution: .orange
        case .protected: .red
        case .positive: .green
        }
    }
}

extension Confidence {
    var tone: Badge.Tone {
        switch self {
        case .confirmed, .high: .positive
        case .review, .shared: .caution
        case .protected: .protected
        }
    }
}

/// 3상태 체크박스 (전체 / 일부 / 없음)
struct TriStateCheckbox: View {
    enum Value { case on, mixed, off }

    let value: Value
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: value == .on ? "checkmark.square.fill" : value == .mixed ? "minus.square.fill" : "square")
                .font(.system(size: 17))
                .foregroundStyle(value == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityValue(value == .on ? "선택됨" : value == .mixed ? "일부 선택" : "선택 안 됨")
    }
}

struct AppIconView: View {
    let url: URL
    var size: CGFloat = 32

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// 긴 값은 말줄임, 클릭하면 전체 값과 복사 버튼을 보여준다
struct CopyableText: View {
    let text: String
    var font: Font = .callout.monospaced()
    @State private var showsFull = false

    var body: some View {
        Button { showsFull = true } label: {
            Text(text)
                .font(font)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(text)
        .popover(isPresented: $showsFull, arrowEdge: .bottom) {
            HStack(spacing: 8) {
                Text(text).font(.callout.monospaced()).textSelection(.enabled)
                Button("복사", systemImage: "doc.on.doc") { Clipboard.copy(text) }
                    .labelStyle(.iconOnly)
                    .help("복사")
            }
            .padding(10)
            .frame(maxWidth: 520)
        }
    }
}

/// 축약 경로 + Finder 열기
struct PathText: View {
    let url: URL

    var body: some View {
        HStack(spacing: 4) {
            Text(url.abbreviatedPath)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(url.path)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Finder에서 보기")
            .accessibilityLabel("Finder에서 보기")
        }
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// 권한 부족 안내 — 한 줄로 최소화
struct PermissionStrip: View {
    let recheck: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield")
                .foregroundStyle(.orange)
            Text("전체 디스크 접근 권한 없음 · 일부 항목 측정 불가")
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("권한 켜기…", action: Permissions.requestFullDiskAccess)
                .help("이 앱이 목록에 자동으로 추가됩니다. 설정에서 MacAppManager 스위치를 켜세요.")
            Button("다시 확인", action: recheck)
        }
        .font(.system(size: 12.5))
        .buttonStyle(.link)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
    }
}

/// 각 화면 상단 제목 (제목 표시줄 대신)
struct PaneHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    init(title: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 22, weight: .bold))
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }
}

/// 텍스트를 사용자가 고른 파일로 저장한다
@MainActor
enum TextExport {
    static func save(_ text: String, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
