// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore

/// One square for every site in History and the address suggestions. A
/// cached favicon sits on a plate the same size and shape as a monogram,
/// so rows with and without an icon line up.
@MainActor
enum SiteIconTile {
    enum Content {
        case favicon(NSImage, lightPlate: Bool)
        case monogram(SiteMonogram)

        @MainActor init(icon: HistoryIcon?, host: String?) {
            if let icon, let image = icon.image() {
                self = .favicon(image, lightPlate: icon.needsLightPlate)
            } else {
                self = .monogram(SiteMonogram(host: host))
            }
        }

        var isFavicon: Bool {
            if case .favicon = self { return true }
            return false
        }
    }

    private static func color(_ rgb: SiteMonogram.RGB) -> NSColor {
        NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }

    /// The favicon is 20 points in History's 28-point tile and 16 points in
    /// the 20-point suggestion tile, so a 32 px icon stays near its own size.
    static func draw(_ content: Content, in tile: NSRect) {
        let path = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.25, yRadius: tile.height * 0.25)
        switch content {
        case .favicon(let image, let light):
            (light ? NSColor(white: 0.86, alpha: 1) : BrowserSurface.ink.withAlphaComponent(0.07)).setFill()
            path.fill()
            let side = tile.width - (tile.width >= 24 ? 8 : 4)
            let inner = NSRect(x: tile.midX - side / 2, y: tile.midY - side / 2, width: side, height: side)
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: inner, from: .zero, operation: .sourceOver, fraction: 1)
        case .monogram(let monogram):
            color(monogram.fill).setFill()
            path.fill()
            let ink = color(monogram.ink)
            guard let letter = monogram.letter else {
                let size = tile.width * 0.55
                let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: size, weight: .medium).applying(.init(paletteColors: [ink])))
                if let globe {
                    let box = globe.size
                    globe.draw(in: NSRect(x: tile.midX - box.width / 2, y: tile.midY - box.height / 2,
                                          width: box.width, height: box.height))
                }
                return
            }
            var font = NSFont.systemFont(ofSize: (tile.height * 0.54).rounded(), weight: .semibold)
            if let rounded = font.fontDescriptor.withDesign(.rounded) { font = NSFont(descriptor: rounded, size: font.pointSize) ?? font }
            let text = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: ink])
            // Centre the cap height, not the line box, so the letter sits
            // in the optical middle of the tile whatever its descent.
            let width = text.size().width
            let baseline = tile.midY - font.capHeight / 2
            text.draw(at: NSPoint(x: (tile.midX - width / 2).rounded(), y: (baseline + font.descender).rounded()))
        }
    }

    /// A resolution-independent image for an `NSImageView`.
    static func image(_ content: Content, side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            draw(content, in: rect)
            return true
        }
    }
}
