// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Foundation
import XCTest
@testable import VaporBrowserUI

/// No application is brought to the front. The same state transitions are
/// driven by synthetic process identities and explicit monotonic time.
@MainActor final class BrowserWatchFocusTests: XCTestCase {
    private let browser: Int32 = 5
    private let viewer = BrowserWatchFocus.Receiver(pid: 7, identity: Data([3]), verify: { true })

    private func ready(_ t: ContinuousClock.Instant, reversed: Bool = false) -> BrowserWatchFocus {
        let focus = BrowserWatchFocus(source: browser, receiver: viewer, now: t)
        XCTAssertFalse(focus.canRead(frontmost: browser, at: t))
        if !reversed { XCTAssertTrue(focus.leaving(at: t)) }
        XCTAssertTrue(focus.activate(viewer.pid, at: t))
        XCTAssertFalse(focus.canRead(frontmost: viewer.pid, at: t))
        XCTAssertTrue(focus.checked(viewer.identity, frontmost: viewer.pid, at: t))
        if reversed { XCTAssertTrue(focus.leaving(at: t)) }
        XCTAssertTrue(focus.verified)
        XCTAssertFalse(focus.canRead(frontmost: viewer.pid, at: t))
        return focus
    }

    func testOriginalProcessNeedsBothActivationAndAuthenticatedConnection() {
        let t = ContinuousClock.now
        for reversed in [true, false] {
            let visit = ready(t, reversed: reversed)
            XCTAssertTrue(visit.claim(viewer, frontmost: viewer.pid, at: t))
            XCTAssertTrue(visit.canRead(frontmost: viewer.pid, at: t + .seconds(119)))
            XCTAssertFalse(visit.canRead(frontmost: viewer.pid, at: t + .seconds(120)))
            XCTAssertFalse(visit.canRead(frontmost: viewer.pid, at: t))
        }
    }

    func testUnexpectedForegroundOrPIDReusePermanentlyWithdrawsPictures() {
        let t = ContinuousClock.now
        for foreground in [browser, 9, nil] as [Int32?] {
            let visit = ready(t)
            XCTAssertTrue(visit.claim(viewer, frontmost: viewer.pid, at: t))
            XCTAssertFalse(visit.canRead(frontmost: foreground, at: t))
            XCTAssertFalse(visit.canRead(frontmost: viewer.pid, at: t))
        }
        let replacement = BrowserWatchFocus.Receiver(pid: viewer.pid, identity: Data([4]), verify: { true })
        let visit = ready(t)
        XCTAssertFalse(visit.claim(replacement, frontmost: viewer.pid, at: t))
        XCTAssertFalse(visit.claim(viewer, frontmost: viewer.pid, at: t))
        let duplicate = ready(t)
        XCTAssertTrue(duplicate.claim(viewer, frontmost: viewer.pid, at: t))
        XCTAssertFalse(duplicate.claim(viewer, frontmost: viewer.pid, at: t))
        XCTAssertFalse(duplicate.canRead(frontmost: viewer.pid, at: t))
    }

    func testOnlyTheSelectedViewerMayCoverBrowserWhileWaitingForTheClaim() {
        let t = ContinuousClock.now
        let focus = BrowserWatchFocus(source: browser, receiver: viewer, now: t)
        XCTAssertTrue(focus.permitsOverlap(frontmost: viewer.pid, receiverVisible: true, at: t))
        XCTAssertFalse(focus.canRead(frontmost: viewer.pid, at: t))
        XCTAssertTrue(focus.leaving(at: t))
        XCTAssertTrue(focus.activate(viewer.pid, at: t))
        XCTAssertTrue(focus.permitsOverlap(frontmost: viewer.pid, receiverVisible: true, at: t))
        XCTAssertTrue(focus.checked(viewer.identity, frontmost: viewer.pid, at: t))
        XCTAssertTrue(focus.permitsOverlap(frontmost: viewer.pid, receiverVisible: true, at: t + .seconds(5)))
        XCTAssertFalse(focus.canRead(frontmost: viewer.pid, at: t + .seconds(5)))
        XCTAssertTrue(focus.claim(viewer, frontmost: viewer.pid, at: t + .seconds(6)))
        XCTAssertTrue(focus.canRead(frontmost: viewer.pid, at: t + .seconds(7)))
        let deadline = BrowserWatchFocus(source: browser, receiver: viewer, now: t)
        XCTAssertTrue(deadline.permitsOverlap(frontmost: viewer.pid, receiverVisible: true, at: t))
        XCTAssertTrue(deadline.leaving(at: t + .seconds(1)))
        XCTAssertFalse(deadline.activate(viewer.pid, at: t + .seconds(2)))
        for active in [false, true] {
            for process in [browser, Int32(9), viewer.pid] {
                let visit = ready(t)
                if active { XCTAssertTrue(visit.claim(viewer, frontmost: viewer.pid, at: t)) }
                XCTAssertFalse(visit.permitsOverlap(frontmost: process, receiverVisible: process != viewer.pid, at: t))
                XCTAssertFalse(visit.claim(viewer, frontmost: viewer.pid, at: t))
                XCTAssertFalse(visit.canRead(frontmost: viewer.pid, at: t))
            }
        }
    }

    func testDelayedOrFailedIdentityCheckCannotReopenAnOldApproval() {
        let t = ContinuousClock.now
        for failure in ["expired", "replaced", "failed", "foreground", "stopped"] {
            let focus = BrowserWatchFocus(source: browser, receiver: viewer, now: t)
            XCTAssertTrue(focus.leaving(at: t))
            XCTAssertTrue(focus.activate(viewer.pid, at: t))
            if failure == "stopped" { focus.end() }
            let id = failure == "failed" ? nil : failure == "replaced" ? Data([5]) : viewer.identity
            XCTAssertFalse(focus.checked(id, frontmost: failure == "foreground" ? browser : viewer.pid,
                                         at: failure == "expired" ? t + .seconds(2) : t))
            XCTAssertFalse(focus.checked(viewer.identity, frontmost: viewer.pid, at: t))
            XCTAssertFalse(focus.canRead(frontmost: viewer.pid, at: t))
        }
        let delayedResign = BrowserWatchFocus(source: browser, receiver: viewer, now: t)
        XCTAssertTrue(delayedResign.activate(viewer.pid, at: t))
        XCTAssertTrue(delayedResign.checked(viewer.identity, frontmost: viewer.pid, at: t))
        XCTAssertFalse(delayedResign.leaving(at: t + .seconds(2)))
        XCTAssertFalse(delayedResign.claim(viewer, frontmost: viewer.pid, at: t))
        let late = ready(t)
        XCTAssertFalse(late.claim(viewer, frontmost: viewer.pid, at: t + .seconds(60)))
        let other = BrowserWatchFocus(source: browser, receiver: viewer, now: t)
        XCTAssertFalse(other.activate(9, at: t))
        XCTAssertFalse(other.activate(viewer.pid, at: t))
    }
}
#endif
