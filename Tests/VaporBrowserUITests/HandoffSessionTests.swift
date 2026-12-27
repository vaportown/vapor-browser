// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit
import XCTest
@testable import VaporBrowserUI

/// Match an app process: AppKit receives its launch notification once, even when
/// multiple journeys create and close independent offscreen windows.
@MainActor
enum NativeTestApplication {
    // These windows must remain offscreen. Tell macOS the worker is
    // actively rendering until this XCTest bundle finishes.
    private final class RenderingActivity: NSObject, XCTestObservation {
        private let token = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Render and verify offscreen Browser checkpoints")

        func testBundleDidFinish(_ testBundle: Bundle) {
            ProcessInfo.processInfo.endActivity(token)
            XCTestObservationCenter.shared.removeTestObserver(self)
        }
    }

    private static let launched: Void = {
        XCTestObservationCenter.shared.addTestObserver(RenderingActivity())
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
    }()
    static func start() { _ = launched }

    static func canOrderOffscreen(file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard NSApplication.shared.activationPolicy() == .prohibited else {
            XCTFail("Start the offscreen test application before ordering a window", file: file, line: line)
            return false
        }
        return true
    }

    // These simulated HTML pages write no website data. Each window keeps
    // its own web view and script handlers, but WebKit can reuse one network
    // process per XCTest shard. Profile, cookie and credential tests need
    // their own stores.
    static let statelessPages = WKWebsiteDataStore.nonPersistent()

    // Keep the machine's spelling service out of the fixture. Selection,
    // app-provided suggestions, and the native field editor stay enabled.
    static func show(_ controller: DesktopBrowserWindowController) {
        guard canOrderOffscreen() else { return }
        controller.window.animationBehavior = .none
        controller.addressField.isAutomaticTextCompletionEnabled = false
        // AppKit also reuses an NSTextView for edits. Configure that
        // window's editor before it can request spelling candidates.
        guard let editor = controller.window.fieldEditor(true, for: controller.addressField) as? NSTextView
        else { return XCTFail("Expected the address field's native editor") }
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        controller.show()
        XCTAssertFalse(editor.isAutomaticTextCompletionEnabled)
        XCTAssertFalse(editor.isContinuousSpellCheckingEnabled)
        XCTAssertFalse(editor.isAutomaticSpellingCorrectionEnabled)
    }
}

/// Visible to AppKit while remaining offscreen and unable to take keyboard focus.
@MainActor
final class HandoffTestWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func showOffscreen() {
        guard NativeTestApplication.canOrderOffscreen() else { return }
        if let footer = contentView?.subviews.compactMap({ $0 as? HandoffFooterView }).first {
            for field: NSTextField in [footer.messageLabel, footer.noticeLabel, footer.linkField] {
                field.isAutomaticTextCompletionEnabled = false
            }
        }
        // AppKit normalizes the constructor's origin before first ordering.
        // Set it explicitly while hidden, and retain it across later ordering.
        animationBehavior = .none
        setFrameOrigin(NSPoint(x: -12000, y: -12000))
        orderBack(nil)
        setFrameOrigin(NSPoint(x: -12000, y: -12000))
    }
}

final class HandoffSessionTests: XCTestCase {
    @MainActor
    private func fixture() -> (HandoffTestWindow, HandoffFooterView, HandoffSession) {
        NativeTestApplication.start()
        let window = HandoffTestWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 388),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 388))
        let footer = HandoffFooterView(profile: "fixture", initialMessage: "Review this page.")
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        let session = HandoffSession(window: window, footer: footer) { status in
            HandoffResult(status: status, tabId: "tab_fixture", url: "https://example.invalid/account", title: "Authenticated page")
        }
        session.begin()
        window.showOffscreen()
        return (window, footer, session)
    }

    @MainActor
    private func button(_ title: String, in view: NSView) throws -> NSButton {
        func all(_ view: NSView) -> [NSButton] {
            view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? all($0) }
        }
        return try XCTUnwrap(all(view).first { $0.title == title })
    }

    @MainActor
    private func registered(_ count: Int, in session: HandoffSession) async {
        for _ in 0..<1000 {
            if session.pendingWaiterCount == count { break }
            await Task.yield()
        }
        XCTAssertEqual(session.pendingWaiterCount, count)
    }

    @MainActor
    private func key(_ value: String, code: UInt16, modifiers: NSEvent.ModifierFlags, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      characters: value, charactersIgnoringModifiers: value,
                                      isARepeat: false, keyCode: code))
    }

    @MainActor
    func testPollStaysWithThePresentedRequestAcrossReplacement() throws {
        let (window, _, session) = fixture()
        defer { session.tearDown(); window.close() }
        var releases = 0
        let first = session.beginPresentation(message: "First page") { releases += 1 }
        let implicit = try XCTUnwrap(session.presentationToken)
        XCTAssertEqual(implicit, first)
        XCTAssertNil(try session.poll(expectedToken: first))
        XCTAssertEqual(session.beginPresentation(message: "Update the first page") { XCTFail() }, first)
        session.returnToAgent()
        XCTAssertEqual(try session.poll(expectedToken: first)?.status, "done")
        XCTAssertEqual(releases, 1)
        try session.beginBrowsing()
        XCTAssertEqual(try session.poll(expectedToken: first)?.status, "done")

        // A second client starts and finishes between two polls on this same window.
        let second = session.beginPresentation(message: "Second page") { releases += 1 }
        XCTAssertNotEqual(second, first)
        XCTAssertThrowsError(try session.poll(expectedToken: implicit))
        XCTAssertNil(try session.poll(expectedToken: second))
        session.cancelAndHide()
        XCTAssertThrowsError(try session.poll(expectedToken: first))
        XCTAssertEqual(try session.poll(expectedToken: second)?.status, "cancelled")
        XCTAssertEqual(releases, 2)
        session.begin(message: "Choose an element")
        XCTAssertNil(session.presentationToken)
        XCTAssertThrowsError(try session.poll(expectedToken: second))
    }

    @MainActor
    func testReturnResolvesEveryWaiterAndKeepsTheActualWindow() async throws {
        let (window, footer, session) = fixture()
        defer { session.tearDown(); window.close() }
        XCTAssertTrue(window.isVisible)
        XCTAssertLessThan(window.frame.maxX, 0)
        let page = window.contentView
        var signals: [String] = []
        session.onCompletion = { signals.append($0.status) }
        let first = Task { await session.waitForCompletion() }
        let second = Task { await session.waitForCompletion() }
        await registered(2, in: session)
        let primary = try button("Return to agent", in: footer)
        XCTAssertTrue(primary.performKeyEquivalent(with: try key("\r", code: 36, modifiers: [.command], window: window)))
        let a = await first.value
        let b = await second.value
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.status, "done")
        session.returnToAgent()
        XCTAssertEqual(signals, ["done"])
        XCTAssertEqual(a.tabId, "tab_fixture")
        XCTAssertEqual(a.url, "https://example.invalid/account")
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.contentView === page)
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(footer.isHandoffActive)
        XCTAssertFalse(try button("Returned", in: footer).isEnabled)
        XCTAssertEqual(session.pendingWaiterCount, 0)
    }

    // spec[verify ui.button.effect]
    @MainActor
    func testHistoryControlsFollowLocalHandoffAndSheetLifetime() async throws {
        NativeTestApplication.start()
        let window = HandoffWindow(contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 388),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = NativeTestApplication.statelessPages
        let page = WKWebView(frame: .zero, configuration: configuration)
        let footer = installHandoffContentView(in: window, webView: page, profile: "sample", initialMessage: "Finish signing in.")
        let session = HandoffSession(window: window, footer: footer) { status in
            HandoffResult(status: status, tabId: "example", url: "", title: "")
        }
        defer { session.tearDown(); window.close() }
        var actions = 0
        session.connectNavigation(to: page) { actions += 1 }
        let back = try key("[", code: 33, modifiers: .command, window: window)
        let forward = try key("]", code: 30, modifiers: .command, window: window)
        let reload = try key("r", code: 15, modifiers: .command, window: window)
        func assertSuspended(file: StaticString = #filePath, line: UInt = #line) {
            let before = actions
            XCTAssertFalse(page.allowsBackForwardNavigationGestures, file: file, line: line)
            XCTAssertTrue(footer.backButton.isHidden, file: file, line: line)
            for event in [back, forward, reload] { _ = window.performKeyEquivalent(with: event) }
            XCTAssertEqual(actions, before, file: file, line: line)
        }
        // Give a cold WebKit load the same five seconds as the desktop and
        // upload journeys. Share the original 15 seconds across all five steps.
        struct NavigationTimeout: Error {}
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        func waitUntil(_ step: String, file: StaticString = #filePath, line: UInt = #line,
                       _ condition: () -> Bool) async throws {
            let end = min(deadline, ContinuousClock.now.advanced(by: .seconds(5)))
            while !condition() {
                guard ContinuousClock.now < end else {
                    XCTFail("Timed out \(step). URL \(page.url?.absoluteString ?? "-"), loading \(page.isLoading), " +
                            "back \(page.canGoBack), forward \(page.canGoForward)", file: file, line: line)
                    throw NavigationTimeout()
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let first = try XCTUnwrap(URL(string: "data:text/html,first"))
        let second = try XCTUnwrap(URL(string: "data:text/html,second"))
        _ = try XCTUnwrap(page.load(URLRequest(url: first)))
        try await waitUntil("loading the first page") { !page.isLoading && page.url == first }
        _ = try XCTUnwrap(page.load(URLRequest(url: second)))
        try await waitUntil("showing Back on the second page") {
            !page.isLoading && page.url == second && !footer.backButton.isHidden
        }
        XCTAssertTrue(page.allowsBackForwardNavigationGestures)
        footer.showLinkEntry()
        assertSuspended()
        footer.hideLinkEntry()
        session.navigationSuspended = true
        assertSuspended()
        // Stopping a workflow or phone share restores local control only after the sheet closes.
        session.windowWillBeginSheet(Notification(name: NSWindow.willBeginSheetNotification, object: window))
        session.navigationSuspended = false
        assertSuspended()
        session.windowDidEndSheet(Notification(name: NSWindow.didEndSheetNotification, object: window))
        footer.showPhoneStatus("Sharing")
        assertSuspended()
        footer.showPhoneStatus(nil)
        XCTAssertTrue(page.allowsBackForwardNavigationGestures)
        XCTAssertFalse(footer.backButton.isHidden)
        footer.backButton.performClick(nil)
        try await waitUntil("going back with the button") {
            !page.isLoading && page.canGoForward && page.url == first
        }
        XCTAssertEqual(actions, 1)
        XCTAssertTrue(window.performKeyEquivalent(with: forward))
        try await waitUntil("going forward with the keyboard") {
            !page.isLoading && page.canGoBack && page.url == second
        }
        XCTAssertTrue(window.performKeyEquivalent(with: back))
        try await waitUntil("going back with the keyboard") {
            !page.isLoading && page.canGoForward && page.url == first
        }
        XCTAssertEqual(actions, 3)
        session.returnToAgent()
        assertSuspended()
        try session.beginBrowsing()
        XCTAssertTrue(page.allowsBackForwardNavigationGestures)
        XCTAssertTrue(window.performKeyEquivalent(with: reload))
        XCTAssertEqual(actions, 4)
        page.stopLoading()
        session.begin()
        footer.beginPicking(message: nil, forPrompt: false)
        assertSuspended()
        session.tearDown()
        assertSuspended()
        XCTAssertNil(window.navigate)
    }

    @MainActor
    func testClosingLinkEntryLeavesTheHandoffActiveAndRestoresShortcuts() throws {
        let (window, footer, session) = fixture()
        defer { session.tearDown(); window.close() }
        let escape = try key("\u{1b}", code: 53, modifiers: [], window: window)
        let done = try key("\r", code: 36, modifiers: [.command], window: window)
        let open = try key("l", code: 37, modifiers: [.command], window: window)
        XCTAssertTrue(footer.openLinkButton.performKeyEquivalent(with: open))
        footer.linkField.stringValue = "https://example.invalid/sign-in"
        session.begin(message: "Finish signing in.")
        XCTAssertEqual(footer.linkField.stringValue, "https://example.invalid/sign-in")
        footer.showWebAuthnBlockedNotice(.noSavedPasskey)
        XCTAssertTrue(footer.openExternalButton.isHidden)
        XCTAssertFalse(footer.doneButton.performKeyEquivalent(with: done))
        XCTAssertFalse(footer.cancelButton.performKeyEquivalent(with: escape))
        XCTAssertTrue(footer.linkCloseButton.performKeyEquivalent(with: escape))
        XCTAssertTrue(session.isActive)
        XCTAssertNil(session.result)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(footer.isLinkEntryVisible)
        XCTAssertEqual(footer.linkField.stringValue, "")
        XCTAssertFalse(footer.openExternalButton.isHidden)
        XCTAssertFalse(footer.noticeLabel.isHidden)
        XCTAssertTrue(footer.doneButton.performKeyEquivalent(with: done))
        XCTAssertEqual(session.result?.status, "done")
        XCTAssertEqual(footer.cancelButton.accessibilityLabel(), "Hide")
        XCTAssertEqual(footer.doneButton.accessibilityLabel(), "Returned")
        footer.showLinkEntry(prefill: "https://example.invalid/stale")
        footer.showWebAuthnBlockedNotice()
        XCTAssertFalse(footer.isLinkEntryVisible)
        XCTAssertTrue(footer.noticeLabel.isHidden, "A late diagnostic cannot replace the completion message")
        XCTAssertFalse(footer.submitLink())
        XCTAssertFalse(footer.linkField.isInvalid)
        XCTAssertTrue(footer.cancelButton.performKeyEquivalent(with: escape))
        XCTAssertFalse(window.isVisible)
    }

    @MainActor
    func testCompletionBeforeRegistrationIsCachedAndHideCannotRewriteDone() async throws {
        let (window, footer, session) = fixture()
        defer { session.tearDown(); window.close() }
        try button("Return to agent", in: footer).performClick(nil)
        let completed = await session.waitForCompletion()
        XCTAssertEqual(completed.status, "done")
        XCTAssertTrue(window.isVisible)
        let returned = try button("Returned", in: footer)
        returned.performClick(nil)
        XCTAssertFalse(returned.performKeyEquivalent(with: try key("\r", code: 36, modifiers: [.command], window: window)))
        XCTAssertEqual(session.result, completed)
        let hide = try button("Hide", in: footer)
        XCTAssertTrue(hide.performKeyEquivalent(with: try key("\u{1b}", code: 53, modifiers: [], window: window)))
        XCTAssertFalse(window.isVisible)
        let late = await session.waitForCompletion()
        XCTAssertEqual(late, completed)
    }

    @MainActor
    func testCancelAndNativeCloseHideAndPreserveCancelledAcrossRegistrationRaces() async throws {
        let (window, footer, session) = fixture()
        defer { session.tearDown(); window.close() }
        let waiter = Task { await session.waitForCompletion() }
        await registered(1, in: session)
        let cancel = try button("Cancel", in: footer)
        XCTAssertTrue(cancel.performKeyEquivalent(with: try key("\u{1b}", code: 53, modifiers: [], window: window)))
        let cancelled = await waiter.value
        XCTAssertEqual(cancelled.status, "cancelled")
        XCTAssertFalse(window.isVisible)

        session.begin(message: "Try again")
        window.showOffscreen()
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(try button("Return to agent", in: footer).isEnabled)
        window.performClose(nil)
        let closedBeforeWait = await session.waitForCompletion()
        XCTAssertEqual(closedBeforeWait.status, "cancelled")
        XCTAssertFalse(window.isVisible)
        XCTAssertNotNil(window.contentView, "Closing a handoff must preserve the page/session")
    }

    @MainActor
    func testTeardownReleasesPendingWaitersAndCannotBeginAnotherHandoff() async throws {
        let (window, footer, session) = fixture()
        defer { window.close() }
        let waiter = Task { await session.waitForCompletion() }
        await registered(1, in: session)
        session.tearDown()
        let result = await waiter.value
        XCTAssertEqual(result.status, "cancelled")
        XCTAssertFalse(session.isActive)
        session.begin()
        XCTAssertFalse(session.isActive)
        XCTAssertNil(footer.onDone)
        XCTAssertNil(footer.onCancel)
        XCTAssertNil(footer.onHide)
        XCTAssertNil(footer.onOpenExternal)
    }

    @MainActor
    func testWebAuthnBlockedNoticeSetsStateAndResetsOnNewHandoff() {
        let (window, footer, session) = fixture()
        defer { window.close() }
        XCTAssertFalse(footer.isWebAuthnBlocked)

        footer.showWebAuthnBlockedNotice()
        XCTAssertTrue(footer.isWebAuthnBlocked)

        session.returnToAgent()
        XCTAssertFalse(footer.isWebAuthnBlocked)

        footer.showWebAuthnBlockedNotice()
        XCTAssertTrue(footer.isWebAuthnBlocked)
        session.begin(message: "Fresh handoff")
        XCTAssertFalse(footer.isWebAuthnBlocked)
    }
}
