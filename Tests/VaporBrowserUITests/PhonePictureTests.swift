// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Foundation
import ImageIO
import VaporTabLink
import XCTest
@testable import VaporBrowserUI

final class PhonePictureTests: XCTestCase {
    @available(macOS 26, *)
    static func picture(_ change: CGRect?, width: Int = 643, height: Int = 397,
                        bits: Int = 8, bytesPerRow: Int = 0) async throws -> PhonePicture {
        let canvas = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: bits,
                                             bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.setFillColor(gray: 0, alpha: 1)
        for y in stride(from: 15, to: height, by: 26) {
            for x in stride(from: 35, to: width, by: 95) {
                canvas.fill(CGRect(x: x, y: y, width: 24 + (x * y) % 56, height: 9))
            }
        }
        if let change {
            canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            canvas.fill(CGRect(x: change.minX, y: CGFloat(height) - change.maxY, width: change.width, height: change.height))
        }
        let pixels = try XCTUnwrap(canvas.makeImage())
        return try await PhonePicture(jpeg: PhonePicture.jpeg(pixels), width: width, height: height, stamp: "page", pixels: pixels)
    }

    // Scaled WebKit snapshots can use 16-bit components even on the
    // same screen where unscaled snapshots use 8-bit components.
    @MainActor func testScaledSnapshotsCanSendTheChangedCorner() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let first = try await Self.picture(nil, bits: 16)
        let change = CGRect(x: 628, y: 379, width: 15, height: 18)
        let second = try await Self.picture(change, bits: 16)
        XCTAssertEqual(first.pixels?.bitsPerPixel, 64)
        let origin = "https://example.org"
        let base = try await TabImage(first.frame(origin: origin, revision: 1, after: nil, base: nil))
        let frame = try await second.frame(origin: origin, revision: 2, after: first, base: 1)
        let region = try XCTUnwrap(frame.region)
        XCTAssertTrue(CGRect(x: region.x, y: region.y, width: region.width, height: region.height).contains(change))
        XCTAssertLessThan(frame.jpeg.count, second.jpeg.count)
        let display = try TabImage(frame, over: base)
        XCTAssertEqual(display.pixels.width, second.width)
        XCTAssertEqual(display.pixels.height, second.height)
        let other = try await Self.picture(nil)
        XCTAssertNil(PhonePicture.changedArea(from: try XCTUnwrap(first.pixels), to: try XCTUnwrap(other.pixels)))
    }

    // spec[verify view.remote.stills-sealed]
    @MainActor func testUpdatesAtEveryEdgeAndFullPageChanges() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let first = try await Self.picture(nil)
        let image = try XCTUnwrap(first.pixels)
        // Row padding can change without changing a single displayed pixel.
        let stride = image.bytesPerRow + 256
        let padded = try await Self.picture(nil, bytesPerRow: stride)
        XCTAssertNil(PhonePicture.changedArea(from: image, to: try XCTUnwrap(padded.pixels)))
        for x in [0, 15, 16, 514, 642] {
            for y in [0, 396] {
                let rect = CGRect(x: x, y: y, width: 1, height: 1)
                let update = try await Self.picture(rect, bytesPerRow: stride)
                let area = try XCTUnwrap(PhonePicture.changedArea(from: image, to: XCTUnwrap(update.pixels)))
                XCTAssertTrue(area.contains(rect))
                XCTAssertTrue(CGRect(x: 0, y: 0, width: first.width, height: first.height).contains(area))
                XCTAssertLessThanOrEqual(area.width * area.height, 16 * 16)
            }
        }
        let full = try await Self.picture(CGRect(x: 0, y: 0, width: 643, height: 397))
        let key = try await full.frame(origin: "https://example.org", revision: 2, after: first, base: 1)
        XCTAssertNil(key.region)
        XCTAssertEqual(key.jpeg, full.jpeg)
    }
}
#endif
