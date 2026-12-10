// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation
import Security

/// A passkey's P-256 private key. A Secure Enclave key never leaves the Secure Enclave: its
/// `blob` is a wrapped handle only this Mac's Secure Enclave can use.
public enum PasskeySigningKey: @unchecked Sendable {
    case secureEnclave(SecureEnclave.P256.Signing.PrivateKey)
    case software(P256.Signing.PrivateKey)

    /// A Secure Enclave key when the Mac has one, otherwise a software key.
    public static func generate(preferSecureEnclave: Bool) throws -> PasskeySigningKey {
        if preferSecureEnclave, SecureEnclave.isAvailable,
           let key = try? SecureEnclave.P256.Signing.PrivateKey() {
            return .secureEnclave(key)
        }
        return .software(P256.Signing.PrivateKey())
    }

    public var publicKey: P256.Signing.PublicKey {
        switch self {
        case .secureEnclave(let key): return key.publicKey
        case .software(let key): return key.publicKey
        }
    }

    /// An ES256 signature (SHA-256 over `data`), DER-encoded as WebAuthn expects.
    public func signature(for data: Data) throws -> Data {
        switch self {
        case .secureEnclave(let key): return try key.signature(for: data).derRepresentation
        case .software(let key): return try key.signature(for: data).derRepresentation
        }
    }

    var kind: String {
        switch self {
        case .secureEnclave: return "secure-enclave"
        case .software: return "software"
        }
    }

    var blob: Data {
        switch self {
        case .secureEnclave(let key): return key.dataRepresentation
        case .software(let key): return key.rawRepresentation
        }
    }

    init(kind: String, blob: Data) throws {
        switch kind {
        case "secure-enclave": self = .secureEnclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob))
        case "software": self = .software(try P256.Signing.PrivateKey(rawRepresentation: blob))
        default: throw PasskeyStoreError.corrupt
        }
    }
}

public enum PasskeyStoreError: Error, Equatable, LocalizedError {
    case keychain(OSStatus)
    case corrupt
    case invalidProfile

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
            return "The Keychain refused the passkey operation: \(detail)"
        case .corrupt:
            return "A stored passkey could not be read."
        case .invalidProfile:
            return "Passkeys belong to one named profile."
        }
    }
}

/// Where a profile's passkeys live. Records and keys are scoped by profile: a lookup never
/// returns another profile's credential. Listing reads records only; the secret part of a
/// passkey is read for the one credential a ceremony signs with.
public protocol PasskeyStore: Sendable {
    /// Where new keys are kept, for `PasskeyRecord.keyStorage`.
    var keyStorage: String { get }
    func makeKey() throws -> PasskeySigningKey
    func records(profile: String, rpID: String?) throws -> [PasskeyRecord]
    func save(_ record: PasskeyRecord, secret: PasskeySecret) throws
    func secret(profile: String, credentialID: Data) throws -> PasskeySecret?
    @discardableResult
    func delete(profile: String, credentialID: Data) throws -> Bool
}

/// Keys and records in memory only: ephemeral profiles, and tests. Dropped with the store.
public final class InMemoryPasskeyStore: PasskeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(record: PasskeyRecord, secret: PasskeySecret)] = []

    public init() {}

    public var keyStorage: String { "memory" }

    public func makeKey() throws -> PasskeySigningKey { .software(P256.Signing.PrivateKey()) }

    public func records(profile: String, rpID: String?) throws -> [PasskeyRecord] {
        lock.withLock {
            entries.map(\.record).filter { $0.profile == profile && (rpID == nil || $0.rpID == rpID) }
        }
    }

    public func save(_ record: PasskeyRecord, secret: PasskeySecret) throws {
        lock.withLock {
            entries.removeAll { $0.record.profile == record.profile && $0.record.credentialID == record.credentialID }
            entries.append((record, secret))
        }
    }

    public func secret(profile: String, credentialID: Data) throws -> PasskeySecret? {
        lock.withLock {
            entries.first { $0.record.profile == profile && $0.record.credentialID == credentialID }?.secret
        }
    }

    public func delete(profile: String, credentialID: Data) throws -> Bool {
        lock.withLock {
            let before = entries.count
            entries.removeAll { $0.record.profile == profile && $0.record.credentialID == credentialID }
            return entries.count != before
        }
    }

    public func removeAll() {
        lock.withLock { entries.removeAll() }
    }
}

/// Passkeys of persistent profiles in the macOS login keychain, one generic-password item per
/// credential: service `town.vapor.browser.passkey:<profile>`, account the credential ID. The
/// record (site, saving origin, user name, creation time) is JSON in the item's generic
/// attribute, which listing reads without decrypting anything. The item's data, read only to
/// sign, holds the key and the user handle. The key is a Secure Enclave key when the Mac has
/// one (CryptoKit wraps it; no keychain entitlement is needed), otherwise a software key
/// protected only by the keychain item. Items never sync. The file-based login keychain ignores
/// `kSecAttrAccessible`, so a backup or migration copies the items; a Secure Enclave key in them
/// stays usable on this Mac only. The item's access list trusts the app that created it, so a
/// differently signed build (an unsigned development build) may get a keychain prompt when it signs.
public struct KeychainPasskeyStore: PasskeyStore, @unchecked Sendable {
    static let servicePrefix = "town.vapor.browser.passkey:"

    private struct Secret: Codable {
        let keyKind: String
        let key: Data
        let userHandle: Data
    }

    /// A `SecKeychain` to use instead of the default search list, for a throwaway keychain.
    private let keychain: AnyObject?
    private let preferSecureEnclave: Bool

    public init(preferSecureEnclave: Bool = true) {
        self.init(keychain: nil, preferSecureEnclave: preferSecureEnclave)
    }

    init(keychain: AnyObject?, preferSecureEnclave: Bool) {
        self.keychain = keychain
        self.preferSecureEnclave = preferSecureEnclave
    }

    public var keyStorage: String {
        preferSecureEnclave && SecureEnclave.isAvailable ? "secure-enclave" : "keychain"
    }

    public func makeKey() throws -> PasskeySigningKey {
        try PasskeySigningKey.generate(preferSecureEnclave: preferSecureEnclave)
    }

    private func service(_ profile: String) throws -> String {
        guard !profile.isEmpty, !StoreId.isEphemeralProfile(profile) else { throw PasskeyStoreError.invalidProfile }
        return Self.servicePrefix + profile
    }

    private func query(_ profile: String, adding: Bool = false, _ extra: [String: Any]) throws -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: try service(profile),
        ]
        if let keychain {
            if adding { query[kSecUseKeychain as String] = keychain } else { query[kSecMatchSearchList as String] = [keychain] }
        }
        query.merge(extra) { _, new in new }
        return query
    }

    /// Attributes only: the item data, which holds the key, is never read here.
    public func records(profile: String, rpID: String?) throws -> [PasskeyRecord] {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(try query(profile, [
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]) as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw PasskeyStoreError.keychain(status) }
        let decoder = JSONDecoder()
        return (result as? [[String: Any]] ?? []).compactMap { attributes -> PasskeyRecord? in
            // An item without a readable record is skipped: one bad item must not disable the rest.
            guard let account = attributes[kSecAttrAccount as String] as? String,
                  let generic = attributes[kSecAttrGeneric as String] as? Data,
                  let record = try? decoder.decode(PasskeyRecord.self, from: generic),
                  record.credentialIDString == account, record.profile == profile
            else { return nil }
            return record
        }
        .filter { rpID == nil || $0.rpID == rpID }
        .sorted { $0.createdAt < $1.createdAt }
    }

    public func secret(profile: String, credentialID: Data) throws -> PasskeySecret? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(try query(profile, [
            kSecAttrAccount as String: Base64URL.encode(credentialID),
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]) as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PasskeyStoreError.keychain(status) }
        guard let data = result as? Data, let secret = try? JSONDecoder().decode(Secret.self, from: data) else {
            throw PasskeyStoreError.corrupt
        }
        return PasskeySecret(key: try PasskeySigningKey(kind: secret.keyKind, blob: secret.key), userHandle: secret.userHandle)
    }

    public func save(_ record: PasskeyRecord, secret: PasskeySecret) throws {
        let data = try JSONEncoder().encode(Secret(keyKind: secret.key.kind, key: secret.key.blob, userHandle: secret.userHandle))
        let generic = try JSONEncoder().encode(record)
        _ = try delete(profile: record.profile, credentialID: record.credentialID)
        let status = SecItemAdd(try query(record.profile, adding: true, [
            kSecAttrAccount as String: record.credentialIDString,
            kSecAttrLabel as String: "Vapor Browser passkey: \(record.rpID)",
            kSecAttrDescription as String: "Vapor Browser passkey",
            kSecAttrGeneric as String: generic,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: data,
        ]) as CFDictionary, nil)
        guard status == errSecSuccess else { throw PasskeyStoreError.keychain(status) }
    }

    public func delete(profile: String, credentialID: Data) throws -> Bool {
        let status = SecItemDelete(try query(profile, [kSecAttrAccount as String: Base64URL.encode(credentialID)]) as CFDictionary)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw PasskeyStoreError.keychain(status) }
        return true
    }
}
