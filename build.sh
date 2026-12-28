#!/bin/bash
# Build MacClean.app  —  ./build.sh [--open | --install]
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP=build/MacClean.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MacClean "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
[ -f Resources/AppIcon.icns ] || swift scripts/make_icon.swift Resources
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# Sign with a stable identity so macOS remembers granted permissions across rebuilds
# (ad-hoc signatures change every build → privacy prompts again). Override with SIGN_ID=...
if [ -z "${SIGN_ID:-}" ]; then
  IDS=$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development" || true)
  SIGN_ID=$(echo "$IDS" | { grep "$(id -F)" || true; } | head -1 | awk '{print $2}')
  [ -n "$SIGN_ID" ] || SIGN_ID=$(echo "$IDS" | head -1 | awk '{print $2}')
fi
codesign --force --deep -s "${SIGN_ID:--}" "$APP"

echo "✅ $APP"
if [ "${1:-}" = "--open" ]; then open "$APP"; fi
if [ "${1:-}" = "--install" ]; then
  osascript -e 'tell application id "com.lumi.macclean" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x MacClean >/dev/null || break; sleep 0.5; done
  rm -rf /Applications/MacClean.app
  ditto "$APP" /Applications/MacClean.app
  open /Applications/MacClean.app
  echo "✅ /Applications/MacClean.app"
fi
