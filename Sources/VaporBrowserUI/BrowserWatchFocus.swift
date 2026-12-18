// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Foundation
#if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
import VaporTabLink
#endif

/// One visible, locally approved handoff to the verified Vapor process.
/// Leaving Browser permits a short transition, never access to pixels.
/// Returning to either app after a different activation needs new approval.
// spec[ref view.browser.pin] spec[ref session.live.revocation]
@MainActor
final class BrowserWatchFocus {
    struct Receiver: Sendable {
        let pid: Int32
        let identity: Data
        let verify: @Sendable () -> Bool
    }

    private enum Phase: Equatable {
        case waiting, leaving, checking, foreground, watching, ended
    }

    private var phase = Phase.waiting
    private var resigned = false
    private var transition: ContinuousClock.Instant?
    private let expires: ContinuousClock.Instant
    private let approval: ContinuousClock.Instant
    private let source: Int32
    let receiver: Receiver

    init(source: Int32, receiver: Receiver, now: ContinuousClock.Instant = .now) {
        self.receiver = receiver
        self.source = source
        approval = now
        expires = now + .seconds(120)
        if receiver.pid <= 0 || receiver.pid == source || receiver.identity.isEmpty { phase = .ended }
    }

    var verified: Bool { resigned && (phase == .foreground || phase == .watching) }

    @discardableResult
    func end() -> Bool {
        phase = .ended
        return false
    }

    private func timely(_ now: ContinuousClock.Instant) -> Bool {
        guard phase != .ended, now >= approval, now < expires,
              phase == .watching || now < approval + .seconds(60),
              transition.map({ now < $0 }) ?? true else { return end() }
        return true
    }

    func leaving(at now: ContinuousClock.Instant = .now) -> Bool {
        guard timely(now), !resigned else { return end() }
        resigned = true
        // Workspace activation can precede the local resignation callback.
        if phase == .foreground { transition = nil; return true }
        if phase == .checking { return true }
        guard phase == .waiting else { return end() }
        phase = .leaving
        transition = transition ?? now + .seconds(2)
        return true
    }

    /// Only the first switch to this exact process can start its off-main
    /// code identity check. Other activations retire the original visit.
    func activate(_ pid: Int32, at now: ContinuousClock.Instant = .now) -> Bool {
        guard timely(now), pid == receiver.pid, phase == .leaving || phase == .waiting else { return end() }
        transition = transition ?? now + .seconds(2)
        phase = .checking
        return true
    }

    func checked(_ identity: Data?, frontmost: Int32?, at now: ContinuousClock.Instant = .now) -> Bool {
        guard timely(now), phase == .checking, frontmost == receiver.pid, identity == receiver.identity else { return end() }
        phase = .foreground
        if resigned { transition = nil }
        return true
    }

    func claim(_ process: Receiver, frontmost: Int32?, at now: ContinuousClock.Instant = .now) -> Bool {
        guard timely(now), phase == .foreground, resigned, frontmost == receiver.pid,
              process.pid == receiver.pid, process.identity == receiver.identity else { return end() }
        phase = .watching
        return true
    }

    func valid(frontmost: Int32?, at now: ContinuousClock.Instant = .now) -> Bool {
        guard timely(now) else { return false }
        switch phase {
        case .waiting:
            return frontmost == source || frontmost == receiver.pid || end()
        case .leaving:
            return frontmost == nil || frontmost == source || frontmost == receiver.pid || end()
        case .checking, .foreground, .watching:
            return frontmost == receiver.pid || end()
        case .ended:
            return false
        }
    }

    /// Coverage by the approved receiver is possible before the two
    /// activation notifications arrive. It cannot authorize a picture or
    /// defer the deadline while waiting for either notification.
    func permitsOverlap(frontmost: Int32?, receiverVisible: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        guard timely(now), receiverVisible, frontmost == receiver.pid else { return end() }
        if phase == .waiting { transition = transition ?? now + .seconds(2) }
        return true
    }

    func canRead(frontmost: Int32?, at now: ContinuousClock.Instant = .now) -> Bool {
        valid(frontmost: frontmost, at: now) && phase == .watching
    }
}

/// Implemented only by the separately authorized local Mac path. The
/// Browser owns the document. The viewer supplies neither its identity
/// nor the activation evidence.
@MainActor protocol BrowserWatchMacService: AnyObject {
    var page: BrowserWatchDocument { get }
    var ready: Bool { get }
    #if VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport)
    func chooseTapAndScroll() throws
    func approveTapAndScroll(_ request: TabInteractionReview) throws -> Data
    #endif
    func receiver() async throws -> BrowserWatchFocus.Receiver
    func wait() async throws -> (BrowserWatchFocus.Receiver, BrowserWatchOffer)
    func close()
}
#endif
