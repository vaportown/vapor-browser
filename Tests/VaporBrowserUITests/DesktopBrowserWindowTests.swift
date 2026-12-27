// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import QuartzCore
import WebKit
import XCTest
@testable import VaporBrowserCore
@testable import VaporBrowserUI

final class DesktopBrowserWindowTests: XCTestCase {
    @MainActor
    private func controls(in view: NSView) -> [NSButton] {
        if let button = view as? NSButton { return [button] }
        return view.subviews.flatMap(controls)
    }

    @MainActor
    private func verifyChrome(_ controller: DesktopBrowserWindowController) throws {
        let window = controller.window
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertEqual(window.titleVisibility, .hidden)
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        let zoom = try XCTUnwrap(window.standardWindowButton(.zoomButton))
        let buttons = controls(in: controller.toolbar).filter { $0.image != nil }
        let inset = zoom.convert(zoom.bounds, to: frame).maxX
        let address = controller.addressField.convert(controller.addressField.bounds, to: frame)
        XCTAssertGreaterThan(address.width, 100)
        for control: NSView in buttons + [controller.addressField as NSView] {
            let box = control.convert(control.bounds, to: frame)
            XCTAssertGreaterThan(box.minX, inset)
            XCTAssertLessThanOrEqual(box.maxX, frame.bounds.width)
            XCTAssertEqual(box.midY, address.midY, accuracy: 1)
            let hit = frame.hitTest(NSPoint(x: box.midX, y: box.midY))
            XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true, "\(control) underneath \(String(describing: hit))")
        }
        XCTAssertLessThanOrEqual(controller.toolbar.bounds.height, 48)
    }

    // spec[verify ui.button.effect] spec[verify ui.empty.next-action]
    @MainActor
    func testAddressNavigationAndRecovery() async throws {
        // One slow cold launch can dominate this process on the virtual Mac.
        // Keep phase times beside the result without logging URLs or paths.
        var previous = CACurrentMediaTime()
        var phases: [String] = []
        // A timed-out process never reaches defer. Emit only fixed step
        // names to stderr so the last completed step survives termination.
        func trace(_ step: String) {
            FileHandle.standardError.write(Data("Desktop navigation completed \(step)\n".utf8))
        }
        func completed(_ phase: String) {
            let now = CACurrentMediaTime()
            phases.append("\(phase)=\(Int((now - previous) * 1_000))")
            previous = now
            trace(phase)
        }
        defer { print("Desktop navigation (ms) " + phases.joined(separator: " ")) }
        NativeTestApplication.start()
        trace("application")
        let start = try XCTUnwrap(URL(string: "http://preview.example.invalid/start"))
        let unavailable = try XCTUnwrap(URL(string: "https://offline.example.invalid/"))
        let restored = try XCTUnwrap(URL(string: "https://recovery.example.invalid/recovered"))
        let pages = [
            start: page(title: "Fixture", heading: "Vapor Browser fixture"),
            restored: page(title: "Recovered", heading: "You’re back online", icons: Self.rankedIcons),
        ]
        var requests: [URL] = []

        let controller = DesktopBrowserWindowController(dataStore: NativeTestApplication.statelessPages, offscreen: true) { webView, request in
            if request.url == unavailable { return nil }
            guard let url = request.url, let html = pages[url] else {
                XCTFail("The journey requested an unexpected address.")
                return nil
            }
            requests.append(url)
            return webView.loadSimulatedRequest(request, responseHTML: html)
        }
        defer { controller.window.close() }
        trace("controller")
        NativeTestApplication.show(controller)
        trace("offscreen window")
        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(controller.window.canBecomeKey)
        XCTAssertFalse(controller.window.canBecomeMain)
        XCTAssertLessThan(controller.window.frame.maxX, 0)
        XCTAssertTrue(controller.addressField.isEditable)
        XCTAssertEqual(controller.addressField.stringValue, "")
        XCTAssertFalse(controller.content.subviews.contains { $0 is WKWebView })
        try await waitUntil("laying out the address field") {
            controller.window.contentView?.layoutSubtreeIfNeeded()
            return controller.addressField.bounds.width > 0 && controller.toolbar.bounds.height > 0
        }
        completed("launch")
        try await capture(controller, named: "01-address-on-launch.png")
        try verifyChrome(controller)
        let toolbar = controls(in: controller.toolbar).filter { $0.image != nil }
        XCTAssertEqual(toolbar.count, 5)
        for button in toolbar {
            XCTAssertEqual(button.imagePosition, .imageOnly)
            XCTAssertEqual(button.title, "")
            XCTAssertFalse(button.accessibilityLabel()?.isEmpty ?? true)
            XCTAssertFalse(button.toolTip?.isEmpty ?? true)
            XCTAssertEqual(button.frame.width, 32, accuracy: 0.5)
        }
        let startAction = try XCTUnwrap(controls(in: controller.home).first { $0.accessibilityLabel()?.contains("⌘L") == true })
        XCTAssertTrue(startAction.sendAction(startAction.action, to: startAction.target))
        XCTAssertTrue(controller.addressField.accessibilityLabel()?.contains("history") == true)
        XCTAssertTrue(requests.isEmpty)

        controller.addressField.stringValue = "night train"
        controller.submitAddress()
        XCTAssertEqual(controller.home.screen, .results("night train"))
        XCTAssertTrue(controls(in: controller.home).contains { $0.accessibilityLabel()?.contains("Search DuckDuckGo") == true })
        XCTAssertTrue(requests.isEmpty, "History search must not open the web search")
        try await capture(controller, named: "history-no-matches.png")
        controller.goBack()
        XCTAssertFalse(controller.content.subviews.contains { $0 is WKWebView }, "Searching history stays entirely in AppKit")
        completed("local")

        controller.addressField.stringValue = start.absoluteString
        controller.submitAddress()
        try await waitForPage("Fixture", controller: controller)
        completed("firstPage")
        XCTAssertFalse(controller.webView.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(controller.webView.configuration.websiteDataStore === NativeTestApplication.statelessPages)
        XCTAssertEqual(controller.content.subviews.compactMap { $0 as? WKWebView }, [controller.webView])
        XCTAssertEqual(requests, [start])
        XCTAssertEqual(controller.webView.url, start)
        XCTAssertEqual(controller.addressField.stringValue, start.absoluteString)
        XCTAssertTrue(controller.addressField.accessibilityLabel()?.contains("DuckDuckGo") == true)
        XCTAssertFalse(controller.webView.isHidden)
        // The icon uses an isolated script world and a detached canvas. Both
        // reads see the same committed document before the window resizes.
        async let icon = HistorySiteIcon.read(from: controller.webView, expected: start)
        try await capture(controller, named: "02-page-open.png")
        let badge = await icon
        XCTAssertEqual(badge?.rgba.count, 4096)
        let stale = await HistorySiteIcon.read(from: controller.webView, expected: restored)
        XCTAssertNil(stale)
        completed("pageAndIcon")

        controller.window.setContentSize(NSSize(width: 420, height: 280))
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.window.contentView?.bounds.width ?? 0, 420, accuracy: 1)
        try verifyChrome(controller)
        controller.addressField.stringValue = "file:///private/unsupported"
        controller.submitAddress()
        XCTAssertEqual(requests, [start])
        XCTAssertEqual(controller.webView.url, start)
        XCTAssertEqual(controller.statusLabel.stringValue, "Enter a valid HTTP or HTTPS address.")
        XCTAssertFalse(controller.statusLabel.isHidden)
        XCTAssertTrue(controller.window.makeFirstResponder(nil))
        XCTAssertNil(controller.addressField.currentEditor())
        try await waitUntil("restoring the committed address") { controller.addressField.stringValue == start.absoluteString }
        XCTAssertFalse(controller.statusLabel.isHidden, "Returning focus to the rendered page keeps the error visible.")
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.toolbar.hasAmbiguousLayout)
        try await capture(controller, named: "03-unsupported-address.png")

        XCTAssertFalse(controller.open(unavailable))
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.webView.isHidden, "A declined navigation must leave the committed page usable")
        XCTAssertEqual(controller.addressField.stringValue, start.absoluteString)
        XCTAssertFalse(controller.statusLabel.isHidden)
        XCTAssertEqual(controller.webView.url, start)
        XCTAssertEqual(controller.window.contentView?.bounds.width ?? 0, 420, accuracy: 1)
        try await capture(controller, named: "navigation-declined.png")
        completed("declined")

        XCTAssertTrue(controller.open(restored))
        try await waitForPage("Recovered", controller: controller)
        completed("recovery")
        XCTAssertEqual(controller.content.subviews.compactMap { $0 as? WKWebView }, [controller.webView])
        XCTAssertEqual(requests, [start, restored])
        XCTAssertEqual(controller.webView.url, restored)
        XCTAssertEqual(controller.addressField.stringValue, restored.absoluteString)
        XCTAssertTrue(controller.statusLabel.isHidden)
        XCTAssertFalse(controller.webView.isHidden)
        try await capture(controller, named: "04-recovered.png")
        // The page reports hrefs resolved against its <base>. A temporary
        // store requests nothing, so only embedded icons remain. The 32 px
        // PNG fails to decode, so the 64 px SVG wins over the 16 px icon,
        // the home screen icon and the red stencil.
        let declared = await HistorySiteIcon.links(in: controller.webView, expected: restored)
        XCTAssertTrue(declared?.contains { $0.href == "https://cdn.example.invalid/assets/relative.png" } == true)
        let rankedRead = await HistorySiteIcon.read(from: controller.webView, expected: restored)
        let ranked = try XCTUnwrap(rankedRead)
        let centre = (16 * 32 + 16) * 4
        XCTAssertEqual(Array(ranked.rgba[centre..<centre + 4]), [0, 0, 255, 255])
        XCTAssertEqual(ranked.rgba[3], 0, "The circle leaves the corners transparent")
        completed("rankedIcon")

        // The usage notice stays until dismissed, and an offscreen window never counts as seen.
        var seen = 0
        controller.showNotice(TelemetryPolicy.noticeShort) { seen += 1 }
        let update = "Vapor Browser 1.2.3 will install when idle or on quit."
        XCTAssertFalse(controller.showUpdateNotice(update))
        XCTAssertEqual(controller.noticeLabel.stringValue, TelemetryPolicy.noticeShort)
        XCTAssertFalse(controller.noticeRow.isHidden)
        let root = try XCTUnwrap(controller.window.contentView)
        root.layoutSubtreeIfNeeded()
        let label = controller.noticeLabel
        let required = (label.stringValue as NSString).boundingRect(
            with: NSSize(width: label.bounds.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: try XCTUnwrap(label.font)]
        )
        XCTAssertGreaterThanOrEqual(label.bounds.height + 1, ceil(required.height), "Keep the opt-out command visible at minimum width")
        XCTAssertEqual(root.bounds.width, 420, accuracy: 1)
        try await capture(controller, named: "usage-notice.png")
        controller.addressField.stringValue = "file:///private/unsupported"
        controller.submitAddress()
        XCTAssertFalse(controller.noticeRow.isHidden, "page status does not replace the notice")
        for _ in 0..<(DesktopBrowserWindowController.noticeSeenSeconds + 2) { controller.tickNotice() }
        XCTAssertEqual(seen, 0)
        let dismiss = controller.noticeDismiss
        XCTAssertTrue(dismiss.window === controller.window && dismiss.isEnabled && !dismiss.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(dismiss.sendAction(dismiss.action, to: dismiss.target))
        XCTAssertTrue(controller.noticeRow.isHidden)
        XCTAssertEqual(seen, 1)
        controller.dismissNotice()
        XCTAssertEqual(seen, 1, "seen is reported once")
        for width: CGFloat in [420, 900] {
            controller.window.setContentSize(NSSize(width: width, height: 388))
            XCTAssertTrue(controller.showUpdateNotice(update))
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(label.stringValue, update)
            XCTAssertFalse(dismiss.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(dismiss.sendAction(dismiss.action, to: dismiss.target))
            XCTAssertTrue(controller.noticeRow.isHidden)
            XCTAssertEqual(seen, 1)
        }
        completed("notice")
    }

    @MainActor
    func testSessionsRequestsAndOmnibar() async throws {
        NativeTestApplication.start()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = BrowserHistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite"), embedding: { _ in nil })
        let agent = HistorySession(id: "agent-work", profile: "work", source: .agent, tabID: "demo-tab",
                                   agentSessionID: "fixture-run", reason: "Compare train routes")
        let url = try XCTUnwrap(URL(string: "https://rail.example.invalid/timetable"))
        // The replay compares chronological order, including on a host that
        // can commit the two visits within one millisecond.
        let visit = Date(timeIntervalSince1970: 1_735_732_800)
        try await history.recordVisit(session: agent, id: "outbound", url: url, title: "Night train timetable", at: visit)
        let context = try XCTUnwrap(HistorySessionContext(sessionID: "fixture-run", project: "Rail guide", title: "Plan the journey"))
        try await history.attachLocalContext(context, sessionID: agent.id, tabID: "demo-tab")
        let icon = try XCTUnwrap(HistoryIcon(rgba: Data((0..<1024).flatMap { index -> [UInt8] in
            let x = index % 32, y = index / 32
            if (x - 16) * (x - 16) + (y - 16) * (y - 16) >= 240 { return [0, 0, 0, 0] }
            let rail = (8...23).contains(x) && ([10,11,16,17,22,23].contains(y) || [11,12,19,20].contains(x) && (7...26).contains(y))
            return rail ? [255, 255, 255, 255] : [57, 117, 205, 255]
        })))
        try await history.saveIcon(icon, for: "outbound", session: agent, url: url)
        let storedRequest = try await history.beginHandoff(id: "request", session: agent, message: "Choose a departure time",
                                                           ownerID: "fixture", at: visit.addingTimeInterval(60))
        let user = HistorySession(id: "human", profile: HistorySession.desktopProfile, source: .human)
        let secondURL = try XCTUnwrap(URL(string: "https://atlas.example.invalid/stations"))
        try await history.recordVisit(session: user, id: "stations", url: secondURL, title: "Station atlas",
                                      at: visit.addingTimeInterval(120))
        let controller = DesktopBrowserWindowController(dataStore: NativeTestApplication.statelessPages, offscreen: true, history: history) { webView, request in
            guard let target = request.url, target.host == url.host else {
                XCTFail("Only the rail fixture may be opened")
                return nil
            }
            let title = target == url ? "Night train timetable" : target.lastPathComponent
            return webView.loadSimulatedRequest(request, responseHTML:
                "<title>\(title)</title><meta property='og:site_name' content='Night Rail'><h1>Timetable</h1>")
        }
        defer { controller.window.close() }
        let isolatedCookies = controller.webView.configuration.websiteDataStore
        controller.makeSettingsView = { callback in
            CookieSettingsView(store: isolatedCookies, observations: CookieObservations(directory: directory), onOpenSession: callback)
        }
        let transient = HistoryHandoff(id: "temporary", sessionID: "transient-session", tabID: "temporary-tab", profile: "ephemeral",
                                      ownerID: "fixture", message: "Review the one-time preview", status: .needsYou,
                                      requestedAt: storedRequest.requestedAt)
        var live = [storedRequest, transient]
        controller.liveHandoffs = { live }
        var opened: [String] = []
        controller.onFocusHandoff = { handoff in
            opened.append(handoff.id)
            _ = try await history.finishHandoff(id: handoff.id, status: .done, at: visit.addingTimeInterval(180))
        }
        NativeTestApplication.show(controller)
        func rows(_ view: NSView) -> [BrowserListRow] {
            if let row = view as? BrowserListRow { return [row] }
            return view.subviews.flatMap(rows)
        }
        func row(_ text: String) -> BrowserListRow? {
            rows(controller.home).first { $0.accessibilityLabel()?.contains(text) == true }
        }
        try await waitUntil("showing requests and sessions") { row("Choose a departure time") != nil && row("Station atlas") != nil }
        try await waitUntil("showing a transient request") { row("Review the one-time preview") != nil }
        XCTAssertEqual(rows(controller.home).filter { $0.accessibilityLabel()?.contains("Choose a departure time") == true }.count, 1)
        live = []
        await controller.home.checkForChanges()
        try await waitUntil("removing a resolved transient request") { row("Review the one-time preview") == nil }
        let archivedTransient = try await history.handoff(id: "temporary")
        XCTAssertNil(archivedTransient)
        let actual = rows(controller.home).compactMap { $0.accessibilityLabel() }
        XCTAssertLessThan(try XCTUnwrap(actual.firstIndex(where: { $0.contains("Choose a departure time") })),
                          try XCTUnwrap(actual.firstIndex(where: { $0.contains("Compare train routes") })))
        let human = try XCTUnwrap(actual.firstIndex { $0.contains("Station atlas") })
        let agentVisit = try XCTUnwrap(actual.firstIndex { $0.contains("Compare train routes") })
        XCTAssertLessThan(human, agentVisit)
        XCTAssertTrue(actual[agentVisit].contains("Rail guide"))
        XCTAssertTrue(actual[agentVisit].contains("Night train timetable"))
        XCTAssertTrue(actual[agentVisit].contains("rail.example.invalid/timetable"))
        try await capture(controller, named: "05-needs-you-and-history.png")
        func activate(_ text: String) throws {
            let button = try XCTUnwrap(row(text))
            XCTAssertTrue(button.sendAction(button.action, to: button.target))
        }
        try activate("Choose a departure time")
        try await waitUntil("focusing the exact handoff") { opened == ["request"] }
        controller.home.refresh()
        try await waitUntil("removing the completed request") { row("Choose a departure time") == nil }
        try activate("Compare train routes")
        try await waitUntil("opening session details") {
            row("Night train timetable") != nil && row("Compare train routes") == nil
        }
        XCTAssertEqual(controller.home.screen, .session(agent.id))
        try await capture(controller, named: "06-session-details.png")
        controller.goBack()
        controller.addressField.stringValue = "Night train"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: controller.addressField))
        // Text matches are interactive before their local favicons arrive.
        // A monogram placeholder must not satisfy the screenshot checkpoint.
        try await waitUntil("showing the saved rail icon beside the matching visit") {
            guard controller.suggestions.options.contains(where: { $0.destination == .page(url) }),
                  let match = rows(controller.suggestions).first(where: {
                      $0.accessibilityLabel()?.contains("Night train timetable") == true
                  }),
                  match.showsFavicon,
                  let glyph = match.subviews.compactMap({ $0 as? NSImageView }).first,
                  glyph.contentTintColor == nil,
                  let image = glyph.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
            // AppKit can resample the 32px source for the display. Sample
            // the solid blue between the rails at either backing scale.
            let bitmap = NSBitmapImageRep(cgImage: image)
            guard let pixel = bitmap.colorAt(x: image.width / 2, y: image.height * 7 / 16)?.usingColorSpace(.sRGB)
            else { return false }
            return pixel.alphaComponent > 0.9 && pixel.blueComponent - pixel.redComponent > 0.25
        }
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(controller.addressSurface.bounds.width, controller.toolbar.bounds.width * 0.7)
        XCTAssertEqual(controller.suggestions.bounds.width, controller.addressSurface.bounds.width, accuracy: 1)
        try await capture(controller, named: "07-omnibar-history.png")
        let editor = NSTextView()
        XCTAssertTrue(controller.control(controller.addressField, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(controller.suggestions.active, .web("Night train"))
        XCTAssertTrue(controller.control(controller.addressField, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:))))
        XCTAssertEqual(controller.suggestions.active, .history("Night train"))
        controller.submitAddress()
        try await waitUntil("displaying local results") {
            controller.home.screen == .results("Night train") && row("Night train timetable") != nil
        }
        try activate("Night train timetable")
        try await waitForPage("Night train timetable", controller: controller)
        let deadline = Date().addingTimeInterval(3)
        var saved: [HistoryVisit] = []
        repeat {
            saved = try await history.visits(sessionID: controller.desktopHistorySession.id, profile: HistorySession.desktopProfile)
            if saved.first?.metadata["og:site_name"] == "Night Rail" { break }
            try await Task.sleep(for: .milliseconds(10))
        } while Date() < deadline
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.source, .human)
        XCTAssertEqual(saved.first?.metadata["og:site_name"], "Night Rail")
        controller.goBack()
        XCTAssertFalse(controller.home.isHidden)
        try await waitUntil("restoring the agent's visit beside the new personal visit") {
            controller.home.loadedCount == 2 && row("Compare train routes")?.isAccessibilitySelected() == true
        }
        controller.goForward()
        XCTAssertFalse(controller.webView.isHidden)
        XCTAssertEqual(controller.webView.url, url)
        controller.showSettings()
        let settings = try XCTUnwrap(controller.content.subviews.first { $0 is CookieSettingsView })
        XCTAssertFalse(settings.isHidden)
        controller.goBack()
        XCTAssertTrue(settings.isHidden)
        XCTAssertFalse(controller.webView.isHidden)

        let initial = controller.desktopHistorySession.id
        NativeTestApplication.show(controller)
        _ = try await controller.webView.evaluateJavaScript("history.pushState({}, '', '/later-services')")
        try await waitUntil("recording a same-document navigation") { controller.addressField.stringValue.hasSuffix("/later-services") }
        XCTAssertEqual(initial, controller.desktopHistorySession.id)
        func revisit(_ label: String) async throws -> String {
            let destination = url.deletingLastPathComponent().appendingPathComponent(label)
            XCTAssertTrue(controller.open(destination))
            try await waitForPage(label, controller: controller)
            return controller.desktopHistorySession.id
        }
        controller.window.close()
        NativeTestApplication.show(controller)
        let reopened = try await revisit("reopened")
        XCTAssertNotEqual(initial, reopened)
        controller.hide()
        NativeTestApplication.show(controller)
        let afterQuit = try await revisit("after-quit")
        XCTAssertNotEqual(reopened, afterQuit)
        let oldVisits = try await history.visits(sessionID: initial, profile: HistorySession.desktopProfile)
        XCTAssertEqual(oldVisits.count, 2)
        XCTAssertEqual(Set(oldVisits.compactMap { URL(string: $0.url)?.lastPathComponent }), ["timetable", "later-services"])
    }

    @MainActor
    func testHistorySuggestionsArriveBeforeTheModelAndKeepTheSelection() async throws {
        NativeTestApplication.start()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = AsyncStream<Void>.makeStream()
        let late = AsyncStream<Void>.makeStream()
        let started = expectation(description: "A second query reached the sentence model")
        defer { gate.continuation.finish() }
        defer { late.continuation.finish() }
        let history = BrowserHistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite")) { text in
            if text == "train" {
                for await _ in gate.stream { break }
            } else if text == "rail" {
                started.fulfill()
                for await _ in late.stream { break }
            }
            return HistoryVector(model: "fixture", values: [1, 0])
        }
        let session = HistorySession(id: "travel", profile: HistorySession.desktopProfile, source: .human)
        let train = try XCTUnwrap(URL(string: "https://example.invalid/first"))
        let rail = try XCTUnwrap(URL(string: "https://example.invalid/second"))
        try await history.recordVisit(session: session, id: "1", url: train, title: "Train times")
        try await history.recordVisit(session: session, id: "2", url: rail, title: "Rail map")
        await history.waitForIndex()
        let controller = DesktopBrowserWindowController(dataStore: NativeTestApplication.statelessPages, offscreen: true, history: history) { _, _ in
            XCTFail("Suggestions must stay local")
            return nil
        }
        defer { controller.window.close() }
        NativeTestApplication.show(controller)
        controller.updateSuggestions(input: "train")
        let menu = controller.suggestions
        try await waitUntil("showing the title while its embedding is unavailable") {
            menu.options.contains { $0.destination == .page(train) }
        }
        XCTAssertFalse(menu.options.contains { $0.destination == .page(rail) })
        let editor = NSTextView()
        for _ in 0..<2 {
            XCTAssertTrue(controller.control(controller.addressField, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        }
        XCTAssertEqual(menu.active, .page(train))
        let chosen = try XCTUnwrap(controls(in: menu).compactMap { $0 as? BrowserListRow }.first(where: \.selected))
        gate.continuation.yield(())
        try await waitUntil("adding the related visit") { menu.options.contains { $0.destination == .page(rail) } }
        XCTAssertEqual(menu.active, .page(train))
        XCTAssertTrue(chosen.isDescendant(of: menu))
        XCTAssertTrue(chosen.isAccessibilitySelected())

        // Another window records enough matches to displace the selected
        // visit from a freshly ranked list while this query is expanding.
        controller.updateSuggestions(input: "train")
        try await waitUntil("selecting the original title again") { menu.options.contains { $0.destination == .page(train) } }
        menu.move(2)
        XCTAssertEqual(menu.active, .page(train))
        let expansion = try XCTUnwrap(controller.searchTask)
        for index in 0..<5 {
            let url = try XCTUnwrap(URL(string: "https://example.invalid/new\(index)"))
            try await history.recordVisit(session: session, id: "new-\(index)", url: url, title: "Train",
                                          at: Date().addingTimeInterval(Double(index + 1)))
        }
        let merged = try await history.textSuggestions(query: "train", limit: 5)
        XCTAssertEqual(merged.visits.count, 5)
        XCTAssertFalse(merged.visits.contains { $0.url == train.absoluteString })
        gate.continuation.finish()
        await expansion.value
        XCTAssertEqual(menu.active, .page(train))
        XCTAssertEqual(menu.activeIndex, 2)
        controller.updateSuggestions(input: "rail")
        let obsolete = try XCTUnwrap(controller.searchTask)
        await fulfillment(of: [started], timeout: 3)
        controller.updateSuggestions(input: "file:///unsupported")
        late.continuation.finish()
        await obsolete.value
        XCTAssertTrue(menu.options.isEmpty)
    }

    @MainActor
    func testReusedSuggestionsExposeAndChooseOnlyCurrentDestinations() throws {
        NativeTestApplication.start()
        let menu = BrowserSuggestionView()
        var chosen: [BrowserOmnibar.Destination] = []
        menu.choose = { chosen.append($0) }
        func type(_ text: String) {
            menu.update(BrowserOmnibar.options(text: text, preferHistory: true, visits: []))
        }
        type("example.invalid")
        let first = try XCTUnwrap(controls(in: menu).first as? BrowserListRow)
        let last = try XCTUnwrap(controls(in: menu).last as? BrowserListRow)
        func hoverAreas() -> [NSTrackingArea] {
            first.trackingAreas.filter { $0.owner === first && $0.options.contains([.inVisibleRect, .mouseEnteredAndExited]) }
        }
        let hover = try XCTUnwrap(hoverAreas().first)
        let entered = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
        XCTAssertEqual(first.toolTip, "Open https://example.invalid")
        menu.move(-1)
        XCTAssertTrue(last.isAccessibilitySelected())
        // A detached row can leave the clip without receiving mouseExited.
        first.mouseEntered(with: entered)
        XCTAssertEqual(first.layer?.backgroundColor, BrowserSurface.hover.cgColor)
        first.updateTrackingAreas()
        XCTAssertEqual(first.layer?.backgroundColor, NSColor.clear.cgColor)
        type("trains")
        XCTAssertTrue(first.isDescendant(of: menu))
        first.updateTrackingAreas()
        first.updateTrackingAreas()
        XCTAssertEqual(hoverAreas().count, 1)
        XCTAssertTrue(hoverAreas().first === hover)
        XCTAssertTrue(first.isAccessibilitySelected())
        XCTAssertTrue(first.accessibilityLabel()?.contains("trains") == true)
        XCTAssertTrue(first.toolTip?.contains("trains") == true)
        XCTAssertFalse(last.isAccessibilitySelected())
        last.activate()
        XCTAssertTrue(chosen.isEmpty)
        first.activate()
        XCTAssertEqual(chosen, [.history("trains")])
        type("another.invalid")
        menu.move(-1)
        XCTAssertTrue(last.isAccessibilitySelected())
        XCTAssertTrue(last.accessibilityLabel()?.contains("another.invalid") == true)
        last.activate()
        XCTAssertEqual(chosen.last, .web("another.invalid"))
        menu.update([])
        type("again")
        first.activate()
        XCTAssertEqual(chosen.count, 2)
    }

    @MainActor
    func testCompactSuggestionsKeepTheKeyboardSelectionVisible() throws {
        NativeTestApplication.start()
        let visits = (0..<7).map { index in
            HistoryVisit(id: String(index), sessionID: "example", profile: HistorySession.desktopProfile,
                         source: .human, reason: nil, agentSessionID: nil, url: "https://example.invalid/\(index)",
                         title: "Page \(index)", metadata: [:], visitedAt: Date(timeIntervalSince1970: 0))
        }
        let invalid = BrowserOmnibar.options(text: "file:///tmp/example", preferHistory: true, visits: visits)
        XCTAssertTrue(invalid.isEmpty, "An invalid address must not quietly select the first history match")
        let controller = DesktopBrowserWindowController(dataStore: NativeTestApplication.statelessPages, offscreen: true)
        defer { controller.window.close() }
        controller.window.setContentSize(NSSize(width: 420, height: 280))
        NativeTestApplication.show(controller)
        let root = try XCTUnwrap(controller.window.contentView)
        root.layoutSubtreeIfNeeded()
        controller.updateSuggestions(input: "")
        let suggestions = controller.suggestions
        suggestions.update(BrowserOmnibar.options(text: "", preferHistory: true, visits: visits))
        XCTAssertEqual(suggestions.options.count, visits.count)
        root.layoutSubtreeIfNeeded()
        let lastRow = try XCTUnwrap(controls(in: suggestions).compactMap { $0 as? BrowserListRow }.last)
        let scroll = try XCTUnwrap(lastRow.enclosingScrollView, "A trackpad must reach rows below the visible area")
        XCTAssertLessThan(scroll.documentVisibleRect.height, try XCTUnwrap(scroll.documentView).bounds.height)
        lastRow.scrollToVisible(lastRow.bounds)
        XCTAssertTrue(lastRow.visibleRect.contains(lastRow.bounds))
        let editor = NSTextView()
        suggestions.move(-1)
        suggestions.move(1)
        for index in 0..<8 {
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(root.bounds.width, 420, accuracy: 1)
            XCTAssertTrue(root.bounds.contains(suggestions.frame))
            XCTAssertGreaterThanOrEqual(suggestions.frame.width, 350, "The compact menu can use the room below the toolbar icons")
            let visible = controls(in: suggestions).compactMap { $0 as? BrowserListRow }.filter { !$0.isHidden }
            let active = try XCTUnwrap(visible.first { $0.selected })
            XCTAssertTrue(active.isAccessibilitySelected())
            XCTAssertTrue(active.accessibilityLabel()?.contains("Page \(index % 7)") == true)
            XCTAssertTrue(root.bounds.contains(active.convert(active.bounds, to: root)))
            XCTAssertTrue(active.visibleRect.contains(active.bounds))
            XCTAssertTrue(controller.control(controller.addressField, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        }
        if let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] {
            try NativeCheckpoint.write(view: root, to: URL(fileURLWithPath: output).appendingPathComponent("compact-suggestions.png"))
        }
        XCTAssertTrue(controller.control(controller.addressField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertTrue(suggestions.isHidden)
        XCTAssertEqual(controller.addressField.stringValue, "")
    }

    func testOmnibarClassifiesAddressesAndEncodesWebSearch() throws {
        XCTAssertEqual(BrowserOmnibar.destination(for: "example.com/a", preferHistory: true), .page(try XCTUnwrap(URL(string: "https://example.com/a"))))
        XCTAssertEqual(BrowserOmnibar.destination(for: "localhost:8000/a", preferHistory: true), .page(try XCTUnwrap(URL(string: "http://localhost:8000/a"))))
        XCTAssertEqual(BrowserOmnibar.destination(for: "file:///tmp/example", preferHistory: true), .invalid)
        XCTAssertEqual(BrowserOmnibar.destination(for: "train fares", preferHistory: true), .history("train fares"))
        XCTAssertEqual(BrowserOmnibar.destination(for: "train fares", preferHistory: false), .web("train fares"))
        let search = try XCTUnwrap(BrowserOmnibar.webSearch("trains & buses"))
        XCTAssertEqual(URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems, [URLQueryItem(name: "q", value: "trains & buses")])
    }

    @MainActor
    func testExternalURLsMustHaveWebSchemeAndHostWithoutCredentials() throws {
        for value in ["https://example.com/path", "http://localhost:5555/", "https://[::1]/"] {
            XCTAssertTrue(DesktopBrowserWindowController.accepts(try XCTUnwrap(URL(string: value))), value)
        }
        for value in ["file:///tmp/page", "about:blank", "http:/missing", "https://user:pass@example.com"] {
            XCTAssertFalse(DesktopBrowserWindowController.accepts(try XCTUnwrap(URL(string: value))), value)
        }
    }

    @MainActor
    private func waitForPage(_ title: String, controller: DesktopBrowserWindowController) async throws {
        try await waitUntil("loading \(title), url=\(controller.webView.url?.absoluteString ?? "nil")", timeout: 5) {
            (!controller.webView.isLoading && controller.webView.title == title) ||
                !controller.statusLabel.isHidden
        }
        if controller.webView.title != title {
            throw DesktopFixtureError.navigation(controller.statusLabel.stringValue)
        }
    }

    @MainActor
    func testContinuousHistoryAndReturnToPlace() async throws {
        NativeTestApplication.start()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = BrowserHistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite"), embedding: { _ in nil })
        let start = Date(timeIntervalSince1970: 1_735_732_800)
        let url = try XCTUnwrap(URL(string: "https://rail.example.invalid/"))
        // Build the window while the store prepares the fixture. Showing the
        // window starts the timeline read, so join the seed before then.
        async let seeded: Void = history.seedRoutes(url: url, start: start)
        let controller = DesktopBrowserWindowController(dataStore: NativeTestApplication.statelessPages, offscreen: true, history: history) { _, _ in
            XCTFail("Browsing past sessions must stay local")
            return nil
        }
        defer { controller.window.close() }
        controller.window.setContentSize(NSSize(width: 560, height: 388))
        try await seeded
        NativeTestApplication.show(controller)
        let home = controller.home, scroll = home.scroll
        controller.window.contentView?.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        let size = BrowserHistoryFeed.batchSize
        func pages() -> [HistoryPageButton] {
            table.layoutSubtreeIfNeeded()
            return controls(in: home).compactMap { $0 as? HistoryPageButton }.filter { !$0.visibleRect.isEmpty }
        }
        func visible(_ name: String) -> HistoryPageButton? { pages().first { $0.accessibilityLabel()?.contains(name) == true } }
        func bottom() {
            table.scrollRowToVisible(table.numberOfRows - 1)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        try await waitUntil("reading the first batch") { home.loadedCount == size && visible("Route 000") != nil }
        XCTAssertLessThan(controls(in: home).compactMap { $0 as? HistoryPageButton }.count, size / 2)
        // A visible page is one native control. Independent views for every
        // label and icon used to make layout dominate the cost of Back.
        let firstButton = try XCTUnwrap(visible("Route 000"))
        XCTAssertFalse(firstButton.subviews.contains { $0 is NSTextField || $0 is NSImageView })
        XCTAssertTrue(firstButton.toolTip?.contains("rail.example.invalid/000") == true)
        XCTAssertEqual(home.loadedCount, size)
        // The first page gesture must move the document even with no selection.
        // The fixture alternates rows with and without a reason for the visit.
        let first = scroll.documentVisibleRect
        let firstRow = table.rows(in: first).location
        XCTAssertTrue(home.navigate(keyCode: 121))
        let second = scroll.documentVisibleRect
        XCTAssertGreaterThan(table.rows(in: second).location, firstRow)
        XCTAssertNil(visible("Route 000"))
        XCTAssertEqual(pages().filter { $0.isAccessibilitySelected() }.count, 1)
        XCTAssertTrue(controller.window.firstResponder === table)
        XCTAssertTrue(home.navigate(keyCode: 116))
        XCTAssertEqual(scroll.documentVisibleRect.minY, first.minY, accuracy: 1)
        XCTAssertEqual(table.rows(in: scroll.documentVisibleRect).location, firstRow)
        XCTAssertNotNil(visible("Route 000"))
        XCTAssertEqual(pages().filter { $0.isAccessibilitySelected() }.count, 1)
        XCTAssertTrue(home.navigate(keyCode: 49))
        XCTAssertEqual(scroll.documentVisibleRect.minY, second.minY, accuracy: 1)
        XCTAssertTrue(home.navigate(keyCode: 121))
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, second.minY)
        XCTAssertTrue(home.navigate(keyCode: 116))
        XCTAssertEqual(scroll.documentVisibleRect.minY, second.minY, accuracy: 1)
        XCTAssertTrue(home.navigate(keyCode: 53))
        bottom()
        try await waitUntil("appending to the same document") { home.loadedCount == 2 * size }
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 0)
        try await capture(controller, named: "08-scroll-history.png")
        bottom()
        try await waitUntil("reading the last batch") { home.loadedCount == 115 }
        bottom()
        try await waitUntil("showing the last result") { visible("Route 114") != nil }
        let location = scroll.documentVisibleRect.minY
        let action = try XCTUnwrap(visible("Route 114"))
        XCTAssertTrue(action.sendAction(action.action, to: action.target))
        try await waitUntil("opening the last session") { home.screen == .session("114") && home.loadedCount == size }
        bottom()
        try await waitUntil("appending older visits in the same session") { home.loadedCount == 53 }
        bottom()
        try await waitUntil("showing the oldest visit") { visible("Stop 52") != nil }
        let newer = HistorySession(id: "fresh", profile: HistorySession.desktopProfile, source: .human)
        try await history.recordVisit(session: newer, id: "fresh", url: url, title: "New arrival", at: start.addingTimeInterval(1))
        controller.goBack()
        try await waitUntil("returning to the anchored row after a new visit") {
            home.screen == .timeline && visible("Route 114") != nil
        }
        XCTAssertEqual(visible("Route 114")?.isAccessibilitySelected(), true)
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, location)
        XCTAssertTrue(home.navigate(keyCode: 115))
        XCTAssertLessThanOrEqual(scroll.documentVisibleRect.minY, 1)
        try await waitUntil("returning to the newest visit") { visible("New arrival") != nil }
        let filter = try XCTUnwrap(controls(in: home).first { $0.accessibilityLabel() == "Agents" })
        XCTAssertTrue(controller.window.makeFirstResponder(filter))
        XCTAssertTrue(home.navigate(keyCode: 125))
        XCTAssertTrue(controller.window.firstResponder === table)
        XCTAssertEqual(visible("Route 000")?.isAccessibilitySelected(), true)
        let latest = HistorySession(id: "latest", profile: HistorySession.desktopProfile, source: .human)
        try await history.recordVisit(session: latest, id: "latest", url: url, title: "Latest arrival", at: start.addingTimeInterval(2))
        await home.checkForChanges()
        try await waitUntil("retaining keyboard selection as a row arrives") {
            visible("Latest arrival") != nil && visible("Route 000")?.isAccessibilitySelected() == true
        }
        XCTAssertTrue(home.navigate(keyCode: 36))
        try await waitUntil("activating the same row") { home.screen == .session("000") && home.loadedCount == 1 }
        controller.goBack()
        try await waitUntil("restoring the selection") { visible("Route 000")?.isAccessibilitySelected() == true }
        XCTAssertTrue(filter.sendAction(filter.action, to: filter.target))
        try await waitUntil("filtering by the visitor in storage") { visible("Route 001") != nil && visible("Route 000") == nil }
        bottom()
        try await waitUntil("continuing the selected visitor") { home.loadedCount == 57 }
        bottom()
        try await waitUntil("reaching the last agent") { visible("Route 113") != nil }
        XCTAssertTrue(pages().allSatisfy { $0.accessibilityLabel()?.contains("Agent · research") == true })
        try await capture(controller, named: "09-agent-history.png")
        controller.addressField.stringValue = "Route"
        controller.submitAddress()
        try await waitUntil("searching all visits") { home.screen == .results("Route") && home.loadedCount == size }
        bottom()
        try await waitUntil("scrolling search results") { home.loadedCount == 2 * size }
        let searchTop = scroll.documentVisibleRect.minY
        XCTAssertGreaterThan(searchTop, 0)
        controller.showHistory()
        controller.addressField.stringValue = "Route"
        controller.submitAddress()
        XCTAssertTrue(filter.sendAction(filter.action, to: filter.target))
        try await waitUntil("filtering a second search for the same text") {
            home.screen == .results("Route") && home.source == .agent && home.loadedCount == size
        }
        controller.goBack()
        controller.goBack()
        try await waitUntil("restoring the first unfiltered search") {
            home.screen == .results("Route") && home.source == nil && home.loadedCount == 2 * size
        }
        XCTAssertEqual(scroll.documentVisibleRect.minY, searchTop, accuracy: 1)
        controller.goBack()
        try await waitUntil("returning to the selected visitor") { home.source == .agent && visible("Route 113") != nil }
        XCTAssertTrue(home.navigate(keyCode: 119))
        let agentTop = scroll.documentVisibleRect.minY
        XCTAssertTrue(home.navigate(keyCode: 36))
        try await waitUntil("opening the last agent by keyboard") { home.screen == .session("113") && home.loadedCount == 1 }

        // The two timelines in the window's Back list can have different
        // filters, keyboard selections and positions.
        let allSessions = try XCTUnwrap(controls(in: home).first { $0.accessibilityLabel() == "All sessions" })
        XCTAssertTrue(allSessions.sendAction(allSessions.action, to: allSessions.target))
        try await waitUntil("starting All sessions at the previous position") {
            home.screen == .timeline && home.source == .agent && visible("Route 113") != nil
        }
        let you = try XCTUnwrap(controls(in: home).first { $0.accessibilityLabel() == "You" })
        XCTAssertTrue(you.sendAction(you.action, to: you.target))
        try await waitUntil("opening a separate personal timeline") { home.source == .human && visible("Latest arrival") != nil }
        XCTAssertTrue(home.navigate(keyCode: 121))
        let personalTop = scroll.documentVisibleRect.minY
        let personalLabel = try XCTUnwrap(pages().first { $0.isAccessibilitySelected() }?.accessibilityLabel())
        XCTAssertGreaterThan(personalTop, 0)
        XCTAssertLessThan(personalTop, agentTop)
        try await capture(controller, named: "10-personal-history.png")
        controller.goBack()
        controller.goBack()
        XCTAssertEqual(home.source, .agent)
        try await waitUntil("Back restoring the first timeline") {
            home.screen == .timeline && visible("Route 113")?.isAccessibilitySelected() == true
        }
        XCTAssertEqual(scroll.documentVisibleRect.minY, agentTop, accuracy: 1)
        try await capture(controller, named: "11-back-to-agents.png")
        controller.goForward()
        controller.goForward()
        try await waitUntil("Forward restoring the second timeline") {
            home.screen == .timeline && home.source == .human &&
                pages().first { $0.isAccessibilitySelected() }?.accessibilityLabel() == personalLabel
        }
        XCTAssertEqual(scroll.documentVisibleRect.minY, personalTop, accuracy: 1)
        try await capture(controller, named: "12-forward-to-you.png")
        controller.goBack()
        try await waitUntil("returning to the session between timelines") { home.screen == .session("113") && home.loadedCount == 1 }
        // A new branch discards the personal timeline that used to be ahead.
        controller.showHistory()
        try await waitUntil("ignoring a discarded forward entry") {
            home.screen == .timeline && home.source == .agent && visible("Route 113") != nil
        }
        controller.goBack()
        // New sessions push the entire previous viewport past the loaded prefix.
        try await history.seedArrivals(url: url, at: start.addingTimeInterval(3))
        controller.goBack()
        try await waitUntil("keeping the last agent visible and selected after a burst of new sessions") {
            home.source == .agent && visible("Route 113")?.isAccessibilitySelected() == true
        }

        let agentCount = home.loadedCount + 1
        let newest = HistorySession(id: "newest", profile: "research", source: .agent)
        try await history.recordVisit(session: newest, id: newest.id, url: url,
                                      title: "Latest transfer", at: start.addingTimeInterval(4))
        home.resume(monitor: false)
        XCTAssertTrue(home.navigate(keyCode: 115))
        // A second refresh starts before the suspended read can deliver a
        // result. Its starting position must include the user's Home key.
        home.refresh()
        try await waitUntil("respecting Home across consecutive refreshes") {
            visible("Latest transfer") != nil && visible("Route 113") == nil
        }

        let missing = try await history.readFeed(.results(""), source: nil, depth: size,
                                                 continuation: nil, revision: nil, through: "removed")
        XCTAssertEqual(missing.entries.count, size + BrowserHistoryFeed.rebuildChunkSize)
        XCTAssertTrue(missing.more)

        // The session being read can itself become the newest one. Its
        // former neighbours stay at the bottom of the timeline.
        bottom()
        try await waitUntil("reaching the last result after the arrivals") { home.loadedCount == agentCount }
        bottom()
        try await waitUntil("revealing Route 113 after the arrivals") { visible("Route 113") != nil }
        XCTAssertTrue(home.navigate(keyCode: 119))
        XCTAssertEqual(visible("Route 113")?.isAccessibilitySelected(), true)
        XCTAssertTrue(home.navigate(keyCode: 36))
        try await waitUntil("opening the last session again") { home.screen == .session("113") && home.loadedCount == 1 }
        let active = HistorySession(id: "113", profile: "research", source: .agent)
        try await history.recordVisit(session: active, id: "arrival-board", url: url.appendingPathComponent("arrivals"),
                                      title: "Arrival board", at: start.addingTimeInterval(5))
        controller.goBack()
        try await waitUntil("restoring Agents after another visit in Route 113") {
            home.screen == .timeline && home.loadedCount == agentCount
        }
        let updated = try XCTUnwrap(visible("Arrival board"))
        XCTAssertTrue(updated.isAccessibilitySelected())
        XCTAssertEqual(updated.visibleRect.height, updated.bounds.height, accuracy: 1)
        try await capture(controller, named: "13-active-session.png")
        XCTAssertTrue(home.navigate(keyCode: 36))
        try await waitUntil("reopening the session from its new position") {
            home.screen == .session("113") && home.loadedCount == 2
        }
        controller.goBack()
        try await waitUntil("restoring the updated selection") { visible("Arrival board")?.isAccessibilitySelected() == true }

        // A click takes precedence over a different keyboard selection.
        let transfer = try XCTUnwrap(visible("Latest transfer"))
        XCTAssertTrue(transfer.sendAction(transfer.action, to: transfer.target))
        try await waitUntil("opening the clicked session") { home.screen == .session(newest.id) && home.loadedCount == 1 }
        controller.goBack()
        try await waitUntil("returning to both sessions") { home.screen == .timeline && visible("Latest transfer") != nil }
        XCTAssertEqual(visible("Latest transfer")?.isAccessibilitySelected(), true)
        XCTAssertEqual(visible("Arrival board")?.isAccessibilitySelected(), false)
        XCTAssertTrue(home.navigate(keyCode: 36))
        XCTAssertEqual(home.screen, .session(newest.id))
        controller.goBack()
        try await waitUntil("returning to the clicked row") { visible("Latest transfer")?.isAccessibilitySelected() == true }
        bottom()
        try await waitUntil("scrolling away from the selected row") { visible("Route 111") != nil }
        let readingTop = scroll.documentVisibleRect.minY
        let last = HistorySession(id: "111", profile: "research", source: .agent)
        try await history.recordVisit(session: last, id: last.id, url: url.appendingPathComponent(last.id),
                                      title: "Departure board", at: start)
        await home.checkForChanges()
        try await waitUntil("refreshing the visible row after scrolling away") { visible("Departure board") != nil }
        XCTAssertEqual(scroll.documentVisibleRect.minY, readingTop, accuracy: 1)
        XCTAssertNil(visible("Latest transfer"))
        XCTAssertFalse(controller.content.subviews.contains { $0 is WKWebView }, "History never mounts a page, even after paging and Back")

        // At a full first page the opened entry can cross the boundary
        // while the last visible neighbour moves in the opposite direction.
        let edge = BrowserHistoryStore(databaseURL: directory.appendingPathComponent("edge.sqlite"), embedding: { _ in nil })
        try await edge.seedRoutes(url: url, start: start, count: size)
        let list = BrowserHistoryView(history: edge)
        list.frame = NSRect(x: 0, y: 0, width: 420, height: 236)
        controller.content.addSubview(list)
        defer { list.pause(); list.removeFromSuperview() }
        list.showSession = { [weak list] id in list?.display(.session(id), at: 1, returning: false, monitor: false) }
        list.display(.timeline, at: 0, returning: false, monitor: false)
        list.layoutSubtreeIfNeeded()
        let edgeTable = try XCTUnwrap(list.scroll.documentView as? NSTableView)
        func penultimate() -> HistoryPageButton? {
            edgeTable.layoutSubtreeIfNeeded()
            return controls(in: list).compactMap { $0 as? HistoryPageButton }.first {
                !$0.visibleRect.isEmpty && $0.accessibilityLabel()?.contains("Route 046") == true
            }
        }
        try await waitUntil("loading exactly one history batch") { list.loadedCount == size }
        edgeTable.scrollRowToVisible(edgeTable.numberOfRows - 1)
        let open = try XCTUnwrap(penultimate())
        XCTAssertTrue(open.sendAction(open.action, to: open.target))
        try await waitUntil("opening the next-to-last row") { list.screen == .session("046") && list.loadedCount == 1 }
        let neighbor = HistorySession(id: "047", profile: "research", source: .agent, reason: "Check connections")
        try await edge.recordVisit(session: neighbor, id: "updated", url: url, title: "Updated route", at: start.addingTimeInterval(1))
        try await edge.recordVisit(session: newest, id: "added", url: url, title: "Added route", at: start.addingTimeInterval(2))
        list.display(.timeline, at: 0, returning: true, monitor: false)
        try await waitUntil("following the activated row into the next batch") { list.loadedCount == size + 1 }
        XCTAssertEqual(penultimate()?.isAccessibilitySelected(), true)
        XCTAssertTrue(list.navigate(keyCode: 36))
        XCTAssertEqual(list.screen, .session("046"))
    }

    @MainActor
    func testSearchContinuationSeesAnArrivalDuringRanking() async throws {
        actor Model {
            var arrival: (@Sendable () async -> Void)?
            var queries = 0
            func onNextQuery(_ action: @escaping @Sendable () async -> Void) { arrival = action }
            func embed(_ text: String) async -> HistoryVector? {
                if text == "Route" { queries += 1 }
                if text == "Route", let action = arrival {
                    arrival = nil
                    await action()
                }
                return HistoryVector(model: "fixture/en/v1", values: [0.3, 1, -0.7])
            }
        }
        let model = Model()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = BrowserHistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite"),
                                          embedding: { await model.embed($0) })
        let url = try XCTUnwrap(URL(string: "https://rail.example.invalid/"))
        let session = HistorySession(id: "rail", profile: HistorySession.desktopProfile, source: .human)
        let start = Date(timeIntervalSince1970: 1_735_732_800)
        let size = BrowserHistoryFeed.batchSize
        for index in 0..<(size + 2) {
            try await history.recordVisit(session: session, id: "visit-\(index)", url: url,
                                          title: "Route planner", at: start)
        }
        await history.waitForIndex()
        let first = try await history.readFeed(.results("Route"), source: nil, depth: 0, continuation: nil, revision: nil)
        XCTAssertEqual(first.entries.count, size)
        XCTAssertTrue(first.more)
        let textOnly = await model.queries
        XCTAssertEqual(textOnly, 0)
        await model.onNextQuery {
            do {
                try await history.recordVisit(session: session, id: "latest", url: url,
                                              title: "Route planner", at: start.addingTimeInterval(1))
            } catch { XCTFail("Could not add a visit during ranking: \(error)") }
        }
        let second = try await history.readFeed(.results("Route"), source: nil, depth: size,
                                                continuation: first.entries.last, revision: first.revision)
        XCTAssertNotEqual(second.revision, first.revision)
        XCTAssertEqual(second.entries.first?.id, "latest")
        XCTAssertEqual(second.entries.count, size + 3)
        XCTAssertEqual(Set(second.entries.map(\.id)).count, size + 3)
        XCTAssertFalse(second.more)

        // Restore a long prefix. A missing anchor can require another read,
        // and a different visitor must not reuse the previous ranking.
        let depth = 2 * BrowserHistoryFeed.rebuildChunkSize + 1
        let agent = HistorySession(id: "travel", profile: "research", source: .agent)
        try await history.seedMatches(session: agent, count: depth + 1, url: url, at: start)
        await history.waitForIndex()
        let before = await model.queries
        let matches = try await history.readFeed(.results("Route"), source: .agent, depth: depth,
                                                 continuation: nil, revision: nil)
        XCTAssertEqual(matches.entries.map(\.id), (0..<depth).map { String(format: "%04d", $0) })
        XCTAssertTrue(matches.more)
        let after = await model.queries
        XCTAssertEqual(after - before, 1)
        let missing = try await history.readFeed(.results("Route"), source: .agent, depth: depth,
                                                 continuation: nil, revision: nil, through: "removed")
        XCTAssertEqual(missing.entries.map(\.id), (0...depth).map { String(format: "%04d", $0) })
        XCTAssertFalse(missing.more)
        let recovered = await model.queries
        XCTAssertEqual(recovered - after, 1)
        let personal = try await history.readFeed(.results("Route"), source: .human, depth: depth,
                                                  continuation: nil, revision: nil)
        XCTAssertEqual(personal.entries.map(\.id), second.entries.map(\.id))
        let final = await model.queries
        XCTAssertEqual(final - recovered, 1)
    }

    /// A stencil, a small icon, a large one, an undecodable best match and an SVG.
    /// The SVG has the best usable size and draws under the page's img-src.
    private static let rankedIcons = [
        #"<link rel="mask-icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 8'%3E%3Crect width='8' height='8' fill='red'/%3E%3C/svg%3E">"#,
        #"<link rel="icon" sizes="16x16" href="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=">"#,
        #"<link rel="apple-touch-icon" sizes="180x180" href="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=">"#,
        #"<link rel="shortcut icon" sizes="32x32" href="data:image/png;base64,AAAA">"#,
        #"<base href="https://cdn.example.invalid/assets/"><link rel="icon" sizes="48x48" href="relative.png">"#,
        #"<link rel="icon" sizes="64x64" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 8'%3E%3Ccircle cx='4' cy='4' r='3' fill='%2300f'/%3E%3C/svg%3E">"#,
    ].joined(separator: "\n")

    private func page(title: String, heading: String, icons: String? = nil) -> String {
        """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; connect-src data:">
        \(icons ?? #"<link rel="icon" href="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=">"#)
        <title>\(title)</title>
        <style>body{margin:34px;background:#f6f4ee;color:#222;font:16px -apple-system}h1{font-size:26px}</style>
        <h1>\(heading)</h1><p>Sample page for the standalone browser journey.</p>
        """
    }

    @MainActor
    private func waitUntil(_ operation: @autoclosure () -> String, timeout: TimeInterval = 3, _ ready: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !ready() {
            guard Date() < deadline else {
                // XCTest can report an earlier Swift error it observed instead of this one.
                XCTFail("timed out: \(operation())")
                throw DesktopFixtureError.timeout(operation())
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    private func capture(_ controller: DesktopBrowserWindowController, named name: String) async throws {
        guard let output = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        let content = try XCTUnwrap(controller.window.contentView)
        content.layoutSubtreeIfNeeded()
        let bitmap = try NativeCheckpoint(size: content.bounds.size)
        bitmap.context.setFillColor(BrowserSurface.panel.cgColor)
        bitmap.context.fill(content.bounds)
        if let page = controller.mountedPage, let url = page.url, DesktopBrowserWindowController.accepts(url), !page.isHidden {
            // Pixel verification tells us when WebKit has actually painted. An offscreen
            // window can wait for a throttled display frame if every snapshot asks to repaint.
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = false
            let deadline = Date().addingTimeInterval(3)
            var pagePixels: CGImage
            var background: NSColor
            repeat {
                let pageImage = try await page.takeSnapshot(configuration: configuration)
                pagePixels = try XCTUnwrap(pageImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
                let sample = try XCTUnwrap(pagePixels.cropping(to: CGRect(x: pagePixels.width - 30, y: pagePixels.height - 30, width: 1, height: 1)))
                background = try XCTUnwrap(NSBitmapImageRep(cgImage: sample).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
                if abs(background.redComponent - 246.0 / 255) < 0.04,
                   abs(background.greenComponent - 244.0 / 255) < 0.04,
                   abs(background.blueComponent - 238.0 / 255) < 0.04 { break }
                try await Task.sleep(for: .milliseconds(10))
            } while Date() < deadline
            XCTAssertEqual(background.redComponent, 246.0 / 255, accuracy: 0.04)
            XCTAssertEqual(background.greenComponent, 244.0 / 255, accuracy: 0.04)
            XCTAssertEqual(background.blueComponent, 238.0 / 255, accuracy: 0.04)
            bitmap.context.draw(pagePixels, in: page.convert(page.bounds, to: content))
        } else {
            try bitmap.draw(controller.content, at: controller.content.frame.origin)
        }
        try bitmap.draw(controller.toolbar, at: controller.toolbar.frame.origin)
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let button = try XCTUnwrap(controller.window.standardWindowButton(type))
            let image = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds))
            button.cacheDisplay(in: button.bounds, to: image)
            bitmap.context.draw(try XCTUnwrap(image.cgImage), in: button.convert(button.bounds, to: content))
        }
        if !controller.suggestions.isHidden { try bitmap.draw(controller.suggestions, at: controller.suggestions.frame.origin) }
        try bitmap.write(to: URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name))
    }
}

private enum DesktopFixtureError: LocalizedError {
    case timeout(String)
    case navigation(String)

    var errorDescription: String? {
        switch self {
        case .timeout(let operation): "Timed out while \(operation)."
        case .navigation(let detail): "Fixture navigation failed. \(detail)"
        }
    }
}

private extension BrowserHistoryStore {
    func seedMatches(session: HistorySession, count: Int, url: URL, at: Date) throws {
        for index in 0..<count {
            try recordVisit(session: session, id: String(format: "%04d", index), url: url,
                            title: "Route planner", at: at)
        }
    }

    func seedArrivals(url: URL, at: Date) throws {
        for index in 0..<72 {
            let session = HistorySession(id: "arrival-\(index)", profile: "research", source: .agent)
            try recordVisit(session: session, id: session.id, url: url, title: "Transfer \(index)", at: at)
        }
    }

    /// Keep setup on the store actor, so indexing sees one batch instead of
    /// racing the main actor for each of the 167 synthetic visits.
    func seedRoutes(url: URL, start: Date, count: Int = 115) throws {
        for index in 0..<count {
            let id = String(format: "%03d", index)
            let agent = !index.isMultiple(of: 2)
            let session = HistorySession(id: id, profile: agent ? "research" : HistorySession.desktopProfile,
                                         source: agent ? .agent : .human, reason: agent ? "Check connections" : nil)
            try recordVisit(session: session, id: id, url: url.appendingPathComponent(id),
                            title: "Route \(id)", at: start)
            if index == 114 {
                for stop in 1...52 {
                    try recordVisit(session: session, id: "stop-\(stop)", url: url.appendingPathComponent("stop/\(stop)"),
                                    title: "Stop \(stop)", at: start.addingTimeInterval(-Double(stop)))
                }
            }
        }
    }
}
