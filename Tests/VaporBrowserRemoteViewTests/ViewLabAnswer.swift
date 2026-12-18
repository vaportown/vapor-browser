// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if compiler(>=6.2)
import Foundation
@testable import VaporTabLink

/// Compare each SDP with the digest independently of the transport. Match
/// vapor_view::wire::fingerprint_digest for the synthetic ASCII descriptions.
struct ViewLabAnswer {
    let fingerprints: ViewLabFingerprints
    let payload: Data

    static func fingerprint(_ sdp: Data) throws -> Data {
        guard (1...8192).contains(sdp.count), sdp.allSatisfy({ $0 < 128 }),
              let description = String(data: sdp, encoding: .utf8) else { throw TabLinkError.invalid }
        let lines = description.components(separatedBy: "\n")
        guard lines.count <= 256 else { throw TabLinkError.invalid }
        let prefix = "a=fingerprint:"
        var found: Data?
        for line in lines where line.hasPrefix(prefix) {
            let pair = line.dropFirst(prefix.count).split(whereSeparator: { $0.isWhitespace })
            guard pair.count == 2, pair[0].lowercased() == "sha-256" else { throw TabLinkError.invalid }
            let octets = pair[1].split(separator: ":", omittingEmptySubsequences: false)
            guard octets.count == 32, octets.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) })
            else { throw TabLinkError.invalid }
            let next = digest(Data(("sha-256 " + pair[1].uppercased()).utf8))
            if let found, next != found { throw TabLinkError.unauthorized }
            found = next
        }
        guard let found else { throw TabLinkError.invalid }
        return found
    }

    static func offer(_ record: Data) throws -> Data {
        var reply = Reader(record)
        let observed = try reply.take(32)
        guard try fingerprint(reply.rest(limit: 8192)) == observed else { throw TabLinkError.unauthorized }
        return observed
    }

    init(_ record: Data, offer: Data, hostKey: Data, view: Data) throws {
        var reply = Reader(record)
        fingerprints = try ViewLabFingerprints(offer + reply.take(32))
        let expected = try reply.take(32)
        let size = try reply.number(UInt32.self)
        guard size <= 8192 else { throw TabLinkError.invalid }
        let sdp = try reply.take(Int(size))
        payload = try reply.rest(limit: 12_288)
        guard digest(payload) == expected, try Self.fingerprint(sdp) == fingerprints.answer,
              let name = String(data: view, encoding: .utf8), let answer = String(data: sdp, encoding: .utf8)
        else { throw TabLinkError.unauthorized }
        // This one fixture has an exact serde_json encoding. Rebuild it to
        // refuse duplicate keys, extra fields, another SDP, TURN, or limits.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let encoded = hostKey.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var canonical = Data(#"{"view":"#.utf8)
        canonical += try encoder.encode(name)
        canonical += Data(#","seq":1,"body":{"kind":"open","answer":"#.utf8)
        canonical += try encoder.encode(answer)
        canonical += Data(#","host_view_key":"#.utf8)
        canonical += try encoder.encode(encoded)
        canonical += Data(#","limits":{"idle_ms":120000,"absolute_ms":600000}}}"#.utf8)
        guard payload == canonical else { throw TabLinkError.unauthorized }
    }

    var confirmation: Data {
        fingerprints.offer + fingerprints.answer + digest(payload)
    }
}
#endif
#endif
