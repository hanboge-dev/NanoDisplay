#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-1.0.0}"
APP_BUNDLE="$ROOT_DIR/NanoDisplay.app"
DMG_NAME="NanoDisplay-v${VERSION}-AppleSilicon.dmg"
DMG_OUT="${DMG_OUTPUT_DIR:-$ROOT_DIR}/$DMG_NAME"
STAGING_DIR="$(mktemp -d /tmp/nanodisplay-dmg.XXXXXX)"

trap 'rm -rf "$STAGING_DIR"' EXIT

# Build a clean Ad-hoc signed release bundle (never embeds personal dev certificates)
echo "[1/3] Building clean NanoDisplay.app..."
CODESIGN_IDENTITY="-" "$ROOT_DIR/Scripts/build_app.sh"

echo "[2/3] Preparing DMG staging folder (NanoDisplay.app + Applications symlink)..."
cp -R "$APP_BUNDLE" "$STAGING_DIR/NanoDisplay.app"
ln -s /Applications "$STAGING_DIR/Applications"

echo "[3/3] Creating compressed macOS installer DMG: $DMG_OUT ..."
rm -f "$DMG_OUT"
hdiutil create \
    -volname "NanoDisplay" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_OUT"

echo "Done! Installer ready at: $DMG_OUT"
ls -lh "$DMG_OUT"
