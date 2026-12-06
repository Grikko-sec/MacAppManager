import SwiftUI
import MacAppManagerCore

/// 설정 — 권한 관리
struct SettingsView: View {
    let library: AppLibrary

    private var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("전체 디스크 접근") {
                    HStack {
                        Badge(text: library.hasFullDiskAccess ? "허용됨" : "허용 안 됨",
                              tone: library.hasFullDiskAccess ? .positive : .caution)
                        Button("권한 켜기…", action: Permissions.requestFullDiskAccess)
                        Button("다시 확인") { library.refreshPermissions() }
                    }
                }
                if !library.hasFullDiskAccess {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\"권한 켜기…\"를 누르면 이 앱이 전체 디스크 접근 목록에 자동으로 추가되고 설정 화면이 열립니다.")
                        Text("목록에서 MacAppManager 스위치를 켜고, macOS가 \"종료 후 다시 열기\"를 물으면 다시 엽니다.")
                            .foregroundStyle(.secondary)
                        HStack {
                            Text("목록에 보이지 않으면").foregroundStyle(.secondary)
                            Button("Finder에서 앱 보기", action: Permissions.revealAppInFinder)
                            Text("→ 목록으로 끌어다 놓기").foregroundStyle(.secondary)
                        }
                        LabeledContent("이 앱 위치") { PathText(url: Bundle.main.bundleURL) }
                    }
                    .font(.callout)
                }
                if Permissions.isRunningFromBuildFolder {
                    Label("빌드 폴더에서 실행 중입니다. 이 위치의 앱은 다시 빌드하면 서명이 바뀌어 권한이 풀립니다. ~/Applications 에 설치된 앱에 권한을 주세요.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                LabeledContent("앱 관리") {
                    HStack {
                        Text("macOS가 상태를 알려주지 않아 제거할 때 결과로 확인합니다")
                            .foregroundStyle(.secondary)
                        Button("설정 열기", action: Permissions.openAppManagementSettings)
                    }
                }
                LabeledContent("관리자 권한") {
                    Text("필요할 때 macOS 암호 창으로 승인 (작업마다 한 번, 휴지통 이동만 실행)")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("App Sandbox") {
                    Text(isSandboxed ? "사용 중" : "사용 안 함 — 다른 앱의 파일을 분석하기 위해 필요")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Network Extension") {
                    Text("사용 안 함 (P3에서 검토)").foregroundStyle(.secondary)
                }
                LabeledContent("백그라운드 실행") {
                    Text("사용 안 함 (P2에서 검토)").foregroundStyle(.secondary)
                }
            } header: {
                Text("권한")
            } footer: {
                Text("권한 상태는 실제 파일 접근 결과로 판단합니다. 권한이 없어도 접근 가능한 기능은 그대로 사용할 수 있습니다. SIP 해제를 요구하지 않습니다.")
            }

            Section("앱 목록을 읽지 못한 위치") {
                if library.issues.isEmpty {
                    Text("없음").foregroundStyle(.secondary)
                } else {
                    ForEach(library.issues, id: \.self) { issue in
                        VStack(alignment: .leading, spacing: 1) {
                            PathText(url: issue.url)
                            Text(issue.kind.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("데이터") {
                LabeledContent("삭제 기록 저장 위치") {
                    PathText(url: URL.applicationSupportDirectory.appending(path: "MacAppManager"))
                }
                Text("모든 분석은 이 Mac에서만 이루어지며 외부 서버로 데이터를 보내지 않습니다.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top) { PaneHeader(title: "설정") }
    }
}
