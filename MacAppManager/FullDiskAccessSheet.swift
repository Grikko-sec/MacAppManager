import SwiftUI

/// 실행 시 전체 디스크 접근 권한이 없으면 띄우는 안내
struct FullDiskAccessSheet: View {
    let library: AppLibrary
    let close: () -> Void
    @AppStorage(FullDiskAccessSheet.skipKey) private var skip = false

    static let skipKey = "skipFullDiskAccessPrompt"

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 44))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 6) {
                    Text("전체 디스크 접근 권한이 필요합니다").font(.system(size: 20, weight: .semibold))
                    Text("권한이 없으면 다른 앱의 컨테이너·그룹 컨테이너 등 일부 위치를 읽지 못해 남은 파일을 빠뜨리거나 용량을 측정하지 못합니다. 다운로드·데스크탑 폴더에 접근할 때마다 macOS 확인창이 뜰 수도 있습니다.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if Permissions.isRunningFromTemporaryLocation {
                Label("지금 디스크 이미지(DMG) 또는 임시 위치에서 실행 중입니다. 이 상태에서 준 권한은 유지되지 않습니다. 앱을 응용 프로그램 폴더로 옮긴 뒤 다시 여세요.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                step(1, "설정을 엽니다. 이 앱이 목록에 자동으로 추가됩니다.") {
                    Button("시스템 설정 열기", action: Permissions.requestFullDiskAccess)
                        .buttonStyle(.borderedProminent)
                }
                step(2, "목록에서 MacAppManager 스위치를 켭니다.") {
                    Button("목록에 없으면: Finder에서 앱 보기", action: Permissions.revealAppInFinder)
                        .buttonStyle(.link)
                        .help("Finder에 보이는 앱을 설정의 목록으로 끌어다 놓으세요")
                }
                step(3, "앱을 다시 열어야 권한이 적용됩니다. macOS가 \"종료 후 다시 열기\"를 물으면 눌러도 됩니다.") {
                    Button("다시 열기", action: Permissions.relaunch)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))

            HStack {
                Toggle("다시 묻지 않기", isOn: $skip).toggleStyle(.checkbox)
                Spacer()
                Text("권한은 설정 화면에서도 켤 수 있습니다.").font(.callout).foregroundStyle(.secondary)
                Button("나중에", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        // 설정에서 돌아오면 다시 확인하고, 이미 적용됐으면 닫는다
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            library.refreshPermissions()
            if library.hasFullDiskAccess { close() }
        }
    }

    private func step(_ number: Int, _ text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor.opacity(0.2)))
            VStack(alignment: .leading, spacing: 6) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                action()
            }
        }
    }
}
