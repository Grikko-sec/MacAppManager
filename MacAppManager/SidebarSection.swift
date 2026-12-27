import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case applications, cleanup, updates, startup, extensions, packages, defaultApps, history, settings

    var id: Self { self }

    /// 사이드바 상단 메뉴 (설정은 하단에 따로 배치)
    static let main: [SidebarSection] = [.applications, .cleanup, .updates, .startup, .extensions, .packages, .defaultApps, .history]

    var title: String {
        switch self {
        case .applications: "응용 프로그램"
        case .cleanup: "공간 정리"
        case .updates: "업데이트"
        case .startup: "시작 프로그램"
        case .extensions: "확장 프로그램"
        case .packages: "설치 패키지"
        case .defaultApps: "기본 앱"
        case .history: "삭제 기록"
        case .settings: "설정"
        }
    }

    var systemImage: String {
        switch self {
        case .applications: "square.grid.2x2"
        case .cleanup: "internaldrive"
        case .updates: "arrow.down.circle"
        case .startup: "power"
        case .extensions: "puzzlepiece.extension"
        case .packages: "archivebox"
        case .defaultApps: "arrow.up.forward.app"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }

}

/// 아이콘 아래 메뉴명이 있는 좁은 사이드바
struct IconSidebar: View {
    @Binding var selection: SidebarSection

    var body: some View {
        VStack(spacing: 4) {
            ForEach(SidebarSection.main) { button(for: $0) }
            Spacer(minLength: 8)
            button(for: .settings)
            Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.horizontal, 10)
        .padding(.top, 52)      // 창 버튼(신호등) 자리 — 버튼이 사이드바 색 안에 오도록 사이드바를 창 모서리까지 채운다
        .padding(.bottom, 14)
        .frame(width: 140)
        .frame(maxHeight: .infinity)
        .background(
            LinearGradient(colors: [Color.accentColor.opacity(0.24), Color.accentColor.opacity(0.10)],
                           startPoint: .top, endPoint: .bottom)
        )
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1)
        }
        .ignoresSafeArea(.container, edges: [.top, .bottom])
    }

    private func button(for section: SidebarSection) -> some View {
        SidebarButton(section: section, isSelected: selection == section) {
            withAnimation(.easeInOut(duration: 0.15)) { selection = section }
        }
    }
}

private struct SidebarButton: View {
    let section: SidebarSection
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 25, weight: isSelected ? .semibold : .regular))
                    .frame(height: 30)
                Text(section.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? Color.primary.opacity(0.13) : isHovering ? Color.primary.opacity(0.06) : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? Color.primary.opacity(0.12) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
