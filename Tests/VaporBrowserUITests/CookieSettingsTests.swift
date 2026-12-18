// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import WebKit
import XCTest
@testable import VaporBrowserUI

@MainActor
final class CookieSettingsTests: XCTestCase {
    private func cookie(_ name: String, domain: String = ".example.test", path: String = "/") throws -> HTTPCookie {
        try XCTUnwrap(HTTPCookie(properties: [.domain: domain, .path: path, .name: name,
                                               .value: "fixture-only-value-9af7",
                                               .secure: "TRUE", .expires: Date().addingTimeInterval(900)]))
    }

    func testMatchingUsesDocumentedNamesAndUnambiguousDomainBoundaries() throws {
        let ga = try cookie("_ga_123")
        let grouped = CookieItem.group([ga, ga])
        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped.first?.count, 2)
        XCTAssertEqual(CookieAttribution(CookieKey(ga)).vendor, "Google Analytics")
        XCTAssertEqual(CookieAttribution(CookieKey(try cookie("__stripe_mid"))).vendor, "Stripe")
        XCTAssertEqual(CookieAttribution(CookieKey(try cookie("locale", domain: "fakegithub.com"))).vendor, "fakegithub.com")
        let one = CookieVisit(sessionID: "one", host: "shop.example.test")
        let two = CookieVisit(sessionID: "two", host: "another.example.test")
        let misleading = CookieVisit(sessionID: "bad", host: "notexample.test")
        XCTAssertEqual(ObservedCookies.relatedVisit(key: CookieKey(ga), visits: ["a": one, "b": misleading]), one)
        XCTAssertNil(ObservedCookies.relatedVisit(key: CookieKey(ga), visits: ["a": one, "b": two]))
        XCTAssertNil(ObservedCookies.relatedVisit(key: CookieKey(ga), visits: ["a": misleading]))
    }

    func testArchivePreservesFirstObservationAcrossProcessesAndResetsAfterRemoval() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = CookieOriginArchive(directory: dir)
        let second = CookieOriginArchive(directory: dir)
        let baseline = CookieOrigin(firstSeen: Date(timeIntervalSinceReferenceDate: 100), inBaseline: true, visit: nil)
        let linked = CookieOrigin(firstSeen: Date(timeIntervalSinceReferenceDate: 102), inBaseline: false,
                                  visit: CookieVisit(sessionID: "session-123", host: "example.test"))
        let key = CookieKey(try cookie("sessionid")).fingerprint
        _ = try await first.reconcile(scope: .desktop, candidates: [key: baseline], observedAt: baseline.firstSeen)
        let again = try await second.reconcile(scope: .desktop, candidates: [key: linked], observedAt: linked.firstSeen)
        XCTAssertEqual(again[key], baseline)
        let lateEmpty = try await first.reconcile(scope: .desktop, candidates: [:], observedAt: Date(timeIntervalSinceReferenceDate: 101))
        XCTAssertEqual(lateEmpty[key], baseline)
        let other = try await first.reconcile(scope: .profile("default"), candidates: [key: linked], observedAt: linked.firstSeen)
        XCTAssertEqual(other[key], linked)
        _ = try await second.reconcile(scope: .desktop, candidates: [:], observedAt: Date(timeIntervalSinceReferenceDate: 103))
        let stale = try await first.reconcile(scope: .desktop, candidates: [key: baseline], observedAt: baseline.firstSeen)
        XCTAssertTrue(stale.isEmpty)
        // The first observer still holds the session link returned by the archive, while
        // another observer has already recorded that this profile no longer has the cookie.
        _ = try await second.reconcile(scope: .profile("default"), candidates: [:], observedAt: Date(timeIntervalSinceReferenceDate: 103))
        let recreatedAt = Date(timeIntervalSinceReferenceDate: 104)
        let recreated = try await first.reconcile(scope: .profile("default"), candidates: other, observedAt: recreatedAt)
        XCTAssertEqual(recreated[key], CookieOrigin(firstSeen: recreatedAt, inBaseline: false, visit: nil))

        // Empty inventories can advance the watermark without rewriting the plist. The
        // stale observation falls between these two empty reads and still predates absence.
        let emptyScope = CookieScope.profile("initially-empty")
        _ = try await second.reconcile(scope: emptyScope, candidates: [:], observedAt: baseline.firstSeen)
        _ = try await second.reconcile(scope: emptyScope, candidates: [:], observedAt: recreatedAt)
        let now = Date(timeIntervalSinceReferenceDate: 105)
        let freshKey = CookieKey(try cookie("locale")).fingerprint
        let fresh = CookieOrigin(firstSeen: now, inBaseline: false, visit: linked.visit)
        let newlyPresent = try await first.reconcile(scope: emptyScope, candidates: [key: linked, freshKey: fresh], observedAt: now)
        XCTAssertEqual(newlyPresent[key], CookieOrigin(firstSeen: now, inBaseline: false, visit: nil))
        XCTAssertEqual(newlyPresent[freshKey], fresh)
        let bytes = try Data(contentsOf: dir.appendingPathComponent("desktop.plist"))
        XCTAssertNil(bytes.range(of: Data("fixture-only-value".utf8)))
        XCTAssertNil(bytes.range(of: Data("sessionid".utf8)))
    }

    func testContinuousCookieRowsAndRestoration() throws {
        NativeTestApplication.start()
        let items = try (0..<101).map { CookieItem(try cookie(String(format: "item-%03d", $0))) }
        let view = CookieList(frame: NSRect(x: 0, y: 0, width: 420, height: 280))
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 420, height: 280),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.showOffscreen()
        defer { window.close() }
        var opened: CookieKey?
        view.open = { opened = $0 }
        view.display(cookies: items)
        view.layoutSubtreeIfNeeded()
        let table = view.table
        XCTAssertEqual(table.numberOfRows, 101)
        table.scrollRowToVisible(items.count - 1)
        table.layoutSubtreeIfNeeded()
        try click("item-100,", in: view)
        XCTAssertEqual(opened, items.last?.key)
        let y = table.visibleRect.minY
        XCTAssertGreaterThan(y, 3000)
        XCTAssertNil(find("item-000,", in: view))
        view.display(scopes: [.desktop, .profile("work")], selected: .desktop)
        view.display(cookies: items)
        XCTAssertEqual(table.visibleRect.minY, y, accuracy: 1)
        view.display(cookies: Array(items.dropFirst()))
        XCTAssertEqual(table.visibleRect.minY, y - table.rowHeight, accuracy: 1)
        table.layoutSubtreeIfNeeded()
        try checkpoint(view, name: "cookies-end.png")
        view.reset()
        view.display(cookies: Array(items.prefix(2)))
        XCTAssertEqual(table.visibleRect.minY, 0, accuracy: 1)
        try click("item-000,", in: view)
        XCTAssertEqual(opened, items.first?.key)
        XCTAssertNil(find("item-100,", in: view))
    }

    func testInspectCancelThenRemoveFromOnlyOneStore() async throws {
        // This can be the first window in a fresh XCTest process.
        NativeTestApplication.start()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let observations = CookieObservations(directory: dir)
        let store = WKWebsiteDataStore.nonPersistent()
        let other = WKWebsiteDataStore.nonPersistent()
        let ga = try cookie("_ga")
        let login = try cookie("sessionid")
        // Each ephemeral store brings up its own WebKit resources.
        let seedOtherStore = Task { @MainActor in await other.httpCookieStore.setCookie(ga) }
        await store.httpCookieStore.setCookie(ga)
        let inventory = observations.inventory(scope: .desktop, store: store)
        await inventory.refresh()
        XCTAssertTrue(try XCTUnwrap(inventory.items.first?.origin).inBaseline)
        observations.visit(profile: nil, tabID: "tab-1", sessionID: "demo", url: URL(string: "https://example.test/private")!)
        await store.httpCookieStore.setCookie(login)
        await inventory.refresh()
        let item = try XCTUnwrap(inventory.items.first { $0.key.name == "sessionid" })
        XCTAssertEqual(item.origin?.visit?.sessionID, "demo")

        var opened: String?
        var site: URL?
        var phoneEnabled = false
        let work = observations.inventory(scope: .profile("work"), store: other)
        let stores = CookieSettingsView.Stores(scopes: { [.desktop, .profile("work")] },
                                               open: { $0 == .desktop ? inventory : work })
        let phone = CookieSettingsView.PhonePasskeys(enabled: { phoneEnabled }, setEnabled: { phoneEnabled = $0 })
        let view = CookieSettingsView(inventory: inventory, stores: stores, phonePasskeys: phone,
                                      onOpenWebsite: { site = $0 }) { opened = $0 }
        let window = HandoffTestWindow(contentRect: NSRect(x: -12000, y: -12000, width: 420, height: 280),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.showOffscreen()
        defer { window.close() }
        await seedOtherStore.value
        await work.refresh()
        try click("Enable phone passkeys", in: view)
        XCTAssertTrue(phoneEnabled)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.bounds.width, 420, accuracy: 1)
        let toggle = try XCTUnwrap(find("Disable phone passkeys", in: view))
        XCTAssertGreaterThanOrEqual(toggle.bounds.width, toggle.intrinsicContentSize.width - 1)
        try checkpoint(view, name: "settings-compact.png")
        try click("Disable phone passkeys", in: view)
        XCTAssertFalse(phoneEnabled)
        try click("Personal browser", in: view)
        try checkpoint(view, name: "cookies-choose-store.png")
        try click("Agent · work", in: view)
        XCTAssertNotNil(find("_ga,", in: view))
        XCTAssertNil(find("sessionid,", in: view))
        try click("Agent · work", in: view)
        try click("Personal browser", in: view)
        let filter = try XCTUnwrap(filterField(in: view))
        filter.stringValue = "example"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        XCTAssertTrue(view.control(filter, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(filter.stringValue, "")
        filter.stringValue = "session"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        XCTAssertNotNil(find("sessionid,", in: view))
        XCTAssertNil(find("_ga,", in: view))
        XCTAssertNil(find("Clear all", in: view), "A filtered list must not offer removal of cookies outside its scope")
        XCTAssertTrue(shows("1 matching entry · 2 cookies in this store", in: view))
        try checkpoint(view, name: "cookies-filtered.png")
        filter.stringValue = "no-such-cookie"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        XCTAssertTrue(shows("No matching cookies. Change or reset the filter.", in: view))
        try checkpoint(view, name: "cookies-no-results.png")
        try click("Reset filter", in: view)
        XCTAssertEqual(filter.stringValue, "")
        XCTAssertNotNil(find("_ga,", in: view))
        window.setContentSize(NSSize(width: 740, height: 650))
        try click("sessionid,", in: view)
        XCTAssertTrue(shows("First observed", in: view))
        try checkpoint(view, name: "01-cookie-details.png")
        try click("Open matching session,", in: view)
        XCTAssertEqual(opened, "demo")
        try click("Open website,", in: view)
        XCTAssertEqual(site?.absoluteString, "https://example.test/")

        try click("Remove cookie", in: view)
        let review = try await dialog(in: window)
        XCTAssertNil(review.window?.defaultButtonCell)
        let remove = try XCTUnwrap(find("Remove cookie", in: review) as? BrowserActionButton)
        XCTAssertTrue(remove.variant == .destructive)
        XCTAssertEqual(remove.keyEquivalent, "")
        try checkpoint(review, name: "cookie-remove-review.png")
        try click("Cancel", in: review)
        await Task.yield()
        let afterCancel = await store.httpCookieStore.allCookies()
        XCTAssertEqual(afterCancel.count, 2)
        try click("Remove cookie", in: view)
        let accepted = try await dialog(in: window)
        try click("Remove cookie", in: accepted)
        try await waitUntil { inventory.items.count == 1 && self.find("Clear all", in: view)?.isEnabled == true }
        XCTAssertEqual(inventory.items.first?.key.name, "_ga")
        try click("Clear all", in: view)
        let clear = try await dialog(in: window)
        XCTAssertNil(clear.window?.defaultButtonCell)
        try checkpoint(clear, name: "cookies-clear-review.png")
        try click("Clear all cookies", in: clear)
        try await waitUntil {
            inventory.items.isEmpty && self.shows("Cookies cleared from Personal browser.", in: view)
        }
        try checkpoint(view, name: "02-empty-cookie-store.png")
        let untouched = await other.httpCookieStore.allCookies()
        XCTAssertEqual(untouched.map(\.name), ["_ga"])
    }

    private func filterField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { self.filterField(in: $0) }.first
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        var ready = condition()
        while !ready, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(8))
            ready = condition()
        }
        XCTAssertTrue(ready)
    }

    private func dialog(in window: NSWindow) async throws -> NSView {
        try await waitUntil { window.attachedSheet?.contentView != nil }
        return try XCTUnwrap(window.attachedSheet?.contentView)
    }

    private func shows(_ text: String, in view: NSView) -> Bool {
        guard !view.isHidden else { return false }
        if (view as? NSTextField)?.stringValue == text { return true }
        return view.subviews.contains { shows(text, in: $0) }
    }

    private func find(_ name: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == name || button.accessibilityLabel()?.hasPrefix(name) == true { return button }
        return view.subviews.lazy.compactMap { self.find(name, in: $0) }.first
    }

    private func click(_ name: String, in view: NSView) throws {
        let button = try XCTUnwrap(find(name, in: view), "Missing \(name)")
        XCTAssertTrue(button.isEnabled)
        _ = button.sendAction(button.action, to: button.target)
    }

    private func checkpoint(_ view: NSView, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["VLINT_WALK_DIR"] else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name)
        try NativeCheckpoint.write(view: view, to: url)
    }
}
