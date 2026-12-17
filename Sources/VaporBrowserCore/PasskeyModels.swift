// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// A failed WebAuthn ceremony, named after the `DOMException` (or `TypeError`) the page sees.
public enum PasskeyError: Error, Equatable, Sendable, LocalizedError {
    /// The person declined, nobody was there to ask, the request timed out, or no credential
    /// fits. `notice` says when the footer should explain a case Vapor Browser cannot serve.
    case notAllowed(String, notice: PasskeyNotice? = nil)
    case invalidState(String)
    case notSupported(String)
    case security(String)
    case abort
    case type(String)

    /// The name the page's `DOMException` carries (`TypeError` for a malformed request).
    public var domExceptionName: String {
        switch self {
        case .notAllowed: return "NotAllowedError"
        case .invalidState: return "InvalidStateError"
        case .notSupported: return "NotSupportedError"
        case .security: return "SecurityError"
        case .abort: return "AbortError"
        case .type: return "TypeError"
        }
    }

    public var message: String {
        switch self {
        case .notAllowed(let message, _), .invalidState(let message), .notSupported(let message),
             .security(let message), .type(let message):
            return message
        case .abort:
            return "The operation was aborted."
        }
    }

    public var notice: PasskeyNotice? {
        if case .notAllowed(_, let notice) = self { return notice }
        return nil
    }

    public var errorDescription: String? { "\(domExceptionName): \(message)" }
}

/// A request Vapor Browser cannot serve, which the handoff footer explains to the person.
public enum PasskeyNotice: String, Equatable, Sendable {
    /// The site wants a security key or a passkey on another device (phone QR code, USB, NFC).
    case otherDevice
    /// No passkey saved in this profile matches the request.
    case noSavedPasskey
    /// Saving a passkey, or using one another page saved, needs a person, and the window is hidden.
    case needsPerson
    /// The page did not delegate this sign-in, or the frame requested an unsupported operation.
    case frame
    case phoneBluetooth
    case phoneUnavailable
}

/// A stored passkey's details that are not secret: what a listing or a sheet shows. The private
/// key and the user handle stay in the `PasskeyStore` as a `PasskeySecret`.
public struct PasskeyRecord: Codable, Equatable, Sendable {
    /// Default COSE algorithm identifier (`ES256`, `-7`) for records saved before explicit
    /// algorithm tagging was persisted.
    public static let defaultAlgorithm = -7

    public let credentialID: Data
    public let rpID: String
    /// The serialized origin of the page that saved the passkey. Nil for a record saved before
    /// Vapor Browser recorded it; such a passkey always signs in through a sheet.
    public let origin: String?
    public let userName: String
    public let userDisplayName: String
    public let createdAt: Date
    public let profile: String
    /// Where the private key lives: `secure-enclave`, `keychain`, or `memory`.
    public let keyStorage: String
    /// Explicit COSE algorithm identifier (`-7` for ES256; future post-quantum COSE codes plug in here).
    public let algorithm: Int

    public init(credentialID: Data, rpID: String, origin: String?, userName: String, userDisplayName: String,
                createdAt: Date, profile: String, keyStorage: String, algorithm: Int = Self.defaultAlgorithm) {
        self.credentialID = credentialID
        self.rpID = rpID
        self.origin = origin
        self.userName = userName
        self.userDisplayName = userDisplayName
        self.createdAt = createdAt
        self.profile = profile
        self.keyStorage = keyStorage
        self.algorithm = algorithm
    }

    private enum CodingKeys: String, CodingKey {
        case credentialID, rpID, origin, userName, userDisplayName, createdAt, profile, keyStorage, algorithm
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.credentialID = try c.decode(Data.self, forKey: .credentialID)
        self.rpID = try c.decode(String.self, forKey: .rpID)
        self.origin = try c.decodeIfPresent(String.self, forKey: .origin)
        self.userName = try c.decode(String.self, forKey: .userName)
        self.userDisplayName = try c.decode(String.self, forKey: .userDisplayName)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.profile = try c.decode(String.self, forKey: .profile)
        self.keyStorage = try c.decode(String.self, forKey: .keyStorage)
        self.algorithm = try c.decodeIfPresent(Int.self, forKey: .algorithm) ?? Self.defaultAlgorithm
    }

    /// The credential ID as sites and the CLI show it.
    public var credentialIDString: String { Base64URL.encode(credentialID) }

    /// A short prefix of the credential ID, safe to log.
    public var logID: String { String(credentialIDString.prefix(8)) }
}

/// A passkey's secret part, read only for the one credential a ceremony uses.
public struct PasskeySecret: Sendable {
    public let key: PasskeySigningKey
    public let userHandle: Data

    public init(key: PasskeySigningKey, userHandle: Data) {
        self.key = key
        self.userHandle = userHandle
    }
}

/// A credential descriptor from `excludeCredentials` or `allowCredentials`.
public struct PasskeyCredentialDescriptor: Codable, Equatable, Sendable {
    public let type: String
    public let id: String
    public let transports: [String]?

    public init(type: String = "public-key", id: String, transports: [String]? = nil) {
        self.type = type
        self.id = id
        self.transports = transports
    }
}

/// `PublicKeyCredentialCreationOptions`, binary members base64url-encoded by the page script.
public struct PasskeyCreationOptions: Codable, Equatable, Sendable {
    public struct RelyingParty: Codable, Equatable, Sendable {
        public let id: String?
        public let name: String
        public init(id: String?, name: String) { self.id = id; self.name = name }
    }

    public struct User: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let displayName: String
        public init(id: String, name: String, displayName: String) {
            self.id = id; self.name = name; self.displayName = displayName
        }
    }

    public struct Parameter: Codable, Equatable, Sendable {
        public let type: String
        public let alg: Int
        public init(type: String = "public-key", alg: Int) { self.type = type; self.alg = alg }
    }

    public struct Selection: Codable, Equatable, Sendable {
        public let authenticatorAttachment: String?
        public let residentKey: String?
        public let requireResidentKey: Bool?
        public let userVerification: String?
        public init(authenticatorAttachment: String? = nil, residentKey: String? = nil,
                    requireResidentKey: Bool? = nil, userVerification: String? = nil) {
            self.authenticatorAttachment = authenticatorAttachment
            self.residentKey = residentKey
            self.requireResidentKey = requireResidentKey
            self.userVerification = userVerification
        }
    }

    public let rp: RelyingParty
    public let user: User
    public let challenge: String
    public let pubKeyCredParams: [Parameter]
    public let timeout: Double?
    public let excludeCredentials: [PasskeyCredentialDescriptor]?
    public let authenticatorSelection: Selection?
    public let attestation: String?
    public let credProps: Bool?

    public init(rp: RelyingParty, user: User, challenge: String, pubKeyCredParams: [Parameter],
                timeout: Double? = nil, excludeCredentials: [PasskeyCredentialDescriptor]? = nil,
                authenticatorSelection: Selection? = nil, attestation: String? = nil, credProps: Bool? = nil) {
        self.rp = rp
        self.user = user
        self.challenge = challenge
        self.pubKeyCredParams = pubKeyCredParams
        self.timeout = timeout
        self.excludeCredentials = excludeCredentials
        self.authenticatorSelection = authenticatorSelection
        self.attestation = attestation
        self.credProps = credProps
    }
}

/// `PublicKeyCredentialRequestOptions`, binary members base64url-encoded by the page script.
public struct PasskeyRequestOptions: Codable, Equatable, Sendable {
    public let challenge: String
    public let timeout: Double?
    public let rpId: String?
    public let allowCredentials: [PasskeyCredentialDescriptor]?
    public let userVerification: String?
    public let hints: [String]?

    public init(challenge: String, timeout: Double? = nil, rpId: String? = nil,
                allowCredentials: [PasskeyCredentialDescriptor]? = nil, userVerification: String? = nil, hints: [String]? = nil) {
        self.challenge = challenge
        self.timeout = timeout
        self.rpId = rpId
        self.allowCredentials = allowCredentials
        self.userVerification = userVerification
        self.hints = hints
    }
}

/// A new credential, binary members base64url-encoded for the page script.
public struct PasskeyRegistrationResult: Codable, Equatable, Sendable {
    public let id: String
    public let clientDataJSON: String
    public let attestationObject: String
    public let authenticatorData: String
    public let publicKey: String
    public let publicKeyAlgorithm: Int
    public let transports: [String]
    public let credProps: Bool
    public var authenticatorAttachment: String? = nil
}

/// An assertion, binary members base64url-encoded for the page script.
public struct PasskeyAssertionResult: Codable, Equatable, Sendable {
    public let id: String
    public let clientDataJSON: String
    public let authenticatorData: String
    public let signature: String
    public let userHandle: String?
    public var authenticatorAttachment: String? = nil
}

/// What the consent sheet shows before a passkey is saved.
public struct PasskeyCreationRequest: Equatable, Sendable {
    public let rpID: String
    /// The serialized origin of the page requesting creation (used to surface related origins on the sheet).
    public let origin: String?
    public let userName: String
    public let userDisplayName: String
    public let profile: String
    /// True when this profile already has a passkey for the same site and user name. Saving adds
    /// another; the old one stays until someone deletes it.
    public let hasExisting: Bool
    /// True when the site listed a passkey this profile holds in `excludeCredentials`: after the
    /// person answers, the page learns it is already registered and nothing is saved.
    public let alreadyRegistered: Bool

    public init(rpID: String, origin: String? = nil, userName: String, userDisplayName: String, profile: String,
                hasExisting: Bool = false, alreadyRegistered: Bool = false) {
        self.rpID = rpID
        self.origin = origin
        self.userName = userName
        self.userDisplayName = userDisplayName
        self.profile = profile
        self.hasExisting = hasExisting
        self.alreadyRegistered = alreadyRegistered
    }
}

/// What the sign-in sheet shows when a page other than the one that saved a passkey asks for it.
public struct PasskeySignInRequest: Equatable, Sendable {
    /// The serialized origin of the page asking now.
    public let origin: String
    public let record: PasskeyRecord

    public init(origin: String, record: PasskeyRecord) {
        self.origin = origin
        self.record = record
    }
}

/// Who answers for a person during a ceremony. The tab window implements it with native
/// sheets; tests answer directly.
public protocol PasskeyPresence: Sendable {
    /// Whether a person can see this tab's window now, so a sheet would reach them.
    func personCanRespond() async -> Bool
    /// Asks the person to approve saving a passkey. Must return false when cancelled.
    func confirmCreation(_ request: PasskeyCreationRequest) async -> Bool
    /// Offers the phone alongside the Mac when both can create the passkey.
    func chooseCreation(_ request: PasskeyCreationRequest, offersPhone: Bool) async -> PasskeyCreationChoice
    /// Asks the person to approve one passkey for a conditional request or a different origin.
    func confirmSignIn(_ request: PasskeySignInRequest) async -> Bool
    /// Asks the person which of several passkeys `origin` may sign in with; nil when they decline.
    func chooseCredential(_ candidates: [PasskeyRecord], origin: String) async -> Int?
    /// Show both origins even when only one passkey matches the frame that saved it.
    func chooseEmbeddedCredential(_ candidates: [PasskeyRecord], origin: String, topOrigin: String) async -> Int?
}

public enum PasskeyCreationChoice: Sendable {
    case mac
    case phone
    case cancel
}

extension PasskeyPresence {
    public func chooseEmbeddedCredential(_ candidates: [PasskeyRecord], origin: String, topOrigin: String) async -> Int? {
        nil
    }

    public func chooseCreation(_ request: PasskeyCreationRequest, offersPhone: Bool) async -> PasskeyCreationChoice {
        await confirmCreation(request) ? .mac : .cancel
    }
}
