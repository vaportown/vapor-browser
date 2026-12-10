// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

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
            if op != "abort" {
                report(PasskeyEvent(operation: op, rpID: nil, credentialPrefix: nil, error: "frame"))
                onNotice?(.frame)
            }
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
        guard let origin = PasskeyOrigin.calling(protocol: securityOrigin.protocol, host: securityOrigin.host, port: securityOrigin.port)
        else {
            report(PasskeyEvent(operation: op, rpID: nil, credentialPrefix: nil, error: "opaque origin"))
            replyHandler(Self.failure(.notAllowed("Passkeys need an http or https page, and this page has no origin.")), nil)
            return
        }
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
                    if Task.isCancelled {
                        // The page aborted, navigated, or closed while the passkey was saved: it
                        // will never receive the credential, so take the passkey out again.
                        _ = try? authenticator.store.delete(profile: profile, credentialID: record.credentialID)
                        throw PasskeyError.abort
                    }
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
///
/// Against clickjacking, a sheet's approval buttons work only after it has been on screen for
/// `armDelay`, and after the person cancels a save, further saves from the tab are refused
/// without a sheet for `cancelCooldown`.
@MainActor
public final class WindowPasskeyPresence: PasskeyPresence {
    public weak var window: NSWindow?
    public var armDelay: Duration = .milliseconds(500)
    public var cancelCooldown: TimeInterval = 10
    public var now: () -> Date = { Date() }
    private let prompt = WorkflowPrompt()
    private var refuseSavesUntil: Date?

    public init(window: NSWindow?) {
        self.window = window
    }

    public func personCanRespond() async -> Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    public func confirmCreation(_ request: PasskeyCreationRequest) async -> Bool {
        guard let window else { return false }
        if let until = refuseSavesUntil, now() < until { return false }
        let text = Self.consentText(request)
        let accepted = await prompt.ask(in: window, title: text.title, detail: text.detail, accept: "Save", armAfter: armDelay)
        if !accepted, !Task.isCancelled { refuseSavesUntil = now().addingTimeInterval(cancelCooldown) }
        return accepted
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
        if request.alreadyRegistered {
            detail += " The site says this profile already has its passkey, so Vapor Browser tells it so and saves nothing."
        } else if request.hasExisting {
            detail += " This profile already has a passkey for this user; it stays until you delete it."
        }
        return (title, detail)
    }

    public func confirmSignIn(_ request: PasskeySignInRequest) async -> Bool {
        guard let window else { return false }
        let text = Self.signInText(request)
        return await prompt.ask(in: window, title: text.title, detail: text.detail, accept: "Sign in", armAfter: armDelay)
    }

    /// The sheet for a passkey a different page saved: who asks, for which site and user, and
    /// which page saved it.
    static func signInText(_ request: PasskeySignInRequest) -> (title: String, detail: String) {
        let record = request.record
        let requester = display(request.origin, limit: 160)
        let site = display(record.rpID, limit: 120)
        let user = display(record.userName.isEmpty ? record.userDisplayName : record.userName, limit: 80)
        let savedBy = record.origin.map { display($0, limit: 160) }
        let detail = "\(requester) wants to sign in to \(site) as \(user.isEmpty ? "this user" : user) with a passkey "
            + (savedBy.map { "saved by \($0)." } ?? "saved before Vapor Browser recorded which page saved it.")
        return ("Sign in with a passkey?", detail)
    }

    public func chooseCredential(_ candidates: [PasskeyRecord], origin: String) async -> Int? {
        guard let window, let site = candidates.first?.rpID else { return nil }
        // Newest six; the sheet offers six buttons at most.
        let offered = Array(candidates.enumerated().sorted { $0.element.createdAt > $1.element.createdAt }.prefix(6))
        let labels = offered.map { _, record in
            let name = Self.display(record.userName.isEmpty ? record.userDisplayName : record.userName, limit: 36)
            return name.isEmpty ? "Passkey \(record.logID)" : name
        }
        let siteText = Self.display(site, limit: 120)
        let sameOrigin = offered.allSatisfy { $0.element.origin == origin }
        let detail = sameOrigin ? "Sign in to \(siteText) as:"
            : "\(Self.display(origin, limit: 160)) wants to sign in to \(siteText). Another page saved some of these passkeys. Sign in as:"
        let choice = await prompt.choose(in: window, title: "Choose a passkey", detail: detail, options: labels, armAfter: armDelay)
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
