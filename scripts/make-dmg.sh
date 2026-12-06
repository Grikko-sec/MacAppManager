#!/bin/sh
# Release 빌드 후 dist/MacAppManager-<버전>.dmg 를 만든다. (앱 + 응용 프로그램 폴더 바로가기)
set -e
cd "$(dirname "$0")/.."
DD="${TMPDIR:-/tmp}/MacAppManager-dmg-build"
# Apple Silicon + Intel 공용(Universal) 빌드
if ! xcodebuild -project MacAppManager.xcodeproj -scheme MacAppManager -configuration Release \
  -derivedDataPath "$DD" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build > "$DD.log" 2>&1; then
  grep -E "error:" "$DD.log" | sort -u
  echo "빌드 실패 (로그: $DD.log)"
  exit 1
fi
APP="$DD/Build/Products/Release/MacAppManager.app"
SIGN_NAME="MacAppManager Local Signing"
if security find-certificate -c "$SIGN_NAME" >/dev/null 2>&1; then
  codesign --force --deep --options runtime --sign "$SIGN_NAME" "$APP"
fi
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/MacAppManager-dmg.XXXXXX")
ditto "$APP" "$STAGE/MacAppManager.app"
ln -s /Applications "$STAGE/Applications"

mkdir -p dist
OUT="dist/MacAppManager-$VERSION.dmg"
if [ -e "$OUT" ]; then
  echo "이미 있음: $OUT (지우거나 버전을 올린 뒤 다시 실행)"
  exit 1
fi
hdiutil create -volname "Mac App Manager $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$OUT" >/dev/null
echo "만들어짐: $OUT"
