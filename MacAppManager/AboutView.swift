import AppKit
import SwiftUI

/// 앱 정보 창 (앱 메뉴 > Mac App Manager 정보)
struct AboutView: View {
    static let githubUser = "Grikko-sec"
    static let githubURL = URL(string: "https://github.com/\(githubUser)")!

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "버전 \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 128, height: 128)
                    .accessibilityHidden(true)
                Text("Mac App Manager").font(.system(size: 24, weight: .semibold))
                Text(version).font(.system(size: 14)).foregroundStyle(.secondary)
            }
            .padding(.top, 24)
            .padding(.bottom, 22)

            Divider()

            HStack(spacing: 12) {
                aboutButton("GitHub") { NSWorkspace.shared.open(Self.githubURL) }
                aboutButton("데이터 폴더") {
                    NSWorkspace.shared.open(URL.applicationSupportDirectory.appending(path: "MacAppManager"))
                }
                aboutButton("앱 위치") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
            }
            .padding(22)

            Link(destination: Self.githubURL) {
                Label("github.com/\(Self.githubUser)", systemImage: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 15, weight: .medium))
            }
            .padding(.bottom, 20)

            Divider()

            VStack(spacing: 6) {
                Text("Copyright © 2026 \(Self.githubUser). All rights reserved.")
                Text("모든 분석은 이 Mac에서만 이루어지며 외부 서버로 데이터를 보내지 않습니다.")
            }
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(18)
        }
        .frame(width: 480)
    }

    private func aboutButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }
}
