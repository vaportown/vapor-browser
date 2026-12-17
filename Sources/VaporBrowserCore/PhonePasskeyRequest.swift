// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// The worker takes a verified RP ID and the hash of the client data built by the browser.
/// WebKit's origin stays the source of both, including when the page asks for a parent domain.
package struct PhonePasskeyRequest: Encodable, Sendable {
    package enum Operation: String, Encodable, Sendable { case create, get }

    package let operation: Operation
    package let rpID: String
    /// The top-level origin requesting the ceremony when it is a validated related origin
    /// outside `rpID`'s registrable domain (nil for same-site ceremonies). Never sent to the worker.
    package let relatedOrigin: String?
    /// Shown on both phone sheets. Only the client data hash goes to the worker.
    package let frame: (origin: String, topOrigin: String)?
    package let clientDataHash: String
    private let user: PasskeyCreationOptions.User?
    private let excludeCredentials: [PasskeyCredentialDescriptor]?
    private let allowCredentials: [PasskeyCredentialDescriptor]?
    private let clientDataJSON: Data
    private let requireUserVerification: Bool
    private let credProps: Bool

    private enum CodingKeys: String, CodingKey {
        case operation, rpID = "rpId", clientDataHash, user, excludeCredentials, allowCredentials
    }

    package init(_ options: PasskeyCreationOptions, origin: PasskeyOrigin, approval: PasskeyRelyingParty.RelatedOrigin? = nil) throws {
        guard options.authenticatorSelection?.authenticatorAttachment != "platform" else {
            throw PasskeyError.notAllowed("This site asked for a passkey on this Mac.")
        }
        guard options.pubKeyCredParams.isEmpty || options.pubKeyCredParams.contains(where: {
            $0.type == "public-key" && $0.alg == PasskeyAuthenticator.es256
        }) else { throw PasskeyError.notSupported("This site does not accept ES256 passkeys.") }
        guard let id = Base64URL.decode(options.user.id), (1...64).contains(id.count) else {
            throw PasskeyError.type("user.id must be 1 to 64 bytes.")
        }
        operation = .create
        frame = nil
        rpID = try PasskeyRelyingParty.resolveRPID(
            options.rp.id, origin: origin, relatedOrigin: approval
        )
        relatedOrigin = PasskeyRelyingParty.isRegistrableSuffix(rpID, of: origin.host) ? nil : origin.serialized
        clientDataJSON = try Self.clientData(.create, challenge: options.challenge, origin: origin)
        clientDataHash = Self.hash(clientDataJSON)
        user = .init(id: Base64URL.encode(id), name: options.user.name, displayName: options.user.displayName)
        excludeCredentials = try Self.descriptors(options.excludeCredentials)
        allowCredentials = nil
        requireUserVerification = options.authenticatorSelection?.userVerification == "required"
        credProps = options.credProps == true
    }

    package init(
        _ options: PasskeyRequestOptions, origin: PasskeyOrigin,
        approval: PasskeyRelyingParty.RelatedOrigin? = nil, topOrigin: PasskeyOrigin? = nil
    ) throws {
        operation = .get
        frame = topOrigin.map { (origin.serialized, $0.serialized) }
        rpID = try PasskeyRelyingParty.resolveRPID(
            options.rpId, origin: origin, relatedOrigin: approval
        )
        relatedOrigin = PasskeyRelyingParty.isRegistrableSuffix(rpID, of: origin.host) ? nil : origin.serialized
        clientDataJSON = try Self.clientData(.get, challenge: options.challenge, origin: origin, topOrigin: topOrigin)
        clientDataHash = Self.hash(clientDataJSON)
        user = nil
        excludeCredentials = nil
        let allowed = try Self.descriptors(options.allowCredentials)
        if allowed.isEmpty, options.allowCredentials?.isEmpty == false {
            throw PasskeyError.notAllowed("No public-key credential fits the request.")
        }
        allowCredentials = allowed
        requireUserVerification = options.userVerification == "required"
        credProps = false
    }

    package func registration(authenticatorData: String, publicKey: String) throws -> PasskeyRegistrationResult {
        var data = try checkedData(authenticatorData, expectsAttestedCredential: true)
        guard operation == .create, data.count >= 55,
              let key = Base64URL.decode(publicKey), key.count == 65,
              let p256 = try? P256.Signing.PublicKey(x963Representation: key) else { throw Self.invalidResponse }
        let idLength = (Int(data[53]) << 8) | Int(data[54])
        guard (1...1023).contains(idLength), 55 + idLength < data.count else { throw Self.invalidResponse }
        let id = Base64URL.encode(data[55..<55 + idLength])
        // Strip device attestation and its AAGUID, preserving the phone's public key, flags,
        // sign counter, and any included authenticator extensions.
        data.replaceSubrange(37..<53, with: WebAuthnEncoding.aaguid)
        return PasskeyRegistrationResult(
            id: id, clientDataJSON: Base64URL.encode(clientDataJSON),
            attestationObject: Base64URL.encode(WebAuthnEncoding.noneAttestationObject(authenticatorData: data)),
            authenticatorData: Base64URL.encode(data), publicKey: Base64URL.encode(p256.derRepresentation),
            publicKeyAlgorithm: PasskeyAuthenticator.es256, transports: ["hybrid"], credProps: credProps,
            authenticatorAttachment: "cross-platform"
        )
    }

    package func assertion(id: String, authenticatorData: String, signature: String, userHandle: String?) throws -> PasskeyAssertionResult {
        _ = try checkedData(authenticatorData, expectsAttestedCredential: false)
        guard operation == .get, let allowed = allowCredentials,
              let credential = Base64URL.decode(id), (1...1023).contains(credential.count),
              allowed.isEmpty || allowed.contains(where: { $0.id == id }),
              let signatureData = Base64URL.decode(signature), !signatureData.isEmpty,
              userHandle != nil || !allowed.isEmpty else { throw Self.invalidResponse }
        if let userHandle, !(1...64).contains(Base64URL.decode(userHandle)?.count ?? 0) {
            throw Self.invalidResponse
        }
        return PasskeyAssertionResult(
            id: id, clientDataJSON: Base64URL.encode(clientDataJSON), authenticatorData: authenticatorData,
            signature: signature, userHandle: userHandle, authenticatorAttachment: "cross-platform"
        )
    }

    private func checkedData(_ encoded: String, expectsAttestedCredential: Bool) throws -> Data {
        guard let data = Base64URL.decode(encoded), (37...16_384).contains(data.count),
              data.prefix(32) == WebAuthnEncoding.rpIDHash(rpID) else { throw Self.invalidResponse }
        let flags = data[32]
        guard flags & WebAuthnEncoding.Flag.userPresent != 0,
              !requireUserVerification || flags & WebAuthnEncoding.Flag.userVerified != 0,
              (flags & WebAuthnEncoding.Flag.attestedCredentialData != 0) == expectsAttestedCredential
        else { throw Self.invalidResponse }
        return data
    }

    private static func clientData(
        _ type: WebAuthnEncoding.CeremonyType, challenge: String, origin: PasskeyOrigin, topOrigin: PasskeyOrigin? = nil
    ) throws -> Data {
        guard let bytes = Base64URL.decode(challenge), !bytes.isEmpty else {
            throw PasskeyError.type("The challenge is missing or not binary.")
        }
        return WebAuthnEncoding.clientDataJSON(
            type: type, challenge: bytes, origin: origin.serialized, topOrigin: topOrigin?.serialized
        )
    }

    private static func hash(_ data: Data) -> String { Base64URL.encode(Data(SHA256.hash(data: data))) }

    private static func descriptors(_ options: [PasskeyCredentialDescriptor]?) throws -> [PasskeyCredentialDescriptor] {
        try (options ?? []).filter { $0.type == "public-key" }.map {
            guard let id = Base64URL.decode($0.id), (1...1023).contains(id.count) else {
                throw PasskeyError.type("The site sent an invalid credential ID.")
            }
            return PasskeyCredentialDescriptor(id: Base64URL.encode(id))
        }
    }

    private static var invalidResponse: PasskeyError {
        .notAllowed("The phone returned an invalid passkey response.", notice: .phoneUnavailable)
    }
}
