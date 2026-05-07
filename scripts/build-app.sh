#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUILD_FILE="$ROOT/.build-number"
if [[ -f "$BUILD_FILE" ]]; then
  BUILD_NUMBER="$(<"$BUILD_FILE")"
else
  BUILD_NUMBER=0
fi
BUILD_NUMBER=$((BUILD_NUMBER + 1))
printf '%s\n' "$BUILD_NUMBER" > "$BUILD_FILE"

VERSION="0.0.$BUILD_NUMBER"
APP_NAME="Global Memory Assistant $VERSION"
APP_ID="local.global-memory-assistant.build-$BUILD_NUMBER"

swift build -c release

APP_DIR="$ROOT/dist/$APP_NAME.app"
LATEST_APP="$ROOT/dist/Global Memory Assistant Latest.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RESOURCES"

cp "$ROOT/.build/release/GlobalMemoryAssistant" "$MACOS/GlobalMemoryAssistant"
cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $APP_ID" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string $APP_NAME" "$CONTENTS/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$CONTENTS/Info.plist"

xattr -cr "$APP_DIR"
xattr -d com.apple.FinderInfo "$APP_DIR" 2>/dev/null || true
xattr -d 'com.apple.fileprovider.fpfs#P' "$APP_DIR" 2>/dev/null || true
xattr -d com.apple.macl "$APP_DIR" 2>/dev/null || true
xattr -dr com.apple.provenance "$APP_DIR" 2>/dev/null || true
xattr -dr com.apple.FinderInfo "$APP_DIR" 2>/dev/null || true
xattr -dr 'com.apple.fileprovider.fpfs#P' "$APP_DIR" 2>/dev/null || true
xattr -dr com.apple.macl "$APP_DIR" 2>/dev/null || true
/usr/bin/codesign --force --deep --sign - "$APP_DIR" >/dev/null
/usr/bin/codesign --verify --deep "$APP_DIR" >/dev/null
rm -f "$LATEST_APP"
ln -s "$(basename "$APP_DIR")" "$LATEST_APP"

if [[ "${SKIP_OPEN:-0}" != "1" ]]; then
  /usr/bin/pkill -x GlobalMemoryAssistant 2>/dev/null || true
  /usr/bin/open "$APP_DIR" --args --register-permissions
fi

echo "$APP_DIR"
