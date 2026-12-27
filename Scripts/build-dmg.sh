#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DMG="$ROOT/build/Vyro-arm64.dmg"
STAGE="$ROOT/build/dmg-stage"

echo "==> Building release Vyro.app (arm64)..."
"$ROOT/Scripts/build-app.sh" release

APP_DIR="$ROOT/build/Vyro.app"
FRAMEWORKS="$APP_DIR/Contents/Frameworks"
mkdir -p "$FRAMEWORKS"

echo "==> Note: Full recursive dylib bundling + sandbox signing will be finalized in Phase 6."
echo "    Current script packages the arm64 Vyro.app into an installable DMG."

rm -rf "$STAGE" "$OUT_DMG"
mkdir -p "$STAGE"
cp -R "$APP_DIR" "$STAGE/Vyro.app"
ln -s /Applications "$STAGE/Applications"

hdiutil create \
  -volname "Vyro" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  "$OUT_DMG"

rm -rf "$STAGE"
echo "==> Created: $OUT_DMG"
