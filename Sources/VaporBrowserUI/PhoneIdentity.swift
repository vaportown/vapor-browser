// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import CryptoKit
import Foundation
import LocalAuthentication
import Security
import VaporTabLink

/// Pairing creates a device-bound identity. One Keychain item ties the public
/// pins to an opaque Secure Enclave key reference. Forget removes both.
@available(macOS 26, *)
struct PhoneIdentity {
    enum Failure: Error { case secureEnclaveUnavailable }

    private struct Record: Codable {
        let keyReference: Data
        let peer: TabPeer
    }

    private let key: SecureEnclave.P256.Signing.PrivateKey
    let peer: TabPeer?

    private static var query: [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "town.vapor.browser.iphone",
            kSecAttrAccount as String: "paired",
            kSecAttrSynchronizable as String: false,
            kSecUseAuthenticationContext as String: context,
        ]
    }

    static func load() throws -> Self {
        guard SecureEnclave.isAvailable else { throw Failure.secureEnclaveUnavailable }
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                               .privateKeyUsage, nil) else { throw TabLinkError.unavailable }
            let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            return Self(key: key, peer: nil)
        }
        guard status == errSecSuccess, let bytes = result as? Data else { throw TabLinkError.unavailable }
        let record = try JSONDecoder().decode(Record.self, from: bytes)
        let context = LAContext()
        context.interactionNotAllowed = true
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: record.keyReference,
                                                            authenticationContext: context)
        guard record.peer.hostPublicKey == key.publicKey.x963Representation else { throw TabLinkError.unauthorized }
        return Self(key: key, peer: record.peer)
    }

    @MainActor func host() throws -> TabHost {
        try TabHost(hostPublicKey: key.publicKey.x963Representation, peer: peer, streaming: true) { statement in
            try key.signature(for: statement).derRepresentation
        }
    }

    func save(_ enrolled: TabPeer) throws {
        guard peer == nil, enrolled.hostPublicKey == key.publicKey.x963Representation else { throw TabLinkError.unauthorized }
        let record = Record(keyReference: key.dataRepresentation, peer: enrolled)
        var item = Self.query
        item[kSecAttrLabel as String] = "Vapor Browser paired iPhone"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = try JSONEncoder().encode(record)
        // A second Browser process can never replace a pairing.
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw TabLinkError.unavailable }
    }

    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw TabLinkError.unavailable }
    }
}
#endif
