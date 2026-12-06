import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Compose the real AppKit and WebKit surfaces at one pixel per logical point. Keeping
/// the context in sRGB avoids intermediate Retina images and TIFF encode/decode passes.
@MainActor
struct NativeCheckpoint {
    let context: CGContext

    init(size: CGSize) throws {
        context = try XCTUnwrap(CGContext(data: nil, width: Int(ceil(size.width)), height: Int(ceil(size.height)),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    func draw(_ view: NSView, at point: CGPoint = .zero) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let layer = try XCTUnwrap(view.layer)
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        layer.render(in: context)
        context.restoreGState()
    }

    func write(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let image = try XCTUnwrap(context.makeImage())
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
        let options = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_NONE]]
        CGImageDestinationAddImage(target, image, options as CFDictionary)
        if !CGImageDestinationFinalize(target) { throw CocoaError(.fileWriteUnknown) }
    }

    static func write(view: NSView, to url: URL) throws {
        let bitmap = try NativeCheckpoint(size: view.bounds.size)
        try bitmap.draw(view)
        try bitmap.write(to: url)
    }
}
