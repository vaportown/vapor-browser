import CryptoKit
import Foundation
import XCTest
@testable import VaporBrowserCore

/// Answers for a person without any window. `answer` nil never answers (until cancelled).
private final class StubPresence: PasskeyPresence, @unchecked Sendable {
    var present = true
    var answer: Bool? = true
    var choice: Int? = 0
    private(set) var confirmations: [PasskeyCreationRequest] = []
    private(set) var offered: [[PasskeyRecord]] = []

    func personCanRespond() async -> Bool { present }

    func confirmCreation(_ request: PasskeyCreationRequest) async -> Bool {
        confirmations.append(request)
        if let answer { return answer }
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        return false
    }

    func chooseCredential(_ candidates: [PasskeyRecord]) async -> Int? {
        offered.append(candidates)
        return choice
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
        let cose = WebAuthnEncoding.coseKey(key.publicKey)
        XCTAssertEqual(cose, Data([0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20]) + raw.prefix(32)
                       + Data([0x22, 0x58, 0x20]) + raw.suffix(32))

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
        XCTAssertEqual(created.suffix(from: 58), cose)

        let asserted = WebAuthnEncoding.authenticatorData(rpID: "example.com", flags: flags, signCount: 0)
        XCTAssertEqual(asserted.count, 37)
        XCTAssertEqual(asserted[32], 0x05)

        let attestation = WebAuthnEncoding.noneAttestationObject(authenticatorData: created)
        var expected = Data([0xa3, 0x63]) + Data("fmt".utf8) + Data([0x64]) + Data("none".utf8)
        expected += Data([0x67]) + Data("attStmt".utf8) + Data([0xa0])
        expected += Data([0x68]) + Data("authData".utf8) + Data([0x58, UInt8(created.count)]) + created
        XCTAssertEqual(attestation, expected)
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
        XCTAssertEqual(Base64URL.decode(assertion.userHandle), Data([7, 7, 7]))
        let assertionData = try XCTUnwrap(Base64URL.decode(assertion.authenticatorData))
        let assertionClient = try XCTUnwrap(Base64URL.decode(assertion.clientDataJSON))
        XCTAssertEqual(assertionData.prefix(32), Data(SHA256.hash(data: Data("example.com".utf8))))
        XCTAssertEqual(assertionData[32], 0x05)
        XCTAssertEqual(String(decoding: assertionClient, as: UTF8.self),
                       #"{"type":"webauthn.get","challenge":""# + Base64URL.encode(challenge) + #"","origin":"https://login.example.com","crossOrigin":false}"#)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: XCTUnwrap(Base64URL.decode(assertion.signature)))
        XCTAssertTrue(publicKey.isValidSignature(signature, for: assertionData + Data(SHA256.hash(data: assertionClient))))
        XCTAssertTrue(presence.offered.isEmpty, "One saved passkey signs in without asking.")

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

        await expect("InvalidStateError") {
            _ = try await authenticator.register(self.creation(userID: Data([3]), exclude: [firstID]), origin: self.origin, profile: "p", presence: presence)
        }
        // The same site and user replaces the earlier passkey.
        let (replacement, _) = try await authenticator.register(creation(userID: Data([2])), origin: origin, profile: "p", presence: presence)
        XCTAssertEqual(presence.confirmations.last?.replacesExisting, true)
        XCTAssertEqual(Set(try store.records(profile: "p", rpID: "example.com").map(\.credentialIDString)), [first.id, replacement.id])
        XCTAssertNil(try store.signingKey(profile: "p", credentialID: XCTUnwrap(Base64URL.decode(second.id))))

        let (allowed, _) = try await authenticator.authenticate(
            request(allow: [PasskeyCredentialDescriptor(id: replacement.id), PasskeyCredentialDescriptor(id: "AAAA")]),
            origin: origin, profile: "p", presence: presence)
        XCTAssertEqual(allowed.id, replacement.id)
        XCTAssertTrue(presence.offered.isEmpty)

        presence.choice = 1
        let (picked, _) = try await authenticator.authenticate(request(), origin: origin, profile: "p", presence: presence)
        XCTAssertEqual(presence.offered.last?.count, 2)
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
    }
}
