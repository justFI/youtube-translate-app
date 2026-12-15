#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="YouTubeLiveTranslate"
DIST_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cd "$PROJECT_DIR"

echo "==> 1. Compiling Swift release binary..."
swift build -c release

BIN_PATH="$PROJECT_DIR/.build/release/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH"
    exit 1
fi

echo "==> 2. Assembling macOS .app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
cp "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$PROJECT_DIR/Resources/argos_worker.py" "$RESOURCES_DIR/argos_worker.py"
chmod +x "$RESOURCES_DIR/argos_worker.py"
cp "$PROJECT_DIR/Resources/whisper_worker.py" "$RESOURCES_DIR/whisper_worker.py"
chmod +x "$RESOURCES_DIR/whisper_worker.py"

# Generate a crisp native AppIcon.icns if not yet present
if [[ ! -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
    echo "==> 3. Generating AppIcon.icns..."
    ICONSET_DIR="$PROJECT_DIR/.build/AppIcon.iconset"
    rm -rf "$ICONSET_DIR"
    mkdir -p "$ICONSET_DIR"
    swift - "$ICONSET_DIR" << 'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let sizes: [(String, CGFloat)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, dim) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(dim),
        pixelsHigh: Int(dim),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: dim, height: dim)
    let inset = dim * 0.06
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = dim * 0.22
    let path = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(
        starting: NSColor(calibratedRed: 0.92, green: 0.16, blue: 0.18, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.56, green: 0.08, blue: 0.26, alpha: 1.0)
    )!
    gradient.draw(in: path, angle: -45)

    // Subtitle badge pill at bottom
    let pillW = dim * 0.64
    let pillH = dim * 0.24
    let pillRect = NSRect(x: (dim - pillW) / 2, y: dim * 0.17, width: pillW, height: pillH)
    let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH * 0.35, yRadius: pillH * 0.35)
    NSColor.black.withAlphaComponent(0.38).setFill()
    pillPath.fill()

    // Draw "译" character in upper area
    let mainAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: dim * 0.38, weight: .bold),
        .foregroundColor: NSColor.white
    ]
    let mainStr = NSAttributedString(string: "译", attributes: mainAttrs)
    let mainSize = mainStr.size()
    mainStr.draw(at: NSPoint(x: (dim - mainSize.width) / 2, y: dim * 0.43))

    // Draw "EN → 中" inside bottom pill
    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: dim * 0.12, weight: .semibold),
        .foregroundColor: NSColor.white.withAlphaComponent(0.95)
    ]
    let subStr = NSAttributedString(string: "EN → 中", attributes: subAttrs)
    let subSize = subStr.size()
    subStr.draw(at: NSPoint(x: (dim - subSize.width) / 2, y: pillRect.midY - subSize.height / 2))

    NSGraphicsContext.restoreGraphicsState()
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
SWIFT
    iconutil -c icns "$ICONSET_DIR" -o "$PROJECT_DIR/Resources/AppIcon.icns"
fi

cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

echo "==> 4. Ad-hoc signing .app bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done! App bundle ready at: $APP_BUNDLE"
