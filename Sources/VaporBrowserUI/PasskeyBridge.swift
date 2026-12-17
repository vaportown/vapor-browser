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
/// (`WKScriptMessage.frameInfo.securityOrigin`). A direct child may ask for a sign-in
/// with a grant from `PasskeyFrames` and the person's approval. Only the main page may
/// create passkeys or request one for a validated related origin.
/// spec[impl view.browser.profile-isolated+2] spec[impl view.browser.delegated-sign-in]
@MainActor
public final class PasskeyBridge: NSObject, WKScriptMessageHandlerWithReply {
    private static let relatedOriginsCacheTTL: Duration = .seconds(300)
    private static let relatedOriginsCacheLimit = 64
    private static let maxConcurrentRelatedOriginFetches = 4

    public let profile: String
    public let authenticator: PasskeyAuthenticator
    public var presence: any PasskeyPresence
    /// Called when a request fails for a reason the handoff footer explains.
    public var onNotice: ((PasskeyNotice) -> Void)?
    public var onEvent: ((PasskeyEvent) -> Void)?
    package weak var handoffFooter: HandoffFooterView? {
        didSet {
            oldValue?.onPasskeyOffersEnded = nil
            handoffFooter?.onPasskeyOffersEnded = { [weak self] in
                guard let self else { return }
                // A selection may already have advanced to a sheet, including one
                // awaiting a phone. Returning control cancels that approval too.
                for request in running.values where request.offerID != nil { request.task.cancel() }
                frameProbeGeneration &+= 1
            }
        }
    }
    package var phonePasskeys: (any PhonePasskeySession)?
    package var relatedOriginsFetcher: @Sendable (String) async -> Data? = PasskeyBridge.fetchRelatedOriginsDocument
    package let frames = PasskeyFrames()
    private struct RequestID: Hashable {
        let id: String
        let frame: PasskeyOrigin?
    }
    private var running: [RequestID: (task: Task<Void, Never>, offerID: UUID?)] = [:]
    private var relatedOriginsCache: [String: (expiresAt: ContinuousClock.Instant, approval: PasskeyRelyingParty.RelatedOrigin)] = [:]
    private var inFlightRelatedOriginFetches = 0
    private var frameProbeGeneration: UInt64 = 0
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
        frames.install(in: controller)
        controller.addUserScript(WKUserScript(
            source: passkeyUserScriptJS, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page
        ))
        controller.addScriptMessageHandler(self, contentWorld: .page, name: passkeyMessageHandlerName)
    }

    public func uninstall(from controller: WKUserContentController) {
        cancelAll()
        controller.removeScriptMessageHandler(forName: passkeyMessageHandlerName, contentWorld: .page)
        handoffFooter = nil
        onSuspendedRequest = nil
        onNotice = nil
        onEvent = nil
    }

    /// Ends every running ceremony, closing any sheet it shows. Called when the page goes away.
    public func cancelAll() {
        for request in running.values { request.task.cancel() }
        handoffFooter?.endPasskeyOffer()
        frameProbeGeneration &+= 1
    }

    /// A History API route change can leave the same document and frames alive.
    /// Compare routes directly, including sign-in URLs excluded from browsing history.
    package func pageURLChanged(from oldURL: URL, to newURL: URL, footer: HandoffFooterView) {
        func route(_ url: URL) -> String {
            String(url.absoluteString.prefix { $0 != "#" })
        }
        guard route(oldURL) != route(newURL) else { return }
        for (key, request) in running where key.frame != nil || request.offerID != nil { request.task.cancel() }
        footer.endPasskeyOffer()
        frameProbeGeneration &+= 1
        footer.clearWebAuthnNotice()
        footer.updateLocation(url: newURL)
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
            // Background checks and offers can arrive on load. They never end phone sharing.
            if op == "hybrid-capability" { replyHandler(["available": false], nil); return }
            if op == "abort" || op == "frame-probe" { replyHandler(["ok": true], nil); return }
            replyHandler(Self.failure(.notAllowed("Use a passkey on your Mac after sharing stops.")), nil)
            if op != "conditional-get" { onSuspendedRequest?() }
            return
        }
        let frame = message.frameInfo
        let securityOrigin = frame.securityOrigin
        guard let origin = PasskeyOrigin.calling(protocol: securityOrigin.protocol, host: securityOrigin.host, port: securityOrigin.port)
        else {
            report(PasskeyEvent(operation: op, rpID: nil, credentialPrefix: nil, error: "opaque origin"))
            replyHandler(Self.failure(.notAllowed("Passkeys need an http or https page, and this page has no origin.")), nil)
            return
        }
        if op == "frame-probe" || op == "hybrid-capability" {
            let capabilities = ["platform": true, "available": phonePasskeys?.isAvailable == true,
                                "conditional": handoffFooter?.supportsPasskeyOffers == true]
            guard !frame.isMainFrame else {
                replyHandler(capabilities, nil)
                return
            }
            // Capability checks never start a ceremony or mark a sign-in as blocked.
            let generation = frameProbeGeneration
            Task { [weak self] in
                guard let self, let web = message.webView,
                      await frames.verify(frame, in: web, origin: origin) != nil,
                      generation == frameProbeGeneration, !suspendedForPhone else {
                    replyHandler(["platform": false, "available": false], nil)
                    return
                }
                replyHandler(capabilities, nil)
            }
            return
        }
        let key = RequestID(id: id, frame: frame.isMainFrame ? nil : origin)
        if op == "abort" {
            if let request = running[key] {
                request.task.cancel()
                if let id = request.offerID { handoffFooter?.endPasskeyOffer(id: id) }
            }
            replyHandler(["ok": true], nil)
            return
        }
        let conditional = op == "conditional-get"
        if !frame.isMainFrame, op != "get", !conditional {
            report(PasskeyEvent(operation: "creation", rpID: nil, credentialPrefix: nil, error: "frame"))
            onNotice?(.frame)
            replyHandler(Self.failure(.notAllowed("To save a passkey, use the main page.")), nil)
            return
        }
        guard op == "create" || op == "get" || conditional, running[key] == nil else {
            replyHandler(Self.failure(.type("Malformed passkey request.")), nil)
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
        let offerID = conditional ? UUID() : nil
        let task = Task { [weak self] in
            guard let self else { replyHandler(Self.failure(.abort), nil); return }
            let reply: [String: Any]
            do {
                let credential: Any
                if op == "create" {
                    let options = try Self.decode(PasskeyCreationOptions.self, payload)
                    credential = try Self.object(await register(options, origin: origin, started: started))
                } else {
                    let options = try Self.decode(PasskeyRequestOptions.self, payload)
                    credential = try Self.object(await get(
                        options, origin: origin, started: started, frame: frame, in: message.webView, offerID: offerID
                    ))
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
            running[key] = nil
            replyHandler(reply, nil)
        }
        running[key] = (task, offerID)
    }

    private func register(
        _ options: PasskeyCreationOptions, origin: PasskeyOrigin, started: ContinuousClock.Instant
    ) async throws -> PasskeyRegistrationResult {
        guard let challenge = Base64URL.decode(options.challenge), !challenge.isEmpty else {
            throw PasskeyError.type("The challenge is missing or not binary.")
        }
        guard let userHandle = Base64URL.decode(options.user.id), (1...64).contains(userHandle.count) else {
            throw PasskeyError.type("user.id must be 1 to 64 bytes.")
        }
        let approval = try await validateRelatedOriginIfNeeded(requestedRPID: options.rp.id, origin: origin)
        try Task.checkCancellation()
        let route = try await authenticator.registration(
            options, origin: origin, profile: profile, presence: presence,
            offersPhone: phonePasskeys?.isAvailable == true,
            approval: approval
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
            let request = try PhonePasskeyRequest(options, origin: origin, approval: approval)
            let deadline = started.advanced(by: .milliseconds(Int(authenticator.clampedTimeout(options.timeout))))
            let response = try await phonePasskeys.perform(request, approved: approved, deadline: deadline)
            try Task.checkCancellation()
            guard case .registration(let data, let key) = response else { throw PasskeyError.abort }
            let result = try request.registration(authenticatorData: data, publicKey: key)
            report(PasskeyEvent(operation: "saved on phone", rpID: request.rpID, credentialPrefix: nil, error: nil))
            return result
        }
    }

    /// Recheck the same two documents and the current permission before releasing
    /// a result. A canceled or navigated frame never receives a completed assertion.
    private func get(
        _ options: PasskeyRequestOptions, origin: PasskeyOrigin, started: ContinuousClock.Instant,
        frame: WKFrameInfo, in webView: WKWebView?, offerID: UUID?
    ) async throws -> PasskeyAssertionResult {
        if frame.isMainFrame && offerID == nil {
            return try await authenticate(options, origin: origin, started: started, topOrigin: nil)
        }
        guard let webView else { throw PasskeyError.abort }
        let grant: PasskeyFrames.Grant?
        if frame.isMainFrame {
            grant = nil
        } else {
            guard let verified = await frames.verify(frame, in: webView, origin: origin), !suspendedForPhone else {
                throw PasskeyError.notAllowed("This page did not authorize embedded passkey sign-in.", notice: .frame)
            }
            grant = verified
        }
        func stillAuthorized() async -> Bool {
            guard !Task.isCancelled, !suspendedForPhone else { return false }
            if let grant {
                guard await frames.verify(frame, in: webView, origin: origin) == grant else { return false }
                return !Task.isCancelled && !suspendedForPhone
            }
            return webView.url.flatMap(PasskeyOrigin.init(url:)) == origin
        }

        if let offerID {
            guard let handoffFooter, handoffFooter.supportsPasskeyOffers else {
                throw PasskeyError.type("This window does not support conditional passkey sign-in.")
            }
            guard let challenge = Base64URL.decode(options.challenge), !challenge.isEmpty else {
                throw PasskeyError.type("The challenge is missing or not binary.")
            }
            // Related sites need a network check. Leave it and all key lookups until
            // the person selects the offer. A frame must use its own domain.
            if grant != nil || PasskeyRelyingParty.candidateRelatedRPID(options.rpId, origin: origin) == nil {
                _ = try PasskeyRelyingParty.resolveRPID(options.rpId, origin: origin)
            }
            try await handoffFooter.offerPasskey(id: offerID)
            guard await stillAuthorized() else { throw PasskeyError.abort }
        }
        guard await presence.personCanRespond() else {
            throw PasskeyError.notAllowed("Show this tab to approve a passkey.", notice: .needsPerson)
        }
        try Task.checkCancellation()
        let result = try await authenticate(
            options, origin: origin, started: offerID == nil ? started : .now,
            topOrigin: grant?.top, requireSelection: offerID != nil
        )
        guard await stillAuthorized() else { throw PasskeyError.abort }
        return result
    }

    private func authenticate(
        _ options: PasskeyRequestOptions, origin: PasskeyOrigin, started: ContinuousClock.Instant,
        topOrigin: PasskeyOrigin?, requireSelection: Bool = false
    ) async throws -> PasskeyAssertionResult {
        guard let challenge = Base64URL.decode(options.challenge), !challenge.isEmpty else {
            throw PasskeyError.type("The challenge is missing or not binary.")
        }
        let approval = topOrigin == nil
            ? try await validateRelatedOriginIfNeeded(requestedRPID: options.rpId, origin: origin) : nil
        try Task.checkCancellation()
        let phone = phonePasskeys?.isAvailable == true ? phonePasskeys : nil
        let offerPhone = options.allowCredentials?.contains { descriptor in
            guard descriptor.type == "public-key" else { return false }
            guard let transports = descriptor.transports, !transports.isEmpty else { return true }
            return transports.contains("hybrid") || transports.contains("internal")
        } ?? true
        var preferPhone = false
        if options.hints?.first == "hybrid", phone != nil, options.allowCredentials?.isEmpty != false || offerPhone {
            preferPhone = await presence.personCanRespond()
        }
        if !preferPhone {
            do {
                let (result, record) = try await authenticator.authenticate(
                    options, origin: origin, profile: profile, presence: presence,
                    approval: approval, topOrigin: topOrigin, requireSelection: requireSelection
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
        let request = try PhonePasskeyRequest(options, origin: origin, approval: approval, topOrigin: topOrigin)
        let deadline = started.advanced(by: .milliseconds(Int(authenticator.clampedTimeout(options.timeout))))
        let response = try await phone.perform(request, approved: false, deadline: deadline)
        try Task.checkCancellation()
        guard case .assertion(let id, let data, let signature, let userHandle) = response else { throw PasskeyError.abort }
        let result = try request.assertion(id: id, authenticatorData: data, signature: signature, userHandle: userHandle)
        report(PasskeyEvent(operation: "used from phone", rpID: request.rpID, credentialPrefix: nil, error: nil))
        return result
    }

    func validateRelatedOriginIfNeeded(
        requestedRPID: String?, origin: PasskeyOrigin
    ) async throws -> PasskeyRelyingParty.RelatedOrigin? {
        guard let candidate = PasskeyRelyingParty.candidateRelatedRPID(requestedRPID, origin: origin) else {
            return nil
        }
        guard await presence.personCanRespond() else {
            throw PasskeyError.notAllowed("Show this tab to use a passkey for another site.", notice: .needsPerson)
        }
        try Task.checkCancellation()
        if let cached = relatedOriginsCache[candidate], cached.expiresAt > ContinuousClock.now,
           cached.approval.origin == origin {
            return cached.approval
        }
        guard inFlightRelatedOriginFetches < Self.maxConcurrentRelatedOriginFetches else { return nil }
        inFlightRelatedOriginFetches += 1
        defer { inFlightRelatedOriginFetches -= 1 }
        let fetched = await relatedOriginsFetcher(candidate)
        try Task.checkCancellation()
        guard let fetched, let approval = PasskeyRelyingParty.validateRelatedOrigins(
            origin: origin, rpID: candidate, documentData: fetched
        ) else { return nil }
        // A retry after cancellation or a transient failure must fetch a fresh document.
        let now = ContinuousClock.now
        if relatedOriginsCache.count >= Self.relatedOriginsCacheLimit {
            relatedOriginsCache = relatedOriginsCache.filter { $0.value.expiresAt > now }
            if relatedOriginsCache.count >= Self.relatedOriginsCacheLimit {
                relatedOriginsCache.removeAll(keepingCapacity: true)
            }
        }
        relatedOriginsCache[candidate] = (expiresAt: now.advanced(by: Self.relatedOriginsCacheTTL), approval: approval)
        return approval
    }

    // A handoff with no visible controls may need navigation help. This hint never
    // grants permission or marks a credential request as failed.
    static let delegatedPasskeyIframeCheckJS = """
    if (location.protocol !== 'https:' || !window.length) return false;
    const delegated = (() => {
      const iframes = document.querySelectorAll('iframe[allow]');
      for (const iframe of iframes) {
        const rawSrc = iframe.getAttribute('src');
        let iframeOrigin = null;
        if (!rawSrc) {
          if (iframe.hasAttribute('srcdoc')) iframeOrigin = location.origin;
        } else {
          try { iframeOrigin = new URL(rawSrc, location.href).origin; } catch (_) {}
        }
        if (!iframeOrigin?.startsWith('https://')) continue;

        const allow = (iframe.getAttribute('allow') || '').toLowerCase();
        const directives = allow.split(';').map((part) => part.trim()).filter(Boolean);
        for (const dir of directives) {
          const tokens = dir.split(/\\s+/).filter(Boolean);
          if (tokens.length === 0) continue;
          const feature = tokens[0];
          if (feature !== 'publickey-credentials-get') continue;
          const allowlist = tokens.slice(1);
          if (allowlist.length === 0) return true;
          if (allowlist.includes("'none'")) continue;
          for (const token of allowlist) {
            if (token === '*' || token === "'src'") return true;
            if (token === "'self'") {
              if (iframeOrigin === location.origin) return true;
              continue;
            }
            try {
              const url = new URL(token);
              if (!url.username && !url.password && url.pathname === '/' && !url.search && !url.hash &&
                  url.origin === iframeOrigin) return true;
            } catch (_) {}
          }
        }
      }
      return false;
    })();
    if (!delegated) return false;
    // A page offering other sign-in choices needs no extra prompt.
    const choices = 'a[href],button,summary,textarea,select,input:not([type="hidden"]),' +
      '[role="button"],[role="link"],[role="textbox"][tabindex],[contenteditable]:not([contenteditable="false" i])';
    for (const action of document.querySelectorAll(choices)) {
      if (action.matches(':disabled') || action.closest('[inert],[aria-disabled="true"]')) continue;
      const bounds = action.getBoundingClientRect();
      if (!bounds.width || !bounds.height || getComputedStyle(action).visibility !== 'visible') continue;
      // Opacity applies to the whole subtree without being inherited.
      let el = action;
      while (el && getComputedStyle(el).opacity !== '0') el = el.parentElement;
      if (!el) return false;
    }
    return true;
    """

    nonisolated static func isJSONMimeEssence(_ contentType: String?) -> Bool {
        guard let raw = contentType else { return false }
        let essence = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return essence == "application/json"
    }

    /// Uncredentialed HTTPS fetch of `https://<rpID>/.well-known/webauthn` with redirects refused,
    /// strict JSON MIME essence check, 3 s timeout, and a 64 KiB body cap (WebAuthn Level 3 §5.11.1).
    private static func fetchRelatedOriginsDocument(rpID: String) async -> Data? {
        await fetchRelatedOriginsDocument(rpID: rpID, configuration: .ephemeral)
    }

    nonisolated static func fetchRelatedOriginsDocument(rpID: String, configuration: URLSessionConfiguration) async -> Data? {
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
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 3
        let session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            return try await withTaskCancellationHandler {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
                guard isJSONMimeEssence(http.value(forHTTPHeaderField: "Content-Type")) else { return nil }
                var data = Data()
                data.reserveCapacity(4096)
                for try await byte in bytes {
                    if data.count == PasskeyRelyingParty.relatedOriginsByteLimit { return nil }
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
        var detail = ""
        if let rawOrigin = request.origin, isRelatedOrigin(rawOrigin, forRPID: request.rpID) {
            let requester = display(rawOrigin, limit: 160)
            detail += "\(requester) wants to save a passkey for \(site). "
        }
        detail += "\(introduction) using profile \(profile) can then sign in to \(site) as \(user.isEmpty ? "this user" : user). "
            + "The passkey stays on this Mac."
        if request.alreadyRegistered {
            detail += " The site says this profile already has its passkey, so Vapor Browser tells it so and saves nothing."
        } else if request.hasExisting {
            detail += " This profile already has a passkey for this user; it stays until you delete it."
        }
        return (title, detail)
    }

    static func isRelatedOrigin(_ origin: String, forRPID rpID: String) -> Bool {
        guard let url = URL(string: origin), let host = url.host?.lowercased() else { return false }
        return !PasskeyRelyingParty.isRegistrableSuffix(rpID.lowercased(), of: host)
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
        await choose(candidates, origin: origin, topOrigin: nil)
    }

    static func embeddedSignInText(origin: String, topOrigin: String, site: String) -> String {
        if origin == topOrigin { return "Use a passkey on \(origin) to sign in to \(site)?" }
        return "You’re on \(topOrigin).\n\(origin) asks to sign in to \(site).\nBoth sites can see this sign-in."
    }

    public func chooseEmbeddedCredential(_ candidates: [PasskeyRecord], origin: String, topOrigin: String) async -> Int? {
        await choose(candidates, origin: origin, topOrigin: topOrigin)
    }

    private func choose(_ candidates: [PasskeyRecord], origin: String, topOrigin: String?) async -> Int? {
        guard let window, let site = candidates.first?.rpID else { return nil }
        if let topOrigin, candidates.count == 1 {
            let record = candidates[0]
            let name = Self.display(record.userName.isEmpty ? record.userDisplayName : record.userName, limit: 80)
            let savedBy = record.origin.flatMap { $0 == origin ? nil : " \($0) saved this passkey." } ?? ""
            let detail = Self.embeddedSignInText(origin: origin, topOrigin: topOrigin, site: site)
                + "\nSign in as \(name.isEmpty ? "this user" : name).\(savedBy)"
            let accepted = await prompt.ask(
                in: window, title: "Sign in with a passkey?", detail: detail, accept: "Sign in", armAfter: armDelay
            )
            return accepted ? 0 : nil
        }
        // Newest six; the sheet offers six buttons at most.
        let offered = Array(candidates.enumerated().sorted { $0.element.createdAt > $1.element.createdAt }.prefix(6))
        let labels = offered.map { _, record in
            let name = Self.display(record.userName.isEmpty ? record.userDisplayName : record.userName, limit: 36)
            return name.isEmpty ? "Passkey \(record.logID)" : name
        }
        let siteText = Self.display(site, limit: 120)
        let sameOrigin = offered.allSatisfy { $0.element.origin == origin }
        let related = Self.isRelatedOrigin(origin, forRPID: site)
        let detail: String
        if let topOrigin {
            detail = Self.embeddedSignInText(origin: origin, topOrigin: topOrigin, site: site) + "\nChoose a passkey."
        } else if !sameOrigin {
            detail = "\(Self.display(origin, limit: 160)) wants to sign in to \(siteText). Another page saved some of these passkeys. Sign in as:"
        } else if related {
            detail = "\(Self.display(origin, limit: 160)) wants to sign in to \(siteText). Sign in as:"
        } else {
            detail = "Sign in to \(siteText) as:"
        }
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
