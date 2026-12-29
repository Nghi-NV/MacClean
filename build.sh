#!/bin/bash
# Build MacClean.app  —  ./build.sh [--universal] [--open | --install]
set -euo pipefail
cd "$(dirname "$0")"

BUILD_FLAGS=()
ACTION=""
for arg in "$@"; do
  case "$arg" in
    --universal) BUILD_FLAGS+=(--arch arm64 --arch x86_64) ;;
    --open|--install) ACTION="$arg" ;;
    *) echo "Usage: $0 [--universal] [--open | --install]" >&2; exit 1 ;;
  esac
done

swift build -c release ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"}
BIN_DIR=$(swift build -c release ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"} --show-bin-path)

APP=build/MacClean.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MacClean" "$APP/Contents/MacOS/"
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
if [ "$ACTION" = "--open" ]; then open "$APP"; fi
if [ "$ACTION" = "--install" ]; then
  osascript -e 'tell application id "com.lumi.macclean" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x MacClean >/dev/null || break; sleep 0.5; done
  rm -rf /Applications/MacClean.app
  ditto "$APP" /Applications/MacClean.app
  open /Applications/MacClean.app
  echo "✅ /Applications/MacClean.app"
fi
