// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import ImageIO
import VaporBrowserUI
import XCTest

@MainActor
final class ScreenshotEncoderTests: XCTestCase {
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
