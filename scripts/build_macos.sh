#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$PROJECT_DIR/dist-flutter"

mkdir -p "$DIST_DIR"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "========================================================"
  echo "[LOI] Khong the build muc tieu macOS tren he dieu hanh $(uname -s)."
  echo "Flutter va Xcode chi ho tro bien dich ung dung macOS khi chay tren macOS."
  echo "========================================================"
  exit 1
fi

cd "$PROJECT_DIR"

PUBSPEC_VER_LINE="$(grep -E '^version:' "$PROJECT_DIR/pubspec.yaml" | head -n 1 | awk '{print $2}' | tr -d '\r')"
APP_VERSION="${PUBSPEC_VER_LINE%%+*}"
if [[ "$PUBSPEC_VER_LINE" == *"+"* ]]; then
  APP_BUILD_NUMBER="${PUBSPEC_VER_LINE##*+}"
else
  APP_BUILD_NUMBER="1"
fi
if [ -z "$APP_VERSION" ]; then
  APP_VERSION="1.3.0"
fi

echo "========================================================"
echo " DONG GOI BAN CAI DAT MACOS CHO DIEN VIEN MXH (v${APP_VERSION}+${APP_BUILD_NUMBER})"
echo "========================================================"

rm -rf "$PROJECT_DIR/build/symbols/macos"
mkdir -p "$PROJECT_DIR/build/symbols/macos"

echo "[1/4] Chuan bi cau hinh Flutter macOS Release (Obfuscated)..."
flutter build macos --release --config-only --obfuscate --split-debug-info="$PROJECT_DIR/build/symbols/macos" \
  --build-name="$APP_VERSION" \
  --build-number="$APP_BUILD_NUMBER" \
  --dart-define=APP_VERSION="$APP_VERSION" \
  --dart-define=APP_BUILD_NUMBER="$APP_BUILD_NUMBER"

echo "[2/4] Bien dich ung dung macOS (ban phan phoi truc tiep cho Google Drive)..."
XCODE_LOG="$PROJECT_DIR/build/xcodebuild.log"
set +e
xcodebuild -workspace macos/Runner.xcworkspace \
  -scheme Runner \
  -configuration Release \
  -derivedDataPath "$PROJECT_DIR/build/macos" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGN_STYLE=Manual \
  PROVISIONING_PROFILE="" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  DEVELOPMENT_TEAM="" \
  CODE_SIGN_ENTITLEMENTS="" \
  build 2>&1 | tee "$XCODE_LOG"
XCODE_EXIT=${PIPESTATUS[0]}
set -e

if [ "$XCODE_EXIT" -ne 0 ]; then
  echo "::error::xcodebuild that bai voi ma loi $XCODE_EXIT"
  grep -E "error:|BUILD FAILED|fatal error|Undefined symbols|Command .* failed" "$XCODE_LOG" | tail -n 25 | while IFS= read -r line; do
    echo "::error::$line"
  done
  exit "$XCODE_EXIT"
fi

APP_PATH="$PROJECT_DIR/build/macos/Build/Products/Release/agent_mxh_auto.app"
if [ ! -d "$APP_PATH" ]; then
  APP_PATH="$(find "$PROJECT_DIR/build/macos" -maxdepth 5 -type d -name "*.app" | head -n 1)"
fi
if [ -z "$APP_PATH" ] || [ ! -d "$APP_PATH" ]; then
  echo "::error::Khong tim thay goi .app sau khi bien dich xcodebuild!"
  exit 1
fi

echo "[3/4] Ky ad-hoc va dong goi DMG + ZIP trong dist-flutter/..."
DMG_OUT="$DIST_DIR/MXH-Tu-Dong-macOS-${APP_VERSION}.dmg"
ZIP_OUT="$DIST_DIR/MXH-Tu-Dong-macOS-${APP_VERSION}.zip"
rm -f "$DMG_OUT" "$ZIP_OUT"

DMG_STAGE="$PROJECT_DIR/build/macos_dmg_stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP_PATH" "$DMG_STAGE/Diễn viên MXH.app"
# Ky ad-hoc toan bo bundle (frameworks + binary) de chay muot tren Apple Silicon (M1/M2/M3/M4)
codesign --force --deep --sign - "$DMG_STAGE/Diễn viên MXH.app"
ln -s /Applications "$DMG_STAGE/Applications"

hdiutil create \
  -volname "Dien vien MXH ${APP_VERSION}" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$DMG_OUT"

ditto -c -k --sequesterRsrc --keepParent "$DMG_STAGE/Diễn viên MXH.app" "$ZIP_OUT"
rm -rf "$DMG_STAGE"

echo "[4/4] Cap nhat manifest phat hanh (version.json)..."
python3 "$SCRIPT_DIR/generate_version_manifest.py" --app-dir "$PROJECT_DIR" --dist-dir "$DIST_DIR"

echo "========================================================"
echo " HOAN TAT DONG GOI MACOS (v${APP_VERSION}+${APP_BUILD_NUMBER})!"
echo " DMG: $DMG_OUT"
echo " ZIP: $ZIP_OUT"
echo "========================================================"
