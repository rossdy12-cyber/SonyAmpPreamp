#!/usr/bin/env bash
set -uo pipefail

STORE_URL="https://navidrome.nas-server.co.uk"
TOKEN="${SIDESTORE_UPLOAD_TOKEN:?set SIDESTORE_UPLOAD_TOKEN}"
VERSION="1.0.11"
BUNDLE_ID="com.ross.crimsonkeys"
APP_NAME="CrimsonKeys"

cd "$(dirname "$0")"
LOG="/tmp/crimsonkeys_build.log"

set +e
(
  set -e
  command -v xcodegen >/dev/null 2>&1 || brew install xcodegen
  xcodegen generate
  xcodebuild \
    -project "${APP_NAME}.xcodeproj" \
    -target "${APP_NAME}" \
    -configuration Release \
    -sdk iphoneos \
    SYMROOT="$PWD/build" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    build
  APP_PATH="build/Release-iphoneos/${APP_NAME}.app"
  test -d "$APP_PATH/PlugIns/CrimsonKeysKeyboard.appex"
  rm -rf out && mkdir -p out/Payload
  cp -R "$APP_PATH" out/Payload/
  ( cd out && zip -qry "${APP_NAME}.ipa" Payload )
  python3 - <<'PY'
import plistlib, zipfile
path = 'out/CrimsonKeys.ipa'
with zipfile.ZipFile(path) as z:
    app = 'Payload/CrimsonKeys.app/'
    main = plistlib.loads(z.read(app + 'Info.plist'))
    ext_path = app + 'PlugIns/CrimsonKeysKeyboard.appex/'
    ext = plistlib.loads(z.read(ext_path + 'Info.plist'))
    assert main['CFBundleIdentifier'] == 'com.ross.crimsonkeys'
    assert ext['CFBundleIdentifier'] == 'com.ross.crimsonkeys.keyboard'
    assert main['CFBundleShortVersionString'] == ext['CFBundleShortVersionString'] == '1.0.11'
    assert main['CFBundleVersion'] == ext['CFBundleVersion'] == '12'
    assert ext['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.keyboard-service'
    assert ext['NSExtension']['NSExtensionAttributes']['RequestsOpenAccess'] is False
    executable = ext['CFBundleExecutable']
    assert any(name == ext_path + executable for name in z.namelist())
    print('IPA verified: matching app/extension versions, embedded keyboard service and no-open-access privacy setting.')
PY
) > "$LOG" 2>&1
BUILD_STATUS=$?

tail -c 8000 "$LOG" || true
{ echo "----- context (last 30 lines) -----"; tail -n 30 "$LOG"; echo; echo "===== SWIFT ERRORS ====="; grep -E "error:" "$LOG" | tail -n 50; echo "===== END ERRORS ====="; } > /tmp/cm_tail.log 2>/dev/null
curl -fsSL -X POST -H "X-Upload-Token: $TOKEN" --data-binary @/tmp/cm_tail.log \
  "$STORE_URL/sidestore-api/upload?buildLog=1" || true

if [ "$BUILD_STATUS" -ne 0 ]; then
  echo "BUILD FAILED ($BUILD_STATUS)"
  exit "$BUILD_STATUS"
fi

echo "=== Upload to TrueNAS for signing ==="
curl -fsSL -X POST \
  -H "X-Upload-Token: $TOKEN" \
  -H "Content-Type: application/octet-stream" \
  --data-binary @"out/${APP_NAME}.ipa" \
  "$STORE_URL/sidestore-api/upload?bundleId=${BUNDLE_ID}&version=${VERSION}&name=Crimson%20Keys" \
  | tee out/publish.json
echo
curl -fsSL "$STORE_URL/sidestore-api/verify-ipa?bundleId=${BUNDLE_ID}" || true
echo
