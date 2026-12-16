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
///
/// Top-level WebAuthn Level 3 Related Origin Requests (`https://<rpId>/.well-known/webauthn`)
/// are supported for `https` pages when `rpId` is outside the page's registrable domain.
/// Subframe capability probes are inspected against main-frame `<iframe allow="...">` declarations
/// so a site that silently stalls on a passkey iframe still surfaces the handoff footer notice.
/// spec[impl view.browser.profile-isolated]
@MainActor
public final class PasskeyBridge: NSObject, WKScriptMessageHandlerWithReply {
    private static let isolatedWorld = WKContentWorld.world(name: "VaporBrowserPasskey")
    private static let maxRelatedOriginsBytes = 65_536
    private static let relatedOriginsCacheTTL: Duration = .seconds(300)
    private static let relatedOriginsCacheLimit = 64

    public let profile: String
    public let authenticator: PasskeyAuthenticator
    public var presence: any PasskeyPresence
    /// Called when a request fails for a reason the handoff footer explains.
    public var onNotice: ((PasskeyNotice) -> Void)?
    public var onEvent: ((PasskeyEvent) -> Void)?
    package var phonePasskeys: (any PhonePasskeySession)?
    package var relatedOriginsFetcher: @Sendable (String) async -> Data? = PasskeyBridge.fetchRelatedOriginsDocument
    private var running: [String: Task<Void, Never>] = [:]
    private var relatedOriginsCache: [String: (expiresAt: ContinuousClock.Instant, data: Data?)] = [:]
    private var reportedFrameProbeURL: URL?
    package var suspendedForPhone = false {
        didSet { if suspendedForPhone { cancelAll() } }
    }
    package var onSuspendedRequest: (() -> Void)?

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
        onSuspendedRequest = nil
        onNotice = nil
        onEvent = nil
    }

    /// Ends every running ceremony, closing any sheet it shows. Called when the page goes away.
    public func cancelAll() {
        for task in running.values { task.cancel() }
        reportedFrameProbeURL = nil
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
        if suspendedForPhone {
            // Capability detection can run on load. Only an actual ceremony interrupts sharing.
            if op == "hybrid-capability" { replyHandler(["available": false], nil); return }
            if op == "abort" || op == "frame-probe" { replyHandler(["ok": true], nil); return }
            replyHandler(Self.failure(.notAllowed("Use a passkey on your Mac after sharing stops.")), nil)
            onSuspendedRequest?()
            return
        }
        let frame = message.frameInfo
        guard frame.isMainFrame else {
            if op == "frame-probe" {
                replyHandler(["ok": true], nil)
                handleFrameProbe(message: message)
                return
            }
            if op != "abort", op != "hybrid-capability" {
                report(PasskeyEvent(operation: op, rpID: nil, credentialPrefix: nil, error: "frame"))
                onNotice?(.frame)
            }
            replyHandler(Self.failure(.notAllowed("Vapor Browser serves passkeys to the top-level page only, not to frames.")), nil)
            return
        }
        if op == "frame-probe" {
            replyHandler(["ok": true], nil)
            return
        }
        if op == "hybrid-capability" {
            replyHandler(["available": phonePasskeys?.isAvailable == true], nil)
            return
        }
        if op == "abort" {
            running[id]?.cancel()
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

        let started = ContinuousClock.now
        running[id] = Task { [weak self] in
            guard let self else { replyHandler(Self.failure(.abort), nil); return }
            let reply: [String: Any]
            do {
                let credential: Any
                if op == "create" {
                    let options = try Self.decode(PasskeyCreationOptions.self, payload)
                    credential = try Self.object(await register(options, origin: origin, started: started))
                } else {
                    let options = try Self.decode(PasskeyRequestOptions.self, payload)
                    credential = try Self.object(await authenticate(options, origin: origin, started: started))
                }
                reply = ["ok": true, "credential": credential]
            } catch let error as PasskeyError {
                let failure = Task.isCancelled ? PasskeyError.abort : error
                report(PasskeyEvent(operation: op == "create" ? "creation" : "sign-in", rpID: origin.host,
                                    credentialPrefix: nil, error: failure.domExceptionName))
                if let notice = failure.notice { onNotice?(notice) }
                reply = Self.failure(failure)
            } catch {
                reply = Self.failure(Task.isCancelled ? .abort : .notAllowed("Vapor Browser could not complete the passkey request."))
            }
            running[id] = nil
            replyHandler(reply, nil)
        }
    }

    private func register(
        _ options: PasskeyCreationOptions, origin: PasskeyOrigin, started: ContinuousClock.Instant
    ) async throws -> PasskeyRegistrationResult {
        let relatedValidated = await validateRelatedOriginIfNeeded(requestedRPID: options.rp.id, origin: origin)
        try Task.checkCancellation()
        let route = try await authenticator.registration(
            options, origin: origin, profile: profile, presence: presence,
            offersPhone: phonePasskeys?.isAvailable == true,
            relatedOriginValidated: relatedValidated
        )
        switch route {
        case .local(let result, let record):
            if Task.isCancelled {
                // The page has gone away and will never receive the newly saved credential.
                _ = try? authenticator.store.delete(profile: profile, credentialID: record.credentialID)
                throw PasskeyError.abort
            }
            report(PasskeyEvent(operation: "saved", rpID: record.rpID, credentialPrefix: record.logID, error: nil))
            return result
        case .phone(let approved):
            try Task.checkCancellation()
            guard let phonePasskeys else { throw PasskeyError.abort }
            let request = try PhonePasskeyRequest(options, origin: origin, relatedOriginValidated: relatedValidated)
            let deadline = started.advanced(by: .milliseconds(Int(authenticator.clampedTimeout(options.timeout))))
            let response = try await phonePasskeys.perform(request, approved: approved, deadline: deadline)
            try Task.checkCancellation()
            guard case .registration(let data, let key) = response else { throw PasskeyError.abort }
            let result = try request.registration(authenticatorData: data, publicKey: key)
            report(PasskeyEvent(operation: "saved on phone", rpID: request.rpID, credentialPrefix: nil, error: nil))
            return result
        }
    }

    private func authenticate(
        _ options: PasskeyRequestOptions, origin: PasskeyOrigin, started: ContinuousClock.Instant
    ) async throws -> PasskeyAssertionResult {
        let relatedValidated = await validateRelatedOriginIfNeeded(requestedRPID: options.rpId, origin: origin)
        try Task.checkCancellation()
        let phone = phonePasskeys?.isAvailable == true ? phonePasskeys : nil
        let offerPhone = options.allowCredentials?.contains { descriptor in
            guard descriptor.type == "public-key" else { return false }
            guard let transports = descriptor.transports, !transports.isEmpty else { return true }
            return transports.contains("hybrid") || transports.contains("internal")
        } ?? true
        var preferPhone = false
        if options.hints?.first == "hybrid", phone != nil {
            preferPhone = await presence.personCanRespond()
        }
        if !preferPhone {
            do {
                let (result, record) = try await authenticator.authenticate(
                    options, origin: origin, profile: profile, presence: presence,
                    relatedOriginValidated: relatedValidated
                )
                try Task.checkCancellation()
                report(PasskeyEvent(operation: "used", rpID: record.rpID, credentialPrefix: record.logID, error: nil))
                return result
            } catch let error as PasskeyError {
                guard phone != nil, options.allowCredentials?.isEmpty != false || offerPhone,
                      error.notice == .noSavedPasskey || error.notice == .otherDevice,
                      await presence.personCanRespond() else { throw error }
            }
        }

        try Task.checkCancellation()
        guard let phone else { throw PasskeyError.abort }
        let request = try PhonePasskeyRequest(options, origin: origin, relatedOriginValidated: relatedValidated)
        let deadline = started.advanced(by: .milliseconds(Int(authenticator.clampedTimeout(options.timeout))))
        let response = try await phone.perform(request, approved: false, deadline: deadline)
        try Task.checkCancellation()
        guard case .assertion(let id, let data, let signature, let userHandle) = response else { throw PasskeyError.abort }
        let result = try request.assertion(id: id, authenticatorData: data, signature: signature, userHandle: userHandle)
        report(PasskeyEvent(operation: "used from phone", rpID: request.rpID, credentialPrefix: nil, error: nil))
        return result
    }

    private func validateRelatedOriginIfNeeded(requestedRPID: String?, origin: PasskeyOrigin) async -> Bool {
        guard let candidate = PasskeyRelyingParty.candidateRelatedRPID(requestedRPID, origin: origin) else {
            return false
        }
        let now = ContinuousClock.now
        let documentData: Data?
        if let cached = relatedOriginsCache[candidate], cached.expiresAt > now {
            documentData = cached.data
        } else {
            let fetched = await relatedOriginsFetcher(candidate)
            if relatedOriginsCache.count >= Self.relatedOriginsCacheLimit {
                relatedOriginsCache = relatedOriginsCache.filter { $0.value.expiresAt > now }
                if relatedOriginsCache.count >= Self.relatedOriginsCacheLimit {
                    relatedOriginsCache.removeAll(keepingCapacity: true)
                }
            }
            relatedOriginsCache[candidate] = (expiresAt: now.advanced(by: Self.relatedOriginsCacheTTL), data: fetched)
            documentData = fetched
        }
        guard let documentData else { return false }
        return PasskeyRelyingParty.validateRelatedOrigins(origin: origin, rpID: candidate, documentData: documentData)
    }

    /// Surfaces `.frame` only when the main document actually delegates WebAuthn to an iframe of
    /// `frame`'s origin, so passive fingerprinting iframes stay silent while sites like Meta's
    /// passkey iframe surface recovery controls immediately.
    private func handleFrameProbe(message: WKScriptMessage) {
        guard !suspendedForPhone, let webView = message.webView else { return }
        let initialURL = webView.url
        guard reportedFrameProbeURL == nil || reportedFrameProbeURL != initialURL else { return }
        let securityOrigin = message.frameInfo.securityOrigin
        guard let frameOrigin = PasskeyOrigin.calling(
            protocol: securityOrigin.protocol, host: securityOrigin.host, port: securityOrigin.port
        ) else { return }
        let expectedOrigin = frameOrigin.serialized
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, !self.suspendedForPhone else { return }
            let delegated = (try? await webView.callAsyncJavaScript(
                Self.delegatedPasskeyIframeCheckJS,
                arguments: ["targetOrigin": expectedOrigin],
                in: nil,
                contentWorld: Self.isolatedWorld
            )) as? Bool
            guard delegated == true, !self.suspendedForPhone,
                  webView.url == initialURL,
                  self.reportedFrameProbeURL == nil || self.reportedFrameProbeURL != initialURL
            else { return }
            self.reportedFrameProbeURL = initialURL
            self.report(PasskeyEvent(operation: "frame-probe", rpID: frameOrigin.host, credentialPrefix: nil, error: "frame"))
            self.onNotice?(.frame)
        }
    }

    private static let delegatedPasskeyIframeCheckJS = """
    const iframes = document.querySelectorAll('iframe[allow]');
    for (const iframe of iframes) {
      const allow = (iframe.getAttribute('allow') || '').toLowerCase();
      const directives = allow.split(';').map((part) => part.trim());
      let delegated = false;
      for (const dir of directives) {
        if (dir === 'publickey-credentials-get' || dir.startsWith('publickey-credentials-get ') ||
            dir === 'publickey-credentials-create' || dir.startsWith('publickey-credentials-create ')) {
          if (!dir.includes("'none'")) { delegated = true; break; }
        }
      }
      if (!delegated) continue;
      const rawSrc = iframe.getAttribute('src');
      if (!rawSrc) {
        if (iframe.hasAttribute('srcdoc') && location.origin === targetOrigin) return true;
        continue;
      }
      try {
        if (new URL(rawSrc, location.href).origin === targetOrigin) return true;
      } catch (_) {}
    }
    return false;
    """

    /// Uncredentialed HTTPS fetch of `https://<rpID>/.well-known/webauthn` with redirects refused,
    /// strict JSON content-type check, 3 s timeout, and a 64 KiB body cap (WebAuthn Level 3 §5.1.3).
    private static func fetchRelatedOriginsDocument(rpID: String) async -> Data? {
        guard let url = URL(string: "https://\(rpID)/.well-known/webauthn") else { return nil }
        final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
            func urlSession(
                _ session: URLSession, task: URLSessionTask,
                willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                completionHandler: @escaping @Sendable (URLRequest?) -> Void
            ) {
                completionHandler(nil)
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 3
        let session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            return try await withTaskCancellationHandler {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
                let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                guard contentType.contains("application/json") else { return nil }
                var data = Data()
                data.reserveCapacity(4096)
                for try await byte in bytes {
                    if data.count == maxRelatedOriginsBytes { return nil }
                    data.append(byte)
                }
                return data.isEmpty ? nil : data
            } onCancel: {
                session.invalidateAndCancel()
            }
        } catch {
            return nil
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

    public func chooseCreation(_ request: PasskeyCreationRequest, offersPhone: Bool) async -> PasskeyCreationChoice {
        guard offersPhone else { return await confirmCreation(request) ? .mac : .cancel }
        guard let window else { return .cancel }
        if let until = refuseSavesUntil, now() < until { return .cancel }
        let text = Self.consentText(request, choosingLocation: true)
        let choice = await prompt.choose(
            in: window, title: text.title, detail: text.detail,
            options: ["Save on this Mac", "Use phone"], armAfter: armDelay
        )
        switch choice {
        case 0: return .mac
        case 1: return .phone
        default:
            if !Task.isCancelled { refuseSavesUntil = now().addingTimeInterval(cancelCooldown) }
            return .cancel
        }
    }

    /// The consent sheet's copy. Page-supplied names are cleaned and shortened.
    static func consentText(_ request: PasskeyCreationRequest, choosingLocation: Bool = false) -> (title: String, detail: String) {
        let site = display(request.rpID, limit: 120)
        let user = display(request.userName.isEmpty ? request.userDisplayName : request.userName, limit: 80)
        let profile = display(request.profile, limit: 80)
        let shortTitle = "Save a passkey for \(site)?"
        let title = shortTitle.utf8.count <= 96 ? shortTitle : "Save a passkey?"
        let introduction = choosingLocation ? "If you save on this Mac, agents" : "Agents"
        var detail = "\(introduction) using profile \(profile) can then sign in to \(site) as \(user.isEmpty ? "this user" : user). "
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
