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
    /// Saving a passkey needs a person to approve it, and the window is hidden.
    case needsPerson
}

/// A stored passkey's public details. The private key stays in the `PasskeyStore`.
public struct PasskeyRecord: Codable, Equatable, Sendable {
    public let credentialID: Data
    public let rpID: String
    public let userHandle: Data
    public let userName: String
    public let userDisplayName: String
    public let createdAt: Date
    public let profile: String
    /// Where the private key lives: `secure-enclave`, `keychain`, or `memory`.
    public let keyStorage: String

    public init(credentialID: Data, rpID: String, userHandle: Data, userName: String, userDisplayName: String,
                createdAt: Date, profile: String, keyStorage: String) {
        self.credentialID = credentialID
        self.rpID = rpID
        self.userHandle = userHandle
        self.userName = userName
        self.userDisplayName = userDisplayName
        self.createdAt = createdAt
        self.profile = profile
        self.keyStorage = keyStorage
    }

    /// The credential ID as sites and the CLI show it.
    public var credentialIDString: String { Base64URL.encode(credentialID) }

    /// A short prefix of the credential ID, safe to log.
    public var logID: String { String(credentialIDString.prefix(8)) }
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

    public init(challenge: String, timeout: Double? = nil, rpId: String? = nil,
                allowCredentials: [PasskeyCredentialDescriptor]? = nil, userVerification: String? = nil) {
        self.challenge = challenge
        self.timeout = timeout
        self.rpId = rpId
        self.allowCredentials = allowCredentials
        self.userVerification = userVerification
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
}

/// An assertion, binary members base64url-encoded for the page script.
public struct PasskeyAssertionResult: Codable, Equatable, Sendable {
    public let id: String
    public let clientDataJSON: String
    public let authenticatorData: String
    public let signature: String
    public let userHandle: String
}

/// What the consent sheet shows before a passkey is saved.
public struct PasskeyCreationRequest: Equatable, Sendable {
    public let rpID: String
    public let userName: String
    public let userDisplayName: String
    public let profile: String
    /// True when saving replaces this profile's passkey for the same site and user.
    public let replacesExisting: Bool

    public init(rpID: String, userName: String, userDisplayName: String, profile: String, replacesExisting: Bool) {
        self.rpID = rpID
        self.userName = userName
        self.userDisplayName = userDisplayName
        self.profile = profile
        self.replacesExisting = replacesExisting
    }
}

/// Who answers for a person during a ceremony. The tab window implements it with native
/// sheets; tests answer directly.
public protocol PasskeyPresence: Sendable {
    /// Whether a person can see this tab's window now, so a sheet would reach them.
    func personCanRespond() async -> Bool
    /// Asks the person to approve saving a passkey. Must return false when cancelled.
    func confirmCreation(_ request: PasskeyCreationRequest) async -> Bool
    /// Asks the person which of several passkeys to sign in with; nil when they decline.
    func chooseCredential(_ candidates: [PasskeyRecord]) async -> Int?
}
