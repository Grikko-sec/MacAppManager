# Mac App Manager 작업 기록

macOS 앱을 관련 파일까지 찾아 휴지통으로 정리하는 개인용 앱 삭제 도구의 개발 기록이다.
무엇을 왜 만들었고, 어떻게 동작하며, 무엇을 확인했고 무엇이 남았는지를 정리한다.

- 현재 버전: **1.1.1** (2026-12-06)
- 저장소: https://github.com/Grikko-sec/MacAppManager (공개, MIT)
- 대상: macOS 15 이상, Apple Silicon·Intel 공용 (1.1.0부터)
- 규모: Swift 약 8,400줄, Core 테스트 79개

---

## 1. 범위 결정

목표는 **앱 삭제 도구**다. 앱을 지울 때 남는 설정·캐시·실행 항목까지 찾아서, 사용자가 검토한 것만 휴지통으로 옮긴다.

| 기능 | 결정 | 이유 |
|---|---|---|
| 앱 삭제 (관련 파일 포함) | 구현 | 핵심 기능 |
| 잔여 파일 (이미 지워진 앱의 흔적) | 구현 | 핵심 기능 |
| 삭제 감지 (Finder에서 지운 앱의 남은 파일) | 구현 | 앱 삭제 도구에 필요 |
| 업데이트 확인 | 구현 | 사용자가 버튼을 누를 때만 인터넷 접속 |
| 시작 프로그램 | 구현 | 앱이 남기는 실행 항목 관리 |
| 확장 프로그램 | 구현 | 브라우저 확장·플러그인·설치 파일 정리 |
| 삭제 기록·복구 | 구현 | 휴지통 이동을 되돌릴 수 있게 |
| 메뉴 막대 | 구현 | 창을 닫아도 삭제 감지 유지 |
| 대시보드 | **제외** | 삭제 도구에 필요 없음 |
| 캐시 정리 | **제외** | 삭제 도구에 집중 |
| 네트워크 접근 관리 | **제외** | 필요 없음 |

---

## 2. 버전 기록

### 1.0.0 — 첫 버전
- 앱 목록: 제조사 폴더 묶음, 검색·필터·정렬, 아키텍처·서명·App Store 여부·마지막 사용일
- 앱 상세: 큰 헤더 카드, 일반 정보, 관련 파일(분류별·신뢰도별), 빠른 선택(권장·전체·데이터만·캐시만·환경설정), 큰 "제거" 버튼
- 잔여 파일: 설치된 앱과 이어지지 않는 역도메인(com.회사.앱) 항목을 묶어서 표시
- 업데이트: App Store 조회 + Sparkle 업데이트 피드
- 시작 프로그램: LaunchAgent·LaunchDaemon·앱 로그인 항목, 켜기/끄기, 제거
- 확장 프로그램: 설치 파일, 브라우저 확장, 앱 확장, 화면 보호기, 설정 패널, 각종 플러그인, 입력기, 서비스
- 삭제 기록·복구, 설정(권한), 정보 창(GitHub 링크)
- 화면: 제목 표시줄 없는 창, 아이콘 사이드바(창 버튼이 사이드바 색 안에 위치), 목록 | 상세 2단
- 사이드바 아래 버전 표시, DMG 만들기 스크립트

### 1.1.0
- **삭제 감지**: FSEvents로 앱 폴더를 감시해 앱이 사라지면 남은 파일을 찾아 정리할지 묻는다
- 앱 설치·업데이트·삭제 시 목록 자동 갱신 (바뀐 앱만 다시 분석)
- 시작 프로그램 폴더 변경 시 목록 다시 읽기
- **메뉴 막대**: 디스크 여유 공간, 잔여 파일 결과, 업데이트 대상 수, 최근 설치·삭제 앱, 빠른 스캔, 메인 창 열기
- 설정: 삭제 감지 / 메뉴 막대 표시 / 로그인 시 자동 시작
- 보안 보강 (6장)
- DMG를 Apple Silicon·Intel 공용(Universal)으로 빌드

### 1.1.1
- 실행 시 전체 디스크 접근 권한이 없으면 3단계 안내 창 (설정 열기 → 스위치 켜기 → 다시 열기)
- DMG 안이나 임시 위치(App Translocation)에서 실행 중이면 응용 프로그램 폴더로 옮기라고 경고

---

## 3. 기능별 동작

### 3.1 앱 목록과 관련 파일 찾기
- 앱 위치: `/Applications`, `~/Applications`(사용자 앱), `/System/Applications`(조회 전용)
- 관련 파일을 찾는 근거 (`FileScanner`):
  - Bundle ID와 그 접두사, 앱 이름
  - LaunchAgent/Daemon plist의 실행 파일 경로와 `AssociatedBundleIdentifiers`
  - 그룹 컨테이너 ID, 코드 서명의 Team ID
- 신뢰도 (`OwnershipValidator`): 확정 · 높음 · 검토 필요 · 공유 · 보호
  - 제조사 공용 구성요소(Adobe·Microsoft·Google·JetBrains 등)는 "공유"로 보호
  - 시스템·Apple 앱 데이터는 선택 불가, 용량도 측정하지 않음 (측정하면 개인정보 확인창이 뜰 수 있음)
- 기본 선택은 확정·높음 등급만. Application Support·Containers 등 사용자 데이터가 있을 수 있는 곳은 기본 미선택
- 목록은 먼저 보여 주고, 번들 용량(동시 4개) → 관련 파일 용량(동시 2개) 순으로 뒤에서 계산

### 3.2 삭제 (휴지통 이동)
1. 계획 (`RemovalPlanner`): 선택한 항목, 허용된 위치의 바로 아래인지 확인
2. 검토 시트: 항목·용량·관리자 권한 필요 여부, 실행 중인 앱이 있으면 종료 요청
3. 실행 직전 재검증: 파일 ID(볼륨+inode) 일치, 상위 경로의 실제 경로 불변
4. 휴지통 이동. 관리자 권한 항목은 macOS 암호 창으로 한 번 승인받아 `mv -n`으로 옮김
5. 결과를 파일 시스템에서 다시 확인하고 기록 저장
- 복구는 덮어쓰지 않는다. 같은 이름이 있으면 "(복구됨)" 이름으로 복구할지 묻는다

### 3.3 잔여 파일 (`RemainsScanner`)
- Library 아래 항목 이름에서 역도메인 ID를 뽑는다
  - Team ID 접두사, `group.`·`groups.` 접두사, ByHost UUID를 떼고 비교
- 설치된 앱, 앱 안의 도우미 번들, 실행 중인 앱, LaunchServices에 등록된 앱의 ID와 이어지지 않으면 잔여 파일로 본다
- 실행 파일이 사라진 LaunchAgent/Daemon은 "높음"
- 같은 제조사 앱이 설치돼 있으면 "공유"로 표시
- Apple·시스템 구성요소 ID(com.apple., org.cups. 등)는 제외
- 이 Mac 실측 (읽기 전용): 약 115묶음, 약 1.7GB, 0.3초

### 3.4 삭제 감지 (1.1.0)
- `DirectoryWatcher`(FSEvents)로 앱 폴더와 LaunchAgents/LaunchDaemons 폴더를 감시한다. 이벤트는 2초씩 모아서 처리한다
- 앱 폴더 이벤트 중 목록에 영향을 주는 것만 처리한다 (`AppChanges.isRelevant`)
  - 대상: 앱 폴더, 제조사 폴더, `X.app`, `X.app/Contents`
  - 앱 내부의 다른 변경은 무시한다
- 목록을 다시 읽어 비교한다 (`AppChanges.diff`): 설치·삭제·업데이트를 구분한다. 같은 Bundle ID가 다른 위치에 있으면 이동으로 본다
- 지워진 앱은 **남아 있는 기록(AppRecord)만으로** 관련 파일을 다시 찾는다
  - 앱 번들은 이미 없으므로 앱 번들 항목은 제외한다
  - 찾은 파일이 있으면 창을 앞으로 가져와 안내한다: 남은 파일 목록 → 검토 후 제거
- 이 앱으로 지운 직후 15초 동안은 안내하지 않는다 (사용자가 이미 고른 결과이므로)
- 앱이 실행 중일 때만 동작한다. 메뉴 막대와 로그인 시 자동 시작으로 유지한다

### 3.5 업데이트 (`UpdateChecker`)
- App Store 앱: `itunes.apple.com/lookup`에 Bundle ID로 조회
- 그 외: 앱의 `SUFeedURL`(Sparkle 피드)을 받아 최신 버전을 비교한다. 버전은 숫자 단위로 비교한다 (1.10 > 1.9)
- 동시 요청 8개, 15초 제한, 쿠키·캐시 없는 세션
- "업데이트" 버튼은 App Store 페이지나 내려받기 주소를 연다. **설치는 사용자가 직접 한다**
- 둘 다 없는 앱(자체 업데이터 사용)은 "확인 불가"로 센다

### 3.6 시작 프로그램 (`StartupItems`)
- 위치: `~/Library/LaunchAgents`, `/Library/LaunchAgents`, `/Library/LaunchDaemons`, 앱 안의 `Contents/Library/LoginItems`
- 상태: `launchctl print-disabled`(사용 중지 목록), `launchctl list`(실행 중)
- 끄기: `disable` + `bootout`. 켜기: `enable` + `bootstrap`. 시스템 항목은 관리자 암호 창으로 승인받는다
- 앱 로그인 항목은 macOS가 직접 관리하므로 시스템 설정으로 안내만 한다
- 이름 아래에 종류와 식별자를 함께 표시한다. 같은 앱의 서로 다른 항목(예: 데몬 2개, 도우미 2개)이 중복처럼 보이던 문제 때문이다

### 3.7 확장 프로그램 (`ExtensionScanner`)
- 앱 확장: `pluginkit -mAvvv` 결과를 해석하고 `pluginkit -e use|ignore`로 켜고 끈다. 파일 삭제는 하지 않는다 (앱을 지워야 없어짐)
- 브라우저 확장: Chromium 계열은 `manifest.json`을 읽고 `__MSG_` 이름을 현지화한다. Firefox는 `.xpi`
- Library 아래 플러그인 폴더: 화면 보호기, 설정 패널, 인터넷·빠른 보기·Spotlight·오디오 플러그인, 입력기, 서비스
- 설치 파일: 다운로드·데스크탑 폴더의 `.dmg`, `.pkg`

### 3.8 권한
- **전체 디스크 접근**
  - 판단: 보호된 파일(시스템 TCC.db 등)을 실제로 열어 본다
  - 자동 등록: 접근을 시도하면 macOS가 이 앱을 권한 목록에 꺼진 상태로 추가한다. 그래서 "권한 켜기"를 누르면 사용자는 스위치만 켜면 된다
  - 다시 열기: 권한은 앱을 다시 열어야 적용된다
  - 재설치: ad-hoc 서명은 빌드마다 서명이 바뀌어, 다시 설치하면 권한이 풀린다. `scripts/make-signing-cert.sh`로 로컬 인증서를 만들면 유지된다
- 권한이 없어도 쓸 수 있는 기능은 그대로 동작한다. 읽지 못한 위치는 따로 표시한다
- SIP 해제를 요구하지 않는다

---

## 4. 구조

| 경로 | 내용 |
|---|---|
| `Core/` | 엔진 Swift Package (`MacAppManagerCore`) + 테스트. UI 없음 |
| `MacAppManager/` | SwiftUI 앱 (Xcode 폴더 동기화 그룹: 파일을 넣으면 자동 포함) |
| `scripts/` | 설치, DMG, 로컬 서명 인증서 |
| `docs/` | 이 문서 |

**Core**

| 파일 | 역할 |
|---|---|
| `AppInventoryService` | 앱 목록, Info.plist, Mach-O 아키텍처, 코드 서명, App Store 영수증, 마지막 사용일, 중복 설치 |
| `FileScanner` | 앱 하나의 관련 파일 찾기 |
| `OwnershipValidator` | 신뢰도, 제조사 공용 구성요소 보호, 제조사 제거 도구 찾기 |
| `RemainsScanner` | 잔여 파일 |
| `Removal` | 삭제 계획·재검증·휴지통 이동·관리자 이동·복구 |
| `StartupItems` | 시작 항목 찾기, `launchctl` 실행 |
| `ExtensionScanner` | 확장·플러그인·설치 파일 |
| `UpdateChecker` | App Store·Sparkle 업데이트 확인 |
| `ChangeWatcher` | FSEvents 감시, 앱 목록 비교 |
| `SizeCalculator` | 할당 용량 (심볼릭 링크 미추적) |

**앱**

| 파일 | 역할 |
|---|---|
| `MacAppManagerApp` | 메인 창(`Window`), 정보 창, 메뉴 막대(`MenuBarExtra`) |
| `AppState` | 메인 창과 메뉴 막대가 함께 쓰는 상태, 변경 감지 처리, 삭제 후 갱신 |
| `ContentView` / `SidebarSection` | 사이드바와 화면 전환 |
| `AppLibrary` / `AppListView` / `AppDetailView` / `AppScanModel` | 응용 프로그램 |
| `RemainsModel` / `RemainsViews` | 잔여 파일 |
| `UpdatesView` / `StartupView` / `ExtensionsView` | 각 메뉴 (모델 포함) |
| `RemovalSession` / `RemovalSheet` | 삭제 검토·실행 |
| `HistoryModels` / `HistoryView` | 삭제 기록 (SwiftData) |
| `BackgroundViews` | 남은 파일 안내 창, 메뉴 막대 화면 |
| `FullDiskAccessSheet` / `Permissions` / `SettingsView` | 권한 안내와 설정 |
| `AboutView` | 정보 창 |

데이터: 삭제 기록은 `~/Library/Application Support/MacAppManager/History.store`에 저장한다.

---

## 5. 안전 원칙

- 삭제는 **휴지통 이동만** 한다. 실패해도 영구 삭제로 우회하지 않는다 (`rm` 사용 안 함)
- 사용자가 검토한 항목만 옮긴다. 기본 선택은 보수적으로 한다
- 시스템·Apple 앱, 제조사 공용 구성요소, 심볼릭 링크는 선택할 수 없다
- 실행 직전에 다시 검증한다 (파일 ID, 상위 경로)
- 외부 접속은 업데이트 확인 버튼을 누를 때만 한다. 그 외 분석은 모두 이 Mac에서만 한다
- 테스트는 임시 폴더와 가짜 앱으로 한다. 실제로 쓰는 앱을 테스트로 지우지 않는다

---

## 6. 보안 점검 (1.1.0)

| 항목 | 결과 |
|---|---|
| 관리자 명령의 셸 주입 | 안전. 경로·이름은 인자로 넘기고 `quoted form of`로 인용한다. `'; rm -rf x` 같은 이름으로 생성 명령을 확인했다 |
| 업데이트 피드의 주소 | **수정**. 받은 주소를 그대로 열어 `file://` 등으로 로컬 파일이 실행될 수 있었다 → `https`만 연다 (테스트 추가) |
| 관리자 이동의 대상 경로 | **수정**. 이동 직전에 휴지통 쪽에 링크를 만들면 다른 폴더로 옮겨질 틈이 있었다 → 대상에 무엇이든(링크 포함) 있으면 옮기지 않는다 (임시 폴더에서 확인) |
| 관리자 이동 부분 실패 | **수정**. 일부만 실패해도 전부 실패로 표시하던 것 → 항목마다 파일 시스템으로 확인한다 (테스트 추가) |
| XML 외부 엔터티 | 안전. Foundation `XMLParser` 기본값(외부 엔터티 해석 안 함) |
| 다른 외부 프로그램 실행 | `launchctl`, `pluginkit`, `osascript`, `open`만 고정 경로·인자 배열로 실행한다 |
| 비밀 정보·개인 정보 | 저장소에 없음 (비밀번호·토큰·이메일·이름 검색) |
| 서명 인증서 스크립트 | 개인 키는 권한이 제한된 임시 폴더에 만들고 끝나면 지운다 |

공개 전에 개인 기획 문서를 커밋 기록 전체에서 빼고, 깨끗한 기록으로 새 공개 저장소를 만들었다.

---

## 7. 검증 기록

**자동 테스트 (79개, `cd Core && swift test`)**

| 묶음 | 개수 | 주요 내용 |
|---|---|---|
| ScannerTests | 13 | 관련 파일 근거, 이름이 비슷한 다른 앱 구분, 심볼릭 링크 |
| OwnershipTests | 14 | 신뢰도, 공용 구성요소 보호, Apple 앱 보호 |
| RemovalTests | 14 | 휴지통 이동, 재검증, 관리자 이동·취소·부분 실패, 복구 충돌 |
| RemainsTests | 10 | ID 추출, 설치·실행·등록 앱 제외, 실행 파일 없는 항목 |
| InventoryTests | 7 | 앱 목록, 중복 설치, 웹 앱 |
| UpdateTests | 5 | 버전 비교, 피드 해석, 가짜 네트워크, https만 허용 |
| ExtensionTests | 4 | pluginkit 해석, 브라우저 확장 |
| StartupTests | 4 | 시작 항목 찾기, 상태 해석 |
| ChangeWatcherTests | 4 | 설치·삭제·업데이트·이동 구분, 이벤트 경로 선별, 실제 FSEvents, 지워진 앱의 남은 파일 |
| SizeCalculatorTests | 4 | 할당 용량, 링크 미추적 |

**실제 화면·실제 데이터로 확인한 것**
- 앱 목록, 제조사 폴더 묶음, 사이드바(창 버튼 위치), 버전 표시
- 잔여 파일 실측 (읽기 전용)
- 시작 프로그램 목록 (68개), 업데이트 화면
- **삭제 감지 전체 흐름**: 테스트용 가짜 앱을 휴지통으로 옮김 → 감지 → 남은 파일 안내 → 삭제 검토 → 캐시·환경설정 2개 휴지통 이동. Application Support는 기본 미선택으로 남았다
- 전체 디스크 접근 안내 창 (DMG 안에서 실행해 임시 위치 경고까지)
- DMG: 내용(앱 + 응용 프로그램 바로가기), 버전, 서명 확인, Universal(arm64 + x86_64)

**아직 실제로 해 보지 않은 것**
- 업데이트 확인을 실제 인터넷으로 실행 (가짜 네트워크 테스트만)
- 시작 프로그램 켜기/끄기를 실제 항목에 실행, 관리자 암호 창
- 잔여 파일·확장 프로그램·시작 항목 화면에서 실제 파일 삭제
- 확장 프로그램 결과 화면 (다운로드 폴더 접근 확인창에서 멈춤)
- 메뉴 막대 창, 로그인 시 자동 시작
- 다른 Mac에서 설치, Intel Mac에서 실행

---

## 8. 빌드·설치·배포

```sh
# 테스트
cd Core && swift test

# 이 Mac에 설치: Release 빌드 → ~/Applications/MacAppManager.app (이전 버전은 휴지통으로)
./scripts/install.sh

# DMG: dist/MacAppManager-<버전>.dmg (Universal)
./scripts/make-dmg.sh

# (한 번만) 로컬 서명 인증서: 다시 설치해도 전체 디스크 접근 권한 유지
./scripts/make-signing-cert.sh
```

새 버전 배포 순서
1. `MacAppManager.xcodeproj/project.pbxproj`의 `MARKETING_VERSION`을 올린다 (사이드바·정보 창에 자동 표시)
2. `cd Core && swift test`
3. `./scripts/make-dmg.sh`
4. 커밋 → `git tag -a vX.Y.Z` → `git push && git push origin vX.Y.Z`
5. `gh release create vX.Y.Z dist/MacAppManager-X.Y.Z.dmg --latest`

다른 Mac에서 처음 열 때: ad-hoc 서명이라 실행이 막힌다. 한 번 열어 본 뒤 시스템 설정 > 개인정보 보호 및 보안 > "그래도 열기". 앱은 응용 프로그램 폴더로 옮긴 뒤 실행해야 권한이 유지된다.

---

## 9. 해결한 주요 문제

| 문제 | 원인 | 해결 |
|---|---|---|
| 빌드가 실패했는데 예전 앱이 설치됨 | 설치 스크립트가 빌드 실패를 확인하지 않음 | 빌드 실패 시 중단하고 오류 출력 |
| 권한을 켰는데 "없음"으로 표시 | 사용자 TCC.db가 이 macOS에 없음 / 권한은 다시 열어야 적용 | 여러 보호 파일로 판단, 다시 열기 안내 |
| 다시 설치하면 권한이 풀림 | ad-hoc 서명은 빌드마다 서명이 바뀜 | 로컬 서명 인증서 스크립트 |
| 잔여 파일에 `group.com.microsoft` 등 오탐 | Team ID 접두사와 group 접두사를 떼는 순서 | Team ID → group 순서로 제거 |
| pluginkit 버전 `((null))` 오해석 | 첫 괄호 기준이 아니었음 | 첫 `(` 기준으로 해석 |
| 시작 프로그램 중복처럼 보임 | 실제로 서로 다른 항목(데몬 2개 등) | 종류·식별자 부제목 표시 |
| 창 버튼이 사이드바 색과 어긋남 | 사이드바가 창 모서리까지 채워지지 않음 | 사이드바를 제목 표시줄 영역까지 확장 |
| FSEvents 경로 불일치 (테스트) | FSEvents는 `/private/var/…` 실제 경로로 알려 줌 | 감시 폴더를 `realpath`로 비교 |
| 다른 Mac 첫 실행 안내가 틀림 | macOS 15부터 우클릭 > 열기 우회가 막힘 | "그래도 열기" 안내로 수정 |
| Intel Mac에서 실행 불가 | Release 빌드가 arm64만 | DMG를 Universal로 빌드 |

---

## 10. 알려진 제한

- 공증(notarization)이 없다. 다른 Mac에서는 첫 실행 때 "그래도 열기"가 필요하다
- 업데이트는 확인만 하고 설치는 사용자가 직접 한다
- 앱 로그인 항목은 시스템 설정에서만 켜고 끌 수 있다
- 앱 확장은 켜고 끄기만 된다
- 삭제 감지는 앱이 실행 중일 때만 동작한다
- 용량 캐싱, 바뀐 부분만 다시 찾는 증분 스캔, APFS 복제 파일을 고려한 실제 확보량 계산은 없다
- 확장 프로그램 화면은 전체 디스크 접근 권한이 없으면 다운로드·데스크탑 폴더 접근 확인창을 띄운다

## 11. 다음 작업 후보

1. 7장의 "아직 실제로 해 보지 않은 것" 확인 (특히 시작 프로그램 켜기/끄기, 업데이트 확인)
2. 다른 Mac·Intel Mac 설치 확인
3. 공증 (Apple Developer 계정 필요) — 첫 실행 경고 제거
4. 용량 분석 결과 캐싱 (앱이 많을 때 시작 속도)
