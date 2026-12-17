// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// Base64url without padding, the encoding WebAuthn uses for binary values in JSON.
public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes base64url, with or without padding. Standard base64 characters are refused.
    public static func decode(_ string: String) -> Data? {
        var trimmed = Substring(string)
        while trimmed.hasSuffix("=") { trimmed = trimmed.dropLast() }
        guard trimmed.unicodeScalars.allSatisfy({ scalar in
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", "-", "_": return true
            default: return false
            }
        }) else { return nil }
        var base64 = String(trimmed)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: base64)
    }
}

/// The subset of CBOR (RFC 8949) WebAuthn needs, written in CTAP2 canonical form: definite
/// lengths, shortest integer encodings, and map keys in the order given (callers pass them sorted).
public indirect enum CBORValue: Equatable, Sendable {
    case unsigned(UInt64)
    case negative(Int64)
    case bytes(Data)
    case text(String)
    case array([CBORValue])
    case map([(CBORValue, CBORValue)])

    public static func int(_ value: Int64) -> CBORValue {
        value >= 0 ? .unsigned(UInt64(value)) : .negative(value)
    }

    public static func == (lhs: CBORValue, rhs: CBORValue) -> Bool {
        lhs.encoded() == rhs.encoded()
    }

    public func encoded() -> Data {
        var out = Data()
        append(to: &out)
        return out
    }

    private func append(to out: inout Data) {
        switch self {
        case .unsigned(let value):
            Self.head(major: 0, value, into: &out)
        case .negative(let value):
            Self.head(major: 1, UInt64(-1 - value), into: &out)
        case .bytes(let data):
            Self.head(major: 2, UInt64(data.count), into: &out)
            out.append(data)
        case .text(let string):
            let utf8 = Data(string.utf8)
            Self.head(major: 3, UInt64(utf8.count), into: &out)
            out.append(utf8)
        case .array(let items):
            Self.head(major: 4, UInt64(items.count), into: &out)
            for item in items { item.append(to: &out) }
        case .map(let pairs):
            Self.head(major: 5, UInt64(pairs.count), into: &out)
            for (key, value) in pairs {
                key.append(to: &out)
                value.append(to: &out)
            }
        }
    }

    private static func head(major: UInt8, _ value: UInt64, into out: inout Data) {
        let type = major << 5
        switch value {
        case 0..<24:
            out.append(type | UInt8(value))
        case 24...UInt64(UInt8.max):
            out.append(contentsOf: [type | 24, UInt8(value)])
        case 256...UInt64(UInt16.max):
            out.append(type | 25)
            out.append(contentsOf: withUnsafeBytes(of: UInt16(value).bigEndian, Array.init))
        case 65_536...UInt64(UInt32.max):
            out.append(type | 26)
            out.append(contentsOf: withUnsafeBytes(of: UInt32(value).bigEndian, Array.init))
        default:
            out.append(type | 27)
            out.append(contentsOf: withUnsafeBytes(of: value.bigEndian, Array.init))
        }
    }
}

/// Byte layouts defined by WebAuthn Level 3: client data, authenticator data, the COSE public
/// key, and the "none" attestation object.
public enum WebAuthnEncoding {
    /// AAGUID of a Vapor Browser credential: all zeros, as WebAuthn asks of "none" attestation.
    public static let aaguid = Data(count: 16)

    public enum Flag {
        public static let userPresent: UInt8 = 0x01
        public static let userVerified: UInt8 = 0x04
        public static let backupEligible: UInt8 = 0x08
        public static let backedUp: UInt8 = 0x10
        public static let attestedCredentialData: UInt8 = 0x40
        public static let extensionData: UInt8 = 0x80
    }

    public enum CeremonyType: String, Sendable {
        case create = "webauthn.create"
        case get = "webauthn.get"
    }

    /// `clientDataJSON` in the serialization WebAuthn §5.8.1.1 fixes: type, challenge, origin,
    /// crossOrigin, then topOrigin for a cross-origin assertion. Only direct children qualify.
    public static func clientDataJSON(type: CeremonyType, challenge: Data, origin: String, topOrigin: String? = nil) -> Data {
        var out = "{\"type\":"
        out += serializeString(type.rawValue)
        out += ",\"challenge\":"
        out += serializeString(Base64URL.encode(challenge))
        out += ",\"origin\":"
        out += serializeString(origin)
        if let topOrigin, topOrigin != origin {
            out += ",\"crossOrigin\":true,\"topOrigin\":"
            out += serializeString(topOrigin) + "}"
        } else {
            out += ",\"crossOrigin\":false}"
        }
        return Data(out.utf8)
    }

    /// CCDToString from WebAuthn §5.8.1.2.
    static func serializeString(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x00...0x1F: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// COSE_Key for an ES256 public key: kty EC2 (1: 2), alg ES256 (3: -7), crv P-256 (-1: 1),
    /// x (-2), y (-3), in CTAP2 canonical key order.
    public static func coseKey(_ publicKey: P256.Signing.PublicKey) -> Data {
        let raw = publicKey.rawRepresentation
        return CBORValue.map([
            (.int(1), .int(2)),
            (.int(3), .int(-7)),
            (.int(-1), .int(1)),
            (.int(-2), .bytes(raw.prefix(32))),
            (.int(-3), .bytes(raw.suffix(32))),
        ]).encoded()
    }

    public static func rpIDHash(_ rpID: String) -> Data {
        Data(SHA256.hash(data: Data(rpID.utf8)))
    }

    /// Authenticator data: rpIdHash (32) | flags (1) | signCount (4, big-endian) |
    /// [attested credential data: AAGUID (16) | credentialIdLength (2) | credentialId | COSE key].
    public static func authenticatorData(
        rpID: String, flags: UInt8, signCount: UInt32,
        attestedCredential: (id: Data, publicKey: P256.Signing.PublicKey)? = nil
    ) -> Data {
        var out = rpIDHash(rpID)
        var flags = flags
        if attestedCredential != nil { flags |= Flag.attestedCredentialData }
        out.append(flags)
        out.append(contentsOf: withUnsafeBytes(of: signCount.bigEndian, Array.init))
        if let credential = attestedCredential {
            out.append(aaguid)
            out.append(contentsOf: withUnsafeBytes(of: UInt16(credential.id.count).bigEndian, Array.init))
            out.append(credential.id)
            out.append(coseKey(credential.publicKey))
        }
        return out
    }

    /// `{"fmt": "none", "attStmt": {}, "authData": …}`, keys in canonical (length-first) order.
    public static func noneAttestationObject(authenticatorData: Data) -> Data {
        CBORValue.map([
            (.text("fmt"), .text("none")),
            (.text("attStmt"), .map([])),
            (.text("authData"), .bytes(authenticatorData)),
        ]).encoded()
    }
}
