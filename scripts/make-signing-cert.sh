#!/bin/sh
# 이 Mac 전용 코드 서명 인증서를 로그인 키체인에 만든다 (한 번만 실행).
# 같은 인증서로 서명하면 다시 설치해도 macOS가 같은 앱으로 인식해 전체 디스크 접근 권한이 유지된다.
# 지우려면: 키체인 접근 > 로그인 > 내 인증서 > "MacAppManager Local Signing" 삭제
set -e
NAME="MacAppManager Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "이미 있습니다: $NAME"; exit 0
fi
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
openssl req -x509 -newkey rsa:2048 -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 3650 -nodes \
  -subj "/CN=$NAME" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  -addext "basicConstraints=critical,CA:false" 2>/dev/null
# OpenSSL 3 기본값(AES·SHA-256)은 macOS security가 못 읽으므로 예전 형식으로 만든다
openssl pkcs12 -export -out "$WORK/id.p12" -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
  -passout pass:mamlocal -name "$NAME"
security import "$WORK/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P mamlocal -T /usr/bin/codesign
echo "만들었습니다: $NAME"
echo "이제 scripts/install.sh 로 설치하세요. 처음 서명할 때 키체인 허용 창이 뜨면 '항상 허용'을 누르세요."
