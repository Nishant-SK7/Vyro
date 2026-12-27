#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-debug}"
APP_DIR="$ROOT/build/Vyro.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

echo "==> Building Vyro ($CONFIG, arm64)..."
cd "$ROOT"
if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi
swift build --arch arm64 -c "$CONFIG"

BIN_DIR="$(swift build --arch arm64 -c "$CONFIG" --show-bin-path)"

echo "==> Assembling Vyro.app..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RESOURCES/Shaders"
cp "$BIN_DIR/Vyro" "$MACOS/Vyro"
chmod +x "$MACOS/Vyro"
cp "$ROOT/Config/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/Resources/Shaders/"*.glsl "$RESOURCES/Shaders/"

echo "==> Ad-hoc signing Vyro.app (non-sandboxed local dev mode when linked to Homebrew dylibs)..."
codesign --force --deep --sign - "$APP_DIR"

echo "==> Done: $APP_DIR"
