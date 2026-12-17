// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// A WebAuthn platform authenticator for one browser profile: ES256 keys only, "none"
/// attestation, an all-zero AAGUID, device-bound credentials (BE and BS clear), and a
/// signature counter that stays 0.
///
/// The origin always comes from WebKit's record of the calling frame, never from the page.
/// Saving a passkey needs a person's approval through `PasskeyPresence`. Signing in does not
/// when exactly one passkey fits and the top page has the same origin as the page that saved
/// it, so an agent can sign back in by itself; any other sign-in goes through a sheet.
public struct PasskeyAuthenticator: Sendable {
    public static let es256 = -7
    /// WebAuthn's recommended default ceremony timeout.
    public static let defaultTimeoutMs: Double = 300_000

    public let store: any PasskeyStore
    /// How long the person has to answer: the page's `timeout`, clamped to this range.
    public var timeoutRangeMs: ClosedRange<Double> = 10_000...600_000
    public var now: @Sendable () -> Date = { Date() }
    public var newCredentialID: @Sendable () -> Data = {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    public init(store: any PasskeyStore) {
        self.store = store
    }

    // MARK: Registration

    public func register(
        _ options: PasskeyCreationOptions, origin: PasskeyOrigin, profile: String, presence: any PasskeyPresence
    ) async throws -> (result: PasskeyRegistrationResult, record: PasskeyRecord) {
        guard case .local(let result, let record) = try await registration(options, origin: origin, profile: profile,
                                                                              presence: presence, offersPhone: false)
        else { throw PasskeyError.notAllowed("This request needs a phone.") }
        return (result, record)
    }

    package enum Registration: Sendable {
        case local(PasskeyRegistrationResult, PasskeyRecord)
        case phone(approved: Bool)
    }

    package func registration(
        _ options: PasskeyCreationOptions, origin: PasskeyOrigin, profile: String, presence: any PasskeyPresence,
        offersPhone: Bool, approval: PasskeyRelyingParty.RelatedOrigin? = nil
    ) async throws -> Registration {
        guard let challenge = Base64URL.decode(options.challenge), !challenge.isEmpty else {
            throw PasskeyError.type("The challenge is missing or not binary.")
        }
        guard let userHandle = Base64URL.decode(options.user.id), (1...64).contains(userHandle.count) else {
            throw PasskeyError.type("user.id must be 1 to 64 bytes.")
        }
        let rpID = try PasskeyRelyingParty.resolveRPID(
            options.rp.id, origin: origin, relatedOrigin: approval
        )
        let publicKeyParams = options.pubKeyCredParams.filter { $0.type == "public-key" }
        // An empty list asks for the defaults, ES256 and RS256; ES256 is the one offered here.
        if !options.pubKeyCredParams.isEmpty, !publicKeyParams.contains(where: { $0.alg == Self.es256 }) {
            throw PasskeyError.notSupported("Vapor Browser creates ES256 passkeys only, and this site does not accept ES256.")
        }
        if options.authenticatorSelection?.authenticatorAttachment == "cross-platform" {
            if offersPhone { return .phone(approved: false) }
            throw PasskeyError.notAllowed("This site asked for a security key or another device.", notice: .otherDevice)
        }

        let existing = try storedRecords(profile: profile, rpID: rpID)
        let excluded = Set((options.excludeCredentials ?? []).filter { $0.type == "public-key" }.compactMap { Base64URL.decode($0.id) })
        // An excluded passkey is reported only after the person answers, so a page cannot probe
        // which passkeys this profile holds without anyone seeing it ask.
        let alreadyRegistered = existing.contains { excluded.contains($0.credentialID) }

        guard await presence.personCanRespond() else {
            throw PasskeyError.notAllowed("Saving a passkey needs a person, and nobody is viewing this tab.", notice: .needsPerson)
        }
        let request = PasskeyCreationRequest(
            rpID: rpID, origin: origin.serialized, userName: options.user.name, userDisplayName: options.user.displayName,
            profile: profile, hasExisting: existing.contains { $0.userName == options.user.name },
            alreadyRegistered: alreadyRegistered
        )
        let canOfferPhone = offersPhone && options.authenticatorSelection?.authenticatorAttachment != "platform"
        let answer = await Self.withTimeout(ms: clampedTimeout(options.timeout)) {
            await presence.chooseCreation(request, offersPhone: canOfferPhone)
        }
        if Task.isCancelled { throw PasskeyError.abort }
        switch answer {
        case .none: throw PasskeyError.notAllowed("The request timed out before the passkey was saved.")
        case .some(.cancel): throw PasskeyError.notAllowed("Saving the passkey was cancelled.")
        case .some(.phone):
            guard canOfferPhone else { throw PasskeyError.notAllowed("This request cannot use a phone.") }
            return .phone(approved: true)
        case .some(.mac): break
        }
        if alreadyRegistered {
            throw PasskeyError.invalidState("A passkey for this site is already saved in this profile.")
        }

        let key: PasskeySigningKey
        do { key = try store.makeKey() } catch {
            throw PasskeyError.notAllowed("Vapor Browser could not make a key.")
        }
        let credentialID = newCredentialID()
        let record = PasskeyRecord(
            credentialID: credentialID, rpID: rpID, origin: origin.serialized,
            userName: options.user.name, userDisplayName: options.user.displayName,
            createdAt: now(), profile: profile, keyStorage: keyStorage(key)
        )
        let authenticatorData = WebAuthnEncoding.authenticatorData(
            rpID: rpID, flags: WebAuthnEncoding.Flag.userPresent | WebAuthnEncoding.Flag.userVerified,
            signCount: 0, attestedCredential: (credentialID, key.publicKey)
        )
        let clientData = WebAuthnEncoding.clientDataJSON(type: .create, challenge: challenge, origin: origin.serialized)
        // An abort, navigation, or hidden window after approval: the page never receives this
        // credential, so it is not saved. (`PasskeyBridge` removes it again if that happens
        // between here and the reply.) A passkey for the same user is kept: the site has not
        // accepted the new one yet, and only a person deletes passkeys.
        if Task.isCancelled { throw PasskeyError.abort }
        do {
            try store.save(record, secret: PasskeySecret(key: key, userHandle: userHandle))
        } catch {
            throw PasskeyError.notAllowed("Vapor Browser could not save the passkey.")
        }
        let result = PasskeyRegistrationResult(
            id: record.credentialIDString,
            clientDataJSON: Base64URL.encode(clientData),
            attestationObject: Base64URL.encode(WebAuthnEncoding.noneAttestationObject(authenticatorData: authenticatorData)),
            authenticatorData: Base64URL.encode(authenticatorData),
            publicKey: Base64URL.encode(key.publicKey.derRepresentation),
            publicKeyAlgorithm: Self.es256,
            transports: ["internal"],
            credProps: options.credProps == true
        )
        return .local(result, record)
    }

    // MARK: Authentication

    public func authenticate(
        _ options: PasskeyRequestOptions, origin: PasskeyOrigin, profile: String, presence: any PasskeyPresence,
        approval: PasskeyRelyingParty.RelatedOrigin? = nil, topOrigin: PasskeyOrigin? = nil,
        requireSelection: Bool = false
    ) async throws -> (result: PasskeyAssertionResult, record: PasskeyRecord) {
        guard let challenge = Base64URL.decode(options.challenge), !challenge.isEmpty else {
            throw PasskeyError.type("The challenge is missing or not binary.")
        }
        let rpID = try PasskeyRelyingParty.resolveRPID(
            options.rpId, origin: origin, relatedOrigin: approval
        )
        let allowed = (options.allowCredentials ?? []).filter { $0.type == "public-key" }
        if allowed.isEmpty, options.allowCredentials?.isEmpty == false {
            throw PasskeyError.notAllowed("No public-key credential fits the request.")
        }
        var candidates = try storedRecords(profile: profile, rpID: rpID)
        if !allowed.isEmpty {
            let ids = Set(allowed.compactMap { Base64URL.decode($0.id) })
            candidates = candidates.filter { ids.contains($0.credentialID) }
        }
        guard !candidates.isEmpty else {
            throw PasskeyError.notAllowed(
                "No passkey saved in this profile matches this request.",
                notice: Self.wantsOtherDevice(allowed) ? .otherDevice : .noSavedPasskey
            )
        }

        let chosen: PasskeyRecord
        if !requireSelection, topOrigin == nil, candidates.count == 1, let saved = candidates[0].origin, saved == origin.serialized {
            // The page that saved this passkey, asking again: no sheet.
            chosen = candidates[0]
        } else {
            // The top page may embed a frame that saved the only matching key. Always ask.
            guard await presence.personCanRespond() else {
                throw PasskeyError.notAllowed(
                    "Show this tab to choose or approve a passkey.",
                    notice: .needsPerson
                )
            }
            let offered = candidates
            let requester = origin.serialized
            let pick: Int?? = await Self.withTimeout(ms: clampedTimeout(options.timeout)) {
                if let topOrigin {
                    return await presence.chooseEmbeddedCredential(offered, origin: requester, topOrigin: topOrigin.serialized)
                }
                if offered.count == 1 {
                    return await presence.confirmSignIn(PasskeySignInRequest(origin: requester, record: offered[0])) ? 0 : nil
                }
                return await presence.chooseCredential(offered, origin: requester)
            }
            if Task.isCancelled { throw PasskeyError.abort }
            guard case .some(.some(let index)) = pick, candidates.indices.contains(index) else {
                throw PasskeyError.notAllowed(pick == nil ? "The request timed out." : "Signing in was cancelled.")
            }
            chosen = candidates[index]
        }

        let secret: PasskeySecret?
        do { secret = try store.secret(profile: profile, credentialID: chosen.credentialID) } catch {
            throw PasskeyError.notAllowed("Vapor Browser could not read the passkey.")
        }
        guard let secret else { throw PasskeyError.notAllowed("The passkey was deleted.") }
        let key = secret.key
        let authenticatorData = WebAuthnEncoding.authenticatorData(
            rpID: rpID, flags: WebAuthnEncoding.Flag.userPresent | WebAuthnEncoding.Flag.userVerified, signCount: 0
        )
        let clientData = WebAuthnEncoding.clientDataJSON(
            type: .get, challenge: challenge, origin: origin.serialized, topOrigin: topOrigin?.serialized
        )
        let signature: Data
        do {
            signature = try key.signature(for: authenticatorData + Data(SHA256.hash(data: clientData)))
        } catch {
            throw PasskeyError.notAllowed("Vapor Browser could not sign in with the passkey.")
        }
        let result = PasskeyAssertionResult(
            id: chosen.credentialIDString,
            clientDataJSON: Base64URL.encode(clientData),
            authenticatorData: Base64URL.encode(authenticatorData),
            signature: Base64URL.encode(signature),
            userHandle: Base64URL.encode(secret.userHandle)
        )
        return (result, chosen)
    }

    // MARK: Helpers

    /// True when every allowed credential names transports, and none of them is this device
    /// (`internal`) or a passkey Vapor Browser could hold (`hybrid` is a phone): the site
    /// expects a security key.
    static func wantsOtherDevice(_ allowed: [PasskeyCredentialDescriptor]) -> Bool {
        guard !allowed.isEmpty else { return false }
        return allowed.allSatisfy { descriptor in
            guard let transports = descriptor.transports, !transports.isEmpty else { return false }
            return !transports.contains("internal")
        }
    }

    private func storedRecords(profile: String, rpID: String) throws -> [PasskeyRecord] {
        do { return try store.records(profile: profile, rpID: rpID) } catch {
            throw PasskeyError.notAllowed("Vapor Browser could not read saved passkeys.")
        }
    }

    private func keyStorage(_ key: PasskeySigningKey) -> String {
        if store.keyStorage == "memory" { return "memory" }
        switch key {
        case .secureEnclave: return "secure-enclave"
        case .software: return "keychain"
        }
    }

    package func clampedTimeout(_ requested: Double?) -> Double {
        guard let requested, requested.isFinite, requested > 0 else {
            return min(max(Self.defaultTimeoutMs, timeoutRangeMs.lowerBound), timeoutRangeMs.upperBound)
        }
        return min(max(requested, timeoutRangeMs.lowerBound), timeoutRangeMs.upperBound)
    }

    private enum Race<T: Sendable>: Sendable {
        case answered(T)
        case timedOut
    }

    /// Runs `body`, or gives up after `ms`: returns nil on timeout and cancels `body`, which
    /// must then finish promptly (a sheet closes itself when its task is cancelled).
    package static func withTimeout<T: Sendable>(ms: Double, _ body: @escaping @Sendable () async -> T) async -> T? {
        await withTaskGroup(of: Race<T>.self) { group in
            group.addTask { .answered(await body()) }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(Int(ms)))
                return .timedOut
            }
            let first = await group.next()
            group.cancelAll()
            if case .answered(let value) = first { return value }
            return nil
        }
    }
}
