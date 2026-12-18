// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if VAPOR_WATCH_PRIVATE_LAB && VAPOR_PRIVATE_PAIRED_WATCH && VAPOR_PRIVATE_TAB_CONTROL && canImport(VaporWatchPairedTransport)
import Foundation
import VaporBrowserCore
import VaporMacCore
import XCTest
@testable import VaporUI
@testable import VaporTabLink
@testable import VaporBrowserUI

@available(macOS 26, *)
extension WatchPairedPanelTests {
    /// Use the decoded picture and the real panel geometry. The only input
    /// sink is a synthetic document. Stop before activating a native window.
    // spec[verify view.browser.expand] spec[verify view.remote.input-confined]
    func testExpandedTapAndReturnStayWithTheOriginalPinnedRequest() async throws {
        let f = try HeldPhonePage()
        defer { slot.stop(); f.close() }
        try f.accept(input: true)
        let page = try XCTUnwrap(f.hold).selection.page
        let pin = String(decoding: page.tab, as: UTF8.self)
        let link = VaporBrowserCore.BrowserSessionLink(sessionId: String(decoding: page.session, as: UTF8.self),
                                                        taskId: String(decoding: page.task, as: UTF8.self))
        let digest = VaporBrowserCore.SessionBrowserNeed.digest(of: page.handoff.uuidString)
        let original = row(f)
        let panelLink = VaporBrowserCore.BrowserSessionLink(sessionId: original.sessionId, taskId: original.id)
        let panelRequest = try XCTUnwrap(original.browserNeed?.requestId)
        XCTAssertEqual(panelRequest, digest)
        let held = VaporMacCore.SessionBrowserTab(tabId: pin, link: .init(sessionId: "session", taskId: "task"),
            documentId: page.document.uuidString, origin: "https://example.invalid", profile: "sample",
            requestId: digest, requestKind: "handoff", canPick: false, canPreview: false)
        try await open(f, known: held, access: .tapAndScroll)
        let watch = try XCTUnwrap(slot.watch)
        let input = try XCTUnwrap(watch.interaction)
        let stream = Task { await watch.follow() }
        defer { stream.cancel() }
        try await f.wait { watch.presentation.display.map(input.canSend(for:)) == true }
        let visit = try XCTUnwrap(slot.pinnedVisit(for: original, account: account, pinned: pin))
        XCTAssertTrue(watch.matches(original, account: account, tab: held, pinned: pin))
        let image = try XCTUnwrap(watch.presentation.image)
        let size = CGSize(width: image.width, height: image.height)
        let compact = BrowserWatchViewport(picture: size, width: 192, expanded: false)
        let expanded = BrowserWatchViewport(picture: size, width: 192, expanded: true)
        XCTAssertEqual(compact.size, CGSize(width: 192, height: 144))
        XCTAssertEqual(expanded.size, CGSize(width: 288, height: 216))
        XCTAssertEqual(expanded.travel, 96)

        // Show the right edge. The tap is 75% across the document but
        // only 62.5% across the visible portion after panning.
        let viewport = CGRect(x: 32, y: 52, width: 192, height: expanded.size.height)
        let frame = CGRect(origin: viewport.origin, size: expanded.size).offsetBy(dx: -expanded.travel, dy: 0)
        let point = CGPoint(x: 152, y: 160)
        XCTAssertNil(BrowserWatchTap(bounds: frame, viewport: viewport, point: CGPoint(x: 31, y: 160)))
        let tap = try XCTUnwrap(BrowserWatchTap(bounds: frame, viewport: viewport, point: point))
        XCTAssertFalse(tap.accepts(point, in: frame, viewport: viewport.offsetBy(dx: 1, dy: 0)))
        XCTAssertTrue(f.actions.isEmpty)
        let display = try XCTUnwrap(watch.presentation.display)
        let press = try XCTUnwrap(input.beginPress(on: display))
        guard tap.accepts(point, in: frame, viewport: viewport) else { return XCTFail("Tap moved") }
        try await input.send(tap.action, for: press)
        try await f.wait { f.actions.count == 1 }
        XCTAssertEqual(f.actions, [.tap(x: 7500, y: 5000)])
        XCTAssertFalse(input.canSend(for: display))
        XCTAssertEqual(prompts, [.connect, .view, .tapAndScroll])
        XCTAssertEqual(f.hold?.selection.page, page)
        XCTAssertEqual(slot.pinnedVisit(for: original, account: account, pinned: pin), visit)

        // The Mac button first ends that exact visit. A delayed click on
        // another pin cannot disconnect this viewer or open another tab.
        XCTAssertFalse(slot.finishPinnedVisit(visit, for: original, account: account, pinned: "other"))
        XCTAssertTrue(slot.viewing)
        XCTAssertTrue(slot.finishPinnedVisit(visit, for: original, account: account, pinned: pin))
        XCTAssertFalse(slot.finishPinnedVisit(visit, for: original, account: account, pinned: pin))
        XCTAssertNil(watch.presentation.image)
        try await f.wait { f.service.closed && f.stops == 1 }

        let first = VaporBrowserCore.SessionBrowserNeed(link: link, kind: "handoff", requestId: digest, shared: false)
        let newer = VaporBrowserCore.SessionBrowserNeed(link: link, kind: "handoff",
            requestId: VaporBrowserCore.SessionBrowserNeed.digest(of: UUID().uuidString), shared: false)
        var live = ["other": newer, pin: first]
        func resolve() -> String? {
            VaporBrowserCore.SessionBrowserNeed.focusTarget(in: ["other", pin], link: panelLink,
                                                            requestId: panelRequest) { live[$0] }
        }
        XCTAssertEqual(resolve(), pin)
        live["other"] = first
        XCTAssertNil(resolve())
        live["other"] = newer
        live[pin] = newer
        XCTAssertNil(resolve())
        XCTAssertEqual(f.actions.count, 1)
    }
}
#endif
#endif
