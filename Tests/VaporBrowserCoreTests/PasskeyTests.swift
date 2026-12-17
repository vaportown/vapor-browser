// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation
import XCTest
@testable import VaporBrowserCore

/// Answers for a person without any window. `answer` nil never answers (until cancelled);
/// `approveWhenCancelled` then approves at the moment the request is cancelled.
private final class StubPresence: PasskeyPresence, @unchecked Sendable {
    var present = true
    var answer: Bool? = true
    var approveWhenCancelled = false
    var signInAnswer = true
    var choice: Int? = 0
    private(set) var confirmations: [PasskeyCreationRequest] = []
    private(set) var signIns: [PasskeySignInRequest] = []
    private(set) var offered: [[PasskeyRecord]] = []
    private(set) var embedded: [(requester: String, top: String)] = []

    func chooseEmbeddedCredential(_ candidates: [PasskeyRecord], origin: String, topOrigin: String) async -> Int? {
        embedded.append((origin, topOrigin))
        return choice
    }

    func personCanRespond() async -> Bool { present }

    func confirmCreation(_ request: PasskeyCreationRequest) async -> Bool {
        confirmations.append(request)
        if let answer { return answer }
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        return approveWhenCancelled
    }

    func confirmSignIn(_ request: PasskeySignInRequest) async -> Bool {
        signIns.append(request)
        return signInAnswer
    }

    func chooseCredential(_ candidates: [PasskeyRecord], origin: String) async -> Int? {
        offered.append(candidates)
        return choice
    }
}

/// A minimal CBOR reader written apart from `CBORValue`, so the encoder is checked against an
/// independent parse rather than against itself.
private enum CBOR: Equatable {
    case int(Int)
    case bytes(Data)
    case text(String)
    case array([CBOR])
    case map([(CBOR, CBOR)])

    static func == (lhs: CBOR, rhs: CBOR) -> Bool {
        switch (lhs, rhs) {
        case let (.int(a), .int(b)): return a == b
        case let (.bytes(a), .bytes(b)): return a == b
        case let (.text(a), .text(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.map(a), .map(b)): return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    subscript(key: CBOR) -> CBOR? {
        guard case .map(let pairs) = self else { return nil }
        return pairs.first { $0.0 == key }?.1
    }

    struct Malformed: Error {}

    /// Parses one item from `data[offset...]`, advancing `offset`.
    static func parse(_ data: [UInt8], _ offset: inout Int) throws -> CBOR {
        guard offset < data.count else { throw Malformed() }
        let head = data[offset]
        offset += 1
        let major = head >> 5
        let info = Int(head & 0x1f)
        var argument = 0
        switch info {
        case 0..<24: argument = info
        case 24, 25, 26, 27:
            let width = 1 << (info - 24)
            guard offset + width <= data.count else { throw Malformed() }
            for byte in data[offset..<offset + width] { argument = argument << 8 | Int(byte) }
            offset += width
        default: throw Malformed()
        }
        switch major {
        case 0: return .int(argument)
        case 1: return .int(-1 - argument)
        case 2, 3:
            guard offset + argument <= data.count else { throw Malformed() }
            let slice = Data(data[offset..<offset + argument])
            offset += argument
            return major == 2 ? .bytes(slice) : .text(String(decoding: slice, as: UTF8.self))
        case 4: return .array(try (0..<argument).map { _ in try parse(data, &offset) })
        case 5: return .map(try (0..<argument).map { _ in (try parse(data, &offset), try parse(data, &offset)) })
        default: throw Malformed()
        }
    }

    /// The single item `data` holds, refusing trailing bytes.
    static func parseAll(_ data: Data) throws -> CBOR {
        let bytes = [UInt8](data)
        var offset = 0
        let value = try parse(bytes, &offset)
        guard offset == bytes.count else { throw Malformed() }
        return value
    }
}

final class PasskeyTests: XCTestCase {
    private let origin = PasskeyOrigin(scheme: "https", host: "login.example.com", port: nil)
    private let challenge = Data((0..<32).map { UInt8($0) })

    private func creation(userID: Data = Data([7, 7, 7]), rpID: String? = "example.com", algs: [Int] = [-8, -7, -257],
                          exclude: [Data] = [], attachment: String? = nil, timeout: Double? = nil) -> PasskeyCreationOptions {
        PasskeyCreationOptions(
            rp: .init(id: rpID, name: "Example"),
            user: .init(id: Base64URL.encode(userID), name: "ada@example.com", displayName: "Ada"),
            challenge: Base64URL.encode(challenge),
            pubKeyCredParams: algs.map { .init(alg: $0) },
            timeout: timeout,
            excludeCredentials: exclude.map { PasskeyCredentialDescriptor(id: Base64URL.encode($0)) },
            authenticatorSelection: .init(authenticatorAttachment: attachment, residentKey: "required", userVerification: "preferred"),
            attestation: "direct",
            credProps: true
        )
    }

    private func request(rpID: String? = "example.com", allow: [PasskeyCredentialDescriptor] = []) -> PasskeyRequestOptions {
        PasskeyRequestOptions(challenge: Base64URL.encode(challenge), rpId: rpID, allowCredentials: allow, userVerification: "required")
    }

    private func expect(_ expected: String, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as PasskeyError {
            XCTAssertEqual(error.domExceptionName, expected, error.message, file: file, line: line)
        } catch {
            XCTFail("Unexpected \(error)", file: file, line: line)
        }
    }

    // MARK: Public suffixes and relying party IDs

    func testPublicSuffixListRules() {
        XCTAssertEqual(PublicSuffixList.publicSuffix(of: "www.example.co.uk"), "co.uk")
        XCTAssertEqual(PublicSuffixList.registrableDomain(of: "a.b.example.co.uk"), "example.co.uk")
        XCTAssertEqual(PublicSuffixList.registrableDomain(of: "octocat.github.io"), "octocat.github.io")
        for suffix in ["com", "co.uk", "github.io", "appspot.com", "blogspot.com"] {
            XCTAssertTrue(PublicSuffixList.isPublicSuffix(suffix), suffix)
        }
        XCTAssertFalse(PublicSuffixList.isPublicSuffix("example.com"))
        // `*.ck` with the exception `!www.ck`.
        XCTAssertEqual(PublicSuffixList.publicSuffix(of: "shop.anything.ck"), "anything.ck")
        XCTAssertEqual(PublicSuffixList.publicSuffix(of: "www.ck"), "ck")
        XCTAssertEqual(PublicSuffixList.registrableDomain(of: "www.ck"), "www.ck")
        // An unlisted top-level label is its own suffix.
        XCTAssertEqual(PublicSuffixList.publicSuffix(of: "host.notarealtld"), "notarealtld")
        XCTAssertNil(PublicSuffixList.registrableDomain(of: "co.uk"))
    }

    func testRelyingPartyIDMustBeTheHostOrARegistrableSuffix() throws {
        XCTAssertEqual(try PasskeyRelyingParty.resolveRPID(nil, origin: origin), "login.example.com")
        XCTAssertEqual(try PasskeyRelyingParty.resolveRPID("example.com", origin: origin), "example.com")
        XCTAssertEqual(try PasskeyRelyingParty.resolveRPID("Login.Example.com", origin: origin), "login.example.com")

        let uk = PasskeyOrigin(scheme: "https", host: "www.shop.co.uk", port: nil)
        XCTAssertEqual(try PasskeyRelyingParty.resolveRPID("shop.co.uk", origin: uk), "shop.co.uk")
        let pages = PasskeyOrigin(scheme: "https", host: "octocat.github.io", port: nil)
        XCTAssertEqual(try PasskeyRelyingParty.resolveRPID("octocat.github.io", origin: pages), "octocat.github.io")
        let refused: [(String, PasskeyOrigin)] = [
            ("co.uk", uk), ("uk", uk), ("github.io", pages), ("other.com", origin), ("ample.com", origin),
            ("com", origin), ("sub.login.example.com", origin), ("", origin), ("exa mple.com", origin),
        ]
        for (rpID, page) in refused {
            XCTAssertThrowsError(try PasskeyRelyingParty.resolveRPID(rpID, origin: page), rpID) { error in
                XCTAssertEqual((error as? PasskeyError)?.domExceptionName, "SecurityError")
            }
        }
        // A page served from a public suffix may use exactly its own host.
        let suffixHost = PasskeyOrigin(scheme: "https", host: "github.io", port: nil)
        XCTAssertEqual(try PasskeyRelyingParty.resolveRPID("github.io", origin: suffixHost), "github.io")
    }

    func testOnlySecureDomainOriginsMayUsePasskeys() throws {
        let insecure = ["http://example.com", "https://127.0.0.1", "https://[::1]", "ftp://example.com"]
        for text in insecure {
            let page = try XCTUnwrap(PasskeyOrigin(url: try XCTUnwrap(URL(string: text))))
            XCTAssertThrowsError(try PasskeyRelyingParty.effectiveDomain(of: page), text)
        }
        XCTAssertThrowsError(try PasskeyRelyingParty.effectiveDomain(of: PasskeyOrigin(scheme: "", host: "", port: 0)))
        let local = PasskeyOrigin(scheme: "http", host: "localhost", port: 8080)
        XCTAssertEqual(try PasskeyRelyingParty.effectiveDomain(of: local), "localhost")
        XCTAssertEqual(local.serialized, "http://localhost:8080")
        XCTAssertEqual(PasskeyOrigin(scheme: "HTTPS", host: "Example.com", port: 443).serialized, "https://example.com")
    }

    // MARK: Encodings

    func testBase64URLRoundTripsAndRefusesStandardAlphabet() {
        let bytes = Data([0xfb, 0xff, 0xfe, 0x00, 0x01])
        XCTAssertEqual(Base64URL.encode(bytes), "-__-AAE")
        XCTAssertEqual(Base64URL.decode("-__-AAE"), bytes)
        XCTAssertEqual(Base64URL.decode("-__-AAE="), bytes)
        XCTAssertNil(Base64URL.decode("+//+AAE"))
        XCTAssertNil(Base64URL.decode("A"))
        XCTAssertEqual(Base64URL.decode(""), Data())
    }

    func testClientDataJSONUsesTheFixedSerialization() {
        let json = WebAuthnEncoding.clientDataJSON(type: .create, challenge: Data([1, 2, 3]), origin: "https://login.example.com")
        XCTAssertEqual(String(decoding: json, as: UTF8.self),
                       #"{"type":"webauthn.create","challenge":"AQID","origin":"https://login.example.com","crossOrigin":false}"#)
        XCTAssertEqual(WebAuthnEncoding.serializeString("a\"b\\c\u{1}\u{1f}é"), #""a\"b\\c\u0001\u001fé""#)
    }

    func testCBORUsesShortestHeads() {
        XCTAssertEqual(CBORValue.int(0).encoded(), Data([0x00]))
        XCTAssertEqual(CBORValue.int(23).encoded(), Data([0x17]))
        XCTAssertEqual(CBORValue.int(24).encoded(), Data([0x18, 0x18]))
        XCTAssertEqual(CBORValue.int(256).encoded(), Data([0x19, 0x01, 0x00]))
        XCTAssertEqual(CBORValue.int(-1).encoded(), Data([0x20]))
        XCTAssertEqual(CBORValue.int(-7).encoded(), Data([0x26]))
        XCTAssertEqual(CBORValue.int(-257).encoded(), Data([0x39, 0x01, 0x00]))
        XCTAssertEqual(CBORValue.int(70_000).encoded(), Data([0x1a, 0x00, 0x01, 0x11, 0x70]))
        XCTAssertEqual(CBORValue.text("fmt").encoded(), Data([0x63, 0x66, 0x6d, 0x74]))
        XCTAssertEqual(CBORValue.bytes(Data(count: 32)).encoded().prefix(2), Data([0x58, 0x20]))
        XCTAssertEqual(CBORValue.map([]).encoded(), Data([0xa0]))
        XCTAssertEqual(CBORValue.array([.int(1), .text("a")]).encoded(), Data([0x82, 0x01, 0x61, 0x61]))
    }

    func testCOSEKeyAuthenticatorDataAndAttestationObjectLayout() throws {
        let key = P256.Signing.PrivateKey()
        let raw = key.publicKey.rawRepresentation
        // RFC 9053 EC2 key: kty 2, alg -7 (ES256), crv 1 (P-256), x and y from CryptoKit.
        let cose = try CBOR.parseAll(WebAuthnEncoding.coseKey(key.publicKey))
        XCTAssertEqual(cose[.int(1)], .int(2))
        XCTAssertEqual(cose[.int(3)], .int(-7))
        XCTAssertEqual(cose[.int(-1)], .int(1))
        XCTAssertEqual(cose[.int(-2)], .bytes(raw.prefix(32)))
        XCTAssertEqual(cose[.int(-3)], .bytes(raw.suffix(32)))
        guard case .map(let coseEntries) = cose else { return XCTFail("COSE key is not a map") }
        XCTAssertEqual(coseEntries.map(\.0), [.int(1), .int(3), .int(-1), .int(-2), .int(-3)], "CTAP2 canonical key order")

        let id = Data([0xaa, 0xbb, 0xcc])
        let flags = WebAuthnEncoding.Flag.userPresent | WebAuthnEncoding.Flag.userVerified
        let created = WebAuthnEncoding.authenticatorData(rpID: "example.com", flags: flags, signCount: 0,
                                                         attestedCredential: (id, key.publicKey))
        XCTAssertEqual(created.prefix(32), Data(SHA256.hash(data: Data("example.com".utf8))))
        XCTAssertEqual(created[32], 0x45, "UP | UV | AT, and BE/BS clear")
        XCTAssertEqual(created[33..<37], Data([0, 0, 0, 0]))
        XCTAssertEqual(created[37..<53], Data(count: 16), "all-zero AAGUID")
        XCTAssertEqual(created[53..<55], Data([0x00, 0x03]))
        XCTAssertEqual(created[55..<58], id)
        XCTAssertEqual(try CBOR.parseAll(created.suffix(from: 58)), cose, "the COSE key ends the authenticator data")

        let asserted = WebAuthnEncoding.authenticatorData(rpID: "example.com", flags: flags, signCount: 0)
        XCTAssertEqual(asserted.count, 37)
        XCTAssertEqual(asserted[32], 0x05)

        let attestation = try CBOR.parseAll(WebAuthnEncoding.noneAttestationObject(authenticatorData: created))
        XCTAssertEqual(attestation, .map([(.text("fmt"), .text("none")), (.text("attStmt"), .map([])), (.text("authData"), .bytes(created))]))
    }

    // MARK: Ceremonies

    func testRegisterThenSignInProducesAVerifiableAssertion() async throws {
        let store = InMemoryPasskeyStore()
        let presence = StubPresence()
        let authenticator = PasskeyAuthenticator(store: store)
        let (created, record) = try await authenticator.register(creation(), origin: origin, profile: "claude:work", presence: presence)
        XCTAssertEqual(presence.confirmations.first?.rpID, "example.com")
        XCTAssertEqual(presence.confirmations.first?.profile, "claude:work")
        XCTAssertEqual(record.keyStorage, "memory")
        XCTAssertEqual(record.origin, "https://login.example.com")
        XCTAssertEqual(created.publicKeyAlgorithm, -7)
        XCTAssertEqual(created.transports, ["internal"])
        XCTAssertTrue(created.credProps)
        XCTAssertEqual(Base64URL.decode(created.id)?.count, 16)

        let clientData = try XCTUnwrap(Base64URL.decode(created.clientDataJSON))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: clientData) as? [String: Any])
        XCTAssertEqual(parsed["type"] as? String, "webauthn.create")
        XCTAssertEqual(parsed["origin"] as? String, "https://login.example.com")
        XCTAssertEqual(parsed["challenge"] as? String, Base64URL.encode(challenge))
        let publicKey = try P256.Signing.PublicKey(derRepresentation: XCTUnwrap(Base64URL.decode(created.publicKey)))
        let authData = try XCTUnwrap(Base64URL.decode(created.authenticatorData))
        XCTAssertEqual(authData.suffix(77), WebAuthnEncoding.coseKey(publicKey))
        XCTAssertEqual(Base64URL.decode(created.attestationObject),
                       WebAuthnEncoding.noneAttestationObject(authenticatorData: authData))

        let (assertion, used) = try await authenticator.authenticate(request(), origin: origin, profile: "claude:work", presence: presence)
        XCTAssertEqual(used, record)
        XCTAssertEqual(assertion.id, created.id)
        XCTAssertEqual(Base64URL.decode(try XCTUnwrap(assertion.userHandle)), Data([7, 7, 7]))
        let assertionData = try XCTUnwrap(Base64URL.decode(assertion.authenticatorData))
        let assertionClient = try XCTUnwrap(Base64URL.decode(assertion.clientDataJSON))
        XCTAssertEqual(assertionData.prefix(32), Data(SHA256.hash(data: Data("example.com".utf8))))
        XCTAssertEqual(assertionData[32], 0x05)
        XCTAssertEqual(String(decoding: assertionClient, as: UTF8.self),
                       #"{"type":"webauthn.get","challenge":""# + Base64URL.encode(challenge) + #"","origin":"https://login.example.com","crossOrigin":false}"#)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: XCTUnwrap(Base64URL.decode(assertion.signature)))
        XCTAssertTrue(publicKey.isValidSignature(signature, for: assertionData + Data(SHA256.hash(data: assertionClient))))
        XCTAssertTrue(presence.offered.isEmpty && presence.signIns.isEmpty,
                      "The page that saved the only passkey signs in without asking.")

        // Another profile never sees this profile's passkey.
        await expect("NotAllowedError") {
            _ = try await authenticator.authenticate(self.request(), origin: self.origin, profile: "claude:other", presence: presence)
        }
    }

    func testCreationNeedsAPersonAndES256() async throws {
        let store = InMemoryPasskeyStore()
        let presence = StubPresence()
        var authenticator = PasskeyAuthenticator(store: store)
        authenticator.timeoutRangeMs = 1...50

        await expect("NotSupportedError") {
            _ = try await authenticator.register(self.creation(algs: [-8, -257]), origin: self.origin, profile: "p", presence: presence)
        }
        _ = try await authenticator.register(creation(algs: []), origin: origin, profile: "p", presence: presence)

        await expect("TypeError") {
            _ = try await authenticator.register(self.creation(userID: Data(count: 65)), origin: self.origin, profile: "p", presence: presence)
        }
        await expect("SecurityError") {
            _ = try await authenticator.register(self.creation(rpID: "co.uk"), origin: self.origin, profile: "p", presence: presence)
        }
        do {
            _ = try await authenticator.register(creation(attachment: "cross-platform"), origin: origin, profile: "p", presence: presence)
            XCTFail("Expected NotAllowedError")
        } catch let error as PasskeyError {
            XCTAssertEqual(error.notice, .otherDevice)
        }

        presence.present = false
        do {
            _ = try await authenticator.register(creation(userID: Data([2])), origin: origin, profile: "p", presence: presence)
            XCTFail("Expected NotAllowedError")
        } catch let error as PasskeyError {
            XCTAssertEqual(error.domExceptionName, "NotAllowedError")
            XCTAssertEqual(error.notice, .needsPerson)
        }
        presence.present = true
        presence.answer = false
        await expect("NotAllowedError") {
            _ = try await authenticator.register(self.creation(userID: Data([2])), origin: self.origin, profile: "p", presence: presence)
        }
        presence.answer = nil
        await expect("NotAllowedError") {
            _ = try await authenticator.register(self.creation(userID: Data([2]), timeout: 20), origin: self.origin, profile: "p", presence: presence)
        }
        let options = creation(userID: Data([3]), timeout: 50)
        let page = origin
        let frozen = authenticator
        let pending = Task { try await frozen.register(options, origin: page, profile: "p", presence: presence) }
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Expected AbortError")
        } catch let error as PasskeyError {
            XCTAssertEqual(error, .abort)
        }
        XCTAssertEqual(try store.records(profile: "p", rpID: nil).count, 1, "Only the approved passkey was saved.")
    }

    func testExcludeAllowAndChoosingAmongDiscoverablePasskeys() async throws {
        let store = InMemoryPasskeyStore()
        let presence = StubPresence()
        let authenticator = PasskeyAuthenticator(store: store)
        let (first, _) = try await authenticator.register(creation(userID: Data([1])), origin: origin, profile: "p", presence: presence)
        let (second, _) = try await authenticator.register(creation(userID: Data([2])), origin: origin, profile: "p", presence: presence)
        let firstID = try XCTUnwrap(Base64URL.decode(first.id))

        // An unsupported credential type cannot turn an allow list into a request for every key.
        await expect("NotAllowedError") {
            let bad = self.request(allow: [.init(type: "unknown", id: first.id)])
            _ = try await authenticator.authenticate(bad, origin: self.origin, profile: "p", presence: presence)
        }
        XCTAssertTrue(presence.offered.isEmpty)

        // An excluded passkey: the person answers first, then the page learns it is registered.
        let asked = presence.confirmations.count
        await expect("InvalidStateError") {
            _ = try await authenticator.register(self.creation(userID: Data([3]), exclude: [firstID]), origin: self.origin, profile: "p", presence: presence)
        }
        XCTAssertEqual(presence.confirmations.count, asked + 1)
        XCTAssertEqual(presence.confirmations.last?.alreadyRegistered, true)
        presence.answer = false
        await expect("NotAllowedError") {
            _ = try await authenticator.register(self.creation(userID: Data([3]), exclude: [firstID]), origin: self.origin, profile: "p", presence: presence)
        }
        presence.answer = true
        presence.present = false
        await expect("NotAllowedError") {
            _ = try await authenticator.register(self.creation(userID: Data([3]), exclude: [firstID]), origin: self.origin, profile: "p", presence: presence)
        }
        presence.present = true
        XCTAssertEqual(try store.records(profile: "p", rpID: nil).count, 2)

        // The same site and user adds a passkey and keeps the earlier one: the site has not
        // accepted the new one when it is saved.
        let (replacement, _) = try await authenticator.register(creation(userID: Data([2])), origin: origin, profile: "p", presence: presence)
        XCTAssertEqual(presence.confirmations.last?.hasExisting, true)
        XCTAssertEqual(Set(try store.records(profile: "p", rpID: "example.com").map(\.credentialIDString)), [first.id, second.id, replacement.id])
        XCTAssertNotNil(try store.secret(profile: "p", credentialID: XCTUnwrap(Base64URL.decode(second.id))))

        let (allowed, _) = try await authenticator.authenticate(
            request(allow: [PasskeyCredentialDescriptor(id: replacement.id), PasskeyCredentialDescriptor(id: "AAAA")]),
            origin: origin, profile: "p", presence: presence)
        XCTAssertEqual(allowed.id, replacement.id)
        XCTAssertTrue(presence.offered.isEmpty)

        presence.choice = 1
        let (picked, _) = try await authenticator.authenticate(request(), origin: origin, profile: "p", presence: presence)
        XCTAssertEqual(presence.offered.last?.count, 3)
        XCTAssertEqual(picked.id, presence.offered.last?[1].credentialIDString)

        presence.choice = nil
        await expect("NotAllowedError") {
            _ = try await authenticator.authenticate(self.request(), origin: self.origin, profile: "p", presence: presence)
        }
        presence.present = false
        await expect("NotAllowedError") {
            _ = try await authenticator.authenticate(self.request(), origin: self.origin, profile: "p", presence: presence)
        }
        await expect("SecurityError") {
            _ = try await authenticator.authenticate(self.request(rpID: "github.io"), origin: self.origin, profile: "p", presence: presence)
        }
    }

    // spec[verify view.browser.delegated-sign-in]
    func testEmbeddedSignInAlwaysNeedsConsentAndSignsTheRequestingAndTopOrigins() async throws {
        let presence = StubPresence()
        let authenticator = PasskeyAuthenticator(store: InMemoryPasskeyStore())
        let (created, _) = try await authenticator.register(creation(), origin: origin, profile: "p", presence: presence)
        let top = PasskeyOrigin(scheme: "https", host: "shop.example.org", port: 8443)
        func sign(_ embedding: PasskeyOrigin) async throws -> PasskeyAssertionResult {
            try await authenticator.authenticate(request(), origin: origin, profile: "p", presence: presence, topOrigin: embedding).result
        }
        presence.present = false
        await expect("NotAllowedError") { _ = try await sign(top) }
        XCTAssertTrue(presence.embedded.isEmpty)
        presence.present = true
        presence.choice = nil
        await expect("NotAllowedError") { _ = try await sign(top) }
        presence.choice = 0
        let assertion = try await sign(top)
        XCTAssertEqual(presence.embedded.map(\.top), [top.serialized, top.serialized])
        XCTAssertEqual(presence.embedded.last?.requester, origin.serialized)
        let client = try XCTUnwrap(Base64URL.decode(assertion.clientDataJSON))
        let expected = #"{"type":"webauthn.get","challenge":"\#(Base64URL.encode(challenge))","origin":"https://login.example.com","crossOrigin":true,"topOrigin":"https://shop.example.org:8443"}"#
        XCTAssertEqual(String(decoding: client, as: UTF8.self), expected)
        let publicKey = try P256.Signing.PublicKey(derRepresentation: XCTUnwrap(Base64URL.decode(created.publicKey)))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: XCTUnwrap(Base64URL.decode(assertion.signature)))
        let data = try XCTUnwrap(Base64URL.decode(assertion.authenticatorData))
        XCTAssertTrue(publicKey.isValidSignature(signature, for: data + Data(SHA256.hash(data: client))))

        let same = try await sign(origin)
        XCTAssertEqual(presence.embedded.count, 3, "A matching origin never skips consent inside a frame.")
        XCTAssertEqual(Base64URL.decode(same.clientDataJSON), WebAuthnEncoding.clientDataJSON(
            type: .get, challenge: challenge, origin: origin.serialized
        ))
        XCTAssertTrue(presence.signIns.isEmpty && presence.offered.isEmpty)
    }

    func testSignInFromAnotherOriginOfTheSiteNeedsTheSheet() async throws {
        let store = InMemoryPasskeyStore()
        let presence = StubPresence()
        let authenticator = PasskeyAuthenticator(store: store)
        let (created, _) = try await authenticator.register(creation(), origin: origin, profile: "p", presence: presence)
        let other = PasskeyOrigin(scheme: "https", host: "uploads.example.com", port: nil)

        // Another origin under the same rpId: the person sees who asks and which page saved it.
        let (assertion, _) = try await authenticator.authenticate(request(), origin: other, profile: "p", presence: presence)
        XCTAssertEqual(assertion.id, created.id)
        XCTAssertEqual(presence.signIns.map(\.origin), ["https://uploads.example.com"])
        XCTAssertEqual(presence.signIns.first?.record.origin, "https://login.example.com")
        let client = try XCTUnwrap(Base64URL.decode(assertion.clientDataJSON))
        XCTAssertTrue(String(decoding: client, as: UTF8.self).contains(#""origin":"https://uploads.example.com""#))

        presence.signInAnswer = false
        await expect("NotAllowedError") {
            _ = try await authenticator.authenticate(self.request(), origin: other, profile: "p", presence: presence)
        }
        presence.present = false
        do {
            _ = try await authenticator.authenticate(request(), origin: other, profile: "p", presence: presence)
            XCTFail("Expected NotAllowedError")
        } catch let error as PasskeyError {
            XCTAssertEqual(error.domExceptionName, "NotAllowedError")
            XCTAssertEqual(error.notice, .needsPerson)
        }
        // The saving origin still signs in with nobody present.
        _ = try await authenticator.authenticate(request(), origin: origin, profile: "p", presence: presence)
        XCTAssertEqual(presence.signIns.count, 2)

        // A record without a saved origin always asks.
        let legacy = PasskeyRecord(credentialID: Data([9, 9]), rpID: "legacy.example", origin: nil, userName: "ada", userDisplayName: "Ada",
                                   createdAt: Date(), profile: "p", keyStorage: "memory")
        try store.save(legacy, secret: PasskeySecret(key: .software(P256.Signing.PrivateKey()), userHandle: Data([1])))
        let legacyOrigin = PasskeyOrigin(scheme: "https", host: "legacy.example", port: nil)
        await expect("NotAllowedError") {
            _ = try await authenticator.authenticate(self.request(rpID: nil), origin: legacyOrigin, profile: "p", presence: presence)
        }
        presence.present = true
        presence.signInAnswer = true
        _ = try await authenticator.authenticate(request(rpID: nil), origin: legacyOrigin, profile: "p", presence: presence)
        XCTAssertEqual(presence.signIns.last?.record.origin, nil)
    }

    func testAbortAfterApprovalSavesNothing() async throws {
        let store = InMemoryPasskeyStore()
        let presence = StubPresence()
        presence.answer = nil
        presence.approveWhenCancelled = true
        let authenticator = PasskeyAuthenticator(store: store)
        let options = creation()
        let page = origin
        let pending = Task { try await authenticator.register(options, origin: page, profile: "p", presence: presence) }
        while presence.confirmations.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Expected AbortError")
        } catch let error as PasskeyError {
            XCTAssertEqual(error, .abort)
        }
        XCTAssertTrue(try store.records(profile: "p", rpID: nil).isEmpty)
    }

    func testOpaqueAndNonWebOriginsAreRefused() {
        XCTAssertNil(PasskeyOrigin.calling(protocol: "", host: "", port: 0), "opaque origin")
        XCTAssertNil(PasskeyOrigin.calling(protocol: "https", host: "", port: 0))
        XCTAssertNil(PasskeyOrigin.calling(protocol: "file", host: "", port: 0))
        XCTAssertNil(PasskeyOrigin.calling(protocol: "data", host: "", port: 0))
        XCTAssertNil(PasskeyOrigin.calling(protocol: "vapor-app", host: "example.com", port: 0))
        XCTAssertEqual(PasskeyOrigin.calling(protocol: "https", host: "Example.com", port: 443)?.serialized, "https://example.com")
        XCTAssertEqual(PasskeyOrigin.calling(protocol: "http", host: "localhost", port: 8080)?.serialized, "http://localhost:8080")
        XCTAssertTrue(passkeyUserScriptJS.contains("if (w.origin === 'null') return;"))
    }

    func testMissingPasskeysSayWhichNoticeApplies() async throws {
        let authenticator = PasskeyAuthenticator(store: InMemoryPasskeyStore())
        let presence = StubPresence()
        let cases: [([PasskeyCredentialDescriptor], PasskeyNotice)] = [
            ([], .noSavedPasskey),
            ([PasskeyCredentialDescriptor(id: "AAAA", transports: ["internal", "hybrid"])], .noSavedPasskey),
            ([PasskeyCredentialDescriptor(id: "AAAA")], .noSavedPasskey),
            ([PasskeyCredentialDescriptor(id: "AAAA", transports: ["usb", "nfc"]),
              PasskeyCredentialDescriptor(id: "AQID", transports: ["hybrid"])], .otherDevice),
        ]
        for (allow, notice) in cases {
            do {
                _ = try await authenticator.authenticate(request(allow: allow), origin: origin, profile: "p", presence: presence)
                XCTFail("Expected NotAllowedError")
            } catch let error as PasskeyError {
                XCTAssertEqual(error.domExceptionName, "NotAllowedError")
                XCTAssertEqual(error.notice, notice)
            }
        }
    }

    func testErrorNamesMatchDOMExceptions() {
        XCTAssertEqual(PasskeyError.notAllowed("x").domExceptionName, "NotAllowedError")
        XCTAssertEqual(PasskeyError.invalidState("x").domExceptionName, "InvalidStateError")
        XCTAssertEqual(PasskeyError.notSupported("x").domExceptionName, "NotSupportedError")
        XCTAssertEqual(PasskeyError.security("x").domExceptionName, "SecurityError")
        XCTAssertEqual(PasskeyError.abort.domExceptionName, "AbortError")
        XCTAssertEqual(PasskeyError.type("x").domExceptionName, "TypeError")
        XCTAssertEqual(PasskeyAuthenticator(store: InMemoryPasskeyStore()).clampedTimeout(nil), 300_000)
        XCTAssertEqual(PasskeyAuthenticator(store: InMemoryPasskeyStore()).clampedTimeout(1), 10_000)
        XCTAssertEqual(PasskeyAuthenticator(store: InMemoryPasskeyStore()).clampedTimeout(.infinity), 300_000)
    }

    func testPageScriptLocksItsMethodsAndPassesOtherCredentialsThrough() {
        XCTAssertTrue(passkeyUserScriptJS.contains("handlers.vaporPasskey"))
        XCTAssertTrue(passkeyUserScriptJS.contains("writable: false, configurable: false"))
        XCTAssertTrue(passkeyUserScriptJS.contains("apply(origCreate, this, arguments)"))
        XCTAssertTrue(passkeyUserScriptJS.contains("apply(origGet, this, arguments)"))
        XCTAssertFalse(passkeyUserScriptJS.contains("console.log"))
        XCTAssertTrue(passkeyUserScriptJS.contains("if (!hasActivation())"), "create() needs a click or key press")
    }

    func testPasskeyRecordPersistsExplicitCOSEAlgorithmAndDecodesLegacyRecords() throws {
        let record = PasskeyRecord(
            credentialID: Data([1, 2, 3, 4]),
            rpID: "vapor.town",
            origin: "https://vapor.town",
            userName: "ada",
            userDisplayName: "Ada",
            createdAt: Date(timeIntervalSince1970: 1_765_000_000),
            profile: "work",
            keyStorage: "memory"
        )
        XCTAssertEqual(record.algorithm, -7)
        let encoded = try JSONEncoder().encode(record)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(json.contains("\"algorithm\":-7"))
        XCTAssertEqual(try JSONDecoder().decode(PasskeyRecord.self, from: encoded), record)

        // Legacy saved JSON without `algorithm` decodes cleanly as ES256 (-7).
        let legacyJSON = #"{"credentialID":"AQIDBA==","rpID":"vapor.town","origin":"https://vapor.town","userName":"ada","userDisplayName":"Ada","createdAt":786668800,"profile":"work","keyStorage":"memory"}"#
        let decodedLegacy = try JSONDecoder().decode(PasskeyRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.algorithm, -7)
    }

    func testRelatedOriginDocumentMustBeAnArrayOfStrings() throws {
        for document in [
            #"{"origins":[false,"https://login.example.com"]}"#,
            #"{"origins":["https://login.example.com",null]}"#,
            #"{"origins":["https://login.example.com:0"]}"#,
            #"{"origins":["https://login.example.com:65536"]}"#,
            #"{"origins":["http://login.example.com","https://login.example.com/path"]}"#,
            #"{"origins":["https://other.test@login.example.com","https://login.example.com:8443"]}"#,
            #"{"origins":"https://login.example.com"}"#,
            #"{"origins":["https://login.example.com"]}"# + String(repeating: " ", count: 65_536)
        ] {
            XCTAssertNil(PasskeyRelyingParty.validateRelatedOrigins(
                origin: origin, rpID: "sign-in.test", documentData: Data(document.utf8)
            ), String(document.prefix(100)))
        }
    }

    func testRelatedOriginRequestsRespectWebAuthnLabelLimitAndHttpsRules() throws {
        let rpID = "sign-in.test"
        let http = PasskeyOrigin(scheme: "http", host: "localhost", port: nil)
        XCTAssertEqual(PasskeyRelyingParty.candidateRelatedRPID("SIGN-IN.test", origin: origin), rpID)
        for name in ["example.com", "login.example.com", "com", "co.uk", "a.local", "b.localhost", "127.0.0.1"] {
            XCTAssertNil(PasskeyRelyingParty.candidateRelatedRPID(name, origin: origin), name)
        }
        XCTAssertNil(PasskeyRelyingParty.candidateRelatedRPID(rpID, origin: http))
        let doc = Data("""
        {"origins":["broken","https://example.co.uk","https://two.test","https://three.test",
                    "https://four.test","https://five.test","https://six.test","https://login.example.com:443"]}
        """.utf8)
        let sixth = PasskeyOrigin(scheme: "https", host: "six.test", port: nil)
        XCTAssertNil(PasskeyRelyingParty.validateRelatedOrigins(origin: sixth, rpID: rpID, documentData: doc))
        let approval = try XCTUnwrap(PasskeyRelyingParty.validateRelatedOrigins(origin: origin, rpID: rpID, documentData: doc))
        XCTAssertEqual(try PasskeyRelyingParty.resolveRPID(rpID, origin: origin, relatedOrigin: approval), rpID)
        XCTAssertThrowsError(try PasskeyRelyingParty.resolveRPID(rpID, origin: origin))
        XCTAssertThrowsError(try PasskeyRelyingParty.resolveRPID("other.test", origin: origin, relatedOrigin: approval))
        XCTAssertThrowsError(try PasskeyRelyingParty.resolveRPID(rpID, origin: sixth, relatedOrigin: approval))
        let idn = PasskeyOrigin(scheme: "https", host: "xn--mnchen-3ya.de", port: nil)
        XCTAssertNotNil(PasskeyRelyingParty.validateRelatedOrigins(
            origin: idn, rpID: rpID, documentData: Data(#"{"origins":["https://münchen.de"]}"#.utf8)
        ))
    }

    // spec[verify view.browser.profile-isolated+2]
    func testRelatedPasskeyRequiresConsentAcrossOriginsAndStaysInOneProfile() async throws {
        let presence = StubPresence()
        let authenticator = PasskeyAuthenticator(store: InMemoryPasskeyStore())
        let rpID = "sign-in.test"
        let other = PasskeyOrigin(scheme: "https", host: "other.example.com", port: nil)
        let document = Data(#"{"origins":["https://login.example.com","https://other.example.com"]}"#.utf8)
        let approval = try XCTUnwrap(PasskeyRelyingParty.validateRelatedOrigins(origin: origin, rpID: rpID, documentData: document))
        let otherApproval = try XCTUnwrap(PasskeyRelyingParty.validateRelatedOrigins(origin: other, rpID: rpID, documentData: document))
        _ = try await authenticator.registration(creation(rpID: rpID), origin: origin, profile: "one",
                                                  presence: presence, offersPhone: false, approval: approval)
        XCTAssertEqual(presence.confirmations.first?.origin, origin.serialized)
        XCTAssertEqual(presence.confirmations.first?.rpID, rpID)
        let options = request(rpID: rpID)
        _ = try await authenticator.authenticate(options, origin: origin, profile: "one", presence: presence, approval: approval)
        XCTAssertTrue(presence.signIns.isEmpty)
        presence.signInAnswer = false
        await expect("NotAllowedError") {
            _ = try await authenticator.authenticate(options, origin: other, profile: "one", presence: presence, approval: otherApproval)
        }
        XCTAssertEqual(presence.signIns.first?.origin, other.serialized)
        await expect("NotAllowedError") {
            _ = try await authenticator.authenticate(options, origin: self.origin, profile: "two", presence: presence, approval: approval)
        }
        XCTAssertEqual(presence.signIns.count, 1)
    }
}
