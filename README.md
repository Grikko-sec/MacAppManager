# Mac App Manager

macOS 앱과 관련 파일을 분석하고, 사용자가 검토한 항목만 휴지통으로 옮기는 개인용 도구.
**버전 1.4.0** — 앱 삭제(관련 파일 포함)·초기화·잔여 파일, 공간 정리(캐시·로그·개발 도구·기기 백업·Time Machine 로컬 스냅샷), 삭제 감지(Finder에서 지운 앱의 남은 파일 정리), 업데이트 확인, 시작 프로그램, 확장 프로그램(시스템·커널 확장 조회 포함), 설치 패키지(.pkg) 기록, 기본 앱, 삭제 기록·복구, 메뉴 막대, Finder·Dock에서 열기.
버전은 Xcode 프로젝트의 `MARKETING_VERSION`에서 정하며 사이드바 아래와 정보 창에 표시된다.

작업 기록(범위 결정, 기능별 동작, 보안 점검, 검증, 배포 절차): [`docs/WORKLOG.md`](docs/WORKLOG.md)

## 구조

| 경로 | 내용 |
|---|---|
| `Core/` | 엔진 Swift Package (`MacAppManagerCore`) + 테스트 |
| `MacAppManager/` | SwiftUI 앱 (Xcode 폴더 동기화 그룹) |
| `MacAppManager.xcodeproj` | 앱 프로젝트. `Core` 패키지를 로컬 참조 |

Core 구성
- `AppInventoryService` — 앱 목록, Info.plist, 아키텍처(Mach-O), 코드 서명(제조사·Team ID), App Store 영수증, 마지막 사용(Spotlight), 중복 설치
- `FileScanner` — 관련 파일 탐지 (Bundle ID·접두사·LaunchAgent 실행 파일 경로·AssociatedBundleIdentifiers·그룹 ID·Team ID·이름)
- `OwnershipValidator` / `VendorRule` / `UninstallerFinder` — 신뢰도(확정·높음·검토 필요·공유·보호), Adobe·Microsoft·Google·JetBrains 공용 구성요소 보호, 제조사 제거 도구 탐지
- `Removal.swift` — 삭제 계획, 삭제 직전 재검증, 휴지통 이동, 관리자 권한 이동, 복구
- `RemainsScanner` — 잔여 파일: 설치·실행·등록된 앱(내부 도우미 번들 포함)의 Bundle ID와 이어지지 않는 역도메인 항목, 실행 파일이 사라진 실행 항목
- `StartupItems` — LaunchAgent·LaunchDaemon·앱 로그인 항목, `launchctl`로 켜기/끄기
- `ExtensionScanner` — 설치 파일, 브라우저 확장, 앱 확장(`pluginkit`), 화면 보호기·설정 패널·플러그인 등, 시스템 확장(`systemextensionsctl`)·커널 확장(조회 전용)
- `PackageReceipts` — .pkg 설치 기록(`/var/db/receipts`), 남은 파일 확인, `pkgutil --forget`(관리자 승인)
- `SpaceCleaner` — 공간 정리 후보(캐시·로그·개발 도구·기기 백업), 소속 앱·지운 앱 판단, Time Machine 로컬 스냅샷(`tmutil`)
- `Homebrew` — Homebrew cask 설치 기록으로 brew가 설치한 앱 알아보기 (brew는 실행하지 않음)
- `UpdateChecker` — App Store 조회(Bundle ID)와 Sparkle 업데이트 피드로 새 버전 확인
- `ChangeWatcher` — FSEvents로 앱 폴더·LaunchAgents 변화를 감시, 앱 설치·삭제·업데이트 비교 (주기적 전체 스캔 없음)
- `SizeCalculator` — 할당 용량 계산 (심볼릭 링크 미추적)

## 안전 정책

- 삭제는 기본적으로 **휴지통 이동**이다. 실패해도 영구 삭제로 우회하지 않는다.
- **완전히 삭제**는 삭제 검토 창의 별도 버튼과 확인창을 거칠 때만 한다. 같은 재검증을 거치며 되돌릴 수 없다. 관리자 권한 항목은 암호 창 승인 후 인용된 경로만 지운다 (심볼릭 링크는 링크만 지워짐).
- 기본 선택은 확정·높음 등급만. Application Support·Containers·그룹 컨테이너는 사용자 데이터가 있을 수 있어 기본 미선택.
- 시스템·Apple 앱, 제조사 공용 구성요소, 심볼릭 링크는 선택할 수 없다.
- 삭제 직전 재검증: 파일 ID(볼륨+inode) 일치, 상위 경로의 실제 경로 불변, 허용된 위치의 바로 아래 항목인지.
- **관리자 권한 항목**(root 소유 앱, `/Library` 아래 항목): macOS 표준 암호 창으로 한 번 승인받아 `mv -n`으로 `~/.Trash`에 옮긴다. 경로는 인자로 넘겨 `quoted form`으로 인용하고, 대상 위치에 무엇이든(심볼릭 링크 포함) 있으면 옮기지 않는다. 이동 결과는 파일 시스템에서 다시 확인한다. SIP 해제·`rm`·덮어쓰기는 사용하지 않는다.
- 삭제 기록에서 휴지통 항목을 완전히 지울 때는 휴지통 폴더 안에 있고 옮길 때 기록한 파일(볼륨+inode)과 같은 것만 지운다.
- 설치 기록 지우기(`pkgutil --forget`)는 기록만 지우고 파일은 건드리지 않는다.
- Finder·Dock에서 받은 앱은 선택만 하고, 삭제는 검토 후 사용자가 누를 때만 한다.
- 복구는 덮어쓰지 않는다. 충돌 시 "(복구됨)" 이름으로 복구할지 묻는다. 휴지통이 비워졌으면 복구 불가로 표시한다.

## 빌드·실행

- macOS 15 이상, Xcode 최신 안정 버전
- `MacAppManager.xcodeproj`를 열고 Run, 또는 `xcodebuild -project MacAppManager.xcodeproj -scheme MacAppManager build`
- 비샌드박스 앱 (`ENABLE_APP_SANDBOX = NO`), ad-hoc 서명. Mac App Store 배포 대상 아님.
- DMG: `scripts/make-dmg.sh` — `dist/MacAppManager-<버전>.dmg`를 만든다 (앱 + 응용 프로그램 바로가기). ad-hoc 서명이라 다른 Mac에서는 처음 실행이 막힌다: 한 번 열어 본 뒤 시스템 설정 > 개인정보 보호 및 보안 > "그래도 열기". Apple Silicon·Intel 공용(Universal).
- 설치: `scripts/install.sh` — Release 빌드를 `~/Applications/MacAppManager.app`에 설치하고 실행한다. 이전 버전은 휴지통으로 옮긴다.
- 전체 디스크 접근은 **설치된 앱**에 준다. 앱의 "권한 켜기…"를 누르면 앱이 목록에 자동 추가되고(보호 파일 접근 시도로 등록) 설정이 열린다. 스위치만 켜면 된다. 빌드 폴더의 앱은 다시 빌드하면 권한이 풀린다.

## 테스트

```sh
cd Core && swift test
```

92개 테스트. 모두 임시 디렉터리와 가짜 앱·가짜 휴지통·가짜 관리자 이동으로 실행하며 실제 사용자 파일과 휴지통을 건드리지 않는다.

## 권한

- 전체 디스크 접근: 없으면 한 줄 안내가 뜨고, 다른 앱 컨테이너 용량은 측정하지 않는다(macOS 확인창 반복 방지). 읽지 못한 위치는 상세 화면에 따로 표시한다.
- 시스템·Apple 앱의 관련 데이터는 용량을 측정하지 않는다 (삭제 대상이 아니고, 측정하면 개인정보 확인창이 뜰 수 있음).
- 앱 관리: macOS가 상태를 알려주지 않아 제거할 때 결과로 확인한다. 설정 화면에서 바로 열 수 있다.
- ad-hoc 서명은 빌드마다 서명이 바뀌어 권한을 다시 허용해야 할 수 있다.

## 데이터

삭제 기록: `~/Library/Application Support/MacAppManager/History.store` (SwiftData).
외부 접속은 업데이트 화면에서 "업데이트 확인"을 누를 때만 한다 (App Store 조회에 Bundle ID, 각 앱의 업데이트 피드 주소). 받은 주소 중 https만 연다.

## 아직 지원하지 않는 기능

- 대시보드: 범위에서 제외
- 공간 정리는 사용자 데이터 폴더(Application Support·Containers), macOS 임시 파일·가상 메모리를 다루지 않는다
- 네트워크 접근 관리: 범위에서 제외
- 업데이트 자동 설치 (App Store 페이지·내려받기 주소만 연다), 앱 로그인 항목 켜기/끄기 (시스템 설정에서), 앱 확장 파일 삭제 (켜기/끄기만)
- 삭제 감지는 앱이 실행 중일 때만 동작한다 (메뉴 막대·로그인 시 자동 시작으로 유지)
- 앱 아키텍처 제거(lipo)·미사용 언어 제거: 앱 서명이 깨질 수 있어 제외
- 시스템·커널 확장 삭제 (조회만), 검색 폴더 지정·검색 민감도
- Background Services 유형 탐지, 용량 캐싱·증분 스캔, APFS 복제 파일을 고려한 실제 확보량 계산

## 라이선스

MIT — `LICENSE` 참고.
