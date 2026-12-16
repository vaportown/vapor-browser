// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Foundation
import VaporTabLink

/// The service forwards one opaque envelope. Only the pinned peer can open a tab.
/// spec[impl view.remote.stills-sealed]
@available(macOS 26, *)
package struct PhoneEnvelope: Sendable {
    package static let maxLength = 16_384
    package static let maxReply = 524_288
    package let context: TabContext
    package let bytes: Data

    enum Invalid: Error { case request }

    /// A nearby viewer has no routing fields to supply. Only the offer's
    /// pinned identity can be used, and the inner request is authenticated.
    init(local bytes: Data, peer: TabPeer) {
        self.context = peer.context
        self.bytes = bytes
    }

    package init(_ data: Data) throws {
        guard (1...Self.maxLength).contains(data.count) else { throw Invalid.request }
        // Schema is a flat object of five strings. Decode string literals independently so
        // escaped keys and duplicate names cannot collide during dictionary decoding.
        var json = ObjectReader(data)
        var fields: [String: String] = [:]
        try json.expect(0x7b)
        for i in 0..<5 {
            if i != 0 { try json.expect(0x2c) }
            let key = try json.string()
            try json.expect(0x3a)
            guard fields[key] == nil else { throw Invalid.request }
            fields[key] = try json.string()
        }
        try json.expect(0x7d)
        guard json.atEnd, let account = fields["account_id"], let host = fields["host_id"],
              let mac = fields["host_device_id"], let phone = fields["device_id"],
              let encoded = fields["envelope"], let payload = Data(base64Encoded: encoded),
              (1...8_192).contains(payload.count), payload.base64EncodedString() == encoded
        else { throw Invalid.request }
        context = try TabContext(ownerID: account, hostID: host, hostDeviceID: mac, deviceID: phone)
        bytes = payload
    }

    private struct ObjectReader {
        let data: Data
        var offset: Data.Index
        init(_ data: Data) { self.data = data; offset = data.startIndex }

        var atEnd: Bool { offset == data.endIndex }

        mutating func whitespace() {
            while !atEnd {
                switch data[offset] {
                case 9, 10, 13, 32: offset += 1
                default: return
                }
            }
        }

        mutating func expect(_ byte: UInt8) throws {
            whitespace()
            guard !atEnd, data[offset] == byte else { throw Invalid.request }
            offset += 1
            whitespace()
        }

        mutating func string() throws -> String {
            guard !atEnd, data[offset] == 0x22 else { throw Invalid.request }
            let start = offset
            offset += 1
            while !atEnd {
                let byte = data[offset]
                offset += 1
                if byte == 0x22 {
                    return try JSONDecoder().decode(String.self, from: data[start..<offset])
                }
                if byte == 0x5c {
                    guard !atEnd else { throw Invalid.request }
                    offset += 1
                }
            }
            throw Invalid.request
        }
    }
}
#endif
