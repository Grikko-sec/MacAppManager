#!/bin/sh
# Release 빌드 후 /Applications/MacAppManager.app 에 설치한다.
# 전체 디스크 접근 권한은 이 위치의 앱에 준다. (ad-hoc 서명이라 다시 설치하면 권한을 다시 켜야 할 수 있음)
set -e
cd "$(dirname "$0")/.."
DD="${TMPDIR:-/tmp}/MacAppManager-build"
if ! xcodebuild -project MacAppManager.xcodeproj -scheme MacAppManager -configuration Release \
  -derivedDataPath "$DD" build > "$DD.log" 2>&1; then
  grep -E "error:" "$DD.log" | sort -u
  echo "빌드 실패 — 설치하지 않음 (로그: $DD.log)"
  exit 1
fi
APP="$DD/Build/Products/Release/MacAppManager.app"
# 로컬 서명 인증서가 있으면 그것으로 다시 서명 (권한 유지). 없으면 ad-hoc 서명 그대로.
SIGN_NAME="MacAppManager Local Signing"
if security find-certificate -c "$SIGN_NAME" >/dev/null 2>&1; then
  codesign --force --deep --options runtime --sign "$SIGN_NAME" "$APP"
  echo "서명: $SIGN_NAME"
else
  echo "서명: ad-hoc (다시 설치하면 전체 디스크 접근 권한을 다시 켜야 함 — scripts/make-signing-cert.sh 참고)"
fi
DEST="/Applications/MacAppManager.app"
pkill -x MacAppManager || true
# 예전 설치 위치(~/Applications)의 앱도 휴지통으로 (두 개가 남지 않도록)
OLD="$HOME/Applications/MacAppManager.app"
if [ -d "$OLD" ]; then
  mv -n "$OLD" "$HOME/.Trash/MacAppManager $(date +%Y%m%d-%H%M%S)-old.app"
fi
if [ -d "$DEST" ]; then
  # 이전 버전은 휴지통으로 (영구 삭제하지 않음)
  mv -n "$DEST" "$HOME/.Trash/MacAppManager $(date +%Y%m%d-%H%M%S).app"
fi
ditto "$APP" "$DEST"
echo "설치됨: $DEST"
sleep 1
open "$DEST"
