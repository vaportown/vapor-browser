// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import WebKit
import XCTest
import VaporBrowserCore
@testable import VaporBrowserUI

final class HandoffLayoutTests: StatelessPageTestCase {
    // Dispatch the actual target and action, as in the element picker.
    // performClick blocks the offscreen run loop for its highlight animation.
    @MainActor
    private func activate(_ button: NSButton) throws {
        XCTAssertTrue(button.isEnabled)
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(button.sendAction(try XCTUnwrap(button.action), to: button.target))
    }

    // spec[verify ui.design.shared-language]
    @MainActor
    func testHandoffDistinguishesLocalSitesAndDropsThePreviousAddress() {
        NativeTestApplication.start()
        let footer = HandoffFooterView(profile: "work", initialMessage: "Review the report.",
                                       initialURL: URL(string: "http://localhost:3000/report?q=1"))
        func check(_ value: String, line: UInt = #line) {
            XCTAssertEqual(footer.subtitleLabel.stringValue, value, line: line)
            XCTAssertEqual(footer.subtitleLabel.toolTip, value, line: line)
        }
        check("profile: work · http://localhost:3000")
        footer.updateLocation(url: URL(string: "http://localhost:4000/report#chart"))
        check("profile: work · http://localhost:4000")
        footer.showPhoneStatus("Sharing")
        footer.updateLocation(url: URL(string: "https://garden.example:443/roses"))
        check("Sharing · profile: work")
        footer.showPhoneStatus(nil)
        check("profile: work · https://garden.example")
        footer.updateLocation(url: URL(string: "file:///tmp/example.txt"))
        check("profile: work · Local file")
        footer.updateLocation(url: URL(string: "data:text/plain,hello"))
        check("profile: work")
    }

    // spec[verify ui.design.shared-language] spec[ref view.browser.expand]
    @MainActor
    func testSameSiteWindowsKeepTheirProfilesWhileSharingAndAfterDisconnect() throws {
        NativeTestApplication.start()
        let site = "https://studio.example"
        let status = BrowserWatchViewer.Device.iPhone.status(site)
        let link = BrowserSessionLink(sessionId: "wrapper")
        let profiles = ["work", "test"]
        let tabs = profiles.enumerated().map { index, profile in
            let request = SessionBrowserNeed(link: link, kind: "handoff",
                                             requestId: SessionBrowserNeed.digest(of: "request-\(index)"), shared: true)
            let bounds = NSRect(x: -12000, y: -12000, width: index == 0 ? 560 : 1100, height: 388)
            let window = HandoffTestWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let footer = HandoffFooterView(profile: profile, initialMessage: "Review the report.",
                                           initialURL: URL(string: site + "/report?private=1"))
            window.contentView = footer
            footer.onPhone = {}
            footer.showPhoneStatus(status)
            return (window: window, footer: footer, request: request)
        }
        defer { for tab in tabs { tab.window.close() } }
        for index in [1, 0, 1] {
            let target = try XCTUnwrap(SessionBrowserNeed.focusTarget(in: tabs, link: link,
                                                                      requestId: tabs[index].request.requestId) { $0.request })
            target.window.showOffscreen()
            target.footer.layoutSubtreeIfNeeded()
            let label = target.footer.subtitleLabel
            XCTAssertFalse(target.footer.phoneButton.isHidden)
            XCTAssertEqual(target.footer.phoneButton.title, "Stop sharing")
            assertActionsInside(target.footer)
            XCTAssertFalse(label.isHidden)
            XCTAssertGreaterThanOrEqual(label.frame.width + 0.5, label.intrinsicContentSize.width)
            XCTAssertEqual(label.stringValue, "\(status) · profile: \(profiles[index])")
            XCTAssertEqual(label.toolTip, label.stringValue)
            XCTAssertFalse(label.stringValue.contains("private"))
        }
        let first = tabs[0].footer
        first.showPhoneStatus(nil)
        first.showPhoneMessage("Sharing ended.")
        XCTAssertEqual(first.subtitleLabel.stringValue, "Sharing ended. · profile: work")
        XCTAssertEqual(tabs[1].footer.subtitleLabel.stringValue, "\(status) · profile: test")
        first.updateLocation(url: URL(string: site + "/next"))
        XCTAssertEqual(first.subtitleLabel.stringValue, "profile: work · \(site)")
    }

    @MainActor
    func testFooterRemeasuresChangedContentAtTheSameWidth() {
        NativeTestApplication.start()
        let footer = HandoffFooterView(profile: "fixture", initialMessage: "Review this page.")
        func check(_ width: CGFloat, line: UInt = #line) -> CGFloat {
            let height = footer.fittingHeight(forWidth: width)
            let beside = footer.actionsBesideText(forWidth: width)
            footer.invalidateIntrinsicContentSize()
            XCTAssertEqual(height, footer.fittingHeight(forWidth: width), line: line)
            XCTAssertEqual(beside, footer.actionsBesideText(forWidth: width), line: line)
            return height
        }
        let short = check(560)
        footer.updateMessage(String(repeating: "Review the weekly report. ", count: 12))
        let long = check(560)
        XCTAssertGreaterThan(long, short)
        XCTAssertLessThan(check(1280), long)
        XCTAssertEqual(check(560), long)
        footer.updateMessage("Review this page.")
        XCTAssertEqual(check(560), short)
        footer.showWebAuthnBlockedNotice()
        XCTAssertGreaterThan(check(560), short)
        footer.clearWebAuthnNotice()
        XCTAssertEqual(check(560), short)
        footer.beginPicking(message: "Review this page.", forPrompt: true)
        let picking = check(560)
        XCTAssertGreaterThan(picking, short)
        footer.finishHandoff(status: "done")
        XCTAssertLessThan(check(560), picking)
        footer.beginHandoff(message: "Review this page.")
        XCTAssertEqual(check(560), short)
    }

    @MainActor
    func testVerificationPageAndHandoffControlsRemainUsable() async throws {
        let page = takePage(.handoff)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/verify"))
        let window = HandoffTestWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 650),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let footer = installHandoffContentView(
            in: window, webView: page, profile: "fixture",
            initialMessage: "Complete verification above, then choose Return to agent.",
            initialURL: url
        )
        let session = HandoffSession(window: window, footer: footer) { [weak page] status in
            HandoffResult(status: status, tabId: "tab_fixture", url: page?.url?.absoluteString ?? "", title: page?.title ?? "")
        }
        defer { session.tearDown(); window.close() }
        session.begin(message: "Complete verification above, then choose Return to agent.")
        window.showOffscreen()
        window.contentView?.layoutSubtreeIfNeeded()
        let html = """
        <!doctype html><html><meta name="viewport" content="width=device-width">
        <style>body{margin:0;background:#f4f3ef;color:#222;font:16px -apple-system}
        main{margin:60px auto;padding:30px;max-width:420px}h1{font-size:28px}
        input,button{font:inherit;padding:12px;border:1px solid #999;border-radius:6px}
        button{background:#263943;color:white;cursor:pointer}p{line-height:1.6}
        @media(max-height:400px) {
            main{margin:0 auto;padding:12px 20px}
            h1{font-size:22px;margin:8px 0}
            p{margin:8px 0;line-height:1.35}
        }
        </style><main><p>Vapor Browser · verification preview</p><h1>Verify your sign-in</h1>
        <p>The webpage stays visible above the handoff controls.</p>
        <form onsubmit="event.preventDefault();document.querySelector('#result').textContent='Verification complete'">
        <label>Confirmation code<br><input id="code" value="123456" size="10"></label>
        <button type="submit">Verify</button></form><p id="result">Waiting for your confirmation</p></main></html>
        """
        try await loadPage(page, description: "New verification document") {
            page.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
        }
        XCTAssertEqual(page.url, url)
        XCTAssertFalse(page.isLoading)
        let fresh = try await page.evaluateJavaScript("""
            typeof window.clicks === 'undefined' && typeof window.reads === 'undefined'
                && document.querySelector('#result').textContent === 'Waiting for your confirmation'
            """)
        XCTAssertEqual(fresh as? Bool, true)
        let initialText = try evaluate("document.querySelector('h1').textContent", page: page) as? String
        XCTAssertEqual(initialText, "Verify your sign-in")
        try capture(page: page, footer: footer, name: "01-verification-page.png")

        window.setContentSize(NSSize(width: 560, height: 388))
        footer.updateMessage("Complete verification, then choose Return to agent.")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(footer.actionsBesideText(forWidth: 560), "Narrow windows move the actions below the text")
        XCTAssertEqual(footer.frame.height, footer.fittingHeight(forWidth: 560), accuracy: 0.5)
        XCTAssertEqual(page.frame.height, 388 - footer.frame.height, accuracy: 0.5)
        XCTAssertGreaterThan(page.frame.height, 388 * 0.65)
        assertTextFullyVisible(footer)
        let verification = try XCTUnwrap(try evaluate("""
        (() => {
          document.querySelector('button').click()
          const result = document.querySelector('#result')
          const rect = result.getBoundingClientRect()
          return {text: result.textContent, visible: rect.top >= 0 && rect.bottom <= window.innerHeight}
        })()
        """, page: page) as? [String: Any])
        XCTAssertEqual(verification["text"] as? String, "Verification complete")
        XCTAssertEqual(verification["visible"] as? Bool, true, "The compact preview must show the outcome above the footer")
        try capture(page: page, footer: footer, name: "02-small-window-verified.png")

        let done = try XCTUnwrap(buttons(in: footer).first { $0.title == "Return to agent" })
        let cancel = try XCTUnwrap(buttons(in: footer).first { $0.title == "Cancel" })
        for button in [done, cancel] {
            let frame = button.convert(button.bounds, to: footer)
            XCTAssertTrue(footer.bounds.contains(frame), "Handoff actions must fit inside the footer")
        }
        try activate(done)
        let completed = try XCTUnwrap(session.result)
        XCTAssertEqual(completed.status, "done")
        XCTAssertTrue(window.isVisible, "Returning control must leave the same page window open")
        XCTAssertFalse(footer.isHandoffActive)
        XCTAssertFalse(done.isEnabled)
        XCTAssertTrue(done.isHidden, "Hide is the only action after return")
        XCTAssertEqual(cancel.title, "Hide")
        XCTAssertEqual(try evaluate("document.querySelector('#result').textContent", page: page) as? String, "Verification complete")
        try capture(page: page, footer: footer, name: "03-returned-page-open.png")

        try activate(cancel)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(session.result, completed)
        session.begin(message: "Review the page, or Cancel to return without completing verification.")
        window.showOffscreen()
        try activate(cancel)
        let cancelled = try XCTUnwrap(session.result)
        XCTAssertEqual(cancelled.status, "cancelled")
        XCTAssertFalse(window.isVisible)
        session.begin(message: "The same page is ready for another handoff.")
        window.showOffscreen()
        window.setContentSize(NSSize(width: 900, height: 650))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.isVisible)
        XCTAssertLessThan(window.frame.maxX, 0, "Synthetic windows stay offscreen")
        XCTAssertEqual(try evaluate("document.querySelector('#result').textContent", page: page) as? String, "Verification complete")
        try capture(page: page, footer: footer, name: "04-cancel-recovery.png")
    }

    @MainActor
    func testFooterKeepsPageUsableAcrossWindowResizes() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 928),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = NativeTestApplication.statelessPages
        let page = WKWebView(frame: .zero, configuration: config)
        let footer = installHandoffContentView(
            in: window, webView: page, profile: "fixture",
            initialMessage: "Complete verification, then choose Return to agent."
        )

        for size in [NSSize(width: 1280, height: 928), NSSize(width: 640, height: 480), NSSize(width: 900, height: 650)] {
            window.setContentSize(size)
            let container = try XCTUnwrap(window.contentView)
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(footer.frame.height, footer.fittingHeight(forWidth: size.width), accuracy: 0.5)
            XCTAssertEqual(page.frame.height, size.height - footer.frame.height, accuracy: 0.5)
            XCTAssertEqual(page.frame.minY, footer.frame.maxY, accuracy: 0.5)
            XCTAssertGreaterThan(page.frame.height, size.height * 0.8)
            XCTAssertFalse(container.hasAmbiguousLayout)
            XCTAssertFalse(page.hasAmbiguousLayout)
            XCTAssertFalse(footer.hasAmbiguousLayout)
        }
    }

    // spec[ref view.browser.embedded] spec[ref session.live.revocation]
    @MainActor
    func testReadOnlyWatchKeepsStopSharingVisibleAndRestoresHandoff() throws {
        NativeTestApplication.start()
        let window = HandoffTestWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 1100, height: 388),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 388))
        let origin = "https://studio.example"
        let footer = HandoffFooterView(profile: "fixture", initialMessage: "Review the weekly report.",
                                       initialURL: URL(string: origin + "/report"))
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        var stops = 0
        footer.onPhone = { [weak footer] in
            stops += 1
            footer?.showPhoneStatus(nil)
        }
        footer.showPhoneStatus(BrowserWatchViewer.Device.iPhone.status(origin))
        for width in [1100, 560] {
            window.setContentSize(NSSize(width: width, height: 388))
            content.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(footer.allowsNavigation)
            XCTAssertEqual(footer.subtitleLabel.stringValue, "Read-only on iPhone · https://studio.example · profile: fixture")
            XCTAssertGreaterThanOrEqual(footer.subtitleLabel.frame.width + 0.5, footer.subtitleLabel.intrinsicContentSize.width)
            XCTAssertFalse(footer.subtitleLabel.isHidden)
            XCTAssertEqual(footer.phoneButton.title, "Stop sharing")
            XCTAssertEqual(footer.phoneButton.keyEquivalent, "\u{1b}")
            XCTAssertFalse(footer.phoneButton.isHidden)
            XCTAssertTrue(footer.cancelButton.isHidden)
            XCTAssertTrue(footer.doneButton.isHidden)
            XCTAssertTrue(footer.openLinkButton.isHidden)
            assertActionsInside(footer)
            assertTextFullyVisible(footer)
            try captureFooter(footer, name: "footer-watch-\(width).png")
        }
        try activate(footer.phoneButton)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(stops, 1)
        XCTAssertTrue(footer.allowsNavigation)
        XCTAssertEqual(footer.phoneButton.title, "iPhone")
        XCTAssertEqual(footer.cancelButton.keyEquivalent, "\u{1b}")
        XCTAssertFalse(footer.doneButton.isHidden)
        XCTAssertFalse(footer.cancelButton.isHidden)
        XCTAssertFalse(footer.subtitleLabel.stringValue.contains("Read-only"))
        assertActionsInside(footer)
        assertTextFullyVisible(footer)
        try captureFooter(footer, name: "footer-watch-stopped-560.png")

        let mac = BrowserWatchViewer.Device.mac
        XCTAssertEqual(mac.title, "Let your paired Mac watch?")
        XCTAssertTrue(mac.detail(origin).contains("Your paired Mac can see " + origin))
        XCTAssertFalse(mac.detail(origin).contains("iPhone"))
        footer.showPhoneStatus(mac.status(origin))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(footer.subtitleLabel.stringValue, "Read-only on Mac · https://studio.example · profile: fixture")
        XCTAssertEqual(footer.phoneButton.title, "Stop sharing")
        assertActionsInside(footer)
        assertTextFullyVisible(footer)
        try captureFooter(footer, name: "footer-watch-mac-560.png")
        try activate(footer.phoneButton)
        XCTAssertEqual(stops, 2)
        XCTAssertTrue(footer.allowsNavigation)

        XCTAssertTrue(footer.watchButton.isHidden)
        footer.onMacWatch = { [weak footer] in footer?.showPhoneStatus("Waiting for Vapor · " + origin) }
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(footer.watchButton.isHidden)
        XCTAssertEqual(footer.phoneButton.title, "iPhone")
        XCTAssertTrue(footer.watchButton.keyEquivalent.isEmpty)
        assertActionsInside(footer)
        assertTextFullyVisible(footer)
        try captureFooter(footer, name: "footer-watch-choice-560.png")
        try activate(footer.watchButton)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(footer.watchButton.isHidden)
        XCTAssertEqual(footer.phoneButton.title, "Stop sharing")
        XCTAssertEqual(footer.phoneButton.keyEquivalent, "\u{1b}")
        assertActionsInside(footer)
        assertTextFullyVisible(footer)
        try captureFooter(footer, name: "footer-watch-waiting-560.png")
        let waitingHeight = footer.frame.height
        footer.showPhoneStatus("Read-only in Vapor · " + origin)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(footer.frame.height, waitingHeight)
        XCTAssertGreaterThanOrEqual(footer.subtitleLabel.frame.width + 0.5, footer.subtitleLabel.intrinsicContentSize.width)
        assertActionsInside(footer)
        assertTextFullyVisible(footer)
        try captureFooter(footer, name: "footer-watch-local-560.png")
        try activate(footer.phoneButton)
        XCTAssertEqual(stops, 3)
        XCTAssertFalse(footer.watchButton.isHidden)
        XCTAssertTrue(footer.allowsNavigation)
    }

    @MainActor
    func testLongInstructionWrapsInsteadOfTruncating() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 1280, height: 928),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let page = WKWebView(frame: .zero, configuration: nonPersistentConfiguration())
        let instruction = "Sign in to Claude as the account you use for this harness, then open Settings, choose Usage, "
            + "and confirm the weekly limit shows before you choose Return to agent. Choose a sign-in option on the page."
        let footer = installHandoffContentView(in: window, webView: page, profile: "fixture", initialMessage: instruction)

        for size in [NSSize(width: 1280, height: 928), NSSize(width: 900, height: 650), NSSize(width: 560, height: 388)] {
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(footer.messageLabel.stringValue, instruction)
            assertTextFullyVisible(footer)
            assertActionsInside(footer)
            XCTAssertEqual(page.frame.height + footer.frame.height, size.height, accuracy: 0.5)
            XCTAssertFalse(footer.hasAmbiguousLayout)
            try captureFooter(footer, name: "footer-long-\(Int(size.width)).png")
        }
        window.setContentSize(NSSize(width: 1280, height: 928))
        window.contentView?.layoutSubtreeIfNeeded()
        let wide = footer.frame.height
        window.setContentSize(NSSize(width: 560, height: 388))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(footer.frame.height, wide, "Narrow windows grow the footer instead of cutting text")
    }

    @MainActor
    func testVeryLongInstructionTakesTheArrangementThatShowsItWhole() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 650),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let page = WKWebView(frame: .zero, configuration: nonPersistentConfiguration())
        let sentence = "Sign in with the account named in the agent's request and confirm the code on your phone. "
        let footer = installHandoffContentView(in: window, webView: page, profile: "fixture",
                                               initialMessage: String(repeating: sentence, count: 5))
        for width in stride(from: 700, through: 1000, by: 50) {
            window.setContentSize(NSSize(width: CGFloat(width), height: 650))
            window.contentView?.layoutSubtreeIfNeeded()
            if !footer.actionsBesideText(forWidth: CGFloat(width)) { continue }
            assertTextFullyVisible(footer)
        }
        window.setContentSize(NSSize(width: 800, height: 650))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(footer.actionsBesideText(forWidth: 800), "Beside would cut this instruction; below shows it")
        assertTextFullyVisible(footer)
    }

    /// spec[verify ui.action.primary]
    @MainActor
    func testPasskeyOfferKeepsReturnAndPhoneSharingSeparate() async throws {
        NativeTestApplication.start()
        let window = NSWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 388),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let page = WKWebView(frame: .zero, configuration: nonPersistentConfiguration())
        let footer = installHandoffContentView(
            in: window, webView: page, profile: "work", initialMessage: "Sign in, then choose Return to agent."
        )
        footer.updateLocation(url: URL(string: "https://shop.example.test/signin"))
        var shares = 0
        footer.onPhone = { shares += 1 }
        footer.onBack = {}
        footer.canGoBack = true
        footer.showEmbeddedSignInHelp(true)
        XCTAssertTrue(footer.passkeyButton.isHidden)
        let choice = Task { try await footer.offerPasskey() }
        defer { choice.cancel() }
        for _ in 0..<200 where footer.passkeyButton.isHidden { try await Task.sleep(for: .milliseconds(5)) }
        guard !footer.passkeyButton.isHidden else { return XCTFail("Expected an offer for the pending request.") }
        XCTAssertTrue(footer.noticeLabel.isHidden, "A request has arrived. Hide the explanation for a missing request.")
        for width in [560, 640, 900, 1100] {
            window.setContentSize(NSSize(width: width, height: 388))
            window.contentView?.layoutSubtreeIfNeeded()
            for button in [footer.passkeyButton, footer.backButton, footer.doneButton, footer.cancelButton,
                           footer.phoneButton, footer.openLinkButton] {
                XCTAssertFalse(button.isHidden)
                XCTAssertTrue(button.isEnabled)
            }
            assertTextFullyVisible(footer)
            assertActionsInside(footer)
            if width == 560 || width == 1100 {
                try captureFooter(footer, name: "footer-offer-\(width).png")
            }
        }
        footer.onMacWatch = { XCTFail("A passkey offer must not open Watch.") }
        window.setContentSize(NSSize(width: 560, height: 388))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(footer.watchButton.isHidden)
        XCTAssertFalse(footer.passkeyButton.isHidden)
        XCTAssertGreaterThanOrEqual(footer.backButton.frame.minX, 16)
        assertActionsInside(footer)
        assertTextFullyVisible(footer)
        footer.onMacWatch = nil
        footer.navigationSuspended = true
        XCTAssertTrue(footer.passkeyButton.isHidden)
        footer.navigationSuspended = false
        footer.showPhoneStatus("Sharing this tab")
        XCTAssertTrue(footer.passkeyButton.isHidden)
        footer.showPhoneStatus(nil)
        XCTAssertFalse(footer.passkeyButton.isHidden)
        footer.passkeyButton.performClick(nil)
        try await choice.value
        XCTAssertEqual(shares, 0)
        XCTAssertTrue(footer.passkeyButton.isHidden)
        XCTAssertTrue(footer.isHandoffActive)
    }

    @MainActor
    func testPasskeyNoticeKeepsTheAgentInstructionVisible() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 650),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let page = WKWebView(frame: .zero, configuration: nonPersistentConfiguration())
        let footer = installHandoffContentView(in: window, webView: page, profile: "fixture",
                                               initialMessage: "Sign in, then choose Return to agent.")
        window.contentView?.layoutSubtreeIfNeeded()
        let before = footer.frame.height

        footer.showWebAuthnBlockedNotice()
        XCTAssertTrue(footer.noticeLabel.stringValue.contains("option on the page"))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(footer.isWebAuthnBlocked)
        XCTAssertEqual(footer.messageLabel.stringValue, "Sign in, then choose Return to agent.")
        XCTAssertFalse(footer.noticeLabel.isHidden)
        XCTAssertFalse(footer.openExternalButton.isHidden)
        XCTAssertGreaterThan(footer.frame.height, before)
        assertTextFullyVisible(footer)
        assertActionsInside(footer)
        try captureFooter(footer, name: "footer-passkey-900.png")
        window.setContentSize(NSSize(width: 560, height: 388))
        window.contentView?.layoutSubtreeIfNeeded()
        assertTextFullyVisible(footer)
        assertActionsInside(footer)
        try captureFooter(footer, name: "footer-passkey-560.png")
        // A silent frame gets help without claiming a failed request, offering
        // to open a different browser, or hiding the person's instructions.
        footer.clearWebAuthnNotice()
        var requests = 0
        footer.onBack = { requests += 1 }
        footer.onPhone = {}
        for width in [560, 900] {
            window.setContentSize(NSSize(width: width, height: 388))
            footer.showEmbeddedSignInHelp(true)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(footer.isWebAuthnBlocked)
            XCTAssertTrue(footer.openExternalButton.isHidden)
            XCTAssertFalse(footer.phoneButton.isHidden)
            XCTAssertTrue(footer.noticeLabel.stringValue.contains("reload"))
            XCTAssertFalse(footer.noticeLabel.isHidden)
            assertTextFullyVisible(footer)
            assertActionsInside(footer)
            footer.canGoBack = true
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(footer.backButton.isHidden)
            XCTAssertTrue(footer.noticeLabel.stringValue.contains("Back (⌘[)"))
            XCTAssertTrue(footer.noticeLabel.stringValue.contains("If this step repeats, choose Cancel."))
            footer.navigationSuspended = true
            XCTAssertTrue(footer.backButton.isHidden)
            XCTAssertTrue(footer.noticeLabel.isHidden)
            footer.navigationSuspended = false
            XCTAssertFalse(footer.noticeLabel.isHidden)
            XCTAssertTrue(footer.noticeLabel.stringValue.contains("Back (⌘[)"))
            assertTextFullyVisible(footer)
            assertActionsInside(footer)
            try captureFooter(footer, name: "footer-embedded-\(width).png")
            let beforeClick = requests
            try activate(footer.backButton)
            XCTAssertEqual(requests, beforeClick + 1)
            footer.showLinkEntry()
            XCTAssertTrue(footer.noticeLabel.isHidden)
            footer.hideLinkEntry()
            XCTAssertFalse(footer.noticeLabel.isHidden)
            footer.canGoBack = false
            footer.clearWebAuthnNotice()
            XCTAssertTrue(footer.noticeLabel.isHidden)
        }
        footer.onBack = nil
        footer.onPhone = nil
        window.setContentSize(NSSize(width: 560, height: 388))
        footer.showEmbeddedSignInHelp(true)
        // A passkey this profile lacks: the notice says why and keeps a way out.
        footer.showWebAuthnBlockedNotice(.noSavedPasskey)
        XCTAssertTrue(footer.noticeLabel.stringValue.contains("option on the page"))
        window.contentView?.layoutSubtreeIfNeeded()
        footer.showEmbeddedSignInHelp(true)
        XCTAssertEqual(footer.webAuthnNotice, .noSavedPasskey)
        footer.navigationSuspended = true
        XCTAssertFalse(footer.noticeLabel.isHidden)
        footer.navigationSuspended = false
        XCTAssertTrue(footer.noticeLabel.stringValue.contains("isn't saved in this profile"))
        XCTAssertFalse(footer.openExternalButton.isHidden)
        assertTextFullyVisible(footer)
        assertActionsInside(footer)
        try captureFooter(footer, name: "footer-passkey-missing-560.png")
        footer.showWebAuthnBlockedNotice(.needsPerson)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(footer.openExternalButton.isHidden)
        assertTextFullyVisible(footer)
        // An unsupported embedded sign-in offers another route.
        footer.showWebAuthnBlockedNotice(.frame)
        XCTAssertTrue(footer.noticeLabel.stringValue.contains("option on the page"))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(footer.noticeLabel.stringValue, HandoffFooterView.framePasskeyNotice)
        XCTAssertFalse(footer.openExternalButton.isHidden)
        assertTextFullyVisible(footer)
        assertActionsInside(footer)
        window.setContentSize(NSSize(width: 900, height: 650))
        window.contentView?.layoutSubtreeIfNeeded()

        footer.beginHandoff(message: "Review this page, then choose Return to agent.")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(footer.noticeLabel.isHidden)
        XCTAssertTrue(footer.openExternalButton.isHidden)
        XCTAssertEqual(footer.frame.height, before, accuracy: 0.5)
    }

    // spec[verify ui.action.primary] spec[verify ui.design.shared-language]
    @MainActor
    func testOpenLinkLoadsAPastedSignInLinkInTheSameWindow() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 388),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let page = WKWebView(frame: .zero, configuration: nonPersistentConfiguration())
        let footer = installHandoffContentView(in: window, webView: page, profile: "fixture",
                                               initialMessage: "Sign in, then choose Return to agent.",
                                               initialURL: URL(string: "https://example.invalid/login"))
        var opened: [URL] = []
        footer.onOpenLink = { opened.append($0) }
        window.contentView?.layoutSubtreeIfNeeded()
        let closedHeight = footer.frame.height
        XCTAssertFalse(footer.openLinkButton.isHidden)
        XCTAssertEqual(footer.cancelButton.keyEquivalent, "\u{1b}")

        footer.showLinkEntry(prefill: "not a link")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(footer.isLinkEntryVisible)
        XCTAssertEqual(footer.linkField.stringValue, "", "Only a web link is filled in")
        XCTAssertEqual(footer.cancelButton.keyEquivalent, "")
        XCTAssertEqual(footer.linkCloseButton.keyEquivalent, "\u{1b}")
        XCTAssertEqual(buttons(in: footer).filter { !$0.isHidden }.map(\.title).sorted(), ["Close", "Open link"])
        XCTAssertEqual(footer.linkOpenButton.layer?.backgroundColor, BrowserSurface.ink.cgColor)
        XCTAssertEqual(footer.linkCloseButton.layer?.backgroundColor, BrowserSurface.field.cgColor)
        XCTAssertNotNil(footer.linkField.accessibilityLabel())
        let hint = try XCTUnwrap(footer.linkField.placeholderAttributedString)
        XCTAssertLessThanOrEqual(hint.size().width, footer.linkField.bounds.width - 18)
        XCTAssertLessThan(footer.linkCloseButton.frame.maxX, footer.linkOpenButton.frame.minX)
        XCTAssertLessThanOrEqual(footer.frame.height, closedHeight + 38, "The editor replaces the parent actions")
        assertActionsInside(footer)
        for control in [footer.linkField, footer.linkOpenButton, footer.linkCloseButton] as [NSView] {
            XCTAssertTrue(footer.bounds.contains(control.frame), "Link row stays inside the footer")
        }

        try captureFooter(footer, name: "footer-link-entry-560.png")
        footer.linkField.stringValue = "someone@example.com"
        XCTAssertFalse(footer.submitLink(), "An email address is not opened as a site")
        footer.linkField.stringValue = "this is not a link"
        XCTAssertFalse(footer.submitLink())
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(footer.frame.height, footer.fittingHeight(forWidth: footer.frame.width), accuracy: 0.5,
                       "A longer profile line re-measures the footer")
        assertActionsInside(footer)
        try captureFooter(footer, name: "footer-link-error-560.png")
        XCTAssertTrue(footer.isLinkEntryVisible)
        XCTAssertEqual(footer.subtitleLabel.stringValue, HandoffFooterView.invalidLinkMessage)
        XCTAssertLessThanOrEqual(footer.subtitleLabel.intrinsicContentSize.width, footer.subtitleLabel.bounds.width)
        XCTAssertTrue(opened.isEmpty)

        footer.linkField.stringValue = "  example.invalid/magic-link#one-time:code=  "
        XCTAssertTrue(footer.submitLink())
        XCTAssertEqual(opened.map(\.absoluteString), ["https://example.invalid/magic-link#one-time:code="])
        XCTAssertFalse(footer.isLinkEntryVisible)
        XCTAssertEqual(footer.cancelButton.keyEquivalent, "\u{1b}")
        XCTAssertEqual(footer.subtitleLabel.stringValue, "profile: fixture · https://example.invalid")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(footer.frame.height, closedHeight, accuracy: 0.5)

        footer.showLinkEntry(prefill: "https://example.invalid/verify?token=abc")
        XCTAssertEqual(footer.linkField.stringValue, "https://example.invalid/verify?token=abc")
        window.setContentSize(NSSize(width: 1100, height: 700))
        window.contentView?.layoutSubtreeIfNeeded()
        try captureFooter(footer, name: "footer-link-entry-1100.png")
        footer.finishHandoff(status: "done")
        XCTAssertFalse(footer.isLinkEntryVisible)
        XCTAssertTrue(footer.openLinkButton.isHidden)
    }

    @MainActor
    func testBackButtonAndClearNoticeStayWithinBoundsAtMinimumWidth() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 388),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let page = WKWebView(frame: .zero, configuration: nonPersistentConfiguration())
        let footer = installHandoffContentView(
            in: window, webView: page, profile: "fixture",
            initialMessage: "Sign in, then choose Return to agent.",
            initialURL: URL(string: "https://example.invalid/two-factor")
        )
        XCTAssertEqual(footer.backButton.frame.width, footer.backButton.intrinsicContentSize.width,
                       "Hidden Back needs its symbol width before the first layout pass.")
        var backClicks = 0
        footer.onBack = { backClicks += 1 }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(footer.backButton.isHidden, "Back stays hidden when there is no history entry.")

        footer.canGoBack = true
        footer.showWebAuthnBlockedNotice(.frame)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(footer.backButton.isHidden)
        XCTAssertFalse(footer.openExternalButton.isHidden)
        assertTextFullyVisible(footer)
        assertActionsInside(footer)
        XCTAssertFalse(footer.hasAmbiguousLayout)

        XCTAssertTrue(footer.noticeLabel.stringValue.contains("⌘["))
        try captureFooter(footer, name: "footer-frame-back-560.png")
        window.setContentSize(NSSize(width: 1100, height: 700))
        window.contentView?.layoutSubtreeIfNeeded()
        assertTextFullyVisible(footer)
        assertActionsInside(footer)
        try captureFooter(footer, name: "footer-frame-back-1100.png")
        try activate(footer.backButton)
        XCTAssertEqual(backClicks, 1)

        footer.showLinkEntry()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(footer.backButton.isHidden, "Link entry owns the action row.")
        footer.hideLinkEntry()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(footer.backButton.isHidden)

        footer.clearWebAuthnNotice()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(footer.isWebAuthnBlocked)
        XCTAssertTrue(footer.noticeLabel.isHidden)
        XCTAssertTrue(footer.openExternalButton.isHidden)
    }

    @MainActor
    private func nonPersistentConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = NativeTestApplication.statelessPages
        return config
    }

    /// Every label is as tall as its text needs at its width: nothing is truncated.
    @MainActor
    private func assertTextFullyVisible(_ footer: HandoffFooterView, file: StaticString = #filePath, line: UInt = #line) {
        for label in [footer.messageLabel, footer.noticeLabel] where !label.isHidden {
            let needed = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width,
                                                                height: .greatestFiniteMagnitude)).height
            XCTAssertGreaterThanOrEqual(label.frame.height + 0.5, needed, "\(label.stringValue.prefix(40)) is cut off",
                                        file: file, line: line)
            XCTAssertTrue(footer.bounds.contains(label.frame), "Text stays inside the footer", file: file, line: line)
        }
    }

    @MainActor
    private func assertActionsInside(_ footer: HandoffFooterView, file: StaticString = #filePath, line: UInt = #line) {
        let visible = buttons(in: footer).filter { !$0.isHidden }
        for button in visible {
            XCTAssertTrue(footer.bounds.contains(button.frame), "\(button.title) fits inside the footer", file: file, line: line)
            for label in [footer.messageLabel, footer.noticeLabel, footer.subtitleLabel] where !label.isHidden {
                XCTAssertFalse(button.frame.intersects(label.frame), "\(button.title) overlaps text", file: file, line: line)
            }
        }
        for (index, first) in visible.enumerated() {
            for second in visible.dropFirst(index + 1) {
                XCTAssertFalse(first.frame.intersects(second.frame), "\(first.title) overlaps \(second.title)", file: file, line: line)
            }
        }
    }

    @MainActor
    private func buttons(in view: NSView) -> [NSButton] {
        view.subviews.flatMap { child in
            (child as? NSButton).map { [$0] } ?? buttons(in: child)
        }
    }

    @MainActor
    private func capture(page: WKWebView, footer: HandoffFooterView, name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        // Match the dark padding inside Verify at its current position. A
        // white backing surface or a previous viewport must not pass.
        let point = try XCTUnwrap(try evaluate("""
        (() => {
          const r = document.querySelector("button").getBoundingClientRect()
          return [(r.left + 7) / innerWidth, (r.top + r.height / 2) / innerHeight]
        })()
        """, page: page) as? [Double])
        let deadline = Date().addingTimeInterval(5)
        let configuration = WKSnapshotConfiguration()
        // Only wait for a new display frame if the offscreen page has not painted yet.
        configuration.afterScreenUpdates = false
        var pagePixels: CGImage
        repeat {
            var snapshot: Result<NSImage, Error>?
            page.takeSnapshot(with: configuration) { image, error in
                if let error { snapshot = .failure(error) }
                else if let image { snapshot = .success(image) }
            }
            while snapshot == nil && Date() < deadline { serviceWebKit(until: deadline) }
            let image = try XCTUnwrap(snapshot).get()
            pagePixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let sample = CGRect(x: floor(point[0] * Double(pagePixels.width)),
                                y: floor(point[1] * Double(pagePixels.height)), width: 1, height: 1)
            let pixel = try XCTUnwrap(pagePixels.cropping(to: sample))
            let color = try XCTUnwrap(NSBitmapImageRep(cgImage: pixel).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
            // The fixture's dark blue button is distinct from its gray text
            // and light background even after display profile conversion.
            if color.blueComponent < 0.45, color.blueComponent > color.greenComponent,
               color.greenComponent > color.redComponent + 0.03 { break }
            guard !configuration.afterScreenUpdates, Date() < deadline else {
                return XCTFail("WebKit did not paint Verify at its current position.")
            }
            configuration.afterScreenUpdates = true
        } while true
        let bitmap = try NativeCheckpoint(size: NSSize(width: page.frame.width, height: page.frame.height + footer.frame.height))
        bitmap.context.draw(pagePixels, in: NSRect(x: 0, y: footer.frame.height, width: page.frame.width, height: page.frame.height))
        try bitmap.draw(footer)
        try bitmap.write(to: URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name))
    }

    @MainActor
    private func captureFooter(_ footer: HandoffFooterView, name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        let bitmap = try NativeCheckpoint(size: footer.frame.size)
        try bitmap.draw(footer)
        try bitmap.write(to: URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name))
    }

    @MainActor
    private func serviceWebKit(until deadline: Date) {
        // Recheck the callback immediately after each event. Keep a short
        // upper bound for callbacks that do not wake a run-loop source.
        _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.01)))
    }

    @MainActor
    private func evaluate(_ script: String, page: WKWebView) throws -> Any? {
        var result: Result<Any?, Error>?
        page.evaluateJavaScript(script) { value, error in
            if let error { result = .failure(error) }
            else { result = .success(value) }
        }
        let deadline = Date().addingTimeInterval(5)
        while result == nil && Date() < deadline { serviceWebKit(until: deadline) }
        return try XCTUnwrap(result).get()
    }
}
