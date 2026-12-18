// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if VAPOR_WATCH_PRIVATE_LAB && VAPOR_PRIVATE_PAIRED_WATCH && VAPOR_PRIVATE_TAB_CONTROL && canImport(VaporWatchPairedTransport)
import Foundation
import XCTest
@testable import VaporUI
@testable import VaporTabLink
@testable import VaporBrowserUI

/// Exercise the Browser's real document hold and phone approval. Only this
/// synthetic sink receives actions. No native or web events are injected.
// spec[verify view.remote.input-confined] spec[verify session.live.revocation]
@available(macOS 26, *)
extension WatchPairedPanelTests {
    func testPhoneTapAndScrollUseFreshApprovedFramesUntilBrowserStops() async throws {
        let f = try HeldPhonePage()
        defer { slot.stop(); f.close() }
        try f.accept(input: true)
        try await open(f, access: .tapAndScroll)
        let watch = try XCTUnwrap(slot.watch)
        let input = try XCTUnwrap(watch.interaction)
        let stream = Task { await watch.follow() }
        defer { stream.cancel() }
        let choices = [TabInteractionAction.tap(x: 7108, y: 900), .scroll(vertical: -525)]
        for (index, action) in choices.enumerated() {
            try await f.wait { watch.presentation.display.map(input.canSend(for:)) == true }
            let display = try XCTUnwrap(watch.presentation.display)
            try await input.send(action, for: display)
            try await f.wait { f.actions.count == index + 1 }
            XCTAssertFalse(input.canSend(for: display))
        }
        XCTAssertEqual(f.actions, choices)
        XCTAssertEqual(prompts, [.connect, .view, .tapAndScroll])
        XCTAssertEqual(f.signed.withLock { $0 }, 4)
        try await f.wait { watch.presentation.display.map(input.canSend(for:)) == true }
        let press = try XCTUnwrap(input.beginPress(on: XCTUnwrap(watch.presentation.display)))
        let hold = try XCTUnwrap(f.hold)
        hold.hangUp(hold.id)
        XCTAssertTrue(f.service.closed)
        try await f.wait { watch.presentation.ended && self.revoked == 1 }
        do { try await input.send(.tap(x: 1, y: 2), for: press); XCTFail("Accepted a retired press") }
        catch {}
        XCTAssertNil(watch.presentation.image)
        XCTAssertEqual(f.actions, choices)
        XCTAssertEqual(f.stops, 1)
    }

    func testPhonePinRemovedAfterPressCannotApplyToThePage() async throws {
        let f = try HeldPhonePage()
        defer { slot.stop(); f.close() }
        try f.accept(input: true)
        try await open(f, access: .tapAndScroll)
        let watch = try XCTUnwrap(slot.watch)
        let input = try XCTUnwrap(watch.interaction)
        let stream = Task { await watch.follow() }
        defer { stream.cancel() }
        try await f.wait { watch.presentation.display.map(input.canSend(for:)) == true }
        let press = try XCTUnwrap(input.beginPress(on: XCTUnwrap(watch.presentation.display)))
        f.current.withLock { $0 = false }
        // The message can already be on the wire. The Browser still
        // rechecks its pairing before spending the page's single stamp.
        try? await input.send(.scroll(vertical: 410), for: press)
        try await f.wait { f.service.closed && watch.presentation.ended && self.revoked == 1 }
        XCTAssertTrue(f.actions.isEmpty)
        XCTAssertEqual(f.stops, 1)
        XCTAssertNil(watch.presentation.image)
    }

    func testBrowserViewOnlyRefusesPhoneInputBeforeAnySignature() async throws {
        let f = try HeldPhonePage()
        defer { slot.stop(); f.close() }
        try f.accept()
        try await open(f, access: .tapAndScroll)
        XCTAssertNil(slot.watch)
        XCTAssertTrue(slot.failed)
        XCTAssertTrue(prompts.isEmpty)
        XCTAssertEqual(f.signed.withLock { $0 }, 0)
        XCTAssertEqual(f.reads, 0)
        XCTAssertTrue(f.actions.isEmpty)
        try await f.wait { f.service.closed && f.stops == 1 }
    }
}
#endif
#endif
