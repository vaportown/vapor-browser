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
/// returns another profile's credential.
public protocol PasskeyStore: Sendable {
    /// Where new keys are kept, for `PasskeyRecord.keyStorage`.
    var keyStorage: String { get }
    func makeKey() throws -> PasskeySigningKey
    func records(profile: String, rpID: String?) throws -> [PasskeyRecord]
    func save(_ record: PasskeyRecord, key: PasskeySigningKey) throws
    func signingKey(profile: String, credentialID: Data) throws -> PasskeySigningKey?
    @discardableResult
    func delete(profile: String, credentialID: Data) throws -> Bool
}

/// Keys and records in memory only: ephemeral profiles, and tests. Dropped with the store.
public final class InMemoryPasskeyStore: PasskeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(record: PasskeyRecord, key: PasskeySigningKey)] = []

    public init() {}

    public var keyStorage: String { "memory" }

    public func makeKey() throws -> PasskeySigningKey { .software(P256.Signing.PrivateKey()) }

    public func records(profile: String, rpID: String?) throws -> [PasskeyRecord] {
        lock.withLock {
            entries.map(\.record).filter { $0.profile == profile && (rpID == nil || $0.rpID == rpID) }
        }
    }

    public func save(_ record: PasskeyRecord, key: PasskeySigningKey) throws {
        lock.withLock {
            entries.removeAll { $0.record.profile == record.profile && $0.record.credentialID == record.credentialID }
            entries.append((record, key))
        }
    }

    public func signingKey(profile: String, credentialID: Data) throws -> PasskeySigningKey? {
        lock.withLock {
            entries.first { $0.record.profile == profile && $0.record.credentialID == credentialID }?.key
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
/// credential: service `town.vapor.browser.passkey:<profile>`, account the credential ID, and
/// data a JSON document holding the record and the key. The key is a Secure Enclave key when
/// the Mac has one (CryptoKit wraps it; no keychain entitlement is needed), otherwise a
/// software key protected only by the keychain item. Items never sync. The file-based login
/// keychain ignores `kSecAttrAccessible`, so a backup or migration copies the items; a Secure
/// Enclave key in them stays usable on this Mac only. The item's access list trusts the app that
/// created it, so a differently signed build (an unsigned development build) may get a keychain prompt.
public struct KeychainPasskeyStore: PasskeyStore, @unchecked Sendable {
    static let servicePrefix = "town.vapor.browser.passkey:"

    private struct Item: Codable {
        let record: PasskeyRecord
        let keyKind: String
        let key: Data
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

    public func records(profile: String, rpID: String?) throws -> [PasskeyRecord] {
        // macOS cannot return the data of several items in one query, so list accounts first.
        var result: CFTypeRef?
        let status = SecItemCopyMatching(try query(profile, [
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]) as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw PasskeyStoreError.keychain(status) }
        let accounts = (result as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
        return try accounts.compactMap { account in
            guard let id = Base64URL.decode(account) else { return nil }
            do {
                return try item(profile: profile, credentialID: id)?.record
            } catch PasskeyStoreError.corrupt {
                // One unreadable item must not disable the profile's other passkeys.
                return nil
            }
        }
        .filter { $0.profile == profile && (rpID == nil || $0.rpID == rpID) }
        .sorted { $0.createdAt < $1.createdAt }
    }

    private func item(profile: String, credentialID: Data) throws -> Item? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(try query(profile, [
            kSecAttrAccount as String: Base64URL.encode(credentialID),
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]) as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PasskeyStoreError.keychain(status) }
        guard let data = result as? Data, let item = try? JSONDecoder().decode(Item.self, from: data),
              item.record.profile == profile, item.record.credentialID == credentialID
        else { throw PasskeyStoreError.corrupt }
        return item
    }

    public func save(_ record: PasskeyRecord, key: PasskeySigningKey) throws {
        let data = try JSONEncoder().encode(Item(record: record, keyKind: key.kind, key: key.blob))
        let account = record.credentialIDString
        _ = try delete(profile: record.profile, credentialID: record.credentialID)
        let status = SecItemAdd(try query(record.profile, adding: true, [
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Vapor Browser passkey: \(record.rpID)",
            kSecAttrDescription as String: "Vapor Browser passkey",
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: data,
        ]) as CFDictionary, nil)
        guard status == errSecSuccess else { throw PasskeyStoreError.keychain(status) }
    }

    public func signingKey(profile: String, credentialID: Data) throws -> PasskeySigningKey? {
        guard let item = try item(profile: profile, credentialID: credentialID) else { return nil }
        return try PasskeySigningKey(kind: item.keyKind, blob: item.key)
    }

    public func delete(profile: String, credentialID: Data) throws -> Bool {
        let status = SecItemDelete(try query(profile, [kSecAttrAccount as String: Base64URL.encode(credentialID)]) as CFDictionary)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw PasskeyStoreError.keychain(status) }
        return true
    }
}
