// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation
import XCTest
@testable import VaporBrowserCore

final class PhonePasskeyRequestTests: XCTestCase {
    func testRequestUsesTheValidatedRPAndHashesTheBrowserClientData() throws {
        let origin = PasskeyOrigin(scheme: "https", host: "login.example.com", port: 8443)
        XCTAssertThrowsError(try PhonePasskeyRequest(.init(challenge: "AQ", rpId: "other.example"), origin: origin))
        XCTAssertThrowsError(try PhonePasskeyRequest(
            .init(challenge: "AQ", allowCredentials: [.init(type: "other", id: "AQ")]), origin: origin
        ))

        let request = try PhonePasskeyRequest(.init(challenge: "AQ==", rpId: "example.com"), origin: origin)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        let expected = Data(#"{"type":"webauthn.get","challenge":"AQ","origin":"https://login.example.com:8443","crossOrigin":false}"#.utf8)
        XCTAssertEqual(json["operation"] as? String, "get")
        XCTAssertEqual(json["rpId"] as? String, "example.com")
        XCTAssertEqual(json["clientDataHash"] as? String, Base64URL.encode(Data(SHA256.hash(data: expected))))
        XCTAssertNil(json["clientDataJSON"])
    }

    func testAssertionRequiresTheRelyingPartyUserPresenceAndRequestedVerification() throws {
        let origin = PasskeyOrigin(scheme: "https", host: "example.com", port: nil)
        let request = try PhonePasskeyRequest(
            .init(challenge: "AQ", allowCredentials: [.init(id: "Ag==")], userVerification: "required"), origin: origin
        )
        let data = { (rpID: String, flags: UInt8) in
            Base64URL.encode(WebAuthnEncoding.authenticatorData(rpID: rpID, flags: flags, signCount: 0))
        }
        XCTAssertThrowsError(try request.assertion(id: "Ag", authenticatorData: data("example.com", 0x01), signature: "Aw", userHandle: nil))
        XCTAssertThrowsError(try request.assertion(id: "Ag", authenticatorData: data("elsewhere.test", 0x05), signature: "Aw", userHandle: nil))
        XCTAssertThrowsError(try request.assertion(id: "Aw", authenticatorData: data("example.com", 0x05), signature: "Aw", userHandle: nil))
        let result = try request.assertion(id: "Ag", authenticatorData: data("example.com", 0x05), signature: "Aw", userHandle: nil)
        XCTAssertNil(result.userHandle)
        XCTAssertEqual(result.authenticatorAttachment, "cross-platform")
    }

    func testRelatedOriginRequestSetsRequesterWithoutLeakingItToWorker() throws {
        let origin = PasskeyOrigin(scheme: "https", host: "login.example.com", port: nil)
        XCTAssertThrowsError(try PhonePasskeyRequest(.init(challenge: "AQ", rpId: "sign-in.test"), origin: origin))
        let approval = try XCTUnwrap(PasskeyRelyingParty.validateRelatedOrigins(
            origin: origin, rpID: "sign-in.test", documentData: Data(#"{"origins":["https://login.example.com"]}"#.utf8)
        ))
        let request = try PhonePasskeyRequest(
            .init(challenge: "AQ", rpId: "sign-in.test"), origin: origin, approval: approval
        )
        XCTAssertEqual(request.rpID, "sign-in.test")
        XCTAssertEqual(request.relatedOrigin, "https://login.example.com")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(json["rpId"] as? String, "sign-in.test")
        XCTAssertNil(json["relatedOrigin"], "Worker JSON stays minimal and never includes UI display fields.")
    }
}
