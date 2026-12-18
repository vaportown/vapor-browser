// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if compiler(>=6.2)
import AppKit
import CryptoKit
import VaporBrowserCore
@testable import VaporTabLink
import WebKit
import XCTest
@testable import VaporBrowserUI

/// Exercises production WebKit and the handoff controller on the hosted Mac
/// only. All pages are simulated HTTPS responses. Keys live in this test.
final class PhonePageTests: ProbeTestCase {
    @MainActor private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct NoNativePrompts: PasskeyPresence {
        func personCanRespond() async -> Bool { XCTFail("Asked for presence while sharing"); return false }
        func confirmCreation(_ request: PasskeyCreationRequest) async -> Bool { XCTFail("Asked to save"); return false }
        func confirmSignIn(_ request: PasskeySignInRequest) async -> Bool { XCTFail("Asked to sign in"); return false }
        func chooseCredential(_ candidates: [PasskeyRecord], origin: String) async -> Int? {
            XCTFail("Opened a chooser")
            return nil
        }
    }

    @MainActor private func until(_ view: WKWebView, _ condition: String,
                                  file: StaticString = #filePath, line: UInt = #line,
                                  _ check: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !check() {
            // XCTest does not run the app's main event loop. Let AppKit deliver
            // actual window visibility changes without dispatching any input.
            for _ in 0..<32 {
                guard let event = NSApp.nextEvent(matching: .appKitDefined, until: .distantPast,
                                                  inMode: .default, dequeue: true) else { break }
                NSApp.sendEvent(event)
            }
            guard ContinuousClock.now < deadline else {
                let window = view.window
                XCTFail("Waiting for \(condition). Loading \(view.isLoading), URL \(view.url?.absoluteString ?? "none"), "
                        + "visible \(window?.isVisible == true), on screen \(window?.screen != nil), "
                        + "uncovered \(window?.occlusionState.contains(.visible) == true), sheet \(window?.attachedSheet != nil)",
                        file: file, line: line)
                throw TabLinkError.unavailable
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor private func button(in view: NSView?, title: String = "Share tab") -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.title == title { return button }
        for child in view.subviews {
            if let result = button(in: child, title: title) { return result }
        }
        return nil
    }

    /// spec[verify view.remote.input-confined] spec[verify view.browser.native-ui-suppressed]
    @MainActor func testApprovedPageReceivesOneTapAndASealedReturn() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        ProbeApplication.start()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let window = FixtureWindow(contentRect: NSRect(x: 30, y: 30, width: 800, height: 600),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let document = PhonePageBridge()
        document.install(in: configuration.userContentController)
        defer { document.uninstall(from: configuration.userContentController) }
        let bridge = PasskeyBridge(profile: "fixture", store: InMemoryPasskeyStore(), presence: NoNativePrompts())
        bridge.install(in: configuration.userContentController)
        defer { bridge.uninstall(from: configuration.userContentController) }
        bridge.onSuspendedRequest = { PhoneSharing.interrupted(in: window) }
        let view = WKWebView(frame: .zero, configuration: configuration)
        let url = try XCTUnwrap(URL(string: "https://site.example/step"))
        let footer = installHandoffContentView(in: window, webView: view, profile: "fixture",
                                              initialMessage: "Choose the next page.", initialURL: url)
        let session = HandoffSession(window: window, footer: footer) { status in
            HandoffResult(status: status, tabId: "fixture", url: url.absoluteString, title: "")
        }
        defer {
            PhoneSharing.withdraw(from: window)
            session.tearDown()
            window.orderOut(nil)
            window.close()
        }
        window.center()
        window.orderFrontRegardless()
        let content = """
        <body style="height:200vh;margin:0">
        <button type="button" style="width:100%;height:70vh"
        onclick="this.textContent = !event.isTrusted && !navigator.userActivation.isActive &&
                 this.textContent === 'Next' ? 'Ready' : 'Unexpected'">Next</button>
        </body>
        """
        view.loadSimulatedRequest(URLRequest(url: url), responseHTML: content)
        try await until(view, "visible fixture page") { !view.isLoading && view.url == url && window.occlusionState.contains(.visible) }
        let keys = P256.Signing.PrivateKey(), phone = P256.Signing.PrivateKey()
        let host = try TabHost(hostPublicKey: keys.publicKey.x963Representation, peer: nil) {
            try keys.signature(for: $0).derRepresentation
        }
        let context = try TabContext(ownerID: "owner", hostID: "home", hostDeviceID: "mac", deviceID: "ios")
        let invitation = try TabPairing(qr: host.beginPairing(now: Date()), hostID: context.hostID,
                                        viewerPublicKey: phone.publicKey.x963Representation, now: Date())
        let pair = try invitation.request(signature: phone.signature(for: invitation.statement).derRepresentation)
        guard case let .paired(_, receipt) = try host.receive(pair, context: context, offered: nil, now: Date())
        else { return XCTFail("Expected pairing acknowledgement") }
        let pin = try invitation.accept(receipt, now: Date())
        let viewer = try TabViewer(hostID: context.hostID, hostPublicKey: pin,
                                   viewerPublicKey: phone.publicKey.x963Representation)
        var receive: PhoneSocket.Receive?
        let services = PhoneServices(registration: { .init(host: host, save: { _ in XCTFail("Unexpected enrollment") }) },
                                     forget: { XCTFail("Unexpected removal") }, listen: { route in
            receive = route
            return try PhoneSocket(home: home, receive: route)
        })
        var held = false
        let id = UUID()
        session.onEndSharing = { PhoneSharing.withdraw(from: window) }
        let offer: () -> Void = { [weak session, weak footer] in
            guard let footer, let session else { return }
            PhoneSharing.present(handoff: id, window: window, view: view, document: document, footer: footer,
                                 matches: { session.isActive }, hold: { held = $0; bridge.suspendedForPhone = $0 },
                                 complete: { session.returnToAgent() }, services: services)
        }
        footer.onPhone = offer
        for size in [NSSize(width: 560, height: 388), NSSize(width: 900, height: 650)] {
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(footer.bounds.contains(footer.phoneButton.frame))
            XCTAssertFalse(footer.phoneButton.frame.intersects(footer.openLinkButton.frame))
        }
        let previousKey = NSApplication.shared.keyWindow
        footer.phoneButton.performClick(nil)
        try await until(view, "Share tab button") { self.button(in: window.attachedSheet?.contentView)?.isEnabled == true }
        XCTAssertTrue(held)
        XCTAssertNil(receive)
        let share = try XCTUnwrap(button(in: window.attachedSheet?.contentView))
        XCTAssertEqual(share.keyEquivalent, "")
        share.performClick(nil)
        try await until(view, "approved tab offer") { footer.subtitleLabel.stringValue.hasPrefix("Waiting for iPhone") }
        let send = try XCTUnwrap(receive)
        func request(_ envelope: Data, line: UInt = #line) async throws -> Data {
            let bytes = try JSONEncoder().encode(["account_id":"owner", "host_id":"home", "host_device_id":"mac",
                                                  "device_id":"ios", "envelope":envelope.base64EncodedString()])
            do {
                return try await send(PhoneEnvelope(bytes))
            } catch {
                XCTFail("Handoff request failed: \(String(reflecting: error)). Held \(held), "
                        + "footer \(footer.subtitleLabel.stringValue)", line: line)
                throw error
            }
        }
        let challenge = try await request(viewer.challenge())
        let statement = try viewer.prepare(challenge, now: Date())
        let authenticated = try viewer.open(signature: phone.signature(for: statement).derRepresentation, now: Date())
        let opened = try await request(authenticated)
        try viewer.accept(opened, now: Date())
        func command(_ action: TabCommand, line: UInt = #line) async throws -> TabReply {
            let message = try await request(viewer.request(action, now: Date()), line: line)
            do {
                return try viewer.receive(message, now: Date())
            } catch {
                XCTFail("Viewer could not open the response: \(String(reflecting: error))", line: line)
                throw error
            }
        }
        guard case .frame(let first) = try await command(.poll) else { return XCTFail("No first frame") }
        XCTAssertEqual(first.origin, "https://site.example")
        // A poll must not grant the page transient activation or expose the isolated handler.
        guard case .unchanged = try await command(.poll) else { return XCTFail("The static page changed") }
        XCTAssertTrue(held)
        guard case .frame(let changed) = try await command(.tap(x: 0.3, y: 0.25, revision: first.revision))
        else { return XCTFail("No change after tap") }
        let text = try await view.evaluateJavaScript("""
            typeof window.webkit?.messageHandlers?.vaporPhonePage === 'undefined'
                ? document.querySelector('button').textContent : 'Exposed handler'
            """)
        XCTAssertEqual(text as? String, "Ready")
        XCTAssertTrue(NSApplication.shared.keyWindow === previousKey)
        XCTAssertTrue(PhoneSharing.allowsNavigation(from: window, to: url))
        // The viewer polls after the tap. A second paint can advance the
        // frame even when the text in the document is already up to date.
        let revision: UInt64
        switch try await command(.poll) {
        case .unchanged: revision = changed.revision
        case .frame(let painted):
            XCTAssertGreaterThan(painted.revision, changed.revision)
            revision = painted.revision
        case .acknowledged: return XCTFail("A relay poll needs a frame or an unchanged result")
        case .ended: return XCTFail("The tap ended the handoff")
        }
        let result = try await command(.returnToAgent(revision: revision))
        XCTAssertEqual(result, .ended)
        XCTAssertEqual(session.result?.status, "done")
        XCTAssertFalse(held)
        XCTAssertTrue(window.isVisible)

        // A second offer needs approval again. The passkey bridge can interrupt
        // the handoff but cannot consult a credential store or open a prompt.
        session.begin(message: "Choose a different page.")
        footer.onPhone = offer
        footer.phoneButton.performClick(nil)
        try await until(view, "Share tab button") { self.button(in: window.attachedSheet?.contentView)?.isEnabled == true }
        try XCTUnwrap(button(in: window.attachedSheet?.contentView)).performClick(nil)
        try await until(view, "approved tab offer") { footer.subtitleLabel.stringValue.hasPrefix("Waiting for iPhone") }
        XCTAssertTrue(held)
        let rejected: Any?
        do {
            rejected = try await view.callAsyncJavaScript("""
                const reply = await window.webkit.messageHandlers.vaporPasskey.postMessage({op:'get',id:'fixture'});
                return reply.name;
                """, arguments: [:], in: nil, contentWorld: .page)
        } catch {
            return XCTFail("The interrupted request must get a reply: \(String(reflecting: error))")
        }
        XCTAssertEqual(rejected as? String, "NotAllowedError")
        XCTAssertFalse(held)
        XCTAssertTrue(session.isActive)
        XCTAssertNil(session.result)
        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(footer.doneButton.isHidden)
    }

    /// spec[ref view.browser.embedded] spec[ref view.remote.biometric-presence+2]
    @MainActor func testWatchRequiresLocalApprovalAndStopsOnTheSameURLReplacement() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        ProbeApplication.start()
        let window = FixtureWindow(contentRect: NSRect(x: 40, y: 40, width: 560, height: 388),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let document = PhonePageBridge()
        document.install(in: configuration.userContentController)
        let view = WKWebView(frame: .zero, configuration: configuration)
        let url = try XCTUnwrap(URL(string: "https://site.example/weekly"))
        let footer = installHandoffContentView(in: window, webView: view, profile: "fixture",
                                              initialMessage: "Check the weekly report.", initialURL: url)
        let session = HandoffSession(window: window, footer: footer) { status in
            HandoffResult(status: status, tabId: "fixture", url: url.absoluteString, title: "")
        }
        defer {
            PhoneSharing.withdraw(from: window)
            document.uninstall(from: configuration.userContentController)
            session.tearDown()
            window.orderOut(nil)
            window.close()
        }
        window.center()
        window.orderFrontRegardless()
        let page = "<body>Weekly report</body>"
        view.loadSimulatedRequest(URLRequest(url: url), responseHTML: page)
        try await until(view, "isolated HTTPS document") {
            !view.isLoading && document.documentID(in: view) != nil && window.occlusionState.contains(.visible)
        }
        let owner = P256.Signing.PrivateKey()
        let peer = try TabPeer(context: TabContext(ownerID: "owner", hostID: "home", hostDeviceID: "mac", deviceID: "ios"),
                               hostPublicKey: owner.publicKey.x963Representation,
                               viewerPublicKey: P256.Signing.PrivateKey().publicKey.x963Representation)
        let host = try TabHost(hostPublicKey: peer.hostPublicKey, peer: peer) {
            try owner.signature(for: $0).derRepresentation
        }
        let handoff = UUID()
        let viewer = BrowserWatchViewer(peer: peer, device: .iPhone)
        let selection = try BrowserWatchOffer.Selection(viewer: viewer, visit: UUID(), handoff: handoff, document: UUID(),
                                                       session: "session", task: "task", tab: "fixture", profile: "fixture")
        var current: BrowserWatchOffer.Selection? = selection
        var local: BrowserWatchDocument? = nil
        var holds: [BrowserWatchHold] = []
        var stops = 0
        var held = false
        let request = BrowserWatchOffer(selection: selection, current: { current },
                                       accepted: { holds.append($0) }, stopped: { stops += 1 })
        var saved = BrowserWatchViewer(peer: peer, device: .mac)
        let services = PhoneServices(registration: {
            .init(host: host, save: { _ in XCTFail("Unexpected enrollment") }, watchViewer: saved)
        }, forget: { XCTFail("Unexpected removal") }, listen: { _ in
            XCTFail("A watch opened a phone control listener")
            throw TabLinkError.invalid
        }, watch: request)
        footer.onPhone = { [weak session, weak footer] in
            guard let session, let footer else { return }
            if held { PhoneSharing.withdraw(from: window); return }
            PhoneSharing.present(handoff: handoff, window: window, view: view, document: document, footer: footer,
                                  matches: { session.isActive }, hold: { held = $0 },
                                  complete: { XCTFail("Watching returned the tab to the agent") },
                                  owner: { local }, services: services)
        }
        let originalKey = NSApplication.shared.keyWindow
        func review() async throws -> NSButton {
            let started = ContinuousClock.now
            footer.phoneButton.performClick(nil)
            try await until(view, "local watch review after \(holds.count) approvals") {
                !held || self.button(in: window.attachedSheet?.contentView, title: "Allow watching")?.isEnabled == true
            }
            XCTAssertTrue(held, "The watch review ended without presenting its approval button.")
            XCTAssertGreaterThanOrEqual(ContinuousClock.now - started, .milliseconds(500))
            XCTAssertFalse(PhoneSharing.isOffering(handoff, in: window))
            let allow = try XCTUnwrap(button(in: window.attachedSheet?.contentView, title: "Allow watching"))
            XCTAssertTrue(allow.keyEquivalent.isEmpty)
            return allow
        }
        footer.phoneButton.performClick(nil)
        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(held)
        XCTAssertTrue(holds.isEmpty)
        XCTAssertEqual(stops, 1)
        local = selection.page
        footer.phoneButton.performClick(nil)
        try await until(view, "different paired device refused") { stops == 2 && !held }
        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(holds.isEmpty)
        saved = viewer
        let dismissed = try await review()
        let cancel = try XCTUnwrap(button(in: window.attachedSheet?.contentView, title: "Cancel"))
        XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
        cancel.performClick(nil)
        try await until(view, "cancelled watch review") { !held && window.attachedSheet == nil }
        XCTAssertEqual(stops, 3)
        XCTAssertTrue(holds.isEmpty)
        stops = 0
        let first = try await review()
        dismissed.performClick(nil)
        XCTAssertTrue(held)
        XCTAssertTrue(holds.isEmpty)
        first.performClick(nil)
        try await until(view, "approved watch") { holds.count == 1 }
        let one = holds[0]
        XCTAssertEqual(one.origin, "https://site.example")
        XCTAssertEqual(one.document, selection.document)
        var refused = 0
        var competing = services
        competing.watch = BrowserWatchOffer(selection: selection, current: { selection },
            accepted: { _ in XCTFail("Replaced an active watch") }, stopped: { refused += 1 })
        PhoneSharing.present(handoff: handoff, window: window, view: view, document: document, footer: footer,
            matches: { true }, hold: { _ in XCTFail("Displaced the owner") }, complete: { XCTFail("Returned the tab") },
            owner: { local }, services: competing)
        XCTAssertEqual(refused, 1)
        XCTAssertEqual(stops, 0)
        XCTAssertTrue(one.valid())
        XCTAssertTrue(PhoneSharing.isOffering(handoff, in: window))
        XCTAssertTrue(footer.doneButton.isHidden)
        XCTAssertFalse(footer.phoneButton.isHidden)
        XCTAssertEqual(footer.phoneButton.keyEquivalent, "\u{1b}")
        footer.phoneButton.performClick(nil)
        try await until(view, "local stop") { !held }
        XCTAssertFalse(one.valid())
        XCTAssertEqual(stops, 1)
        XCTAssertTrue(session.isActive)

        let second = try await review()
        second.performClick(nil)
        try await until(view, "next approved watch") { holds.count == 2 }
        let two = holds[1]
        two.hangUp(one.id)
        XCTAssertTrue(two.valid())
        XCTAssertTrue(held)
        view.loadSimulatedRequest(URLRequest(url: url), responseHTML: page)
        try await until(view, "same URL reload stopped the original document") { !held && !view.isLoading }
        XCTAssertFalse(two.valid())
        XCTAssertEqual(stops, 2)
        XCTAssertTrue(session.isActive)
        XCTAssertNil(session.result)
        XCTAssertTrue(NSApplication.shared.keyWindow === originalKey)

        let third = try await review()
        third.performClick(nil)
        try await until(view, "approved before a history change") { holds.count == 3 }
        _ = try await view.evaluateJavaScript("history.pushState({}, '', '/changed')")
        try await until(view, "same origin history change stopped watching") { !held }
        XCTAssertFalse(holds[2].valid())
        XCTAssertEqual(stops, 3)

        let stale = try await review()
        current = nil
        stale.performClick(nil)
        try await until(view, "selection changed during review") { !held }
        XCTAssertEqual(holds.count, 3)
        XCTAssertEqual(stops, 4)
    }

    @MainActor func testSensitivePageAndUnsettledDocumentCannotReceiveInput() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        ProbeApplication.start()
        let frame = NSRect(x: 40, y: 40, width: 680, height: 480)
        let window = FixtureWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let document = PhonePageBridge()
        document.install(in: configuration.userContentController)
        defer { document.uninstall(from: configuration.userContentController) }
        let view = WKWebView(frame: frame, configuration: configuration)
        window.contentView = view
        window.center()
        window.orderFrontRegardless()
        let origin = "https://site.example"
        let page = PhoneWebPage(view: view, document: document, origin: origin)
        defer { page.stop(); window.orderOut(nil); window.close() }
        let request = try XCTUnwrap(URL(string: origin + "/first"))
        view.loadSimulatedRequest(URLRequest(url: request), responseHTML: "<body style='height:250vh'>First</body>")
        try await until(view, "visible fixture page") { !view.isLoading && view.url == request && window.occlusionState.contains(.visible) }
        try await page.begin()
        let sample = try await page.capture()
        let first = try XCTUnwrap(sample)
        try await page.apply(.scroll(fraction: 0.5, revision: 1), to: first)
        let y = try await view.evaluateJavaScript("scrollY")
        XCTAssertGreaterThan(try XCTUnwrap(y as? NSNumber).intValue, 0)
        // The old stamp cannot scroll the moved page a second time.
        try await page.apply(.scroll(fraction: 0.5, revision: 1), to: first)
        let position = try await view.evaluateJavaScript("scrollY")
        XCTAssertEqual(position as? NSNumber, y as? NSNumber)
        page.navigationStarted()
        let paused = try await page.capture()
        XCTAssertNil(paused)
        let secondURL = try XCTUnwrap(URL(string: origin + "/second"))
        view.loadSimulatedRequest(URLRequest(url: secondURL), responseHTML: "<body>Second</body>")
        try await until(view, "visible fixture page") { !view.isLoading && view.url == secondURL }
        page.navigationFinished()
        let updated = try await page.capture()
        let second = try XCTUnwrap(updated)
        XCTAssertNotEqual(first.stamp, second.stamp)
        _ = try await view.evaluateJavaScript("document.body.innerHTML='<input type=password>'")
        do {
            _ = try await page.capture()
            XCTFail("Shared a page containing a password control")
        } catch {}
        page.stop()

        // A Mac viewer can request a picture, but cannot reuse either the
        // phone's input path or its still-image API. Losing foreground
        // permission stops the next read even when the URL has not changed.
        _ = try await view.evaluateJavaScript("document.body.textContent='Weekly report'")
        @MainActor final class Selection {
            var foreground = true
        }
        let selected = Selection()
        let watch = PhoneWebPage(view: view, document: document, origin: origin, localWatch: { selected.foreground })
        defer { watch.stop() }
        try await watch.begin()
        let image = try await watch.watchPicture()
        XCTAssertGreaterThan(image.width, 0)
        do {
            try await watch.apply(.scroll(fraction: 0.5, revision: 1), to: second)
            XCTFail("A watch dispatched input through the phone path")
        } catch TabLinkError.unauthorized {}
        do {
            _ = try await watch.capture()
            XCTFail("A watch acquired a reusable phone picture")
        } catch TabLinkError.unauthorized {}
        _ = try await view.evaluateJavaScript("document.body.innerHTML='<input type=password>'")
        do {
            _ = try await watch.watchPicture()
            XCTFail("A watch shared a sensitive document")
        } catch PhoneWebPage.Failure.unsupported {}
        _ = try await view.evaluateJavaScript("document.body.textContent='New report'")
        selected.foreground = false
        do {
            _ = try await watch.watchPicture()
            XCTFail("A watch survived losing the approved viewer")
        } catch TabLinkError.unavailable {}
    }
}
#endif
#endif
