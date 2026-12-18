// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
#if canImport(simd)
import simd
#endif

/// Encode the small reply with the usual sorted keys and unescaped slashes.
/// Only the image string can skip the encoder's character-by-character escaping.
enum ScreenshotJSON {
    static func encode(_ image: String, field: String, envelope: () throws -> Data) rethrows -> Data? {
        guard image.utf8.count >= 64 * 1024 else { return nil }
        return try image.utf8.withContiguousStorageIfAvailable { bytes -> Data? in
            guard needsNoEscapes(bytes) else { return nil }
            let frame = try envelope()
            let empty = Data("\"\(field)\":\"\"".utf8)
            guard let slot = frame.range(of: empty),
                  slot == frame.range(of: empty, options: .backwards) else { return nil }
            let endQuote = slot.upperBound - 1
            var data = Data(capacity: frame.count + bytes.count)
            data.append(frame[..<endQuote])
            data.append(bytes)
            data.append(frame[endQuote...])
            return data
        } ?? nil
    }

    /// Engines can supply arbitrary strings. Accept a subset of printable
    /// ASCII that contains the full base64 alphabet. Bytes above the quote
    /// through "~" never need escaping here, except for the backslash.
    static func needsNoEscapes(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let quote = UInt8(ascii: "\"")
        let backslash = UInt8(ascii: "\\")
        let tilde = UInt8(ascii: "~")
        var i = 0
        #if canImport(simd)
        // Use the platform reductions even in debug builds. Swift's generic
        // min and max visit each lane individually without optimization.
        guard let base = bytes.baseAddress, memchr(base, Int32(backslash), bytes.count) == nil else { return false }
        let buffer = UnsafeRawBufferPointer(bytes)
        while bytes.count - i >= 16 {
            let block = buffer.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
            if simd_reduce_min(block) <= quote || simd_reduce_max(block) > tilde { return false }
            i += 16
        }
        #endif
        return !bytes[i...].contains { $0 <= quote || $0 > tilde || $0 == backslash }
    }

    /// Keep the original envelope, including unknown fields on the client.
    /// Only an image in the first block is eligible for direct insertion.
    static func encodeContent(
        _ content: [JSONValue], envelope: ([JSONValue]) throws -> Data
    ) rethrows -> Data? {
        guard case .object(var first) = content.first, first["type"] == .string("image"),
              case .string(let image) = first["data"] else { return nil }
        return try encode(image, field: "data") {
            var blocks = content
            first["data"] = .string("")
            blocks[0] = .object(first)
            return try envelope(blocks)
        }
    }
}

extension McpResponse {
    func encodedScreenshot(using encoder: JSONEncoder) throws -> Data? {
        guard case .object(var result) = result,
              case .array(let content) = result["content"] else { return nil }
        return try ScreenshotJSON.encodeContent(content) { blocks in
            result["content"] = .array(blocks)
            return try encoder.encode(McpResponse(jsonrpc: jsonrpc, id: id, result: .object(result), error: error))
        }
    }
}
