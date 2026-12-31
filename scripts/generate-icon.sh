#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_ICNS="${1:-$REPO_ROOT/Resources/AppIcon.icns}"
# Exact copy of vaportown/vaportown apps/web/public/studio-icons/browser.svg
# (Git blob 44512060bb90a351d625bd719d2b1a5340c3f340).
MARK_SVG="$REPO_ROOT/Resources/browser.svg"
PREVIEW_DIR="${VAPOR_ICON_PREVIEW_DIR:-}"

TMP_DIR="$(mktemp -d /tmp/vapor-icon.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR" "$(dirname "$OUT_ICNS")"

# AppKit's SVG decoder drops the masked ribbons and horizon. Only
# regeneration needs librsvg. Render directly at each target resolution
# so a downsampled bitmap can't blur the stars or the edge of the globe.
if ! command -v rsvg-convert >/dev/null; then
    echo "Install librsvg with brew install librsvg to regenerate AppIcon.icns." >&2
    exit 1
fi
echo "==> Rendering the Vapor Browser studio icon..."
for side in 16 32 64 128 256 512 1024; do
    # 824 px inside 1024 px, with a one-pixel margin at Finder's smallest size.
    inset=$(((side * 100 + 512) / 1024))
    if [[ "$side" == 16 ]]; then inset=1; fi
    rsvg-convert --width "$((side - inset * 2))" "$MARK_SVG" --output "$TMP_DIR/$side.png"
done

swift - "$ICONSET_DIR" "$TMP_DIR" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func makeSquirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    // Smooth continuous-curvature rounded rect matching macOS Big Sur+ squircle proportions.
    let path = CGMutablePath()
    let minX = rect.minX
    let minY = rect.minY
    let maxX = rect.maxX
    let maxY = rect.maxY
    let r = min(radius, min(rect.width, rect.height) * 0.5)
    let k: CGFloat = 0.5522847498 * 1.12 // slightly fuller superellipse handle
    let c = r * (1.0 - k)

    path.move(to: CGPoint(x: minX + r, y: minY))
    path.addLine(to: CGPoint(x: maxX - r, y: minY))
    path.addCurve(
        to: CGPoint(x: maxX, y: minY + r),
        control1: CGPoint(x: maxX - c, y: minY),
        control2: CGPoint(x: maxX, y: minY + c)
    )
    path.addLine(to: CGPoint(x: maxX, y: maxY - r))
    path.addCurve(
        to: CGPoint(x: maxX - r, y: maxY),
        control1: CGPoint(x: maxX, y: maxY - c),
        control2: CGPoint(x: maxX - c, y: maxY)
    )
    path.addLine(to: CGPoint(x: minX + r, y: maxY))
    path.addCurve(
        to: CGPoint(x: minX, y: maxY - r),
        control1: CGPoint(x: minX + c, y: maxY),
        control2: CGPoint(x: minX, y: maxY - c)
    )
    path.addLine(to: CGPoint(x: minX, y: minY + r))
    path.addCurve(
        to: CGPoint(x: minX + r, y: minY),
        control1: CGPoint(x: minX, y: minY + c),
        control2: CGPoint(x: minX + c, y: minY)
    )
    path.closeSubpath()
    return path
}

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, alpha])!
}

func renderIcon(pixelSize: Int) -> CGImage {
    let artworkURL = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("\(pixelSize).png")
    guard let source = CGImageSourceCreateWithURL(artworkURL as CFURL, nil),
          let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fatalError("Cannot read the rendered Vapor Browser icon")
    }
    let s = CGFloat(pixelSize)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let inset = (s - CGFloat(artwork.width)) / 2
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2.0, height: s - inset * 2.0)
    let cornerRadius = tileRect.width * 0.225
    let squircle = makeSquirclePath(in: tileRect, radius: cornerRadius)

    // Keep the same frame and shadow as the other Vapor apps.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.036,
        color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.42])
    )
    ctx.addPath(squircle)
    ctx.setFillColor(color(0x141414))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    ctx.draw(artwork, in: tileRect)
    ctx.restoreGState()

    let rimInset = s * 0.002
    let rimRect = tileRect.insetBy(dx: rimInset, dy: rimInset)
    let rimPath = makeSquirclePath(in: rimRect, radius: max(1, cornerRadius - rimInset))
    ctx.addPath(rimPath)
    ctx.setStrokeColor(color(0xF2F2F0, alpha: 0.14))
    ctx.setLineWidth(max(0.5, s * 0.004))
    ctx.strokePath()

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination for \(url.path)"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG for \(url.path)"])
    }
}

let specs: [(String, Int)] = [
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

for (filename, size) in specs {
    let img = renderIcon(pixelSize: size)
    try savePNG(img, to: outDir.appendingPathComponent(filename))
}
SWIFT

echo "==> Packing $OUT_ICNS via iconutil..."
iconutil -c icns "$ICONSET_DIR" -o "$OUT_ICNS"
if [[ -n "$PREVIEW_DIR" ]]; then
    mkdir -p "$PREVIEW_DIR"
    cp "$ICONSET_DIR/"*.png "$PREVIEW_DIR/"
    echo "==> Saved icon size previews to $PREVIEW_DIR"
fi
echo "==> Generated $OUT_ICNS ($(wc -c < "$OUT_ICNS" | tr -d ' ') bytes)"
