// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import CryptoKit
import Network
import VaporBrowserCore
import WebKit
import XCTest
@testable import VaporBrowserUI

/// Stands in for the person: approves every creation without a sheet, picks the first passkey.
private final class ApprovingPresence: PasskeyPresence, @unchecked Sendable {
    private(set) var confirmations: [PasskeyCreationRequest] = []
    private(set) var signIns: [PasskeySignInRequest] = []
    func personCanRespond() async -> Bool { true }
    func confirmCreation(_ request: PasskeyCreationRequest) async -> Bool {
        confirmations.append(request)
        return true
    }
    func confirmSignIn(_ request: PasskeySignInRequest) async -> Bool {
        signIns.append(request)
        return true
    }
    func chooseCredential(_ candidates: [PasskeyRecord], origin: String) async -> Int? { 0 }
}

@MainActor
private final class LoadWaiter: NSObject, WKNavigationDelegate {
    weak var frames: PasskeyFrames?
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { frames?.reset() }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        frames?.observe(response)
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { frames?.commit() }
    private var continuation: CheckedContinuation<Void, Error>?
    func wait() async throws {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

/// Supplies well-known documents without a network connection.
private final class RelatedOriginProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.scheme == "https", url.path == "/.well-known/webauthn",
              request.httpMethod == "GET", request.value(forHTTPHeaderField: "Accept") == "application/json",
              request.value(forHTTPHeaderField: "Referer") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        var headers = ["Content-Type": "application/json; charset=UTF-8"]
        let status: Int
        switch url.host {
        case "redirect.test": status = 302; headers["Location"] = "https://valid.test/.well-known/webauthn"
        case "wrong.test": status = 200; headers["Content-Type"] = "text/plain; x=application/json"
        case "failed.test": status = 503
        default: status = 200
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let size = url.host == "oversized.test" ? 65_537 : 65_536
        client?.urlProtocol(self, didLoad: Data(repeating: 32, count: size))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class PasskeyBridgeTests: XCTestCase {
    private static let page = """
    <!doctype html><meta charset="utf-8"><title>Passkey fixture</title>
    <script>
    window.b64 = (buffer) => btoa(String.fromCharCode(...new Uint8Array(buffer)))
      .replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
    window.errorName = async (promise) => { try { await promise; return 'resolved'; } catch (e) { return e.name; } };
    </script>
    <iframe srcdoc="<p>same origin</p>"></iframe>
    <p>Sign in with a passkey</p>
    """

    /// Drives create then get through the page script and the native bridge in an offscreen
    /// web view (nonpersistent store, simulated https response, no network, no window), and
    /// verifies the assertion independently with CryptoKit.
    @MainActor
    func testPageCreatesThenSignsInWithAVerifiablePasskey() async throws {
        NativeTestApplication.start()
        let controller = WKUserContentController()
        let store = InMemoryPasskeyStore()
        let presence = ApprovingPresence()
        let bridge = PasskeyBridge(profile: "fixture", store: store, presence: presence)
        var notices: [PasskeyNotice] = []
        bridge.onNotice = { notices.append($0) }
        bridge.install(in: controller)
        defer { bridge.uninstall(from: controller) }
        let webView = try await load(controller: controller)

        let createChallenge = Data((0..<32).map { UInt8($0) })
        let created = try await run(webView, """
            const cred = await navigator.credentials.create({ publicKey: {
              rp: { id: 'example.test', name: 'Example' },
              user: { id: new Uint8Array([1, 2, 3, 4]), name: 'ada@example.test', displayName: 'Ada' },
              challenge: new Uint8Array(challenge),
              pubKeyCredParams: [{ type: 'public-key', alg: -8 }, { type: 'public-key', alg: -7 }],
              authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
              attestation: 'none', extensions: { credProps: true } } });
            const json = cred.toJSON();
            return {
              secure: window.isSecureContext,
              isCredential: cred instanceof PublicKeyCredential && cred instanceof Credential,
              isAttestation: cred.response instanceof AuthenticatorAttestationResponse,
              id: cred.id, rawId: b64(cred.rawId), type: cred.type, attachment: cred.authenticatorAttachment,
              clientDataJSON: b64(cred.response.clientDataJSON), attestationObject: b64(cred.response.attestationObject),
              authenticatorData: b64(cred.response.getAuthenticatorData()), publicKey: b64(cred.response.getPublicKey()),
              algorithm: cred.response.getPublicKeyAlgorithm(), transports: cred.response.getTransports(),
              rk: cred.getClientExtensionResults().credProps.rk, jsonID: json.id, jsonAttestation: json.response.attestationObject,
              platform: await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable(),
              conditional: await PublicKeyCredential.isConditionalMediationAvailable(),
              locked: Object.getOwnPropertyDescriptor(CredentialsContainer.prototype, 'create').configurable,
              methodLocked: (() => { try { CredentialsContainer.prototype.get = null; } catch (_) {} return typeof navigator.credentials.get; })(),
            };
            """, arguments: ["challenge": [UInt8](createChallenge)])
        XCTAssertEqual(created["secure"] as? Bool, true)
        XCTAssertEqual(created["isCredential"] as? Bool, true)
        XCTAssertEqual(created["isAttestation"] as? Bool, true)
        XCTAssertEqual(created["type"] as? String, "public-key")
        XCTAssertEqual(created["attachment"] as? String, "platform")
        XCTAssertEqual(created["algorithm"] as? Int, -7)
        XCTAssertEqual(created["transports"] as? [String], ["internal"])
        XCTAssertEqual(created["rk"] as? Bool, true)
        XCTAssertEqual(created["platform"] as? Bool, true)
        XCTAssertEqual(created["conditional"] as? Bool, false)
        XCTAssertEqual(created["locked"] as? Bool, false)
        XCTAssertEqual(created["methodLocked"] as? String, "function")
        let credentialID = try XCTUnwrap(created["id"] as? String)
        XCTAssertEqual(created["rawId"] as? String, credentialID)
        XCTAssertEqual(created["jsonID"] as? String, credentialID)
        XCTAssertEqual(created["jsonAttestation"] as? String, created["attestationObject"] as? String)
        XCTAssertEqual(presence.confirmations.map(\.rpID), ["example.test"])
        XCTAssertEqual(presence.confirmations.first?.profile, "fixture")
        let creationClientData = try decoded(created["clientDataJSON"])
        try assertClientData(creationClientData, type: "webauthn.create", challenge: createChallenge)
        let publicKey = try P256.Signing.PublicKey(derRepresentation: decoded(created["publicKey"]))
        let attested = try decoded(created["authenticatorData"])
        XCTAssertEqual(attested.prefix(32), Data(SHA256.hash(data: Data("example.test".utf8))))
        XCTAssertEqual(attested[32], 0x45, "UP, UV, and AT; BE and BS clear")
        XCTAssertEqual(try decoded(created["attestationObject"]), WebAuthnEncoding.noneAttestationObject(authenticatorData: attested))

        // Sign in with the discoverable credential: no allowCredentials, no prompt.
        let getChallenge = Data((0..<32).map { UInt8(255 - $0) })
        let asserted = try await run(webView, """
            const cred = await navigator.credentials.get({ publicKey: {
              challenge: new Uint8Array(challenge), rpId: 'example.test', userVerification: 'required' } });
            return {
              isAssertion: cred.response instanceof AuthenticatorAssertionResponse, id: cred.id,
              clientDataJSON: b64(cred.response.clientDataJSON), authenticatorData: b64(cred.response.authenticatorData),
              signature: b64(cred.response.signature), userHandle: b64(cred.response.userHandle),
              jsonSignature: JSON.parse(JSON.stringify(cred)).response.signature,
            };
            """, arguments: ["challenge": [UInt8](getChallenge)])
        XCTAssertEqual(asserted["isAssertion"] as? Bool, true)
        XCTAssertEqual(asserted["id"] as? String, credentialID)
        XCTAssertEqual(try decoded(asserted["userHandle"]), Data([1, 2, 3, 4]))
        XCTAssertEqual(asserted["jsonSignature"] as? String, asserted["signature"] as? String)
        let clientData = try decoded(asserted["clientDataJSON"])
        try assertClientData(clientData, type: "webauthn.get", challenge: getChallenge)
        let authenticatorData = try decoded(asserted["authenticatorData"])
        XCTAssertEqual(authenticatorData.count, 37)
        XCTAssertEqual(authenticatorData.prefix(32), Data(SHA256.hash(data: Data("example.test".utf8))))
        XCTAssertEqual(authenticatorData[32] & 0x05, 0x05, "user present and verified")
        XCTAssertEqual(authenticatorData[32] & 0x18, 0, "device-bound: BE and BS clear")
        let signature = try P256.Signing.ECDSASignature(derRepresentation: decoded(asserted["signature"]))
        XCTAssertTrue(publicKey.isValidSignature(signature, for: authenticatorData + Data(SHA256.hash(data: clientData))))

        // Errors reach the page as DOMExceptions with the WebAuthn names.
        let errors = try await run(webView, """
            const aborted = new AbortController(); aborted.abort();
            const later = new AbortController();
            const pending = errorName(navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16) }, mediation: 'conditional', signal: later.signal }));
            later.abort();
            const user = { id: new Uint8Array([9]), name: 'ada@example.test', displayName: 'Ada' };
            const es256 = [{ type: 'public-key', alg: -7 }];
            // create() needs transient activation, which this script call has only before its first await.
            const excluded = errorName(navigator.credentials.create({ publicKey: { rp: { id: 'example.test', name: 'Example' }, user,
              challenge: new Uint8Array(16), pubKeyCredParams: es256,
              excludeCredentials: [{ type: 'public-key', id: new Uint8Array(cred) }] } }));
            const rsaOnly = errorName(navigator.credentials.create({ publicKey: { rp: { id: 'example.test', name: 'Example' }, user,
              challenge: new Uint8Array(16), pubKeyCredParams: [{ type: 'public-key', alg: -257 }] } }));
            return {
              excluded: await excluded,
              rsaOnly: await rsaOnly,
              noClick: await new Promise((resolve) => setTimeout(() => resolve(errorName(navigator.credentials.create({ publicKey: {
                rp: { id: 'example.test', name: 'Example' }, user, challenge: new Uint8Array(16), pubKeyCredParams: es256 } }))), 0)),
              publicSuffix: await errorName(navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16), rpId: 'test' } })),
              otherSite: await errorName(navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16), rpId: 'example.org' } })),
              missing: await errorName(navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16), rpId: 'login.example.test' } })),
              securityKey: await errorName(navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16),
                allowCredentials: [{ type: 'public-key', id: new Uint8Array([1]), transports: ['usb'] }] } })),
              abortedFirst: await errorName(navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16) }, signal: aborted.signal })),
              conditionalAborted: await pending,
              malformed: await errorName(navigator.credentials.create({ publicKey: { rp: { name: 'x' }, challenge: new Uint8Array(16), pubKeyCredParams: es256 } })),
              frame: await errorName(document.querySelector('iframe').contentWindow.navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16), rpId: 'example.test' } })).catch(() => 'no frame'),
              frameUVPAA: await document.querySelector('iframe').contentWindow.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable(),
            };
            """, arguments: ["cred": [UInt8](try XCTUnwrap(Base64URL.decode(credentialID)))])
        XCTAssertEqual(errors["excluded"] as? String, "InvalidStateError")
        XCTAssertEqual(presence.confirmations.last?.alreadyRegistered, true, "The person answers before the page learns it.")
        XCTAssertEqual(errors["rsaOnly"] as? String, "NotSupportedError")
        XCTAssertEqual(errors["noClick"] as? String, "NotAllowedError", "create() without a click or key press is refused")
        XCTAssertEqual(errors["publicSuffix"] as? String, "SecurityError")
        XCTAssertEqual(errors["otherSite"] as? String, "SecurityError")
        XCTAssertEqual(errors["missing"] as? String, "NotAllowedError")
        XCTAssertEqual(errors["securityKey"] as? String, "NotAllowedError")
        XCTAssertEqual(errors["abortedFirst"] as? String, "AbortError")
        XCTAssertEqual(errors["conditionalAborted"] as? String, "AbortError")
        XCTAssertEqual(errors["malformed"] as? String, "TypeError")
        // An inline document has no HTTP response or delegated sign-in permission.
        XCTAssertEqual(errors["frame"] as? String, "NotAllowedError")
        XCTAssertEqual(errors["frameUVPAA"] as? Bool, false, "A frame is told there is no platform authenticator.")
        XCTAssertEqual(notices, [.noSavedPasskey, .otherDevice, .frame])
        XCTAssertEqual(try store.records(profile: "fixture", rpID: nil).count, 1)

        // A page with an opaque origin (an https response sandboxed by its CSP) keeps WebKit's
        // own methods: the script does not install there.
        try await load(controller: controller, into: webView, headers: ["Content-Security-Policy": "sandbox allow-scripts"])
        let opaque = try await run(webView, """
            return { origin: self.origin, native: Function.prototype.toString.call(navigator.credentials.create).includes('[native code]') };
            """, arguments: [:])
        XCTAssertEqual(opaque["origin"] as? String, "null")
        XCTAssertEqual(opaque["native"] as? Bool, true)
    }

    @MainActor
    func testConditionalGetWithoutAnOfferSurfaceSettlesInsteadOfWaitingForever() async throws {
        NativeTestApplication.start()
        let controller = WKUserContentController()
        let bridge = PasskeyBridge(profile: "fixture", store: InMemoryPasskeyStore(), presence: ApprovingPresence())
        let phone = SigningPhone()
        bridge.phonePasskeys = phone
        bridge.install(in: controller)
        defer { bridge.uninstall(from: controller) }
        let web = try await load(controller: controller)
        let result = try await run(web, """
            const supported = await PublicKeyCredential.isConditionalMediationAvailable();
            const outcome = errorName(navigator.credentials.get({
              publicKey: { challenge: new Uint8Array([1,2,3]) }, mediation: 'conditional'
            }));
            return { supported, result: await Promise.race([
              outcome, new Promise(resolve => setTimeout(() => resolve('pending'), 1000))
            ]) };
            """, arguments: [:])
        XCTAssertEqual(result["supported"] as? Bool, false)
        XCTAssertEqual(result["result"] as? String, "TypeError")
        XCTAssertTrue(phone.seenRequests.isEmpty)

        // A person can also view a session tab without an active handoff.
        let footer = HandoffFooterView(profile: "fixture", initialMessage: "Session tab")
        footer.beginBrowsing()
        bridge.handoffFooter = footer
        bridge.onNotice = { footer.showWebAuthnBlockedNotice($0) }
        phone.isAvailable = false
        _ = try await web.evaluateJavaScript("""
            window.response = navigator.credentials.get({
              publicKey: {challenge:new Uint8Array([1,2,3])}, mediation:'conditional'
            }).then(() => ({}), e => ({error:e.name}));
            true
            """)
        try await waitForPasskey(footer)
        footer.passkeyButton.performClick(nil)
        let unavailable = try await run(web, "return await window.response", arguments: [:])
        XCTAssertEqual(unavailable["error"] as? String, "NotAllowedError")
        XCTAssertEqual(footer.webAuthnNotice, .noSavedPasskey)
        XCTAssertFalse(footer.noticeLabel.isHidden)
        XCTAssertFalse(footer.cancelButton.isHidden)
        XCTAssertEqual(footer.cancelButton.title, "Hide")
        XCTAssertTrue(footer.doneButton.isHidden)
        XCTAssertTrue(phone.seenRequests.isEmpty)
    }

    /// spec[verify view.browser.native-ui-suppressed]
    @MainActor
    func testConditionalGetFromHiddenTabWaitsForBothPhoneChoices() async throws {
        NativeTestApplication.start()
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 480),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let controller = WKUserContentController()
        let bridge = PasskeyBridge(profile: "fixture", store: InMemoryPasskeyStore(), presence: WindowPasskeyPresence(window: window))
        let phone = SigningPhone()
        bridge.phonePasskeys = WindowPhonePasskeys(window: window, enabled: { true }, armDelay: .zero) { request, status in
            try status(.connected)
            return try await phone.perform(request, approved: true, deadline: .now.advanced(by: .seconds(30)))
        }
        bridge.install(in: controller)
        defer { bridge.uninstall(from: controller) }
        let web = try await load(controller: controller)
        let footer = installHandoffContentView(in: window, webView: web, profile: "fixture",
                                                initialMessage: "Sign in, then choose Return to agent.", initialURL: web.url)
        bridge.handoffFooter = footer
        _ = try await web.evaluateJavaScript("""
            window.signIn = navigator.credentials.get({
              publicKey:{challenge:new Uint8Array([7,8,9])}, mediation:'conditional'
            }).then(c => ({id:c.id}), e => ({error:e.name}));
            true
            """)
        try await waitForPasskey(footer)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(window.attachedSheet)
        window.showOffscreen()
        XCTAssertNil(window.attachedSheet)
        footer.passkeyButton.performClick(nil)
        let review = try await attachedSheet(window)
        XCTAssertTrue(labels(in: review).joined().contains("login.example.test"))
        XCTAssertNil(review.defaultButtonCell)
        let confirm = try button("Use phone", in: review)
        for _ in 0..<200 where !confirm.isEnabled { try await Task.sleep(for: .milliseconds(5)) }
        try saveCheckpoint(review, name: "conditional-passkey-review.png")
        XCTAssertTrue(phone.seenRequests.isEmpty)
        guard confirm.isEnabled else { return XCTFail("The review did not enable phone approval.") }
        confirm.performClick(nil)
        let outcome = try await run(web, """
            return await Promise.race([signIn, new Promise(resolve => setTimeout(() => resolve({error:'waiting'}), 3000))]);
            """, arguments: [:])
        XCTAssertEqual(outcome["id"] as? String, Base64URL.encode(phone.credentialID))
        XCTAssertEqual(phone.seenRequests.count, 1)
        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(footer.isHandoffActive)
    }

    /// spec[verify view.browser.profile-isolated+2]
    @MainActor
    func testConditionalPasskeyRequiresSelectionAndApprovalAndStopsAtHandoffEnd() async throws {
        NativeTestApplication.start()
        let controller = WKUserContentController()
        let presence = ApprovingPresence()
        let bridge = PasskeyBridge(profile: "fixture", store: InMemoryPasskeyStore(), presence: presence)
        let footer = HandoffFooterView(profile: "fixture", initialMessage: "Sign in and return.")
        bridge.handoffFooter = footer
        let phone = SigningPhone()
        bridge.phonePasskeys = phone
        bridge.install(in: controller)
        defer { bridge.uninstall(from: controller) }
        let web = try await load(controller: controller)
        let support = try await run(web, """
            const caps = await PublicKeyCredential.getClientCapabilities();
            return { conditional: await PublicKeyCredential.isConditionalMediationAvailable(),
                     get: caps.conditionalGet, create: caps.conditionalCreate };
            """, arguments: [:])
        XCTAssertEqual(support["conditional"] as? Bool, true)
        XCTAssertEqual(support["get"] as? Bool, true)
        XCTAssertEqual(support["create"] as? Bool, false)
        XCTAssertTrue(footer.passkeyButton.isHidden, "A support check must never offer a credential.")
        let invalid = try await run(web, """
            return {error: await errorName(navigator.credentials.get({
              publicKey: {challenge: new Uint8Array()}, mediation: 'conditional'
            }))};
            """, arguments: [:])
        XCTAssertEqual(invalid["error"] as? String, "TypeError")
        XCTAssertTrue(footer.passkeyButton.isHidden)

        func request() async throws {
            _ = try await web.evaluateJavaScript("""
                window.control = new AbortController();
                window.result = navigator.credentials.get({mediation: 'conditional', signal: control.signal,
                  publicKey: {challenge: new Uint8Array([7, 8, 9]), rpId: 'example.test'}
                }).then(c => ({ id: c.id, data: b64(c.response.clientDataJSON) }), e => ({ error: e.name }));
                true
                """)
            try await waitForPasskey(footer)
        }
        func result() async throws -> [String: Any] {
            try await run(web, "return await window.result", arguments: [:])
        }

        try await request()
        XCTAssertTrue(phone.seenRequests.isEmpty)
        let duplicate = try await run(web, """
            return { error: await errorName(navigator.credentials.get({
              publicKey: {challenge: new Uint8Array([6])}, mediation: 'conditional'
            })) };
            """, arguments: [:])
        XCTAssertEqual(duplicate["error"] as? String, "NotAllowedError")
        footer.showLinkEntry()
        XCTAssertTrue(footer.passkeyButton.isHidden)
        footer.hideLinkEntry()
        XCTAssertFalse(footer.passkeyButton.isHidden)
        footer.passkeyButton.performClick(nil)
        let first = try await result()
        XCTAssertEqual(first["id"] as? String, Base64URL.encode(phone.credentialID))
        try assertClientData(decoded(first["data"]), type: "webauthn.get", challenge: Data([7, 8, 9]))
        XCTAssertFalse(phone.alreadyApproved, "The offer opens a review. Only the next sheet can authorize phone use.")
        XCTAssertTrue(footer.passkeyButton.isHidden)
        XCTAssertEqual(phone.seenRequests.count, 1)

        try await request()
        _ = try await web.evaluateJavaScript("control.abort(); true")
        let aborted = try await result()
        XCTAssertEqual(aborted["error"] as? String, "AbortError")
        try await waitForPasskey(footer, hidden: true)

        // A page can replace a request in one event. The cancelled task's cleanup
        // must not discard the offer for its replacement.
        try await request()
        _ = try await web.evaluateJavaScript("""
            control.abort();
            window.result = navigator.credentials.get({mediation:'conditional',
              publicKey:{challenge:new Uint8Array([9])}
            }).then(() => ({error:"unexpected"}), e => ({error:e.name}));
            true
            """)
        _ = try await run(web, "return {ready:await PublicKeyCredential.isConditionalMediationAvailable()}", arguments: [:])
        try await waitForPasskey(footer)
        bridge.pageURLChanged(from: try XCTUnwrap(web.url), to: try XCTUnwrap(URL(string: "https://login.example.test/next")), footer: footer)
        let navigated = try await result()
        XCTAssertEqual(navigated["error"] as? String, "AbortError")
        XCTAssertTrue(footer.passkeyButton.isHidden)
        try await request()
        bridge.suspendedForPhone = true
        let sharing = try await result()
        XCTAssertEqual(sharing["error"] as? String, "AbortError")
        XCTAssertTrue(footer.passkeyButton.isHidden)
        var interruptions = 0
        bridge.onSuspendedRequest = { interruptions += 1 }
        let background = try await run(web, """
            const supported = await PublicKeyCredential.isConditionalMediationAvailable();
            const error = await errorName(navigator.credentials.get({
              publicKey: {challenge: new Uint8Array([5])}, mediation: 'conditional'
            }));
            return {supported, error};
            """, arguments: [:])
        XCTAssertEqual(background["supported"] as? Bool, false)
        XCTAssertEqual(background["error"] as? String, "NotAllowedError")
        XCTAssertEqual(interruptions, 0, "An automatic offer cannot interrupt phone sharing.")
        let explicit = try await run(web, """
            return {error: await errorName(navigator.credentials.get({
              publicKey: {challenge: new Uint8Array([5])}
            }))};
            """, arguments: [:])
        XCTAssertEqual(explicit["error"] as? String, "NotAllowedError")
        XCTAssertEqual(interruptions, 1)
        bridge.suspendedForPhone = false

        try await request()
        phone.onPerform = { footer.finishHandoff(status: "done") }
        footer.passkeyButton.performClick(nil)
        let late = try await result()
        XCTAssertEqual(late["error"] as? String, "AbortError")
        XCTAssertNil(late["id"])
        phone.onPerform = nil
        let stopped = try await run(web, """
            const caps = await PublicKeyCredential.getClientCapabilities();
            const outcome = errorName(navigator.credentials.get({
              publicKey: {challenge: new Uint8Array([1])}, mediation: 'conditional'
            }));
            return { supported: caps.conditionalGet, result: await Promise.race([
              outcome, new Promise(resolve => setTimeout(() => resolve('pending'), 1000))
            ]) };
            """, arguments: [:])
        XCTAssertEqual(stopped["supported"] as? Bool, false)
        XCTAssertEqual(stopped["result"] as? String, "TypeError")
        footer.beginHandoff(message: "Sign in again.")
        XCTAssertTrue(footer.passkeyButton.isHidden)

        // Saving one passkey for this exact origin must not turn a conditional
        // request into a silent sign-in, even in a profile that permits ordinary reuse.
        let saved = try await run(web, """
            const c = await navigator.credentials.create({publicKey:{
              rp: { id: 'example.test', name: 'Example' },
              user: { id: new Uint8Array([1]), name: 'test', displayName: 'Test' },
              challenge: new Uint8Array([1]), pubKeyCredParams: [{type:'public-key',alg:-7}]
            }});
            return { id: c.id };
            """, arguments: [:])
        try await request()
        XCTAssertEqual(presence.signIns.count, 0)
        footer.passkeyButton.performClick(nil)
        let local = try await result()
        XCTAssertEqual(local["id"] as? String, try XCTUnwrap(saved["id"] as? String))
        XCTAssertEqual(presence.signIns.count, 1)
        try await request()
        footer.finishHandoff(status: "done")
        let returned = try await result()
        XCTAssertEqual(returned["error"] as? String, "AbortError")
        XCTAssertTrue(footer.passkeyButton.isHidden)
        XCTAssertEqual(presence.signIns.count, 1)
        XCTAssertEqual(phone.seenRequests.count, 2)
    }

    @MainActor
    private func waitForPasskey(_ footer: HandoffFooterView, hidden: Bool = false) async throws {
        for _ in 0..<200 where footer.passkeyButton.isHidden != hidden { try await Task.sleep(for: .milliseconds(5)) }
        guard footer.passkeyButton.isHidden == hidden else {
            XCTFail("The pending request must control the passkey button.")
            throw PasskeyError.abort
        }
    }

    /// The consent copy names the site, the profile, and the user, cleaned of control characters.
    @MainActor
    func testConsentAndSignInCopyNameSiteProfileUserAndOrigins() {
        let request = PasskeyCreationRequest(rpID: "example.com", userName: "ada@example.com\u{202E}\n", userDisplayName: "Ada",
                                             profile: "claude:work", hasExisting: true)
        let text = WindowPasskeyPresence.consentText(request)
        XCTAssertEqual(text.title, "Save a passkey for example.com?")
        XCTAssertEqual(text.detail, "Agents using profile claude:work can then sign in to example.com as ada@example.com. "
                       + "The passkey stays on this Mac. This profile already has a passkey for this user; it stays until you delete it.")
        let related = PasskeyCreationRequest(rpID: "sign-in.test", origin: "https://login.example.com",
                                              userName: "Ada", userDisplayName: "", profile: "work")
        for choosingLocation in [true, false] {
            let sheet = WindowPasskeyPresence.consentText(related, choosingLocation: choosingLocation)
            XCTAssertTrue(sheet.detail.contains("https://login.example.com"))
            XCTAssertTrue(sheet.detail.contains("sign-in.test"))
        }
        let long = PasskeyCreationRequest(rpID: String(repeating: "a", count: 90) + ".example.com", userName: "", userDisplayName: "",
                                          profile: "p")
        XCTAssertEqual(WindowPasskeyPresence.consentText(long).title, "Save a passkey?")
        XCTAssertTrue(WindowPasskeyPresence.consentText(long).detail.contains("as this user."))
        let excluded = PasskeyCreationRequest(rpID: "example.com", userName: "ada", userDisplayName: "", profile: "p", alreadyRegistered: true)
        XCTAssertTrue(WindowPasskeyPresence.consentText(excluded).detail.hasSuffix("tells it so and saves nothing."))

        let record = PasskeyRecord(credentialID: Data([1]), rpID: "example.com", origin: "https://login.example.com",
                                   userName: "ada@example.com", userDisplayName: "Ada", createdAt: Date(), profile: "p", keyStorage: "memory")
        let signIn = WindowPasskeyPresence.signInText(PasskeySignInRequest(origin: "https://uploads.example.com", record: record))
        XCTAssertEqual(signIn.title, "Sign in with a passkey?")
        XCTAssertEqual(signIn.detail, "https://uploads.example.com wants to sign in to example.com as ada@example.com "
                       + "with a passkey saved by https://login.example.com.")
        let legacy = PasskeyRecord(credentialID: Data([1]), rpID: "example.com", origin: nil, userName: "ada", userDisplayName: "",
                                   createdAt: Date(), profile: "p", keyStorage: "memory")
        XCTAssertTrue(WindowPasskeyPresence.signInText(PasskeySignInRequest(origin: "https://example.com", record: legacy))
            .detail.hasSuffix("saved before Vapor Browser recorded which page saved it."))
    }

    /// The chooser on an offscreen tab window: one button per passkey, newest first, and the
    /// answer is the index in the caller's list. A hidden window has nobody to ask. The
    /// buttons work only once the sheet has been on screen for the arm delay.
    @MainActor
    func testChooserOffersEachPasskeyAndReturnsTheCallersIndex() async throws {
        NativeTestApplication.start()
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 720, height: 480),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let presence = WindowPasskeyPresence(window: window)
        presence.armDelay = .milliseconds(200)
        let hidden = await presence.personCanRespond()
        XCTAssertFalse(hidden, "A hidden tab has nobody to ask.")
        window.showOffscreen()
        let visible = await presence.personCanRespond()
        XCTAssertTrue(visible)

        let older = PasskeyRecord(credentialID: Data([1]), rpID: "example.com", origin: "https://example.com", userName: "ada@example.com",
                                  userDisplayName: "Ada", createdAt: Date(timeIntervalSince1970: 1), profile: "p", keyStorage: "memory")
        let newer = PasskeyRecord(credentialID: Data([2]), rpID: "example.com", origin: "https://login.example.com", userName: "grace@example.com",
                                  userDisplayName: "Grace", createdAt: Date(timeIntervalSince1970: 2), profile: "p", keyStorage: "memory")
        let choose = Task { await presence.chooseCredential([older, newer], origin: "https://example.com") }
        let chooser = try await attachedSheet(window)
        let buttons = descendants(chooser.contentView ?? NSView()).compactMap { ($0 as? NSButton)?.title }
        XCTAssertEqual(buttons, ["grace@example.com", "ada@example.com", "Cancel"])
        XCTAssertTrue(labels(in: chooser).contains(
            "https://example.com wants to sign in to example.com. Another page saved some of these passkeys. Sign in as:"))
        // Not armed yet: a click that was aimed at the page does nothing.
        XCTAssertFalse(try button("ada@example.com", in: chooser).isEnabled)
        try button("ada@example.com", in: chooser).performClick(nil)
        XCTAssertNotNil(window.attachedSheet)
        for _ in 0..<100 where !(try button("ada@example.com", in: chooser).isEnabled) { try await Task.sleep(for: .milliseconds(10)) }
        let first = try button("grace@example.com", in: chooser)
        let second = try button("ada@example.com", in: chooser)
        XCTAssertEqual(first.layer?.backgroundColor, second.layer?.backgroundColor)
        XCTAssertEqual(first.layer?.backgroundColor, try button("Cancel", in: chooser).layer?.backgroundColor)
        XCTAssertEqual(first.frame.width, second.frame.width, accuracy: 0.5)
        XCTAssertEqual(first.keyEquivalent, "")
        XCTAssertEqual(second.keyEquivalent, "")
        XCTAssertNil(chooser.defaultButtonCell)
        try saveCheckpoint(chooser, name: "passkey-chooser.png")
        try button("ada@example.com", in: chooser).performClick(nil)
        let chosen = await choose.value
        XCTAssertEqual(chosen, 0, "The index refers to the caller's list, not the newest-first buttons.")
    }

    /// A consent sheet closes when the page goes away (navigation and a hidden window both end
    /// the bridge's ceremonies) and nothing is saved; after the person cancels, the tab's next
    /// save is refused without a sheet.
    @MainActor
    func testOpenSheetClosesWhenThePageGoesAwayAndCancelPausesSaves() async throws {
        NativeTestApplication.start()
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 720, height: 480),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let controller = WKUserContentController()
        let store = InMemoryPasskeyStore()
        let presence = WindowPasskeyPresence(window: window)
        presence.armDelay = .milliseconds(100)
        let bridge = PasskeyBridge(profile: "fixture", store: store, presence: presence)
        bridge.install(in: controller)
        defer { bridge.uninstall(from: controller) }
        let webView = try await load(controller: controller)
        window.contentView = webView
        window.showOffscreen()

        let first = Task { await Self.createErrorName(webView) }
        _ = try await attachedSheet(window)
        bridge.cancelAll()
        let aborted = await first.value
        XCTAssertEqual(aborted, "AbortError")
        XCTAssertNil(window.attachedSheet)

        let second = Task { await Self.createErrorName(webView) }
        let sheet = try await attachedSheet(window)
        try button("Cancel", in: sheet).performClick(nil)
        let cancelled = await second.value
        XCTAssertEqual(cancelled, "NotAllowedError")

        let third = await Self.createErrorName(webView)
        XCTAssertEqual(third, "NotAllowedError", "Refused for a while after a cancel, without a sheet.")
        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(try store.records(profile: "fixture", rpID: nil).isEmpty)
    }

    @MainActor
    func testPhonePasskeyRoundTrip() async throws {
        NativeTestApplication.start()
        let controller = WKUserContentController()
        let store = InMemoryPasskeyStore()
        let bridge = PasskeyBridge(profile: "fixture", store: store, presence: ApprovingPresence())
        @MainActor final class Phone: PhonePasskeySession {
            var isAvailable = false
            let answer: (PhonePasskeyRequest) throws -> PhonePasskeyReply

            init(answer: @escaping (PhonePasskeyRequest) throws -> PhonePasskeyReply) { self.answer = answer }

            func perform(_ request: PhonePasskeyRequest, approved: Bool, deadline: ContinuousClock.Instant) async throws -> PhonePasskeyReply {
                try answer(request)
            }
        }
        let key = P256.Signing.PrivateKey()
        let credentialID = Data([6, 7, 8])
        let userHandle = Data([9, 10, 11])
        let phone = Phone { request in
            let flags = WebAuthnEncoding.Flag.userPresent | WebAuthnEncoding.Flag.userVerified
            if request.operation == .create {
                var authData = WebAuthnEncoding.authenticatorData(
                    rpID: request.rpID, flags: flags, signCount: 0, attestedCredential: (credentialID, key.publicKey)
                )
                authData[37] = 0xff
                return .registration(authenticatorData: Base64URL.encode(authData),
                                     publicKey: Base64URL.encode(key.publicKey.x963Representation))
            }
            let authData = WebAuthnEncoding.authenticatorData(rpID: request.rpID, flags: flags, signCount: 0)
            let hash = try XCTUnwrap(Base64URL.decode(request.clientDataHash))
            let signature = try key.signature(for: authData + hash)
            return .assertion(id: Base64URL.encode(credentialID), authenticatorData: Base64URL.encode(authData),
                              signature: Base64URL.encode(signature.derRepresentation), userHandle: Base64URL.encode(userHandle))
        }
        bridge.phonePasskeys = phone
        bridge.install(in: controller)
        defer { bridge.uninstall(from: controller) }
        let webView = try await load(controller: controller)

        let isAvailable = """
            return { available: (await self.webkit.messageHandlers.vaporPasskey.postMessage({
                op: 'hybrid-capability', id: 'hybrid-capability'
            })).available };
            """
        let before = try await run(webView, isAvailable, arguments: [:])
        XCTAssertEqual(before["available"] as? Bool, false)
        phone.isAvailable = true
        let after = try await run(webView, isAvailable, arguments: [:])
        XCTAssertEqual(after["available"] as? Bool, true)

        let created = try await run(webView, """
            const cred = await navigator.credentials.create({ publicKey: {
              rp: { id: 'example.test', name: 'Example' },
              user: { id: new Uint8Array([9, 10, 11]), name: 'ada@example.test', displayName: 'Ada' },
              challenge: new Uint8Array([1, 2, 3]),
              pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
              authenticatorSelection: { authenticatorAttachment: 'cross-platform', userVerification: 'required' }
            } });
            return { id: cred.id, attachment: cred.authenticatorAttachment,
              transports: cred.response.getTransports(), authData: b64(cred.response.getAuthenticatorData()),
              publicKey: b64(cred.response.getPublicKey()), clientData: b64(cred.response.clientDataJSON) };
            """, arguments: [:])
        XCTAssertEqual(created["attachment"] as? String, "cross-platform")
        XCTAssertEqual(created["transports"] as? [String], ["hybrid"])
        XCTAssertEqual(created["id"] as? String, Base64URL.encode(credentialID))
        XCTAssertEqual(try decoded(created["authData"])[37..<53], WebAuthnEncoding.aaguid)
        try assertClientData(decoded(created["clientData"]), type: "webauthn.create", challenge: Data([1, 2, 3]))
        XCTAssertTrue(try store.records(profile: "fixture", rpID: nil).isEmpty)

        let assertion = try await run(webView, """
            const cred = await navigator.credentials.get({ publicKey: {
              rpId: 'example.test', challenge: new Uint8Array([4, 5, 6]), userVerification: 'required'
            } });
            return { attachment: cred.toJSON().authenticatorAttachment, id: cred.id,
              authData: b64(cred.response.authenticatorData), clientData: b64(cred.response.clientDataJSON),
              signature: b64(cred.response.signature), userHandle: b64(cred.response.userHandle) };
            """, arguments: [:])
        XCTAssertEqual(assertion["attachment"] as? String, "cross-platform")
        XCTAssertEqual(assertion["id"] as? String, Base64URL.encode(credentialID))
        XCTAssertEqual(try decoded(assertion["userHandle"]), userHandle)
        let clientData = try decoded(assertion["clientData"])
        try assertClientData(clientData, type: "webauthn.get", challenge: Data([4, 5, 6]))
        let publicKey = try P256.Signing.PublicKey(derRepresentation: decoded(created["publicKey"]))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: decoded(assertion["signature"]))
        XCTAssertTrue(try publicKey.isValidSignature(signature, for: decoded(assertion["authData"]) + Data(SHA256.hash(data: clientData))))
    }

    @MainActor
    func testCancellingPhonePasskeyClosesSheetAndCancelsWorker() async throws {
        NativeTestApplication.start()
        try await cancelPhoneRequest(.taskCancelled)
        try await cancelPhoneRequest(.cancelButton)
    }

    private enum Dismissal { case taskCancelled, cancelButton }

    @MainActor
    private func cancelPhoneRequest(_ dismissal: Dismissal) async throws {
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 720, height: 480),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let (workerEvents, events) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingOldest(2))
        let (connection, connect) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let phone = WindowPhonePasskeys(window: window, enabled: { true }) { _, status in
            try status(.qr("FIDO:/12345678901234567890123456"))
            events.yield("started")
            defer {
                events.yield(Task.isCancelled ? "cancelled" : "finished")
                events.finish()
            }
            var signal = connection.makeAsyncIterator()
            if await signal.next() == true {
                try status(.connected)
                try status(.awaitingApproval)
                events.yield("connected")
            }
            try await Task.sleep(for: .seconds(30))
            throw PasskeyError.abort
        }
        let request = try PhonePasskeyRequest(
            .init(challenge: "AQ"), origin: .init(scheme: "https", host: "example.test", port: nil)
        )
        window.showOffscreen()
        // The two offscreen PNG captures can outlast a short deadline under load.
        // Observe explicit cancellation, with the deadline only bounding a stalled fixture.
        let ceremony = Task { try await phone.perform(request, approved: true, deadline: .now.advanced(by: .seconds(30))) }
        defer { ceremony.cancel() }
        let sheet = try await attachedSheet(window)
        var worker = workerEvents.makeAsyncIterator()
        let started = await worker.next()
        XCTAssertEqual(started, "started")
        let content = try XCTUnwrap(sheet.contentView)
        let views = descendants(content)
        let scanStatus = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first {
            $0.stringValue == "Scan with your phone’s camera."
        })
        let image = try XCTUnwrap(views.compactMap { $0 as? NSImageView }.first { $0.image != nil })
        // The worker reports the QR code before AppKit has necessarily
        // laid out the sheet. Flush the window's constraints before measuring.
        func checkCenters(_ controls: [NSView], line: UInt = #line) {
            sheet.updateConstraintsIfNeeded()
            sheet.layoutIfNeeded()
            content.layoutSubtreeIfNeeded()
            for control in controls {
                let name = String(describing: type(of: control))
                XCTAssertTrue(control.window === sheet, name, line: line)
                XCTAssertFalse(control.isHiddenOrHasHiddenAncestor, name, line: line)
                XCTAssertGreaterThan(control.bounds.width, 0, name, line: line)
                let frame = control.convert(control.bounds, to: content)
                XCTAssertEqual(frame.midX, content.bounds.midX, accuracy: 0.5, "\(name) at \(frame)", line: line)
            }
        }
        let cancel = try button("Cancel", in: sheet)
        checkCenters([scanStatus, image, cancel])

        if dismissal == .cancelButton { try saveCheckpoint(sheet, name: "phone-passkey-ready.png") }
        connect.yield(true)
        connect.finish()
        let connected = await worker.next()
        XCTAssertEqual(connected, "connected")
        XCTAssertEqual(scanStatus.stringValue, "Continue on your phone.")
        XCTAssertTrue(image.isHidden)
        checkCenters([scanStatus, cancel])
        if dismissal == .cancelButton { try saveCheckpoint(sheet, name: "phone-passkey-connected.png") }
        let expected: PasskeyError
        switch dismissal {
        case .taskCancelled:
            ceremony.cancel()
            expected = .abort
        case .cancelButton:
            XCTAssertTrue(cancel.isEnabled)
            cancel.performClick(nil)
            expected = .notAllowed("The phone passkey request was cancelled.")
        }
        do {
            _ = try await ceremony.value
            XCTFail("A cancelled ceremony returned a credential.")
        } catch let error as PasskeyError {
            XCTAssertEqual(error, expected)
        }
        XCTAssertNil(window.attachedSheet)
        let finished = await worker.next()
        XCTAssertEqual(finished, "cancelled")
    }

    @MainActor
    func testRelatedOriginFetchRequiresJSONAndBoundsTheResponse() async throws {
        for invalid in [nil, "", ";application/json", "text/plain; x=application/json", "application/json-patch+json"] {
            XCTAssertFalse(PasskeyBridge.isJSONMimeEssence(invalid))
        }
        XCTAssertTrue(PasskeyBridge.isJSONMimeEssence("Application/JSON ; charset=utf-8"))
        for host in ["valid.test", "wrong.test", "failed.test", "redirect.test", "oversized.test"] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [RelatedOriginProtocol.self]
            let data = await PasskeyBridge.fetchRelatedOriginsDocument(rpID: host, configuration: configuration)
            XCTAssertEqual(data?.count, host == "valid.test" ? 65_536 : nil, host)
            XCTAssertNil(configuration.httpCookieStorage)
            XCTAssertNil(configuration.urlCredentialStorage)
            XCTAssertNil(configuration.urlCache)
        }
    }

    @MainActor
    func testRelatedOriginCacheSurvivesCancellationAndRejectsUnrelatedPages() async throws {
        let bridge = PasskeyBridge(profile: "sample", store: InMemoryPasskeyStore(), presence: ApprovingPresence())
        let origin = PasskeyOrigin(scheme: "https", host: "login.example.test", port: nil)
        let document = Data(#"{"origins":["https://login.example.test"]}"#.utf8)
        let rpID = "sign-in.test"
        bridge.relatedOriginsFetcher = { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return document
        }
        let cancelled = Task { try await bridge.validateRelatedOriginIfNeeded(requestedRPID: rpID, origin: origin) }
        do {
            _ = try await cancelled.value
            XCTFail("A cancelled fetch cannot approve a request.")
        } catch is CancellationError {}
        bridge.relatedOriginsFetcher = { _ in nil }
        let failure = try await bridge.validateRelatedOriginIfNeeded(requestedRPID: rpID, origin: origin)
        XCTAssertNil(failure)
        bridge.relatedOriginsFetcher = { _ in document }
        let retry = try await bridge.validateRelatedOriginIfNeeded(requestedRPID: rpID, origin: origin)
        XCTAssertNotNil(retry)
        bridge.relatedOriginsFetcher = { _ in nil }
        let cached = try await bridge.validateRelatedOriginIfNeeded(requestedRPID: rpID, origin: origin)
        XCTAssertNotNil(cached)
        let other = PasskeyOrigin(scheme: "https", host: "login.example.test", port: 9443)
        let unrelated = try await bridge.validateRelatedOriginIfNeeded(requestedRPID: rpID, origin: other)
        XCTAssertNil(unrelated)
        bridge.presence = WindowPasskeyPresence(window: nil)
        do {
            _ = try await bridge.validateRelatedOriginIfNeeded(requestedRPID: rpID, origin: origin)
            XCTFail("A hidden tab cannot use a related origin.")
        } catch let error as PasskeyError { XCTAssertEqual(error.notice, .needsPerson) }
    }

    @MainActor
    func testPhonePasskeyPreferenceRetainsAnExplicitOptOut() throws {
        NativeTestApplication.start()
        let suiteName = "town.vapor.browser.passkey.test.\(UUID().uuidString)"
        let isolatedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }
        XCTAssertTrue(PhonePasskeyPreference.isEnabled(in: isolatedDefaults), "Phone QR passkeys default to enabled when unset.")
        isolatedDefaults.set(false, forKey: PhonePasskeyPreference.key)
        XCTAssertFalse(PhonePasskeyPreference.isEnabled(in: isolatedDefaults), "Explicit opt-out persists.")
        isolatedDefaults.set("false", forKey: PhonePasskeyPreference.key)
        XCTAssertFalse(PhonePasskeyPreference.isEnabled(in: isolatedDefaults))
    }

    @MainActor
    func testEmbeddedApprovalNamesBothSitesBeforeOfferingAPhoneCodeOrLocalSignIn() async throws {
        NativeTestApplication.start()
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 560),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.showOffscreen()
        let top = PasskeyOrigin(scheme: "https", host: "shop.example.org", port: 8443)
        let child = PasskeyOrigin(scheme: "https", host: "login.example.com", port: nil)
        let request = try PhonePasskeyRequest(.init(challenge: "AQ", rpId: "example.com"), origin: child, topOrigin: top)
        func checkSites(_ sheet: NSWindow, line: UInt = #line) {
            let text = labels(in: sheet).joined(separator: " ")
            XCTAssertTrue(text.contains(top.serialized), text, line: line)
            XCTAssertTrue(text.contains(child.serialized), text, line: line)
            XCTAssertTrue(text.contains("to example.com"), text, line: line)
            XCTAssertTrue(text.contains("Both sites"), text, line: line)
            XCTAssertNil(sheet.defaultButtonCell, line: line)
        }
        var exchanges = 0
        let phone = WindowPhonePasskeys(window: window, enabled: { true }, armDelay: .zero) { _, status in
            exchanges += 1
            try status(.qr("FIDO:/12345678901234567890123456"))
            try await Task.sleep(for: .seconds(30))
            throw PasskeyError.abort
        }
        // Even an approval passed in by a caller must not skip the sheet inside a frame.
        let ceremony = Task { try await phone.perform(request, approved: true, deadline: .now.advanced(by: .seconds(30))) }
        defer { ceremony.cancel() }
        let prompt = try await attachedSheet(window)
        checkSites(prompt)
        XCTAssertEqual(exchanges, 0)
        let usePhone = try button("Use phone", in: prompt)
        for _ in 0..<200 where !usePhone.isEnabled { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(usePhone.isEnabled)
        try saveCheckpoint(prompt, name: "embedded-passkey-approval.png")
        usePhone.performClick(nil)
        for _ in 0..<200 where exchanges == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(exchanges, 1)
        let code = try await attachedSheet(window)
        XCTAssertFalse(code === prompt)
        checkSites(code)
        try saveCheckpoint(code, name: "embedded-passkey-phone.png")
        XCTAssertTrue(descendants(try XCTUnwrap(code.contentView)).contains { ($0 as? NSImageView)?.image != nil })
        ceremony.cancel()
        _ = await ceremony.result
        XCTAssertNil(window.attachedSheet)

        window.setContentSize(NSSize(width: 900, height: 560))
        let presence = WindowPasskeyPresence(window: window)
        presence.armDelay = .zero
        let record = PasskeyRecord(credentialID: Data([4]), rpID: "example.com", origin: child.serialized, userName: "test",
                                   userDisplayName: "User", createdAt: Date(), profile: "p", keyStorage: "memory")
        let local = Task { await presence.chooseEmbeddedCredential([record], origin: child.serialized, topOrigin: top.serialized) }
        defer { local.cancel() }
        let confirm = try await attachedSheet(window)
        checkSites(confirm)
        let approve = try button("Sign in", in: confirm)
        for _ in 0..<200 where !approve.isEnabled { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(approve.isEnabled)
        try saveCheckpoint(confirm, name: "embedded-passkey-local.png")
        try button("Cancel", in: confirm).performClick(nil)
        let answer = await local.value
        XCTAssertNil(answer)
    }

    @MainActor
    func testFrameHeadersCanOnlyRestrictDelegation() throws {
        let top = PasskeyOrigin(scheme: "https", host: "shop.example", port: nil)
        let idp = PasskeyOrigin(scheme: "https", host: "login.example", port: 8443)
        let url = try XCTUnwrap(URL(string: top.serialized))
        let feature = "publickey-credentials-get"
        for (header, cross, same) in [
            ("camera=()", true, true), ("\(feature)=*", true, true),
            ("\(feature)=()", false, false), ("\(feature)=(self)", false, true),
            ("camera=(), \(feature)=(self \"https://login.example:8443\")", true, true),
            ("\(feature)=(self \"https://login.example\")", false, true),
            ("\(feature)=(\"https://login.example:8443\")", false, false),
            ("\(feature)=*, \(feature)=()", false, false), ("\(feature)=(self", false, false)
        ] {
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Permissions-Policy": header]
            ))
            let rule = PasskeyFrames.Policy(response: response)
            XCTAssertEqual(rule.permits(idp, from: top), cross, header)
            XCTAssertEqual(rule.permits(top, from: top), same, header)
        }
        let legacy = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Feature-Policy": feature + " 'none'"]
        ))
        XCTAssertFalse(PasskeyFrames.Policy(response: legacy).permits(idp, from: top))
    }

    // spec[verify view.browser.delegated-sign-in]
    @MainActor
    func testDelegatedSignInUsesOnlyTheAuthorizedFrameAndBindsBothOrigins() async throws {
        NativeTestApplication.start()
        let signIn = """
            <!doctype html><script>
            addEventListener('message', async e => {
              if (e.source !== top || !['sign-in', 'conditional', 'probe'].includes(e.data)) return;
              const port = e.ports[0];
              const result = {};
              try {
                const caps = await PublicKeyCredential.getClientCapabilities();
                result.phone = caps.hybridTransport;
                result.conditional = caps.conditionalGet;
                result.platform = await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable();
                if (e.data === 'probe') { port.postMessage(result); return; }
                if (result.platform) {
                  result.silent = (await navigator.credentials.get({
                    mediation: 'silent', publicKey: { rpId: 'localhost', challenge: new Uint8Array([1]) }
                  })) === null;
                }
                const key = await navigator.credentials.get({ mediation: e.data === 'conditional' ? 'conditional' : 'optional', publicKey: {
                  rpId: 'localhost', challenge: new Uint8Array([7, 8, 9])
                }});
                result.data = new TextDecoder().decode(key.response.clientDataJSON);
                const b64 = x => btoa(String.fromCharCode(...new Uint8Array(x)));
                result.signature = b64(key.response.signature);
                result.auth = b64(key.response.authenticatorData);
              } catch (error) { result.error = error.name; }
              port.postMessage(result);
            });
            </script>
            """
        let child = try await SignInSite.start(signIn)
        defer { child.listener.cancel() }
        let restricted = try await SignInSite.start(signIn, policy: "publickey-credentials-get=()")
        defer { restricted.listener.cancel() }
        let page = try await SignInSite.start("""
            <!doctype html><script>
            window.seen = 0;
            addEventListener('message', () => ++window.seen, true);
            window.ask = (id, mode) => new Promise(resolve => {
              const c = new MessageChannel();
              const timer = setTimeout(() => resolve({ error: 'FixtureTimeout' }), 5000);
              c.port1.onmessage = e => { clearTimeout(timer); resolve(e.data); };
              const frame = document.getElementById(id).contentWindow;
              const target = id === 'nested' ? frame[0] : frame;
              const site = id === 'restricted' ? '\(restricted.origin)' : '\(child.origin)';
              target.postMessage(typeof mode === 'string' ? mode : 'sign-in', site, [c.port2]);
            });
            </script>
            <iframe id="yes" allow="publickey-credentials-get" src="\(child.origin)/signin"></iframe>
            <iframe id="no" src="\(child.origin)/signin"></iframe>
            <iframe id="restricted" allow="publickey-credentials-get" src="\(restricted.origin)/signin"></iframe>
            <iframe id="nested" allow="publickey-credentials-get"
              srcdoc="<iframe allow='publickey-credentials-get' src='\(child.origin)/signin'></iframe>"></iframe>
            <iframe id="denied" allow="publickey-credentials-get 'none'" src="\(child.origin)/signin"></iframe>
            <iframe id="create" allow="publickey-credentials-create" src="\(child.origin)/signin"></iframe>
            """)
        defer { page.listener.cancel() }

        let phone = SigningPhone()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let bridge = PasskeyBridge(profile: "fixture", store: InMemoryPasskeyStore(), presence: ApprovingPresence())
        bridge.phonePasskeys = phone
        bridge.install(in: config.userContentController)
        defer { bridge.uninstall(from: config.userContentController) }
        var notices: [PasskeyNotice] = []
        let waiter = LoadWaiter()
        waiter.frames = bridge.frames
        let footer = HandoffFooterView(profile: "fixture", initialMessage: "Confirm the sites.")
        footer.onPhone = {}
        bridge.onNotice = { notice in
            notices.append(notice)
            footer.showWebAuthnBlockedNotice(notice)
        }
        bridge.handoffFooter = footer
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 320), configuration: config)
        web.navigationDelegate = waiter
        web.load(URLRequest(url: try XCTUnwrap(URL(string: page.origin + "/"))))
        try await waiter.wait()
        // Capability checks are passive. A sibling on the same site cannot speak for the sign-in frame.
        let probes = try await run(web, """
            const first = await ask('yes', 'probe');
            const sibling = await ask('no', 'probe');
            const again = await ask('yes', 'probe');
            const frame = document.createElement('iframe');
            frame.id = 'dynamic';
            document.body.appendChild(frame);
            frame.allow = 'publickey-credentials-get';
            await new Promise(resolve => { frame.onload = resolve; frame.src = '\(child.origin)/sign-in'; });
            const dynamic = await ask('dynamic', 'probe');
            frame.allow = frame.allow;
            const identical = await ask('dynamic', 'probe');
            return { results: [first, sibling, again, dynamic, identical].map(p => p.platform) };
            """, arguments: [:])
        XCTAssertEqual(probes["results"] as? [Bool], [true, false, true, true, true])
        XCTAssertEqual(notices, [], "A sibling probe must never block a working sign-in.")
        XCTAssertTrue(phone.seenRequests.isEmpty)

        let result = try await run(web, """
            const blocked = await Promise.all(['no', 'restricted', 'nested', 'denied', 'create'].map(ask));
            const yes = await ask('yes');
            return { blocked, yes, seen: window.seen };
            """, arguments: [:])
        let blocked = try XCTUnwrap(result["blocked"] as? [[String: Any]])
        XCTAssertEqual(blocked.count, 5)
        XCTAssertEqual(notices, Array(repeating: .frame, count: 5))
        for no in blocked {
            XCTAssertEqual(no["error"] as? String, "NotAllowedError")
            XCTAssertEqual(no["phone"] as? Bool, false)
            XCTAssertEqual(no["conditional"] as? Bool, false)
            XCTAssertEqual(no["platform"] as? Bool, false)
        }
        let yes = try XCTUnwrap(result["yes"] as? [String: Any])
        XCTAssertEqual(yes["phone"] as? Bool, true)
        XCTAssertEqual(yes["conditional"] as? Bool, true)
        XCTAssertEqual(yes["platform"] as? Bool, true)
        XCTAssertEqual(yes["silent"] as? Bool, true)
        XCTAssertNil(yes["error"])
        let expected = #"{"type":"webauthn.get","challenge":"BwgJ","origin":"\#(child.origin)","crossOrigin":true,"topOrigin":"\#(page.origin)"}"#
        XCTAssertEqual(yes["data"] as? String, expected)
        XCTAssertEqual(phone.seenRequests.first?.clientDataHash, Base64URL.encode(Data(SHA256.hash(data: Data(expected.utf8)))))
        XCTAssertEqual(phone.seenRequests.count, 1)
        XCTAssertFalse(phone.alreadyApproved)
        XCTAssertEqual(result["seen"] as? Int, 0)
        XCTAssertEqual(phone.seenRequests.first?.frame?.topOrigin, page.origin)
        XCTAssertEqual(phone.seenRequests.first?.frame?.origin, child.origin)
        let sig = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(yes["signature"] as? String)))
        let auth = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(yes["auth"] as? String)))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: sig)
        XCTAssertTrue(phone.key.publicKey.isValidSignature(signature, for: auth + Data(SHA256.hash(data: Data(expected.utf8)))))

        // A sibling cannot borrow a grant from another element, even by changing its policy later.
        let changed = try await run(web, """
            document.getElementById('no').allow = 'publickey-credentials-get';
            return await ask('no');
            """, arguments: [:])
        XCTAssertEqual(changed["error"] as? String, "NotAllowedError")
        XCTAssertEqual(phone.seenRequests.count, 1)

        // Only a permitted frame may offer a passkey. Selecting it requires a
        // fresh grant, and phone approval must still name the exact two origins.
        let denied = try await run(web, "return await ask('denied', 'conditional')", arguments: [:])
        XCTAssertEqual(denied["error"] as? String, "NotAllowedError")
        XCTAssertTrue(footer.passkeyButton.isHidden)
        XCTAssertFalse(footer.noticeLabel.isHidden)
        XCTAssertFalse(footer.openExternalButton.isHidden)
        _ = try await web.evaluateJavaScript("window.response = ask('yes','conditional'); true")
        try await waitForPasskey(footer)
        XCTAssertTrue(footer.noticeLabel.isHidden, "A previous rejection must not contradict the offer.")
        XCTAssertTrue(footer.openExternalButton.isHidden)
        XCTAssertFalse(footer.phoneButton.isHidden)
        let sibling = try await run(web, "return await ask('denied', 'conditional')", arguments: [:])
        XCTAssertEqual(sibling["error"] as? String, "NotAllowedError")
        XCTAssertTrue(footer.noticeLabel.isHidden, "A sibling cannot displace an authorized offer.")
        XCTAssertFalse(footer.passkeyButton.isHidden)
        XCTAssertEqual(phone.seenRequests.count, 1)
        footer.passkeyButton.performClick(nil)
        let conditional = try await run(web, "return await window.response", arguments: [:])
        XCTAssertEqual(conditional["data"] as? String, expected)
        XCTAssertFalse(footer.isWebAuthnBlocked)
        XCTAssertTrue(footer.noticeLabel.isHidden)
        XCTAssertTrue(footer.openExternalButton.isHidden)
        _ = try await run(web, "return await ask('denied', 'probe')", arguments: [:])
        XCTAssertTrue(footer.noticeLabel.isHidden)
        _ = try await run(web, "return await ask('denied', 'conditional')", arguments: [:])
        XCTAssertFalse(footer.noticeLabel.isHidden, "A later refusal must be explained.")
        XCTAssertFalse(phone.alreadyApproved)
        XCTAssertEqual(phone.seenRequests.count, 2)
        _ = try await web.evaluateJavaScript("window.response = ask('dynamic','conditional'); true")
        try await waitForPasskey(footer)
        _ = try await web.evaluateJavaScript("document.getElementById('dynamic').removeAttribute('allow'); true")
        footer.passkeyButton.performClick(nil)
        let expired = try await run(web, "return await window.response", arguments: [:])
        XCTAssertEqual(expired["error"] as? String, "AbortError")
        XCTAssertEqual(phone.seenRequests.count, 2)

        // Revoke the grant while the phone is answering. No signature may reach the page.
        phone.onPerform = { [weak web] in
            _ = try await web?.evaluateJavaScript("document.getElementById('yes').removeAttribute('allow')")
        }
        let revoked = try await run(web, "return await ask('yes');", arguments: [:])
        XCTAssertEqual(revoked["error"] as? String, "AbortError")
        XCTAssertNil(revoked["signature"])
        XCTAssertEqual(phone.seenRequests.count, 3)
    }

    @MainActor
    func testRelatedOriginPhoneSignInAndDelegatedFrameRecovery() async throws {
        NativeTestApplication.start()
        let controller = WKUserContentController()
        let store = InMemoryPasskeyStore()
        let bridge = PasskeyBridge(profile: "fixture", store: store, presence: ApprovingPresence())
        var notices: [PasskeyNotice] = []
        bridge.onNotice = { notices.append($0) }

        let phone = SigningPhone()
        bridge.phonePasskeys = phone
        bridge.relatedOriginsFetcher = { rpID in
            guard rpID == "accounts.meta.test" else { return nil }
            return Data(#"{"origins":["https://login.example.test"]}"#.utf8)
        }
        bridge.install(in: controller)
        defer { bridge.uninstall(from: controller) }

        let delegatedPage = """
        <!doctype html><meta charset="utf-8"><title>Delegated frame fixture</title>
        <script>
        window.b64 = (buffer) => btoa(String.fromCharCode(...new Uint8Array(buffer)))
          .replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
        window.errorName = async (promise) => { try { await promise; return 'resolved'; } catch (e) { return e.name; } };
        </script>
        <iframe id="plain" srcdoc="<p>plain</p>"></iframe>
        """
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController = controller
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 320), configuration: config)
        let waiter = LoadWaiter()
        webView.navigationDelegate = waiter
        let url = try XCTUnwrap(URL(string: "https://login.example.test/signin"))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html; charset=utf-8"]
        ))
        webView.loadSimulatedRequest(URLRequest(url: url), response: response, responseData: Data(delegatedPage.utf8))
        try await waiter.wait()
        webView.navigationDelegate = nil

        // Related Origin Request succeeds for an allowlisted rpId and fails closed for an unlisted one.
        let ror = try await run(webView, """
            const caps = await PublicKeyCredential.getClientCapabilities();
            const cred = await navigator.credentials.get({ publicKey: {
              rpId: 'accounts.meta.test', challenge: new Uint8Array([7, 8, 9]), userVerification: 'preferred'
            } });
            const denied = await errorName(navigator.credentials.get({ publicKey: {
              rpId: 'unlisted.other.test', challenge: new Uint8Array([7, 8, 9])
            } }));
            return {
              relatedOrigins: caps.relatedOrigins,
              id: cred.id,
              denied,
              clientData: b64(cred.response.clientDataJSON),
            };
            """, arguments: [:])
        XCTAssertEqual(ror["relatedOrigins"] as? Bool, true)
        XCTAssertEqual(ror["id"] as? String, Base64URL.encode(phone.credentialID))
        XCTAssertEqual(ror["denied"] as? String, "SecurityError")
        XCTAssertEqual(phone.seenRequests.first?.rpID, "accounts.meta.test")
        XCTAssertEqual(phone.seenRequests.first?.relatedOrigin, "https://login.example.test")
        try assertClientData(decoded(ror["clientData"]), type: "webauthn.get", challenge: Data([7, 8, 9]))

        // Inspect a detached document so the test never loads an external frame.
        for (policy, allowed) in [
            ("publickey-credentials-get 'self'", false),
            ("publickey-credentials-get 'none'", false),
            ("publickey-credentials-get https://different.test", false),
            ("publickey-credentials-get https://identity.test/path", false),
            ("publickey-credentials-create", false),
            ("publickey-credentials-get 'src'", true),
            ("camera 'none'; publickey-credentials-get https://identity.test", true),
            ("publickey-credentials-get *", true)
        ] {
            let value = try await webView.callAsyncJavaScript("""
                const document = new DOMParser().parseFromString('<iframe src="https://identity.test/login"></iframe>', 'text/html');
                document.querySelector('iframe').setAttribute('allow', policy);
                \(PasskeyBridge.delegatedPasskeyIframeCheckJS)
                """, arguments: ["policy": policy], in: nil, contentWorld: .defaultClient)
            XCTAssertEqual(value as? Bool, allowed, policy)
        }

        // A delegated sign-in frame can load without ever requesting a
        // credential or asking the browser about platform support.
        func silentFrame(_ change: String) async throws -> Bool {
            let result = try await webView.callAsyncJavaScript("""
                \(change)
                \(PasskeyBridge.delegatedPasskeyIframeCheckJS)
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            return try XCTUnwrap(result as? Bool)
        }
        let waiting = try await silentFrame("""
            const f = document.createElement('iframe');
            f.id = 'silent';
            f.width = 1;
            f.height = 1;
            f.allow = 'publickey-credentials-get *';
            f.srcdoc = '<p>sign-in</p>';
            document.body.appendChild(f);
            """)
        XCTAssertTrue(waiting, "A page with no visible choices must offer recovery for a silent delegated frame")
        let helpWindow = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 388),
                                           styleMask: [.titled], backing: .buffered, defer: false)
        helpWindow.isReleasedWhenClosed = false
        let helperFooter = HandoffFooterView(profile: "fixture", initialMessage: "Sign in.")
        let handoff = HandoffSession(window: helpWindow, footer: helperFooter) { status in
            HandoffResult(status: status, tabId: "test", url: "", title: "")
        }
        defer { handoff.tearDown(); helpWindow.close() }
        await handoff.refreshEmbeddedSignIn(on: webView)
        XCTAssertFalse(helperFooter.noticeLabel.isHidden)
        XCTAssertNil(helperFooter.webAuthnNotice)
        let choice = try await silentFrame("document.body.appendChild(document.createElement('button'));")
        XCTAssertFalse(choice, "An ordinary page with its own controls should stay quiet")
        await handoff.refreshEmbeddedSignIn(on: webView)
        XCTAssertTrue(helperFooter.noticeLabel.isHidden)
        let hiddenChoice = try await silentFrame("document.querySelector('button').hidden = true;")
        XCTAssertTrue(hiddenChoice)
        // Keep the delegated frame in place as the page changes its choices.
        for (markup, needsHelp) in [
            ("<div inert><button>Continue</button></div>", true),
            ("<div style='opacity:0'><button>Continue</button></div>", true),
            ("<button style='width:0;height:0;padding:0;border:0'>Continue</button>", true),
            ("<button disabled>Continue</button>", true),
            ("<details><summary>Other sign-in options</summary></details>", false),
            ("<textarea></textarea>", false),
            ("<div role='textbox' contenteditable>Verification code</div>", false),
            ("<div contenteditable='false'>Wait for sign-in</div>", true),
            ("<span role='link' tabindex='0'>Try another way</span>", false)
        ] {
            let result = try await silentFrame("""
                document.getElementById('option')?.remove();
                const option = document.createElement('div');
                option.id = 'option';
                option.innerHTML = "\(markup)";
                document.body.appendChild(option);
                """)
            XCTAssertEqual(result, needsHelp, markup)
        }
        _ = try await webView.evaluateJavaScript("document.getElementById('option').remove()")
        handoff.returnToAgent()
        await handoff.refreshEmbeddedSignIn(on: webView)
        XCTAssertTrue(helperFooter.noticeLabel.isHidden)
        let refused = try await silentFrame("document.getElementById('silent').allow = \"publickey-credentials-get 'none'\";")
        XCTAssertFalse(refused)
        let gone = try await silentFrame("document.getElementById('silent').remove();")
        XCTAssertFalse(gone)
        XCTAssertEqual(phone.seenRequests.count, 1)
        XCTAssertTrue(notices.isEmpty, "Markup alone cannot prove that a request failed")

        // Plain iframe capability checks stay silent.
        _ = try await run(webView, """
            const plain = await document.getElementById('plain').contentWindow
              .PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable();
            return { plain };
            """, arguments: [:])
        _ = try await webView.evaluateJavaScript("document.readyState")
        XCTAssertEqual(notices, [], "Non-delegated frames must not produce passkey notices.")

        let delegatedProbe = try await run(webView, """
            const frame = document.createElement('iframe');
            frame.id = 'delegated';
            frame.setAttribute('allow', 'publickey-credentials-get *;');
            frame.setAttribute('srcdoc', '<p>delegated</p>');
            await new Promise((resolve) => { frame.onload = resolve; document.body.appendChild(frame); });
            const delegated = await frame.contentWindow
              .PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable();
            return { delegated };
            """, arguments: [:])
        XCTAssertEqual(delegatedProbe["delegated"] as? Bool, false)
        XCTAssertEqual(notices, [], "A capability check is not a failed sign-in.")
        let rejected = try await run(webView, """
            const frame = document.getElementById('delegated').contentWindow;
            const error = await errorName(frame.navigator.credentials.get({
              publicKey: { challenge: new Uint8Array(16) }
            }));
            return { error };
            """, arguments: [:])
        XCTAssertEqual(rejected["error"] as? String, "NotAllowedError")
        XCTAssertEqual(notices, [.frame], "A refused sign-in must show the passkey notice.")
        let footer = HandoffFooterView(profile: "sample", initialMessage: "Sign in.")
        footer.showWebAuthnBlockedNotice(.frame)
        let signIn = try XCTUnwrap(URL(string: "https://login.example.test/oauth/passkey"))
        let code = try XCTUnwrap(URL(string: "https://login.example.test/oauth/code"))
        bridge.pageURLChanged(from: signIn, to: try XCTUnwrap(URL(string: signIn.absoluteString + "#help")), footer: footer)
        XCTAssertTrue(footer.isWebAuthnBlocked)
        bridge.pageURLChanged(from: signIn, to: code, footer: footer)
        XCTAssertFalse(footer.isWebAuthnBlocked)
        let probeAgain = """
            const capabilities = await document.getElementById('delegated').contentWindow.PublicKeyCredential.getClientCapabilities();
            return { related: capabilities.relatedOrigins };
            """
        bridge.suspendedForPhone = true
        let suspended = try await run(webView, probeAgain, arguments: [:])
        XCTAssertEqual(suspended["related"] as? Bool, false)
        XCTAssertEqual(notices, [.frame])
        bridge.suspendedForPhone = false
        bridge.pageURLChanged(from: code, to: signIn, footer: footer)
        _ = try await run(webView, probeAgain, arguments: [:])
        XCTAssertEqual(notices, [.frame], "A later capability check must not repeat the warning.")
    }

    // MARK: Helpers

    /// Runs one create() in the page and returns its error name, or "resolved".
    @MainActor
    private static func createErrorName(_ webView: WKWebView) async -> String {
        let value = try? await webView.callAsyncJavaScript("""
            return await errorName(navigator.credentials.create({ publicKey: { rp: { id: 'example.test', name: 'Example' },
              user: { id: new Uint8Array([1]), name: 'ada@example.test', displayName: 'Ada' },
              challenge: new Uint8Array(16), pubKeyCredParams: [{ type: 'public-key', alg: -7 }] } }));
            """, arguments: [:], in: nil, contentWorld: .page)
        return value as? String ?? "no answer"
    }

    /// Loads the fixture page as a simulated https response (no network) into `webView`, or into
    /// a new offscreen web view with a nonpersistent store.
    @MainActor @discardableResult
    private func load(controller: WKUserContentController, into existing: WKWebView? = nil,
                      headers: [String: String] = [:]) async throws -> WKWebView {
        let webView = existing ?? {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController = controller
            return WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 320), configuration: configuration)
        }()
        let waiter = LoadWaiter()
        webView.navigationDelegate = waiter
        let url = try XCTUnwrap(URL(string: "https://login.example.test/signin"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                     headerFields: headers.merging(["Content-Type": "text/html; charset=utf-8"]) { a, _ in a }))
        webView.loadSimulatedRequest(URLRequest(url: url), response: response, responseData: Data(Self.page.utf8))
        try await waiter.wait()
        webView.navigationDelegate = nil
        return webView
    }

    @MainActor
    private func run(_ webView: WKWebView, _ body: String, arguments: [String: Any]) async throws -> [String: Any] {
        let value = try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
        return try XCTUnwrap(value as? [String: Any])
    }

    private func decoded(_ value: Any?) throws -> Data {
        try XCTUnwrap(Base64URL.decode(try XCTUnwrap(value as? String)))
    }

    private func assertClientData(_ data: Data, type: String, challenge: Data) throws {
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       "{\"type\":\"\(type)\",\"challenge\":\"\(Base64URL.encode(challenge))\",\"origin\":\"https://login.example.test\",\"crossOrigin\":false}")
    }

    @MainActor
    private func attachedSheet(_ window: NSWindow) async throws -> NSWindow {
        for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        return try XCTUnwrap(window.attachedSheet)
    }

    @MainActor
    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    @MainActor
    private func labels(in sheet: NSWindow) -> [String] {
        descendants(sheet.contentView ?? NSView()).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    @MainActor
    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(sheet.contentView ?? NSView()).compactMap { $0 as? NSButton }.first { $0.title == title })
    }

    @MainActor
    private func saveCheckpoint(_ sheet: NSWindow, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"], let view = sheet.contentView else { return }
        try NativeCheckpoint.write(view: view, to: URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name))
    }
}

/// Two loopback ports give WebKit distinct secure origins and actual HTTP response policies.
/// A simulated load never reaches the navigation response delegate.
private struct SignInSite {
    let listener: NWListener
    let origin: String

    static func start(_ html: String, policy: String = "camera=()") async throws -> Self {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "sign-in-site")
        let response = Data(("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Permissions-Policy: \(policy)\r\nCache-Control: no-store\r\nConnection: close\r\n"
            + "Content-Length: \(html.utf8.count)\r\n\r\n" + html).utf8)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { _, _, _, _ in
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = AsyncThrowingStream<UInt16, Error> { continuation in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    if let port = listener?.port { continuation.yield(port.rawValue) }
                    continuation.finish()
                case .failed(let error): continuation.finish(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        for try await port in ready { return Self(listener: listener, origin: "http://localhost:\(port)") }
        throw URLError(.cannotConnectToHost)
    }
}

@MainActor
private final class SigningPhone: PhonePasskeySession {
    var isAvailable = true
    var onPerform: (() async throws -> Void)?
    var alreadyApproved = false
    var seenRequests: [PhonePasskeyRequest] = []
    let key = P256.Signing.PrivateKey()
    let credentialID = Data([10, 20, 30])
    let userHandle = Data([40, 50])
    func perform(_ request: PhonePasskeyRequest, approved: Bool, deadline: ContinuousClock.Instant) async throws -> PhonePasskeyReply {
        seenRequests.append(request)
        alreadyApproved = approved
        try await onPerform?()
        let flags = WebAuthnEncoding.Flag.userPresent | WebAuthnEncoding.Flag.userVerified
        let authData = WebAuthnEncoding.authenticatorData(rpID: request.rpID, flags: flags, signCount: 0)
        let hash = try XCTUnwrap(Base64URL.decode(request.clientDataHash))
        let signature = try key.signature(for: authData + hash)
        return .assertion(
            id: Base64URL.encode(credentialID),
            authenticatorData: Base64URL.encode(authData),
            signature: Base64URL.encode(signature.derRepresentation),
            userHandle: Base64URL.encode(userHandle)
        )
    }
}
