// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import WebKit
import XCTest
@testable import VaporBrowserUI

final class CreditWindowTests: XCTestCase {
    @MainActor
    func testCheckoutDoesNotAcceptAnotherDestination() {
        XCTAssertEqual(CreditWindow.start.absoluteString, "https://openrouter.ai/settings/credits")
        XCTAssertTrue(CreditWindow.allows(CreditWindow.start, mainFrame: true))
        XCTAssertTrue(CreditWindow.allows(URL(string: "https://checkout.stripe.com/c/pay"), mainFrame: true))
        for input in ["about:blank", "https://openrouter.ai.example.org/", "https://openrouter.ai@other.invalid/",
                      "https://user@openrouter.ai/", "https://openrouter.ai:4430", "http://openrouter.ai/",
                      "file:///tmp/path", "vapor://workspace", "javascript:void(0)", "https://accounts.google.com/"] {
            XCTAssertFalse(CreditWindow.allows(URL(string: input), mainFrame: true), input)
        }
        XCTAssertFalse(CreditWindow.allows(nil, mainFrame: true))
        XCTAssertTrue(CreditWindow.allows(URL(string: "https://issuer.example/challenge"), mainFrame: false))
        XCTAssertFalse(CreditWindow.allows(URL(string: "https://accounts.google.com/"), mainFrame: false))
        XCTAssertFalse(CreditWindow.allows(URL(string: "http://localhost/"), mainFrame: false))
    }

    // spec[verify ui.surfaces.shared]
    @MainActor
    func testTemporaryCheckoutAndRecovery() async throws {
        NativeTestApplication.start()
        let controller = CreditWindow(offscreen: true)
        let second = CreditWindow(offscreen: true)
        let page = controller.page
        let window = controller.window
        XCTAssertFalse(page.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(page.configuration.websiteDataStore === second.page.configuration.websiteDataStore)
        XCTAssertTrue(page.configuration.userContentController.userScripts.isEmpty)
        XCTAssertFalse(page.isInspectable)
        XCTAssertFalse(page.allowsLinkPreview)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.isRestorable)
        var outcomes: [Int32] = []
        controller.finish = { outcomes.append($0) }
        second.finish = { outcomes.append($0) }
        window.orderFront(nil)
        page.loadHTMLString("""
          <!doctype html><style>body{margin:36px 7%;background:#fafafa;color:#27272a;font:16px system-ui}
          h1{font-size:24px} small{color:#555}</style><small>Test account</small>
          <h1>Account credits</h1><p>Review your account before continuing.</p>
          """, baseURL: CreditWindow.start)
        let deadline = Date().addingTimeInterval(8)
        while (page.isLoading || controller.origin.stringValue != "openrouter.ai") && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.origin.stringValue, "openrouter.ai")
        XCTAssertEqual(controller.message.stringValue, "Check the account before paying.")
        try await verify(controller, width: 940, height: 710, "checkout-wide.png")
        try await verify(controller, width: 480, height: 340, "checkout-compact.png")
        controller.webViewWebContentProcessDidTerminate(page)
        XCTAssertEqual(controller.message.stringValue, "Try a different browser to continue.")
        XCTAssertTrue(outcomes.isEmpty)
        try await verify(controller, width: 560, height: 388, "checkout-recovery.png")
        let other = controller.other
        XCTAssertTrue(other.sendAction(other.action, to: other.target))
        XCTAssertEqual(outcomes, [3])
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(page.navigationDelegate)
        XCTAssertNil(page.uiDelegate)
        window.close()
        XCTAssertEqual(outcomes, [3])
        let done = second.done
        XCTAssertTrue(done.sendAction(done.action, to: done.target))
        XCTAssertEqual(outcomes, [3, 0])
    }

    @MainActor
    private func verify(_ controller: CreditWindow, width: CGFloat, height: CGFloat, _ name: String) async throws {
        controller.window.setContentSize(NSSize(width: width, height: height))
        let root = try XCTUnwrap(controller.window.contentView)
        root.layoutSubtreeIfNeeded()
        let page = controller.page
        XCTAssertGreaterThan(page.bounds.height, 180)
        for label in [controller.message, controller.origin] {
            XCTAssertGreaterThanOrEqual(label.bounds.width, label.intrinsicContentSize.width)
        }
        XCTAssertEqual(controller.done.frame.width, 68)
        XCTAssertEqual(controller.other.frame.width, 168)
        for button in [controller.other, controller.done] {
            XCTAssertTrue(root.bounds.contains(button.frame))
            XCTAssertFalse(page.frame.intersects(button.frame))
            XCTAssertTrue(button.isEnabled)
            let frame = try XCTUnwrap(root.superview)
            let box = button.convert(button.bounds, to: frame)
            let hit = frame.hitTest(NSPoint(x: box.midX, y: box.midY))
            XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true)
        }
        guard let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        let bitmap = try NativeCheckpoint(size: root.bounds.size)
        try bitmap.draw(root)
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        let snapshot = try await page.takeSnapshot(configuration: config)
        let pixels = try XCTUnwrap(snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil))
        bitmap.context.draw(pixels, in: page.frame)
        try bitmap.write(to: URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name))
    }
}
