// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Accelerate
import Darwin
import Foundation
import ImageIO
import os
import zlib

/// Compress the usual large WebKit capture a few rows at a time, in parallel.
/// ImageIO handles transparency, other color spaces and formats, and small images.
/// ScreenshotEncoder admits just one image at a time, including the worker passes.
package enum OpaqueScreenshotPNG {
    package static func encode(_ image: CGImage, pointSize: CGSize) -> Data? {
        let width = image.width
        let height = image.height
        guard (1...8192).contains(width), (1...8192).contains(height),
              (512 * 512...12_000_000).contains(width * height),
              image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.bytesPerRow == 4 * width,
              image.bitmapInfo.rawValue == (CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
              image.colorSpace?.name == CGColorSpace.sRGB, image.decode == nil,
              let x = pixelsPerMeter(pixels: width, points: pointSize.width),
              let y = pixelsPerMeter(pixels: height, points: pointSize.height),
              let rows = filteredRGB(image), !Task.isCancelled else { return nil }

        let count = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))
        let rowBytes = 1 + width * 3
        let strips = OSAllocatedUnfairLock(initialState: [Strip?](repeating: nil, count: count))
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let first = index * height / count
            let end = (index + 1) * height / count
            let strip = compress(rows, bytes: first * rowBytes..<end * rowBytes, last: end == height)
            strips.withLock { $0[index] = strip }
        }
        let parts = strips.withLock { $0.compactMap { $0 } }
        guard parts.count == count, !Task.isCancelled else { return nil }

        var png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        png.reserveCapacity(192 + parts.reduce(0) { $0 + $1.data.count })
        var size = Data()
        size.appendPNGNumber(UInt32(width))
        size.appendPNGNumber(UInt32(height))
        size.append(contentsOf: [8, 2, 0, 0, 0]) // 8-bit RGB, no interlace.
        png.appendPNGChunk("IHDR", size)
        png.appendPNGChunk("sRGB", Data([0]))
        var density = Data()
        density.appendPNGNumber(x)
        density.appendPNGNumber(y)
        density.append(1)
        png.appendPNGChunk("pHYs", density)

        // PNG concatenates every IDAT payload into one zlib stream. Share
        // the header (32 KiB window, fastest compression) and Adler-32.
        png.appendPNGChunk("IDAT", Data([0x78, 0x01]))
        var checksum: UInt = 1
        for part in parts {
            png.appendPNGChunk("IDAT", part.data)
            checksum = adler32_combine(checksum, part.checksum, part.byteCount)
        }
        var trailer = Data()
        trailer.appendPNGNumber(UInt32(truncatingIfNeeded: checksum))
        png.appendPNGChunk("IDAT", trailer)
        png.appendPNGChunk("IEND", Data())
        return png
    }

    private static func pixelsPerMeter(pixels: Int, points: CGFloat) -> UInt32? {
        guard let value = UInt32(exactly: (72 * CGFloat(pixels) / points / 0.0254).rounded()), value > 0 else {
            return nil
        }
        return value
    }

    // These short-lived buffers are sized for uncompressed pixels even
    // when the final PNG is small. Return their pages to the kernel after
    // each capture instead of leaving them in the allocator's large cache.
    private static func scratch(_ count: Int) -> Data? {
        guard let bytes = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              bytes != MAP_FAILED else { return nil }
        return Data(bytesNoCopy: bytes, count: count, deallocator: .unmap)
    }

    private static func filteredRGB(_ image: CGImage) -> Data? {
        let width = image.width
        let height = image.height
        let row = width * 3 + 1
        guard let source = image.dataProvider?.data, CFDataGetLength(source) == image.bytesPerRow * height,
              let start = CFDataGetBytePtr(source) else { return nil }
        defer { withExtendedLifetime(source) {} }
        // The input is tightly packed BGRA. Only remove alpha when every
        // pixel is opaque, so no color component needs unpremultiplication.
        for i in stride(from: 3, to: CFDataGetLength(source), by: 4) where start[i] != 255 { return nil }

        // Leave one byte at the start of each scanline for its PNG filter.
        // Reserve the full vImage stride even after offsetting its destination.
        guard var rows = scratch(row * height + 1) else { return nil }
        let converted = rows.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return false }
            var input = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: start), height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: image.bytesPerRow)
            var output = vImage_Buffer(data: base + 1, height: input.height, width: input.width, rowBytes: row)
            guard vImageConvert_BGRA8888toRGB888(&input, &output, 0) == kvImageNoError else { return false }
            // PNG Up subtracts the preceding scanline modulo 256. Traverse
            // backwards to keep it intact. The first row uses filter None.
            for y in stride(from: height - 1, through: 1, by: -1) {
                let current = UnsafeMutableRawPointer(base + y * row)
                let previous = current - row
                base[y * row] = 2
                var i = 1
                while i + 16 <= row {
                    let delta = current.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                        &- previous.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                    current.storeBytes(of: delta, toByteOffset: i, as: SIMD16<UInt8>.self)
                    i += 16
                }
                while i < row {
                    base[y * row + i] &-= base[(y - 1) * row + i]
                    i += 1
                }
            }
            return true
        }
        return converted ? rows : nil
    }

    private struct Strip: Sendable {
        let data: Data
        let checksum: UInt
        let byteCount: Int
    }

    private static func compress(_ rows: Data, bytes: Range<Int>, last: Bool) -> Strip? {
        // Raw DEFLATE. Each worker starts with an empty dictionary. A sync
        // flush ends on a byte boundary, and only the last block sets BFINAL.
        var stream = z_stream()
        // zlib remembers the stream address until deflateEnd.
        return withUnsafeMutablePointer(to: &stream) { state in
            guard deflateInit2_(state, Z_BEST_SPEED, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY,
                                ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
            defer { _ = deflateEnd(state) }
            guard var data = scratch(Int(deflateBound(state, UInt(bytes.count))) + 32) else { return nil }
            let checksum = rows.withUnsafeBytes { source -> UInt? in
                guard let first = source.bindMemory(to: UInt8.self).baseAddress else { return nil }
                let start = first + bytes.lowerBound
                let complete = data.withUnsafeMutableBytes { output in
                    defer {
                        state.pointee.next_in = nil
                        state.pointee.next_out = nil
                    }
                    state.pointee.next_in = UnsafeMutablePointer(mutating: start)
                    state.pointee.avail_in = UInt32(bytes.count)
                    state.pointee.next_out = output.bindMemory(to: UInt8.self).baseAddress
                    state.pointee.avail_out = UInt32(output.count)
                    let result = deflate(state, last ? Z_FINISH : Z_SYNC_FLUSH)
                    return result == (last ? Z_STREAM_END : Z_OK) && state.pointee.avail_in == 0 && state.pointee.avail_out > 0
                }
                return complete ? adler32(1, start, UInt32(bytes.count)) : nil
            }
            guard let checksum else { return nil }
            // Keep the mapping's original length for unmap.
            return Strip(data: data.prefix(Int(state.pointee.total_out)), checksum: checksum, byteCount: bytes.count)
        }
    }
}

private extension Data {
    mutating func appendPNGNumber(_ value: UInt32) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    mutating func appendPNGChunk(_ name: String, _ body: Data) {
        appendPNGNumber(UInt32(body.count))
        let offset = count
        append(contentsOf: name.utf8)
        append(body)
        let checksum = withUnsafeBytes { buffer in
            crc32(0, buffer.bindMemory(to: UInt8.self).baseAddress?.advanced(by: offset), UInt32(body.count + 4))
        }
        appendPNGNumber(UInt32(truncatingIfNeeded: checksum))
    }
}
