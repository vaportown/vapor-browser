import AppKit
import Foundation
import VaporBrowserCore
import WebKit

/// One line for a tab's log about a passkey ceremony. It names the site and a short credential
/// ID prefix only: never the challenge, the user handle, or key material.
public struct PasskeyEvent: Equatable, Sendable {
    public let operation: String
    public let rpID: String?
    public let credentialPrefix: String?
    public let error: String?

    public var summary: String {
        var parts = ["Passkey \(operation)"]
        if let rpID { parts.append("for \(rpID)") }
        if let credentialPrefix { parts.append("(credential \(credentialPrefix)…)") }
        if let error { parts.append("refused: \(error)") }
        return parts.joined(separator: " ")
    }
}

/// Connects `passkeyUserScriptJS` in a web view to a `PasskeyAuthenticator` for one profile.
///
/// The origin of each request is WebKit's record of the calling frame
/// (`WKScriptMessage.frameInfo.securityOrigin`). Only the main frame is served. WebKit's public
/// frame API cannot show that every ancestor of a subframe is same-origin (top `a.com` →
/// `evil.com` → `a.com` would otherwise pass), so every iframe is refused and `crossOrigin` in
/// `clientDataJSON` is always false.
@MainActor
public final class PasskeyBridge: NSObject, WKScriptMessageHandlerWithReply {
    public let profile: String
    public let authenticator: PasskeyAuthenticator
    public var presence: any PasskeyPresence
    /// Called when a request fails for a reason the handoff footer explains.
    public var onNotice: ((PasskeyNotice) -> Void)?
    public var onEvent: ((PasskeyEvent) -> Void)?
    private var running: [String: Task<Void, Never>] = [:]

    public init(profile: String, store: any PasskeyStore, presence: any PasskeyPresence) {
        self.profile = profile
        self.authenticator = PasskeyAuthenticator(store: store)
        self.presence = presence
    }

    public init(profile: String, authenticator: PasskeyAuthenticator, presence: any PasskeyPresence) {
        self.profile = profile
        self.authenticator = authenticator
        self.presence = presence
    }

    /// Adds the page script (document start, every frame, page world) and this handler.
    public func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: passkeyUserScriptJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page
        ))
        controller.addScriptMessageHandler(self, contentWorld: .page, name: passkeyMessageHandlerName)
    }

    public func uninstall(from controller: WKUserContentController) {
        cancelAll()
        controller.removeScriptMessageHandler(forName: passkeyMessageHandlerName, contentWorld: .page)
        onNotice = nil
        onEvent = nil
    }

    /// Ends every running ceremony, closing any sheet it shows. Called when the page goes away.
    public func cancelAll() {
        for task in running.values { task.cancel() }
        running.removeAll()
    }

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard let body = message.body as? [String: Any], let op = body["op"] as? String,
              let id = body["id"] as? String, !id.isEmpty, id.utf8.count <= 64
        else {
            replyHandler(Self.failure(.type("Malformed passkey request.")), nil)
            return
        }
        let frame = message.frameInfo
        guard frame.isMainFrame else {
            if op != "abort" { report(PasskeyEvent(operation: op, rpID: nil, credentialPrefix: nil, error: "frame")) }
            replyHandler(Self.failure(.notAllowed("Vapor Browser serves passkeys to the top-level page only, not to frames.")), nil)
            return
        }
        if op == "abort" {
            running.removeValue(forKey: id)?.cancel()
            replyHandler(["ok": true], nil)
            return
        }
        guard op == "create" || op == "get", running[id] == nil else {
            replyHandler(Self.failure(.type("Malformed passkey request.")), nil)
            return
        }
        let securityOrigin = frame.securityOrigin
        let origin = PasskeyOrigin(scheme: securityOrigin.protocol, host: securityOrigin.host, port: securityOrigin.port)
        let payload: Data
        do {
            guard let publicKey = body["publicKey"], JSONSerialization.isValidJSONObject(publicKey) else {
                throw PasskeyError.type("Missing publicKey options.")
            }
            payload = try JSONSerialization.data(withJSONObject: publicKey)
        } catch {
            replyHandler(Self.failure(.type("Malformed publicKey options.")), nil)
            return
        }

        let authenticator = self.authenticator
        let presence = self.presence
        let profile = self.profile
        running[id] = Task { [weak self] in
            let reply: [String: Any]
            do {
                if op == "create" {
                    let options = try Self.decode(PasskeyCreationOptions.self, payload)
                    let (result, record) = try await authenticator.register(options, origin: origin, profile: profile, presence: presence)
                    self?.report(PasskeyEvent(operation: "saved", rpID: record.rpID, credentialPrefix: record.logID, error: nil))
                    reply = ["ok": true, "credential": try Self.object(result)]
                } else {
                    let options = try Self.decode(PasskeyRequestOptions.self, payload)
                    let (result, record) = try await authenticator.authenticate(options, origin: origin, profile: profile, presence: presence)
                    self?.report(PasskeyEvent(operation: "used", rpID: record.rpID, credentialPrefix: record.logID, error: nil))
                    reply = ["ok": true, "credential": try Self.object(result)]
                }
            } catch let error as PasskeyError {
                let failure = Task.isCancelled ? PasskeyError.abort : error
                self?.report(PasskeyEvent(operation: op == "create" ? "creation" : "sign-in", rpID: origin.host,
                                          credentialPrefix: nil, error: failure.domExceptionName))
                if let notice = failure.notice { self?.onNotice?(notice) }
                reply = Self.failure(failure)
            } catch {
                reply = Self.failure(.notAllowed("Vapor Browser could not complete the passkey request."))
            }
            self?.running[id] = nil
            replyHandler(reply, nil)
        }
    }

    private func report(_ event: PasskeyEvent) {
        onEvent?(event)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch {
            throw PasskeyError.type("The publicKey options are incomplete.")
        }
    }

    private static func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    static func failure(_ error: PasskeyError) -> [String: Any] {
        ["ok": false, "name": error.domExceptionName, "message": error.message]
    }
}

/// Answers for the person through sheets on a tab window. A person can respond only while the
/// window is on screen and not minimized; a hidden agent tab has nobody to ask.
@MainActor
public final class WindowPasskeyPresence: PasskeyPresence {
    public weak var window: NSWindow?
    private let prompt = WorkflowPrompt()

    public init(window: NSWindow?) {
        self.window = window
    }

    public func personCanRespond() async -> Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    public func confirmCreation(_ request: PasskeyCreationRequest) async -> Bool {
        guard let window else { return false }
        let text = Self.consentText(request)
        return await prompt.ask(in: window, title: text.title, detail: text.detail, accept: "Save")
    }

    /// The consent sheet's copy. Page-supplied names are cleaned and shortened.
    static func consentText(_ request: PasskeyCreationRequest) -> (title: String, detail: String) {
        let site = display(request.rpID, limit: 120)
        let user = display(request.userName.isEmpty ? request.userDisplayName : request.userName, limit: 80)
        let profile = display(request.profile, limit: 80)
        let shortTitle = "Save a passkey for \(site)?"
        let title = shortTitle.utf8.count <= 96 ? shortTitle : "Save a passkey?"
        var detail = "Agents using profile \(profile) can then sign in to \(site) as \(user.isEmpty ? "this user" : user). "
            + "The passkey stays on this Mac."
        if request.replacesExisting {
            detail += " It replaces the passkey this profile already has for this user."
        }
        return (title, detail)
    }

    public func chooseCredential(_ candidates: [PasskeyRecord]) async -> Int? {
        guard let window, let site = candidates.first?.rpID else { return nil }
        // Newest six; the sheet offers six buttons at most.
        let offered = Array(candidates.enumerated().sorted { $0.element.createdAt > $1.element.createdAt }.prefix(6))
        let labels = offered.map { _, record in
            let name = Self.display(record.userName.isEmpty ? record.userDisplayName : record.userName, limit: 36)
            return name.isEmpty ? "Passkey \(record.logID)" : name
        }
        if offered.count == 1 {
            let accepted = await prompt.ask(in: window, title: "Sign in with a passkey?",
                                            detail: "Sign in to \(Self.display(site, limit: 120)) as \(labels[0]).", accept: "Sign in")
            return accepted ? offered[0].offset : nil
        }
        let choice = await prompt.choose(in: window, title: "Choose a passkey",
                                         detail: "Sign in to \(Self.display(site, limit: 120)) as:", options: labels)
        return choice.map { offered[$0].offset }
    }

    /// Page-supplied text without control or format characters, shortened to `limit`.
    static func display(_ text: String, limit: Int) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return true
            }
        }
        let clean = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count <= limit ? clean : String(clean.prefix(limit - 1)) + "…"
    }
}
