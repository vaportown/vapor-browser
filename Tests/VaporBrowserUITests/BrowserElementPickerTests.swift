// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit
import XCTest
@testable import VaporBrowserUI

/// Keep one idle view per family of stateless fixtures in this XCTest
/// process. The picker and handoff layout use the same example.invalid
/// origin. A concurrent test checks out a separate view. Only a matching
/// new navigation can make a fixture ready, even for an unchanged URL.
@MainActor
class StatelessPageTestCase: XCTestCase {
    enum Fixture { case handoff, condition }
    private static var idle: [Fixture: WKWebView] = [:]

    func takePage(_ fixture: Fixture) -> WKWebView {
        NativeTestApplication.start()
        let page: WKWebView
        if let existing = Self.idle.removeValue(forKey: fixture) {
            page = existing
        } else {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = NativeTestApplication.statelessPages
            page = WKWebView(frame: .zero, configuration: config)
        }
        addTeardownBlock { @MainActor in
            page.stopLoading()
            page.navigationDelegate = nil
            page.uiDelegate = nil
            page.removeFromSuperview()
            Self.idle[fixture] = page
        }
        return page
    }

    func loadPage(_ page: WKWebView, description: String, navigate: @escaping @MainActor () -> WKNavigation?) async throws {
        let loaded = expectation(description: description)
        let observer = PageLoad(loaded)
        page.navigationDelegate = observer
        defer { page.navigationDelegate = nil }
        observer.expected = try XCTUnwrap(navigate())
        await fulfillment(of: [loaded], timeout: 5)
        guard observer.finished else { throw WorkflowProblem("WebKit did not finish: \(description).") }
    }

    private final class PageLoad: NSObject, WKNavigationDelegate {
        let loaded: XCTestExpectation
        var expected: WKNavigation?
        var finished = false
        init(_ loaded: XCTestExpectation) { self.loaded = loaded }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let navigation, navigation === expected else { return }
            finished = true
            loaded.fulfill()
        }
    }
}

@MainActor
final class BrowserElementPickerTests: StatelessPageTestCase {
    func testSelectionNeedsNativeApprovalAndStaysInOneRequest() async throws {
        let page = takePage(.handoff)
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 414),
                                       styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let url = try XCTUnwrap(URL(string: "https://example.invalid/reports?day=1"))
        let footer = installHandoffContentView(in: window, webView: page, profile: "work",
                                              initialMessage: "Select a control.", initialURL: url)
        let session = HandoffSession(window: window, footer: footer) {
            HandoffResult(status: $0, tabId: "tab_fixture", url: "", title: "")
        }
        defer { session.tearDown(); window.close() }
        window.showOffscreen()
        let parent = try XCTUnwrap(window.contentView)
        try await loadReport(page, url: url, description: "Local report loaded")
        let instruction = "Which button should export the weekly report?"
        var returnsToDraft = 0
        func open(forPrompt: Bool = false) throws -> BrowserElementPicker {
            session.begin(message: instruction)
            try session.beginElementPick(in: page, message: instruction, forPrompt: forPrompt) { returnsToDraft += 1 }
            parent.layoutSubtreeIfNeeded()
            let picker = try XCTUnwrap(parent.subviews.compactMap { $0 as? BrowserElementPicker }.first)
            XCTAssertTrue(session.isPickingElement)
            XCTAssertNil(session.pickedElement)
            XCTAssertEqual(picker.frame, page.frame)
            XCTAssertTrue(footer.openLinkButton.isHidden)
            XCTAssertTrue(footer.phoneButton.isHidden)
            XCTAssertFalse(footer.doneButton.isEnabled)
            XCTAssertEqual(footer.doneButton.keyEquivalent, "")
            XCTAssertTrue(footer.bounds.contains(footer.doneButton.frame))
            return picker
        }
        XCTAssertLessThan(window.frame.maxX, 0)
        XCTAssertFalse(window.canBecomeKey)
        let picker = try open()
        XCTAssertThrowsError(try session.beginBrowsing())
        XCTAssertThrowsError(try session.beginElementPick(in: page, message: nil))
        session.returnToAgent()
        XCTAssertNil(session.result)
        let expected = try BrowserPickedElement(tag: "button", role: "button",
                                                selector: "body>header>nav>button:nth-child(2)", label: "Export report")
        try await aim("#export", in: page, picker: picker, pin: false)
        try await wait { picker.hovered != nil }
        XCTAssertEqual(picker.hovered?.element, expected)
        XCTAssertFalse(footer.doneButton.isEnabled)
        try await capture(page: page, footer: footer, picker: picker, name: "element-hover.png")
        let delivered = XCTestExpectation(description: "Deliver the original element pick after native approval")
        var answer: BrowserPickedElement?
        let waiter = Task { @MainActor in
            answer = await session.waitForElementPick()
            if !Task.isCancelled { delivered.fulfill() }
        }
        defer { waiter.cancel() }
        try await aim("#export", in: page, picker: picker, pin: true)
        try await self.wait { picker.selected != nil }
        XCTAssertTrue(footer.doneButton.isEnabled)
        XCTAssertTrue(footer.noticeLabel.stringValue.contains(expected.selector))
        XCTAssertNil(session.result)
        let events = try await page.evaluateJavaScript("window.clicks") as? Int
        XCTAssertEqual(events, 0)
        let isolated = try await page.evaluateJavaScript("typeof globalThis.vaporPick") as? String
        XCTAssertEqual(isolated, "undefined")

        // Matching DOM and captions after replacement cannot confirm the old click.
        _ = try await page.evaluateJavaScript("const b = document.getElementById('export'); b.replaceWith(b.cloneNode(true)); true")
        try activate(footer.doneButton)
        try await self.wait { picker.selected == nil }
        XCTAssertNil(session.result)
        XCTAssertFalse(footer.doneButton.isEnabled)

        // A same-size modification without a different label or path also
        // requires review, even when a node isn't replaced.
        try await aim("#export", in: page, picker: picker, pin: true)
        try await self.wait { picker.selected != nil }
        _ = try await page.evaluateJavaScript("document.getElementById('export').dataset.review = 'again'; true")
        try activate(footer.doneButton)
        try await self.wait { picker.selected == nil }
        XCTAssertNil(session.result)

        window.setContentSize(NSSize(width: 560, height: 388))
        parent.layoutSubtreeIfNeeded()
        let previousPage = page.frame
        try await aim("#export", in: page, picker: picker, pin: true)
        try await self.wait { picker.selected != nil }
        parent.layoutSubtreeIfNeeded()
        XCTAssertEqual(page.frame, previousPage)
        XCTAssertTrue(footer.bounds.contains(footer.noticeLabel.frame))
        XCTAssertTrue(footer.bounds.contains(footer.doneButton.frame))
        XCTAssertTrue(footer.bounds.contains(footer.cancelButton.frame))
        XCTAssertFalse(footer.doneButton.frame.intersects(footer.noticeLabel.frame))
        try await capture(page: page, footer: footer, picker: picker, name: "element-review-560.png")
        try activate(footer.doneButton)
        try await self.wait { !session.isPickingElement }
        XCTAssertEqual(session.result?.status, "done")
        XCTAssertTrue(window.isVisible)
        XCTAssertNil(picker.superview)
        window.setContentSize(NSSize(width: 900, height: 630))
        let input = try open(forPrompt: true)
        await fulfillment(of: [delivered], timeout: 3)
        XCTAssertEqual(try XCTUnwrap(answer), expected)
        XCTAssertFalse(input === picker)
        XCTAssertEqual(footer.doneButton.accessibilityLabel(), "Use in prompt")
        let up = try key("\u{f700}", code: 126, window: window)
        for _ in 0..<10 { input.keyDown(with: up) }
        input.keyDown(with: try key(" ", code: 49, window: window))
        try await self.wait { input.selected != nil }
        XCTAssertNil(input.selected?.element.label)
        try await aim("#private", in: page, picker: input, pin: true)
        try await self.wait { input.selected?.element.tag == "button" }
        XCTAssertNil(input.selected?.element.label)
        let encoded = try JSONEncoder().encode(input.selected?.element)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private"))
        try await aim("input", in: page, picker: input, pin: true)
        try await self.wait { input.selected == nil }
        XCTAssertFalse(footer.doneButton.isEnabled)
        let escape = try key("\u{1b}", code: 53, window: window)
        XCTAssertTrue(footer.cancelButton.performKeyEquivalent(with: escape))
        XCTAssertEqual(session.result?.status, "cancelled")
        XCTAssertNil(session.pickedElement)
        XCTAssertFalse(window.isVisible)

        window.showOffscreen()
        XCTAssertEqual(returnsToDraft, 0, "An agent request or cancellation must not activate the draft")
        let prompt = try open(forPrompt: true)
        try await aim("#export", in: page, picker: prompt, pin: true)
        try await self.wait { prompt.selected != nil }
        try activate(footer.doneButton)
        try await self.wait { !session.isPickingElement }
        XCTAssertEqual(session.pickedElement, expected)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(page.window === window)
        XCTAssertEqual(returnsToDraft, 1)

        // A draft may remain open while a client-rendered page replaces
        // a row at the very same address, selector, and caption.
        let current = await ElementPickDocument.stillSelected(expected, in: page)
        XCTAssertTrue(current)
        let hidden = try await page.evaluateJavaScript("typeof globalThis.vaporSelectionMatches") as? String
        XCTAssertEqual(hidden, "undefined")
        _ = try await page.evaluateJavaScript("document.querySelector('input').value = 'unrelated'; true")
        let unrelated = await ElementPickDocument.stillSelected(expected, in: page)
        XCTAssertTrue(unrelated)
        _ = try await page.evaluateJavaScript("const old = document.getElementById('export'); old.replaceWith(old.cloneNode(true)); true")
        let replaced = await ElementPickDocument.stillSelected(expected, in: page)
        XCTAssertFalse(replaced)
        window.showOffscreen()
        let navigated = try open()
        try await aim("#export", in: page, picker: navigated, pin: true)
        try await self.wait { navigated.selected != nil }
        _ = try await page.evaluateJavaScript("history.pushState(null, '', '/reports/next'); true")
        try activate(footer.doneButton)
        try await self.wait { !session.isPickingElement }
        XCTAssertNil(session.pickedElement)
        XCTAssertEqual(session.result?.status, "cancelled")
        window.showOffscreen()
        let last = try open()
        try await aim("#export", in: page, picker: last, pin: true)
        session.cancelElementPick()
        XCTAssertNil(last.superview)
        XCTAssertNil(session.pickedElement)
        XCTAssertEqual(session.result?.status, "cancelled")
        session.begin()
        XCTAssertEqual(footer.doneButton.keyEquivalent, "\r")
        XCTAssertFalse(footer.openLinkButton.isHidden)
        XCTAssertTrue(footer.doneButton.isEnabled)
        XCTAssertNil(session.pickedElement)
    }

    func testSessionCanBrowseWithoutAnAgentRequest() throws {
        NativeTestApplication.start()
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 388),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let footer = HandoffFooterView(profile: "work", initialMessage: "Open a link.")
        window.contentView = footer
        let session = HandoffSession(window: window, footer: footer) {
            HandoffResult(status: $0, tabId: "tab_fixture", url: "", title: "")
        }
        defer { session.tearDown(); window.close() }
        window.showOffscreen()
        var requests: [URL] = []
        footer.onOpenLink = { requests.append($0) }
        try session.beginBrowsing(openLink: true)
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(footer.isLinkEntryVisible)
        footer.linkField.stringValue = "invalid address"
        XCTAssertFalse(footer.submitLink())
        XCTAssertTrue(requests.isEmpty)
        footer.linkField.stringValue = "https://example.invalid/reports"
        XCTAssertTrue(footer.submitLink())
        XCTAssertEqual(requests.map(\.absoluteString), ["https://example.invalid/reports"])
        XCTAssertTrue(footer.doneButton.isHidden)
        XCTAssertFalse(footer.openLinkButton.isHidden)
        XCTAssertEqual(footer.cancelButton.accessibilityLabel(), "Hide")
        try activate(footer.cancelButton)
        XCTAssertNil(session.result)
        XCTAssertFalse(window.isVisible)

        // A new request must not erase an address the person hasn't opened.
        window.showOffscreen()
        footer.showLinkEntry()
        footer.linkField.stringValue = "example.invalid/unsent"
        session.begin()
        XCTAssertTrue(footer.isLinkEntryVisible)
        XCTAssertEqual(footer.linkField.stringValue, "example.invalid/unsent")
        XCTAssertEqual(requests.count, 1)
        footer.hideLinkEntry()
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(footer.doneButton.isEnabled)
        XCTAssertFalse(footer.doneButton.isHidden)
    }

    func testReactNamesAreReviewedAndCannotSurviveAChangedOwner() async throws {
        let page = takePage(.handoff)
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 442),
                                       styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let url = try XCTUnwrap(URL(string: "https://example.invalid/reports"))
        let footer = installHandoffContentView(in: window, webView: page, profile: "work",
                                              initialMessage: "Select a control.", initialURL: url)
        let session = HandoffSession(window: window, footer: footer) {
            HandoffResult(status: $0, tabId: "tab_fixture", url: "", title: "")
        }
        defer { session.tearDown(); window.close() }
        window.showOffscreen()
        let parent = try XCTUnwrap(window.contentView)
        try await loadReport(page, url: url, description: "Report loaded")
        _ = try await page.evaluateJavaScript(#"""
            const button = document.getElementById('export');
            window.reads = 0;
            const owner = { type: { render: function ExportButton() { window.reads++ } },
                            return: { type: { type: function Report() {} } } };
            const fiber = {stateNode:button, type:'button', return:owner,
                           _debugSource:{fileName:'/private/src/ExportButton.tsx', lineNumber:17, columnNumber:8},
                           get memoizedProps(){ window.reads++; return {private:'ignored'}; }};
            button.__reactFiber$sample = fiber;
            true
            """#)
        session.begin(message: "Which export button should change?")
        try session.beginElementPick(in: page, message: nil, forPrompt: true)
        parent.layoutSubtreeIfNeeded()
        let picker = try XCTUnwrap(parent.subviews.compactMap { $0 as? BrowserElementPicker }.first)
        XCTAssertFalse(footer.reactButton.isEnabled)
        // A page with no React instance, a cycle, or an accessor for
        // the instance must leave the DOM-only action available.
        for setup in [
            "delete button.__reactFiber$sample",
            "button.__reactFiber$sample = {stateNode:button, type:'button'}; button.__reactFiber$sample.return = button.__reactFiber$sample",
            "Object.defineProperty(button, '__reactFiber$sample', { configurable: true, get() { window.reads++; return fiber; } })",
        ] {
            _ = try await page.evaluateJavaScript(setup + "; true")
            try await aim("#export", in: page, picker: picker, pin: true)
            try await wait { picker.selected != nil }
            try activate(footer.reactButton)
            try await wait { footer.doneButton.isEnabled }
            XCTAssertNil(picker.react)
            XCTAssertFalse(footer.reactButton.isEnabled)
            XCTAssertTrue(footer.noticeLabel.stringValue.contains("No named React components found."))
        }
        _ = try await page.evaluateJavaScript("delete button.__reactFiber$sample; button.__reactFiber$sample = fiber; true")
        for width in [560, 1040] {
            window.setContentSize(NSSize(width: CGFloat(width), height: 442))
            parent.layoutSubtreeIfNeeded()
            let previousPage = page.frame
            try await aim("#export", in: page, picker: picker, pin: true)
            try await wait { picker.selected != nil }
            XCTAssertNil(picker.react)
            try activate(footer.reactButton)
            try await wait { footer.doneButton.isEnabled }
            XCTAssertEqual(picker.react?.components, ["ExportButton", "Report"])
            XCTAssertEqual(picker.react?.source, "ExportButton.tsx:17:8")
            XCTAssertTrue(footer.noticeLabel.stringValue.contains("ExportButton ← Report"))
            XCTAssertFalse(footer.noticeLabel.stringValue.contains("private"))
            parent.layoutSubtreeIfNeeded()
            XCTAssertEqual(page.frame, previousPage)
            XCTAssertTrue(footer.bounds.contains(footer.reactButton.frame))
            XCTAssertFalse(footer.reactButton.frame.intersects(footer.noticeLabel.frame))
            XCTAssertFalse(footer.reactButton.frame.intersects(footer.cancelButton.frame))
            try await capture(page: page, footer: footer, picker: picker, name: "react-review-\(width).png")
            try activate(footer.reactButton)
            XCTAssertNil(picker.react)
            XCTAssertFalse(footer.noticeLabel.stringValue.contains("Report"))
        }
        try activate(footer.reactButton)
        try await wait { picker.react != nil }
        // A mutation invalidates the review but the person can select again.
        _ = try await page.evaluateJavaScript("button.dataset.version = 'new'; true")
        try activate(footer.doneButton)
        try await wait { picker.selected == nil || !session.isPickingElement }
        XCTAssertNil(session.pickedElement)
        XCTAssertTrue(session.isPickingElement)
        guard session.isPickingElement else { return }
        try await aim("#export", in: page, picker: picker, pin: true)
        try await wait { picker.selected != nil }
        try activate(footer.reactButton)
        try await wait { picker.react != nil }
        _ = try await page.evaluateJavaScript("owner.type = function OtherButton() {}; true")
        try activate(footer.doneButton)
        try await wait { picker.selected == nil }
        XCTAssertNil(session.pickedElement)
        XCTAssertFalse(footer.doneButton.isEnabled)
        XCTAssertTrue(session.isPickingElement)
        _ = try await page.evaluateJavaScript(#"""
            fiber._debugSource = null;
            fiber._debugStack = {stack:"OtherButton@https://example.invalid/src/Button.jsx:19:4"};
            Object.defineProperty(owner.type, 'displayName', { get() { window.reads++; return 'Bad'; } });
            true
            """#)
        try await aim("#export", in: page, picker: picker, pin: true)
        try await wait { picker.selected != nil }
        try activate(footer.reactButton)
        try await wait { picker.react != nil }
        try activate(footer.doneButton)
        try await wait { !session.isPickingElement }
        let selected = try XCTUnwrap(session.pickedElement)
        XCTAssertEqual(selected.react?.components, ["OtherButton", "Report"])
        XCTAssertEqual(selected.react?.source, "Button.jsx:19:4")
        let counts = try await page.evaluateJavaScript("[window.reads, window.clicks]") as? [Int]
        XCTAssertEqual(counts, [0, 0])
        let current = await ElementPickDocument.stillSelected(selected, in: page)
        XCTAssertTrue(current)
        let data = String(decoding: try JSONEncoder().encode(selected), as: UTF8.self)
        for text in ["example.invalid", "src/", "private", "memoizedProps", "Bad"] {
            XCTAssertFalse(data.contains(text))
        }
    }

    func testLongSelectorFitsReviewWithoutMovingThePage() throws {
        NativeTestApplication.start()
        let footer = HandoffFooterView(profile: "work", initialMessage: "Choose a button.")
        let selector = "body" + String(repeating: ">div:nth-child(1234)", count: 9) + ">button"
        let element = try BrowserPickedElement(tag: "button", role: "button", selector: selector, label: "Export report")
        let context = try JSONDecoder().decode(BrowserReactContext.self, from: Data(
            #"{"components":["ExportSelectedReportForActiveProject","ActivityReportList","Workspace"],"source":"ExportSelectionButton.tsx:107:13"}"#.utf8
        ))
        for width in [560, 900, 1280, 1520] {
            footer.beginPicking(message: nil, forPrompt: false)
            let initial = footer.fittingHeight(forWidth: CGFloat(width))
            footer.frame = NSRect(x: 0, y: 0, width: CGFloat(width), height: initial)
            footer.observeSelection(element, react: context)
            footer.layoutSubtreeIfNeeded()
            XCTAssertEqual(footer.fittingHeight(forWidth: CGFloat(width)), initial)
            let text = footer.noticeLabel
            let cell = try XCTUnwrap(text.cell)
            let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: text.frame.width, height: 1000))
            XCTAssertGreaterThanOrEqual(text.frame.height + 0.5, needed.height)
            XCTAssertTrue(footer.bounds.contains(text.frame))
            XCTAssertFalse(text.frame.intersects(footer.doneButton.frame))
            XCTAssertTrue(text.stringValue.contains(selector))
            XCTAssertTrue(text.stringValue.contains(context.description))
        }
    }

    private func aim(_ selector: String, in page: WKWebView, picker: BrowserElementPicker, pin: Bool) async throws {
        let result = try await page.callAsyncJavaScript("""
            const r = document.querySelector(selector).getBoundingClientRect();
            return [(r.x + r.width / 2) / innerWidth, (r.y + r.height / 2) / innerHeight];
            """, arguments: ["selector": selector], in: nil, contentWorld: .page)
        let coordinates = try XCTUnwrap(result as? [Double])
        let local = NSPoint(x: coordinates[0] * picker.bounds.width, y: coordinates[1] * picker.bounds.height)
        let window = try XCTUnwrap(picker.window)
        let point = picker.convert(local, to: nil)
        XCTAssertTrue(window.contentView?.hitTest(point) === picker)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: pin ? .leftMouseDown : .mouseMoved,
                                                      location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil,
                                                      eventNumber: 1, clickCount: pin ? 1 : 0, pressure: pin ? 1 : 0))
        if pin { picker.mouseDown(with: event) } else { picker.mouseMoved(with: event) }
    }

    private func activate(_ button: NSButton) throws {
        XCTAssertTrue(button.isEnabled)
        XCTAssertFalse(button.isHidden)
        XCTAssertTrue(button.sendAction(try XCTUnwrap(button.action), to: button.target))
    }

    private func key(_ value: String, code: UInt16, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil,
                                       characters: value, charactersIgnoringModifiers: value,
                                       isARepeat: false, keyCode: code))
    }

    private func wait(_ test: () -> Bool, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !test() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(test(), line: line)
        if !test() { throw WorkflowProblem("Timed out waiting for a selection change.") }
    }

    private func capture(page: WKWebView, footer: HandoffFooterView, picker: BrowserElementPicker, name: String) async throws {
        guard let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        let captured = expectation(description: "WebKit snapshot for \(name)")
        var snapshot: Result<NSImage, Error>?
        page.takeSnapshot(with: config) { image, error in
            if let error { snapshot = .failure(error) }
            else if let image { snapshot = .success(image) }
            captured.fulfill()
        }
        await fulfillment(of: [captured], timeout: 5)
        let image = try XCTUnwrap(snapshot, "No WebKit image for \(name)").get()
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = try NativeCheckpoint(size: NSSize(width: page.frame.width, height: page.frame.height + footer.frame.height))
        bitmap.context.draw(pixels, in: page.frame)
        try bitmap.draw(picker, at: picker.frame.origin)
        try bitmap.draw(footer)
        try bitmap.write(to: URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name))
    }

    private func loadReport(_ page: WKWebView, url: URL, description: String) async throws {
        try await loadPage(page, description: description) {
            page.loadSimulatedRequest(URLRequest(url: url), responseHTML: Self.html)
        }
        XCTAssertEqual(page.url, url)
        let fresh = try await page.evaluateJavaScript("window.clicks === 0 && typeof window.reads === 'undefined'")
        XCTAssertEqual(fresh as? Bool, true)
    }

    private static let html = """
    <!doctype html>
    <meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
    <style>
    body{margin:28px 5%;background:#fafafa;color:#212936;font:14px -apple-system}
    header,nav{display:flex;align-items:center;justify-content:space-between;gap:10px}
    h1,p{margin:0} h1{font-size:22px} p{color:#5d6674;margin-top:6px}
    button,input{font:inherit;border-radius:7px;padding:9px 13px;background:white;color:#212936;border:1px solid #d1d6de}
    #export{background:#215d4c;color:white;border-color:#215d4c}
    main{margin:34px 0;padding:16px;border:1px solid #dde1e8;background:white;border-radius:12px}
    article{border-top:1px solid #dde1e8;padding:8px 0;color:#536171}
    article:last-child{padding-bottom:0} article:first-child{border:0;padding-top:0}
    strong{float:right;color:#212936} input{width:180px} aside{display:none}
    @media(min-height:450px){aside{display:flex;gap:10px}}
    </style>
    <header>
      <div><h1>Project activity</h1><p>Weekly report · Jan 5 to 11</p></div>
      <nav><button>Share</button><button id="export" aria-label="Ignore this text">Export report</button></nav>
    </header>
    <main>
      <article>Open pull requests<strong>6</strong></article>
      <article>Reviews completed<strong>12</strong></article>
      <article>Changes merged<strong>8</strong></article>
    </main>
    <aside><button id="private">private</button><input spellcheck="false" autocorrect="off" autocomplete="off" value="sample"></aside>
    <script>window.clicks = 0; addEventListener("click", () => window.clicks++);</script>
    """
}
