// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Foundation
import ImageIO
import VaporTabLink

@available(macOS 26, *)
struct PhonePicture: Equatable, Sendable {
    let jpeg: Data
    let width: Int
    let height: Int
    let stamp: String
    var pixels: CGImage?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.stamp == rhs.stamp && lhs.width == rhs.width && lhs.height == rhs.height && lhs.jpeg == rhs.jpeg
    }

    /// Keep the full capture for the next input check. Incremental encoding
    /// affects only what travels to the viewer, never which click can run.
    // spec[impl view.remote.stills-sealed]
    @concurrent func frame(origin: String, revision: UInt64, after previous: Self?, base: UInt64?) async throws -> TabFrame {
        if let previous, let current = pixels, let old = previous.pixels, let base,
           let area = Self.changedArea(from: old, to: current),
           let crop = current.cropping(to: area),
           let patch = try? await Self.jpeg(crop), patch.count + 16 < jpeg.count {
            let region = try TabRegion(x: Int(area.minX), y: Int(area.minY), width: crop.width, height: crop.height, base: base)
            return try TabFrame(jpeg: patch, width: width, height: height,
                                origin: origin, revision: revision, region: region)
        }
        return try TabFrame(jpeg: jpeg, width: width, height: height, origin: origin, revision: revision)
    }

    /// Like an RFB framebuffer update, replace the pixels inside one dirty
    /// rectangle. Scan rows first, then expand horizontal bounds in JPEG blocks.
    /// Fall back to a keyframe for unfamiliar formats and large changes.
    static func changedArea(from old: CGImage, to new: CGImage) -> CGRect? {
        let width = new.width, height = new.height
        let bytes = new.bitsPerPixel / 8
        guard (1...2048).contains(width), (1...2048).contains(height),
              old.width == width, old.height == height,
              old.bitsPerPixel == new.bitsPerPixel, old.bitsPerComponent == new.bitsPerComponent,
              (new.bitsPerPixel == 32 && new.bitsPerComponent == 8)
                  || (new.bitsPerPixel == 64 && new.bitsPerComponent == 16),
              old.colorSpace == new.colorSpace, old.bitmapInfo == new.bitmapInfo,
              old.bytesPerRow >= width * bytes, new.bytesPerRow >= width * bytes,
              old.bytesPerRow <= 16_384, new.bytesPerRow <= 16_384,
              let a = old.dataProvider?.data, let b = new.dataProvider?.data,
              CFDataGetLength(a) >= old.bytesPerRow * height, CFDataGetLength(b) >= new.bytesPerRow * height,
              let p = CFDataGetBytePtr(a), let q = CFDataGetBytePtr(b) else { return nil }
        defer { withExtendedLifetime((a, b)) {} }
        var left = width, right = 0, top = height, bottom = 0
        for y in 0..<height {
            let before = p + y * old.bytesPerRow, after = q + y * new.bytesPerRow
            guard memcmp(before, after, width * bytes) != 0 else { continue }
            top = min(top, y)
            bottom = y + 1
            for x in stride(from: 0, to: left, by: 16) {
                if memcmp(before + bytes * x, after + bytes * x, min(16, width - x) * bytes) != 0 {
                    left = x
                    break
                }
            }
            for x in stride(from: ((width - 1) / 16) * 16, through: right, by: -16) {
                if memcmp(before + bytes * x, after + bytes * x, min(16, width - x) * bytes) != 0 {
                    right = min(x + 16, width)
                    break
                }
            }
            if (right - left) * (bottom - top) > width * height / 2 { return nil }
        }
        guard left < right, top < bottom else { return nil }
        top = top / 16 * 16
        bottom = min(height, (bottom + 15) / 16 * 16)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    @concurrent static func jpeg(_ image: CGImage) async throws -> Data {
        for quality in [0.78, 0.57, 0.36] {
            let data = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(encoder, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(encoder) else { break }
            if data.length <= 480 * 1024 { return data as Data }
        }
        throw TabLinkError.unavailable
    }
}
#endif
