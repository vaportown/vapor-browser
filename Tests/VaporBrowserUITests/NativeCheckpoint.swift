// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit
import XCTest

/// Compose the real AppKit and WebKit surfaces at one pixel per logical point. Keeping
/// the context in sRGB avoids intermediate Retina images and TIFF encode/decode passes.
@MainActor
struct NativeCheckpoint {
    let context: CGContext

    // The native budget runner uses the same priority when it checks fresh captures.
    static var outputDirectory: String? {
        let environment = ProcessInfo.processInfo.environment
        return [environment["VLINT_WALK_DIR"], environment["RA_WALK_DIR"]]
            .compactMap { $0 }.first { !$0.isEmpty }
    }

    init(size: CGSize) throws {
        context = try XCTUnwrap(CGContext(data: nil, width: Int(ceil(size.width)), height: Int(ceil(size.height)),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    func draw(_ view: NSView, at point: CGPoint = .zero) throws {
        let image = try Self.capture(view)
        context.draw(image, in: CGRect(origin: point, size: view.bounds.size))
    }

    func write(to file: URL) throws {
        try Self.write(try XCTUnwrap(context.makeImage()), to: file)
    }

    private static func write(_ image: CGImage, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
        let options = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_NONE]]
        CGImageDestinationAddImage(target, image, options as CFDictionary)
        if !CGImageDestinationFinalize(target) { throw CocoaError(.fileWriteUnknown) }
    }

    static func write(view: NSView, to url: URL) throws {
        try write(try capture(view), to: url)
    }

    static func write(page: WKWebView, name: String) async throws {
        guard let output = outputDirectory else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        let image = try await page.takeSnapshot(configuration: configuration)
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        try write(pixels, to: URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name))
    }

    private static func capture(_ view: NSView) throws -> CGImage {
        // A new window or settings navigation can rebuild the hierarchy in this event turn.
        // Ask AppKit to paint its current controls, including descendants without a backing image yet.
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(bounds.width)), pixelsHigh: Int(ceil(bounds.height)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32))
        bitmap.size = bounds.size
        view.cacheDisplay(in: bounds, to: bitmap)
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        // Each native checkpoint contains readable controls. Detect a flat backing surface
        // without decoding its PNG or depending on a particular display profile or font.
        let first = (Int(pixels[0]), Int(pixels[1]), Int(pixels[2]))
        var contrasting = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                let i = y * bitmap.bytesPerRow + x * 4
                if abs(Int(pixels[i]) - first.0) > 48 || abs(Int(pixels[i+1]) - first.1) > 48 || abs(Int(pixels[i+2]) - first.2) > 48 {
                    contrasting += 1
                    if contrasting >= 32 { break }
                }
            }
            if contrasting >= 32 { break }
        }
        XCTAssertGreaterThanOrEqual(contrasting, 32, "Native checkpoint contains only its background")
        return try XCTUnwrap(bitmap.cgImage)
    }
}
