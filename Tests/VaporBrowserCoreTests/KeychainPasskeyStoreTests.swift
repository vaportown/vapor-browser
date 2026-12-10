// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation
import Security
import XCTest
@testable import VaporBrowserCore

/// `KeychainPasskeyStore` against a throwaway keychain file in a temporary directory. The
/// keychain is never added to the search list, so the login keychain is never read or written.
/// Creating a keychain file needs the deprecated `SecKeychain` API; the class is marked
/// deprecated so that use does not warn.
@available(macOS, deprecated: 10.10, message: "Uses the SecKeychain file API for a throwaway keychain.")
final class KeychainPasskeyStoreTests: XCTestCase {
    private var directory: URL!
    private var keychain: SecKeychain!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vapor-passkey-keychain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("test.keychain-db").path
        let password = "throwaway"
        var created: SecKeychain?
        let status = SecKeychainCreate(path, UInt32(password.utf8.count), password, false, nil, &created)
        XCTAssertEqual(status, errSecSuccess)
        keychain = try XCTUnwrap(created)
    }

    override func tearDownWithError() throws {
        if let keychain { SecKeychainDelete(keychain) }
        keychain = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func record(_ id: UInt8, rpID: String = "example.com", profile: String, user: String = "ada@example.com",
                        at seconds: TimeInterval) -> PasskeyRecord {
        PasskeyRecord(credentialID: Data([id, id, id]), rpID: rpID, origin: "https://login.\(rpID)", userName: user,
                      userDisplayName: "Ada", createdAt: Date(timeIntervalSince1970: seconds), profile: profile, keyStorage: "keychain")
    }

    func testSaveListReadOneDeleteAndProfileScoping() throws {
        let store = KeychainPasskeyStore(keychain: keychain, preferSecureEnclave: false)
        let key = try store.makeKey()
        let first = record(1, profile: "claude:work", at: 20)
        let second = record(2, rpID: "other.com", profile: "claude:work", user: "grace@example.com", at: 10)
        let elsewhere = record(3, profile: "claude:home", at: 30)
        try store.save(first, secret: PasskeySecret(key: key, userHandle: Data([7, 7])))
        try store.save(second, secret: PasskeySecret(key: try store.makeKey(), userHandle: Data([8])))
        try store.save(elsewhere, secret: PasskeySecret(key: try store.makeKey(), userHandle: Data([9])))

        // Listing returns the records, oldest first, scoped to the profile and the site.
        XCTAssertEqual(try store.records(profile: "claude:work", rpID: nil), [second, first])
        XCTAssertEqual(try store.records(profile: "claude:work", rpID: "example.com"), [first])
        XCTAssertEqual(try store.records(profile: "claude:home", rpID: nil), [elsewhere])
        XCTAssertEqual(try store.records(profile: "claude:none", rpID: nil), [])

        // Listing never reads item data: with the secret overwritten, the record still lists,
        // and only reading that one secret fails.
        let damaged = SecItemUpdate([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainPasskeyStore.servicePrefix + "claude:work",
            kSecAttrAccount as String: second.credentialIDString,
            kSecMatchSearchList as String: [keychain as Any],
        ] as CFDictionary, [kSecValueData as String: Data("not json".utf8)] as CFDictionary)
        XCTAssertEqual(damaged, errSecSuccess)
        XCTAssertEqual(try store.records(profile: "claude:work", rpID: nil), [second, first])
        XCTAssertThrowsError(try store.secret(profile: "claude:work", credentialID: second.credentialID)) { error in
            XCTAssertEqual(error as? PasskeyStoreError, .corrupt)
        }

        // Reading one secret returns the key and the user handle.
        let secret = try XCTUnwrap(store.secret(profile: "claude:work", credentialID: first.credentialID))
        XCTAssertEqual(secret.userHandle, Data([7, 7]))
        XCTAssertEqual(secret.key.publicKey.rawRepresentation, key.publicKey.rawRepresentation)
        let message = Data("signed".utf8)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: secret.key.signature(for: message))
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: message))

        // Another profile can neither read nor delete it.
        XCTAssertNil(try store.secret(profile: "claude:home", credentialID: first.credentialID))
        XCTAssertFalse(try store.delete(profile: "claude:home", credentialID: first.credentialID))

        XCTAssertTrue(try store.delete(profile: "claude:work", credentialID: first.credentialID))
        XCTAssertFalse(try store.delete(profile: "claude:work", credentialID: first.credentialID))
        XCTAssertNil(try store.secret(profile: "claude:work", credentialID: first.credentialID))
        XCTAssertEqual(try store.records(profile: "claude:work", rpID: nil), [second])
        XCTAssertEqual(try store.records(profile: "claude:home", rpID: nil), [elsewhere])

        // Ephemeral and empty profiles never reach the keychain.
        for profile in ["", "ephemeral:t1"] {
            XCTAssertThrowsError(try store.records(profile: profile, rpID: nil)) { error in
                XCTAssertEqual(error as? PasskeyStoreError, .invalidProfile)
            }
        }
    }
}
