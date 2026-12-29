#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DMG="$ROOT/build/Vyro-arm64.dmg"
STAGE="$ROOT/build/dmg-stage"

echo "==> Building standalone release Vyro.app (arm64, bundled libmpv + ffmpeg/ffprobe)..."
BUNDLE_DEPS=1 "$ROOT/Scripts/build-app.sh" release

APP_DIR="$ROOT/build/Vyro.app"

echo "==> Smoke-testing bundled helpers with clean loader paths..."
DYLD_LIBRARY_PATH="" DYLD_FALLBACK_LIBRARY_PATH="" "$APP_DIR/Contents/Helpers/ffmpeg" -version | head -n 1
DYLD_LIBRARY_PATH="" DYLD_FALLBACK_LIBRARY_PATH="" "$APP_DIR/Contents/Helpers/ffprobe" -version | head -n 1

echo "==> Staging DMG..."
rm -rf "$STAGE" "$OUT_DMG"
mkdir -p "$STAGE"
cp -R "$APP_DIR" "$STAGE/Vyro.app"
ln -s /Applications "$STAGE/Applications"

echo "==> Creating compressed Vyro-arm64.dmg..."
hdiutil create \
  -volname "Vyro" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$OUT_DMG"

rm -rf "$STAGE"

echo "==> Verifying DMG integrity..."
hdiutil verify "$OUT_DMG"

echo "==> Sizes:"
du -sh "$APP_DIR" "$APP_DIR/Contents/Frameworks" "$APP_DIR/Contents/Helpers"
ls -lh "$OUT_DMG"
echo "==> Created: $OUT_DMG"

