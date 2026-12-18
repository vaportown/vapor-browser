// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if VAPOR_WATCH_PRIVATE_LAB && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport)
import AppKit
import CryptoKit
import Foundation
import VaporMacCore
import XCTest
@testable import VaporUI
@testable import VaporTabLink
@testable import VaporBrowserUI

/// Exercise both sides of the real phone visit. The synthetic authority
/// signs only the two typed prompts and forwards bytes to Browser's socket.
// spec[verify view.browser.embedded] spec[verify session.live.revocation]
@available(macOS 26, *)
@MainActor
final class WatchPairedPanelTests: XCTestCase {
    let slot = BrowserWatchSlot()
    let account = UUID()
    private var selected = true
    var revoked = 0
    var prompts = [BrowserWatchPhoneGrant.Proof.Purpose]()

    func row(_ f: HeldPhonePage) -> TaskRecord {
        let hash = SHA256.hash(data: Data(("vapor.browser.request.v1:" + f.page.handoff.uuidString).utf8))
        let request = hash.map { String(format: "%02x", $0) }.joined()
        return TaskRecord(id: "task", prompt: "", title: "Document", provider: .codex, cwd: "/fixture", project: "work",
            rexSession: "", sessionId: "session", pid: 23, state: .working, headline: "", createdAtSecs: 7,
            updatedAtSecs: 62, hostId: "studio", attention: .init(kind: .question, message: "Open Browser", sinceSecs: 62),
            facets: ["vapor.browser": .object(["kind": .string("handoff"), "count": .int(1),
                "request_id": .string(request), "primary": .bool(true), "shared": .bool(true)])])
    }

    func open(_ f: HeldPhonePage, known: SessionBrowserTab? = nil,
              access: BrowserWatchAccess = .viewOnly) async throws {
        let provider = VaporUI.BrowserWatchPhone.provider(access: access, resolve: { [weak self] host, current in
            guard host == f.peer.context.hostID, current() else { throw TabLinkError.expired }
            return BrowserWatchPhoneGrant(context: f.peer.context, hostKey: f.peer.hostPublicKey,
                phoneKey: f.peer.viewerPublicKey, valid: current,
                check: { guard current() else { throw TabLinkError.expired } },
                exchange: { try await f.relay.exchange($0) },
                sign: { [weak self] proof in
                    self?.prompts.append(proof.purpose)
                    return try f.phone.signature(for: proof.statement).derRepresentation
                }, revoke: { [weak self] in self?.revoked += 1 })
        }, localTestPort: { try await f.service.localTestPort() })
        slot.begin(provider, row: row(f), account: account, tab: known,
                   current: { [weak self] in self?.selected == true })
        try await f.wait { self.slot.opening == nil }
    }

    func testPhonePanelWithdrawsDecodedPictureWhenBrowserStops() async throws {
        let f = try HeldPhonePage()
        defer { slot.stop(); f.close() }
        try f.accept()
        let start = ContinuousClock.now
        try await open(f)
        let watch = try XCTUnwrap(slot.watch)
        XCTAssertEqual(watch.access, .viewOnly)
        XCTAssertTrue(watch.matches(row(f), account: account, pinned: "pinned"))
        XCTAssertFalse(watch.matches(row(f), account: UUID()))
        XCTAssertFalse(watch.matches(row(f), account: account, pinned: "other"))
        let stream = Task { await watch.follow() }
        defer { stream.cancel() }
        try await f.wait { watch.presentation.image != nil }
        let first = ContinuousClock.now - start
        print("Synthetic paired Watch first picture including opening \(first)")
        XCTAssertEqual(watch.presentation.image?.width, 64)
        XCTAssertEqual(watch.presentation.image?.height, 48)
        let image = try XCTUnwrap(watch.presentation.image)
        let size = CGSize(width: image.width, height: image.height)
        let compact = BrowserWatchViewport(picture: size, width: 192, expanded: false)
        let larger = BrowserWatchViewport(picture: size, width: 192, expanded: true)
        XCTAssertGreaterThan(larger.travel, compact.travel)
        XCTAssertEqual(slot.pinnedVisit(for: row(f), account: account, pinned: "pinned"), watch.visit)
        #if VAPOR_PRIVATE_TAB_CONTROL
        XCTAssertNil(watch.interaction)
        XCTAssertTrue(f.actions.isEmpty)
        #endif
        XCTAssertEqual(prompts, [.connect, .view])
        XCTAssertEqual(f.signed.withLock { $0 }, 3)
        let hold = try XCTUnwrap(f.hold)
        hold.hangUp(hold.id)
        hold.hangUp(hold.id)
        XCTAssertTrue(f.service.closed)
        XCTAssertEqual(f.stops, 1)
        try await f.wait { watch.presentation.ended && self.revoked == 1 }
        XCTAssertNil(watch.presentation.image)
        XCTAssertFalse(slot.viewing)
        XCTAssertEqual(f.stops, 1)
    }

    func testPhonePanelRejectsReplacedBrowserDocumentBeforeMediaApproval() async throws {
        let f = try HeldPhonePage()
        defer { slot.stop(); f.close() }
        try f.accept()
        let known = SessionBrowserTab(tabId: "pinned", link: .init(sessionId: "session", taskId: "task"),
            documentId: UUID().uuidString, origin: "https://example.invalid", profile: "sample",
            requestId: try XCTUnwrap(row(f).browserNeed?.requestId), requestKind: "handoff",
            canPick: false, canPreview: false)
        try await open(f, known: known)
        XCTAssertTrue(slot.failed)
        XCTAssertNil(slot.watch)
        XCTAssertEqual(prompts, [.connect])
        XCTAssertEqual(f.reads, 0)
        XCTAssertEqual(revoked, 1)
    }

    func testPhonePanelClosesBrowserWhenForegroundIsLostMidCapture() async throws {
        let f = try HeldPhonePage()
        defer { slot.stop(); f.close() }
        f.pause = true
        try f.accept()
        try await open(f)
        let watch = try XCTUnwrap(slot.watch)
        let stream = Task { await watch.follow() }
        defer { stream.cancel() }
        try await f.wait { f.reads == 1 }
        selected = false
        XCTAssertFalse(watch.live)
        selected = true
        XCTAssertFalse(watch.live)
        try await f.wait { f.service.closed && watch.presentation.ended && self.revoked == 1 }
        XCTAssertNil(watch.presentation.image)
        XCTAssertEqual(f.reads, 1)
        XCTAssertEqual(f.stops, 1)
    }

    func testPhonePanelWithdrawsWhenAnotherBrowserWindowBecomesKey() async throws {
        let background = try HeldPhonePage()
        defer { background.close() }
        background.window.permitsPhoneWatch = false
        XCTAssertNil(background.service.offer.current())
        XCTAssertThrowsError(try background.accept())
        XCTAssertTrue(background.service.closed)
        XCTAssertEqual(background.reads, 0)

        let f = try HeldPhonePage()
        defer { slot.stop(); f.close() }
        f.pause = true
        try f.accept()
        try await open(f)
        let watch = try XCTUnwrap(slot.watch)
        let stream = Task { await watch.follow() }
        defer { stream.cancel() }
        try await f.wait { f.reads == 1 }
        let center = NotificationCenter.default
        center.post(name: NSWindow.didResignKeyNotification, object: background.window)
        XCTAssertFalse(f.service.closed)
        f.window.permitsPhoneWatch = false
        center.post(name: NSWindow.didResignKeyNotification, object: f.window)
        XCTAssertTrue(f.service.closed)
        f.window.permitsPhoneWatch = true
        XCTAssertNil(f.service.offer.current())
        XCTAssertFalse(try XCTUnwrap(f.hold).valid())
        try await f.wait { watch.presentation.ended && self.revoked == 1 }
        XCTAssertNil(watch.presentation.image)
        XCTAssertEqual(f.reads, 1)
        XCTAssertEqual(f.stops, 1)
    }
}
#endif
#endif
