// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import ImageIO
import VaporBrowserUI
import XCTest

@MainActor
final class ScreenshotEncoderTests: XCTestCase {
    private func canvas(_ width: Int, _ height: Int, color: CFString = CGColorSpace.sRGB) throws -> CGContext {
        let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let space = try XCTUnwrap(CGColorSpace(name: color))
        return try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: 4 * width, space: space, bitmapInfo: format))
    }

    func testOpaquePNGJoinsUnevenStripsAndPreservesEveryPixelAndScale() throws {
        // A partial vector at each row end and non-uniform, high-entropy rows
        // across the strip boundaries catch padding and predictor mistakes.
        let width = 517, height = 523
        let image = try canvas(width, height)
        let bytes = try XCTUnwrap(image.data)
        var state: UInt32 = 41
        for i in 0..<(width * height) {
            state = state &* 1_664_525 &+ 1_013_904_223
            bytes.storeBytes(of: 0xff000000 | (state >> 8), toByteOffset: 4 * i, as: UInt32.self)
        }
        let before = Data(bytes: bytes, count: 4 * width * height)
        let pixels = try XCTUnwrap(image.makeImage())
        XCTAssertNil(OpaqueScreenshotPNG.encode(pixels, pointSize: .zero))
        let size = CGSize(width: CGFloat(width) / 2, height: CGFloat(height) / 2)
        let png = try XCTUnwrap(OpaqueScreenshotPNG.encode(pixels, pointSize: size))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
            XCTAssertEqual(try XCTUnwrap(properties[key] as? CGFloat), 144, accuracy: 0.1)
        }
        let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(result.width, width)
        XCTAssertEqual(result.height, height)
        XCTAssertEqual(result.colorSpace?.name as String?, CGColorSpace.sRGB as String)
        let decoded = try canvas(width, height)
        decoded.draw(result, in: CGRect(x: 0, y: 0, width: width, height: height))
        XCTAssertEqual(CGImageSourceGetStatus(source), .statusComplete)
        XCTAssertEqual(Data(bytes: try XCTUnwrap(decoded.data), count: before.count), before)
    }

    func testSmallCompressedOutputsOutliveTheirLargeWorkBuffers() throws {
        // Keep each result until all three sets of scratch mappings are gone.
        let width = 521, height = 517
        let colors: [UInt32] = [0xffff0000, 0xff00ff00, 0xff0000ff]
        let images = try colors.map { color in
            try autoreleasepool {
                let source = try canvas(width, height)
                let pixels = try XCTUnwrap(source.data).bindMemory(to: UInt32.self, capacity: width * height)
                pixels.initialize(repeating: color, count: width * height)
                let image = try XCTUnwrap(source.makeImage())
                let size = CGSize(width: width, height: height)
                return try XCTUnwrap(OpaqueScreenshotPNG.encode(image, pointSize: size))
            }
        }
        for (color, data) in zip(colors, images) {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let result = try canvas(width, height)
            result.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = try XCTUnwrap(result.data)
            XCTAssertEqual(bytes.load(as: UInt32.self), color)
            XCTAssertEqual(bytes.load(fromByteOffset: 4 * (width * height - 1), as: UInt32.self), color)
        }
    }

    func testTransparentLastPixelAndOtherColorSpacesUseImageIO() async throws {
        let side = 513
        let size = CGSize(width: side, height: side)
        for color in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            let image = try canvas(side, side, color: color)
            let raw = try XCTUnwrap(image.data)
            let length = side * side * 4
            memset(raw, 255, length)
            if color == CGColorSpace.sRGB {
                raw.storeBytes(of: UInt32.zero, toByteOffset: length - 4, as: UInt32.self)
            }
            let pixels = try XCTUnwrap(image.makeImage())
            XCTAssertNil(OpaqueScreenshotPNG.encode(pixels, pointSize: size))
            let encoded = await ScreenshotEncoder.shared.base64PNG(pixels, pointSize: size)
            let data = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(encoded)))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let decoded = try canvas(side, side, color: color)
            decoded.draw(result, in: CGRect(origin: .zero, size: size))
            XCTAssertEqual(Data(bytes: try XCTUnwrap(decoded.data), count: length), Data(bytes: raw, count: length))
        }
    }

    func testPNGPreservesScaleColorAndTransparentPixels() async throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let format = CGImageAlphaInfo.premultipliedLast.rawValue
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 24, height: 12, bitsPerComponent: 8,
                                            bytesPerRow: 96, space: space, bitmapInfo: format))
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 3, y: 2, width: 17, height: 6))
        let pixels = try XCTUnwrap(canvas.makeImage())
        let before = Data(bytes: try XCTUnwrap(canvas.data), count: 96 * 12)
        for scale: CGFloat in [1, 2] {
            let size = CGSize(width: 24 / scale, height: 12 / scale)
            let base64 = await ScreenshotEncoder.shared.base64PNG(pixels, pointSize: size)
            let data = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(base64)))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
            let info = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
                XCTAssertEqual(try XCTUnwrap(info[key] as? CGFloat), scale * 72, accuracy: 0.1)
            }
            let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(result.width, 24)
            XCTAssertEqual(result.height, 12)
            canvas.clear(CGRect(x: 0, y: 0, width: 24, height: 12))
            canvas.draw(result, in: CGRect(x: 0, y: 0, width: 24, height: 12))
            XCTAssertEqual(Data(bytes: try XCTUnwrap(canvas.data), count: 96 * 12), before)
        }
    }
}
