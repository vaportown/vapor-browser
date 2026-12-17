// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporBrowserUI
import WebKit
import XCTest

@MainActor
final class WorkflowDocumentTests: XCTestCase {
    private var stage = "load synthetic page"

    func testWebKitDemonstrationCompilesAndReplaysInTheSameDocument() async {
        do {
            try await exerciseDemonstration()
        } catch {
            let detail = error as NSError
            XCTFail("Workflow stage '\(stage)': \(detail.domain) \(detail.code) — \(detail.localizedDescription) \(detail.userInfo)")
        }
    }

    private func exerciseDemonstration() async throws {
        NativeTestApplication.start()
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 620, height: 430),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let config = WKWebViewConfiguration()
        config.websiteDataStore = NativeTestApplication.statelessPages
        let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 620, height: 430), configuration: config)
        window.contentView = page
        window.showOffscreen()
        defer { page.stopLoading(); window.close() }
        let url = URL(string: "https://example.invalid/workflow")!
        let loaded = expectation(description: "synthetic HTTPS document loaded")
        let navigation = PageLoad(loaded)
        page.navigationDelegate = navigation
        page.loadSimulatedRequest(URLRequest(url: url), responseHTML: """
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
            <style>
              body{margin:36px;color:#202225;background:#f6f4ee;font:16px -apple-system}
              input,button{font:inherit;padding:10px;border:1px solid #777;border-radius:6px}
              h1{font-size:24px} input{display:block;margin:8px 0 18px} #confirm{background:#263943;color:white}
            </style>
            <h1>Catalog</h1>
            <label for="query">Search catalog</label><input id="query" spellcheck="false" autocorrect="off" autocomplete="off">
            <button id="unused">Preview</button>
            <button id="confirm">Add item</button>
            <script>
              document.addEventListener("input", e => { if (e.isTrusted) document.body.dataset.typed = "yes" })
              document.querySelector("#confirm").addEventListener("click", e => {
                if (e.isTrusted) document.body.dataset.clicked = "yes"
              })
            </script>
            """)
        // A page load gets the same 5 s bound as the browser window tests.
        await fulfillment(of: [loaded], timeout: 5)
        stage = "start isolated recorder"
        let recorder = WorkflowDocument(page)
        try await recorder.begin(recording: true, expectedURL: url.absoluteString)
        // A page-dispatched click cannot add an action to a demonstration. Route
        // the actual edit through AppKit's text input responder into WebKit.
        stage = "send AppKit text input"
        _ = window.makeFirstResponder(page)
        _ = try await page.evaluateJavaScript("document.querySelector('button').click(); document.querySelector('input').focus(); true")
        try await waitForDOM("document.activeElement?.id === 'query'", in: page)
        page.insertText("sample demonstration")
        try await waitForDOM("document.body.dataset.typed === 'yes'", in: page)
        stage = "send native click while teaching"
        try await clickConfirmation(in: page, window: window)
        try await waitForDOM("document.body.dataset.clicked === 'yes'", in: page)
        stage = "finish demonstration"
        let steps = try await recorder.finishRecording()
        XCTAssertEqual(steps.map(\.kind), [.fill, .click])
        XCTAssertEqual(steps.map(\.key), ["query", "confirm"])
        let record = try LearnedWorkflow(name: "catalog", profile: "fixture", origin: "https://example.invalid",
                                         documentDigest: LearnedWorkflow.digest(url.absoluteString), steps: steps)
        let metadata = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        XCTAssertFalse(metadata.contains("sample demonstration"))
        XCTAssertFalse(record.module.contains("sample demonstration"))
        try await NativeCheckpoint.write(page: page, name: "workflow-taught.png")
        await recorder.stop()

        stage = "compile demonstration with QuickJS"
        let result = try EngramSandbox.transform(module: record.module, input: .object(["input1": .string("new query")]))
        let actions = try record.actions(from: result)
        XCTAssertEqual(actions.map(\.step), [0, 1])
        let action = try XCTUnwrap(actions.first)
        let step = steps[action.step]
        stage = "replay and verify fill"
        let player = WorkflowDocument(page)
        try await player.begin(recording: false, expectedURL: url.absoluteString)
        let label = try await player.prepare(step)
        XCTAssertEqual(label, "Search catalog")
        try await player.perform(value: try XCTUnwrap(action.value))
        let verified = try await player.verifyFill("new query")
        XCTAssertTrue(verified)
        let visible = try await page.evaluateJavaScript("document.querySelector('input').value") as? String
        XCTAssertEqual(visible, "new query")
        try await NativeCheckpoint.write(page: page, name: "workflow-replayed.png")

        stage = "arm and observe guided click"
        let buttonLabel = try await player.prepare(steps[1])
        XCTAssertEqual(buttonLabel, "Add item")
        try await player.armClick()
        _ = try await page.evaluateJavaScript("delete document.body.dataset.clicked; document.querySelector('#confirm').click(); true")
        let scriptedClick = try await player.didClick()
        XCTAssertFalse(scriptedClick)
        try await clickConfirmation(in: page, window: window)
        try await waitForDOM("document.body.dataset.clicked === 'yes'", in: page)
        let ownerClicked = try await player.didClick()
        XCTAssertTrue(ownerClicked)

        // Replace the reviewed node with a visually identical clone between
        // prepare and dispatch, then change its label before a fresh prepare.
        stage = "reject changed controls"
        _ = try await player.prepare(step)
        _ = try await page.evaluateJavaScript("const old = document.querySelector('input'); old.replaceWith(old.cloneNode(true)); true")
        do {
            try await player.perform(value: "unexpected")
            XCTFail("Replaced element accepted a previously approved action")
        } catch {}
        _ = try await page.evaluateJavaScript("document.querySelector('label').textContent = 'Different action'")
        do {
            _ = try await player.prepare(step)
            XCTFail("Changed label accepted the old signature")
        } catch {}
        _ = try await page.evaluateJavaScript("document.querySelector('#unused').textContent = 'Add item'")
        do {
            _ = try await player.prepare(steps[1])
            XCTFail("Guided click accepted two visible controls with the same label")
        } catch {}
        // A restored page must permit a fresh lesson while refusing the old session's approval.
        _ = try await page.evaluateJavaScript("window.dispatchEvent(new PageTransitionEvent('pagehide', {persisted:true}))")
        stage = "start new session after pagehide"
        let fresh = WorkflowDocument(page)
        try await fresh.begin(recording: false, expectedURL: url.absoluteString)
        do {
            _ = try await player.prepare(steps[1])
            XCTFail("Expired isolated-world session regained access")
        } catch {}
        await player.stop()
        await fresh.stop()

        stage = "reject password page"
        _ = try await page.evaluateJavaScript("document.querySelector('input').type = 'password'")
        do {
            try await WorkflowDocument(page).begin(recording: true, expectedURL: url.absoluteString)
            XCTFail("Password page admitted a recorder")
        } catch {}

        stage = "extract a fresh article and reject a stale selection"
        try await exerciseSelectedArticle(in: page)
    }

    private func waitForDOM(_ predicate: String, in page: WKWebView) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        repeat {
            if try await page.evaluateJavaScript(predicate) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        // XCTest can report an earlier Swift error it observed instead of this one.
        XCTFail("timed out: waiting for \(predicate)")
        throw WorkflowProblem("WebKit did not observe the expected event: \(predicate).")
    }

    private func clickConfirmation(in page: WKWebView, window: NSWindow) async throws {
        let result = try await page.callAsyncJavaScript("""
            const r = document.querySelector("#confirm").getBoundingClientRect();
            return [r.left + r.width / 2, r.top + r.height / 2]
            """, arguments: [:], in: nil, contentWorld: .page)
        let xy = try XCTUnwrap(result as? [Double])
        let point = page.convert(NSPoint(x: xy[0], y: page.isFlipped ? xy[1] : page.bounds.height - xy[1]), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            if type == .leftMouseDown { page.mouseDown(with: event) } else { page.mouseUp(with: event) }
        }
    }

    private final class PageLoad: NSObject, WKNavigationDelegate {
        let loaded: XCTestExpectation
        init(_ loaded: XCTestExpectation) { self.loaded = loaded }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded.fulfill() }
    }
}
