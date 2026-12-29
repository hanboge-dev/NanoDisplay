#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="NanoDisplay"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "[1/4] Building release binary..."
cd "$ROOT_DIR"
export TMPDIR="${TMPDIR:-/tmp}"
mkdir -p /tmp/dl-modcache /tmp/dl-swiftpm /tmp/dl-build
export CLANG_MODULE_CACHE_PATH="/tmp/dl-modcache"
export SWIFTPM_MODULECACHE_OVERRIDE="/tmp/dl-modcache"

SWIFT_FLAGS=(
    -c release
    --disable-sandbox
    --build-system native
    --scratch-path /tmp/dl-build
    --cache-path /tmp/dl-swiftpm
    --config-path /tmp/dl-swiftpm
    --security-path /tmp/dl-swiftpm
)

if [[ "${BUILD_UNIVERSAL:-0}" == "1" ]]; then
    echo "    Building Universal binary (arm64 + x86_64)..."
    swift build "${SWIFT_FLAGS[@]}" --arch arm64 --arch x86_64
    BIN_PATH="$(swift build "${SWIFT_FLAGS[@]}" --arch arm64 --arch x86_64 --show-bin-path)/$APP_NAME"
else
    swift build "${SWIFT_FLAGS[@]}"
    BIN_PATH="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)/$APP_NAME"
fi
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "[2/4] Assembling $APP_NAME.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

echo "[3/4] Generating app icon (.icns)..."
swift -module-cache-path /tmp/dl-modcache - "$RESOURCES_DIR/AppIcon.icns" <<'EOF'
import AppKit
import CoreGraphics

let outPath = CommandLine.arguments[1]
let entries: [(String, Int)] = [
    ("icp4", 16),
    ("ic11", 32),
    ("icp5", 32),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

func makeAppleIconPath(in rect: CGRect) -> CGPath {
    let w = rect.width
    let h = rect.height
    let x = rect.minX
    let y = rect.minY
    let r = min(w, h) * 0.2237
    let c = r * 1.2819

    let p = CGMutablePath()
    p.move(to: CGPoint(x: x + c, y: y))
    p.addLine(to: CGPoint(x: x + w - c, y: y))
    p.addCurve(to: CGPoint(x: x + w, y: y + c),
               control1: CGPoint(x: x + w - r * 0.44, y: y),
               control2: CGPoint(x: x + w, y: y + r * 0.44))
    p.addLine(to: CGPoint(x: x + w, y: y + h - c))
    p.addCurve(to: CGPoint(x: x + w - c, y: y + h),
               control1: CGPoint(x: x + w, y: y + h - r * 0.44),
               control2: CGPoint(x: x + w - r * 0.44, y: y + h))
    p.addLine(to: CGPoint(x: x + c, y: y + h))
    p.addCurve(to: CGPoint(x: x, y: y + h - c),
               control1: CGPoint(x: x + r * 0.44, y: y + h),
               control2: CGPoint(x: x, y: y + h - r * 0.44))
    p.addLine(to: CGPoint(x: x, y: y + c))
    p.addCurve(to: CGPoint(x: x + c, y: y),
               control1: CGPoint(x: x, y: y + r * 0.44),
               control2: CGPoint(x: x + r * 0.44, y: y))
    p.closeSubpath()
    return p
}

func drawUnifiedNDMark(in ctx: CGContext, inside rect: CGRect, heightRatio: CGFloat, color: NSColor) {
    // Pure Bauhaus interlocking geometric "ND" emblem (shared central vertical spine, 1 unified mark)
    let totalGridW: CGFloat = 136.0
    let gridH: CGFloat = 100.0
    let t: CGFloat = 20.0

    let targetH = rect.height * heightRatio
    let scale = targetH / gridH
    let drawW = totalGridW * scale
    let drawH = gridH * scale
    let ox = rect.midX - drawW / 2.0
    let oy = rect.midY - drawH / 2.0

    func pt(_ gx: CGFloat, _ gy: CGFloat) -> CGPoint {
        CGPoint(x: ox + gx * scale, y: oy + gy * scale)
    }

    ctx.saveGState()
    ctx.setFillColor(color.cgColor)

    // Left stem of N + shared central spine
    ctx.fill(CGRect(x: ox, y: oy, width: t * scale, height: gridH * scale))
    ctx.fill(CGRect(x: ox + 60.0 * scale, y: oy, width: t * scale, height: gridH * scale))

    // Crisp geometric diagonal of N
    let diag = CGMutablePath()
    diag.move(to: pt(0, 100))
    diag.addLine(to: pt(t * 1.15, 100))
    diag.addLine(to: pt(80.0, 0))
    diag.addLine(to: pt(80.0 - t * 1.15, 0))
    diag.closeSubpath()
    ctx.addPath(diag)
    ctx.fillPath()

    // Semicircular bowl of D seamlessly fused to shared spine
    let dx: CGFloat = 60.0
    let outerR: CGFloat = 50.0
    let innerR: CGFloat = outerR - t
    let straightLen: CGFloat = 26.0

    let dOuter = CGMutablePath()
    dOuter.move(to: pt(dx, 0))
    dOuter.addLine(to: pt(dx + straightLen, 0))
    dOuter.addArc(center: pt(dx + straightLen, 50.0), radius: outerR * scale, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
    dOuter.addLine(to: pt(dx, 100))
    dOuter.closeSubpath()

    let dInner = CGMutablePath()
    dInner.move(to: pt(dx + t, t))
    dInner.addLine(to: pt(dx + straightLen, t))
    dInner.addArc(center: pt(dx + straightLen, 50.0), radius: innerR * scale, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
    dInner.addLine(to: pt(dx + t, 100 - t))
    dInner.closeSubpath()

    let dCombined = CGMutablePath()
    dCombined.addPath(dOuter)
    dCombined.addPath(dInner)
    ctx.addPath(dCombined)
    ctx.fillPath(using: .evenOdd)

    ctx.restoreGState()
}

func renderIcon(px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Standard macOS Dock icon grid (824/1024 centered continuous squircle)
    let margin = s * (100.0 / 1024.0)
    let tileRect = CGRect(x: margin, y: margin, width: s - margin * 2, height: s - margin * 2)
    let squircle = makeAppleIconPath(in: tileRect)

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Pure flat matte obsidian background
    ctx.setFillColor(NSColor(srgbRed: 0.082, green: 0.090, blue: 0.110, alpha: 1.0).cgColor)
    ctx.fill(tileRect)

    // Minimalist pure geometric display frame + single floating base line + #3 interlocking ND emblem
    let fw = tileRect.width * 0.70
    let fh = fw * 0.66
    let strokeW = tileRect.width * 0.036
    let cornerR = tileRect.width * 0.068
    let fRect = CGRect(
        x: tileRect.midX - fw / 2,
        y: tileRect.midY - fh / 2 + tileRect.height * 0.038,
        width: fw,
        height: fh
    )
    let fPath = CGPath(roundedRect: fRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(strokeW)
    ctx.addPath(fPath)
    ctx.strokePath()

    let barW = tileRect.width * 0.28
    let barH = strokeW
    let barY = fRect.minY - strokeW * 2.55
    let barRect = CGRect(x: tileRect.midX - barW / 2, y: barY, width: barW, height: barH)
    let barPath = CGPath(roundedRect: barRect, cornerWidth: barH / 2, cornerHeight: barH / 2, transform: nil)
    ctx.setFillColor(NSColor(srgbRed: 0.62, green: 0.66, blue: 0.74, alpha: 1.0).cgColor)
    ctx.addPath(barPath)
    ctx.fillPath()

    drawUnifiedNDMark(in: ctx, inside: fRect, heightRatio: 0.62, color: .white)

    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var cache: [Int: Data] = [:]
var body = Data()
for (osType, px) in entries {
    let png = cache[px] ?? renderIcon(px: px)
    cache[px] = png
    body.append(contentsOf: osType.utf8)
    var chunkLen = UInt32(png.count + 8).bigEndian
    withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
var totalLen = UInt32(body.count + 8).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(body)

try! icns.write(to: URL(fileURLWithPath: outPath))
EOF

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh_CN</string>
        <string>zh_TW</string>
        <string>en</string>
        <string>ja</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>NanoDisplay</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>local.nanodisplay.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>NanoDisplay</string>
    <key>CFBundleDisplayName</key>
    <string>NanoDisplay</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.1</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
</dict>
</plist>
PLIST

echo "[4/4] Signing $APP_NAME.app..."
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "Done! App bundle ready at: $APP_BUNDLE"
du -sh "$APP_BUNDLE"
