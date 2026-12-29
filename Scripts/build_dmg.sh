#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-1.0.1}"
APP_BUNDLE="${APP_BUNDLE_OVERRIDE:-$ROOT_DIR/NanoDisplay.app}"
DMG_NAME="${DMG_NAME_OVERRIDE:-NanoDisplay-v${VERSION}-Universal.dmg}"
DMG_OUT="${DMG_OUTPUT_DIR:-$ROOT_DIR}/$DMG_NAME"
VOL_NAME="NanoDisplay"
STAGING_DIR="$(mktemp -d /tmp/nanodisplay-dmg.XXXXXX)"
RW_DMG="/tmp/nanodisplay-rw-${VERSION}-$$.dmg"

cleanup() {
    if [[ -d "/Volumes/$VOL_NAME" ]]; then
        hdiutil detach "/Volumes/$VOL_NAME" -quiet -force 2>/dev/null || true
    fi
    rm -rf "$STAGING_DIR" "$RW_DMG"
}
trap cleanup EXIT

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
    echo "[1/5] Building clean Universal NanoDisplay.app..."
    BUILD_UNIVERSAL=1 CODESIGN_IDENTITY="-" "$ROOT_DIR/Scripts/build_app.sh"
else
    echo "[1/5] Using pre-built app bundle: $APP_BUNDLE"
fi

echo "[2/5] Preparing staging folder & rendering Retina HiDPI vector installer background..."
mkdir -p "$STAGING_DIR/.background"
cp -R "$APP_BUNDLE" "$STAGING_DIR/NanoDisplay.app"
ln -s /Applications "$STAGING_DIR/Applications"

export TMPDIR="${TMPDIR:-/tmp}"
mkdir -p /tmp/dl-modcache

BG_1X="$STAGING_DIR/.background/bg.png"
BG_2X="$STAGING_DIR/.background/bg@2x.png"
BG_TIFF="$STAGING_DIR/.background/background.tiff"

swift -module-cache-path /tmp/dl-modcache - "$BG_1X" "$BG_2X" <<'SWIFT'
import AppKit
import CoreGraphics

func renderCanvas(scale: Int, outPath: String) {
    let ptW: CGFloat = 540
    let ptH: CGFloat = 340
    let pxW = Int(ptW) * scale
    let pxH = Int(ptH) * scale

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let rawCtx = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = rawCtx.cgContext
    // Map logical points (0..540, 0..340, top-left origin) cleanly onto (pxW x pxH) pixels
    ctx.translateBy(x: 0, y: CGFloat(pxH))
    ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Clean subtle light ceramic canvas
    let bgColors = [
        NSColor(srgbRed: 0.980, green: 0.984, blue: 0.992, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.946, green: 0.953, blue: 0.968, alpha: 1.0).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: ptH), options: [])
    }

    // Pure CoreGraphics vector arrow (118x73 pt, infinite sharpness at 1x & 2x Retina)
    // Starting near NanoDisplay's upper-right and pointing cleanly at Applications' top-left corner
    let drawX: CGFloat = 230
    let drawY: CGFloat = 63
    let drawW: CGFloat = 118
    let s = drawW / 318.0

    ctx.saveGState()
    ctx.translateBy(x: drawX, y: drawY)
    ctx.scaleBy(x: s, y: s)

    // Solid unified slate-graphite tone (zero double-alpha seam at arrowhead junction)
    let strokeColor = NSColor(srgbRed: 0.345, green: 0.380, blue: 0.435, alpha: 1.0).cgColor
    ctx.setStrokeColor(strokeColor)
    ctx.setLineWidth(30.5)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Smooth circular arc from tail over apex down into the arrowhead tip
    let arcPath = CGMutablePath()
    let center = CGPoint(x: 105, y: 151)
    let radius: CGFloat = 129.5
    arcPath.addArc(
        center: center,
        radius: radius,
        startAngle: -133.0 * .pi / 180.0,
        endAngle: 6.0 * .pi / 180.0,
        clockwise: false
    )
    ctx.addPath(arcPath)
    ctx.strokePath()

    // Crisp 90-degree round-capped chevron centered cleanly at tip
    let tip = CGPoint(x: 233.5, y: 170.5)
    let headPath = CGMutablePath()
    headPath.move(to: CGPoint(x: tip.x - 63.5, y: tip.y - 61.5))
    headPath.addLine(to: tip)
    headPath.addLine(to: CGPoint(x: tip.x + 63.5, y: tip.y - 61.5))
    ctx.addPath(headPath)
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    rep.size = NSSize(width: ptW, height: ptH)
    let png = rep.representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: outPath))
}

renderCanvas(scale: 1, outPath: CommandLine.arguments[1])
renderCanvas(scale: 2, outPath: CommandLine.arguments[2])
SWIFT

sips -s dpiWidth 72 -s dpiHeight 72 "$BG_1X" >/dev/null
sips -s dpiWidth 144 -s dpiHeight 144 "$BG_2X" >/dev/null
tiffutil -cathidpicheck "$BG_1X" "$BG_2X" -out "$BG_TIFF" >/dev/null
rm -f "$BG_1X" "$BG_2X"

echo "[3/5] Creating temporary read-write DMG to configure Finder layout..."
rm -f "$RW_DMG" "$DMG_OUT"
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDRW \
    -size 40m \
    "$RW_DMG"

echo "[4/5] Mounting & styling DMG window (540x340, NanoDisplay -> Applications)..."
if [[ -d "/Volumes/$VOL_NAME" ]]; then
    hdiutil detach "/Volumes/$VOL_NAME" -quiet -force 2>/dev/null || true
    sleep 1
fi
MOUNT_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
MOUNT_DEV="$(echo "$MOUNT_OUT" | awk '/\/Volumes\// {print $1; exit}')"
MOUNT_DIR="/Volumes/$VOL_NAME"
sleep 1

osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOL_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {320, 220, 860, 560}
        set theViewOptions to the icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to 92
        set text size of theViewOptions to 13
        set background picture of theViewOptions to file ".background:background.tiff"
        set position of item "NanoDisplay.app" of container window to {178, 186}
        set position of item "Applications" of container window to {362, 186}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT

sync
hdiutil detach "$MOUNT_DEV" -quiet || hdiutil detach "$MOUNT_DIR" -quiet -force

echo "[5/5] Compressing final read-only DMG: $DMG_OUT ..."
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_OUT"

echo "Done! Installer ready at: $DMG_OUT"
ls -lh "$DMG_OUT"
