// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Foundation
import VaporTabLink

/// One controller per offer. Stopping is terminal, including when a snapshot
/// completes after local takeover. No suspended operation can reopen a view.
/// spec[impl view.remote.biometric-presence+2]
@available(macOS 26, *)
@MainActor
final class PhoneExchange {
    private let host: TabHost
    private let wall: () -> Date
    private let now: () -> ContinuousClock.Instant
    private var pendingUntil: ContinuousClock.Instant?
    private var invitationUntil: ContinuousClock.Instant?
    private var challengeUntil: ContinuousClock.Instant?
    private var lastPicture: PhonePicture?
    private var offer: PhoneOffer?
    private(set) var stopped = false
    var localStream: TabStream? { host.stream }
    private(set) var returnedToAgent = false
    var isOpen: Bool { offer?.isOpen == true }
    var hasOffer: Bool { !stopped && offer?.valid(at: now()) == true }
    var pairing: Bool { invitationUntil != nil }

    init(host: TabHost, wall: @escaping () -> Date = Date.init,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.host = host
        self.wall = wall
        self.now = now
    }

    func invite() throws -> String {
        guard !stopped, offer == nil, !pairing else { throw TabLinkError.invalid }
        let qr = try host.beginPairing(now: wall())
        invitationUntil = now().advanced(by: .seconds(120))
        return qr
    }

    func share(_ handoff: UUID, origin: String) throws {
        guard !stopped, !pairing, offer == nil, host.peer != nil else { throw TabLinkError.invalid }
        offer = PhoneOffer(handoff: handoff, origin: origin, now: now())
    }

    func check() throws {
        let current = now()
        guard !stopped, !Task.isCancelled, !host.expire(now: wall()), offer?.valid(at: current) != false,
              [invitationUntil, challengeUntil, pendingUntil].compactMap({ $0 }).allSatisfy({ current < $0 })
        else {
            stop()
            throw TabLinkError.expired
        }
    }

    func stop() {
        stopped = true
        host.stop()
        offer = nil
        lastPicture = nil
        invitationUntil = nil
        challengeUntil = nil
    }

    func receive(_ envelope: PhoneEnvelope, local: Bool = false,
                 persist: (TabPeer) throws -> Void,
                 capture: () async throws -> PhonePicture?,
                 apply: (TabCommand, PhonePicture) async throws -> Void) async throws -> Data {
        guard pendingUntil == nil, pairing || offer != nil, !local || localStream != nil,
              host.peer.map({ $0.context == envelope.context }) ?? true else { throw TabLinkError.unavailable }
        pendingUntil = now().advanced(by: .seconds(3))
        defer { pendingUntil = nil }

        do {
            try check()
            let result = try host.receive(envelope.bytes, context: envelope.context,
                                          offered: offer?.handoff, now: wall(), local: local)
            try check()
            switch result {
            case let .paired(peer, answer):
                guard pairing, offer == nil else { throw TabLinkError.invalid }
                try persist(peer)
                invitationUntil = nil
                return answer
            case let .reply(answer):
                guard let target = offer?.handoff else { throw TabLinkError.invalid }
                if host.activeHandoff == target {
                    guard challengeUntil != nil else { throw TabLinkError.invalid }
                    try offer?.open(at: now())
                    challengeUntil = nil
                } else {
                    challengeUntil = now().advanced(by: .seconds(60))
                }
                return answer
            case let .command(id, command):
                guard let origin = offer?.origin else { throw TabLinkError.invalid }
                try offer?.begin(command, for: id, at: now())
                if command == .stop { return try end(returning: false) }
                if command == .startLocal || command == .heartbeat { return try acknowledge() }
                // Compare the exact frame and document before acting. A stale tap
                // produces a refreshed frame without clicking what replaced it.
                guard var picture = try await capture() else { return try skipFrame(for: command) }
                try check()
                switch command {
                case .poll, .updates, .localUpdate: break
                case .tap, .scroll:
                    let current = picture == lastPicture
                    if current {
                        try await apply(command, picture)
                        try check()
                    }
                    // A local viewer fetches the result over the same path
                    // as other screen changes. The relay carries only a receipt.
                    if localStream != nil { return try acknowledge() }
                    if current {
                        guard let after = try await capture() else { return try skipFrame(for: command) }
                        picture = after
                        try check()
                    }
                case .returnToAgent:
                    guard picture == lastPicture else { throw TabLinkError.expired }
                    return try end(returning: true)
                case .stop, .startLocal, .heartbeat: throw TabLinkError.invalid
                }
                let changed = lastPicture != picture
                let previous = offer?.revision
                try offer?.finish(changed: changed, at: now())
                guard let revision = offer?.revision else { throw TabLinkError.expired }
                if !changed { return try host.respond(.unchanged, now: wall()) }
                let incremental = command == .updates || command == .localUpdate
                let frame = try await picture.frame(origin: origin, revision: revision,
                                                    after: incremental ? lastPicture : nil, base: previous)
                try check()
                lastPicture = picture
                return try host.respond(.frame(frame), now: wall())
            }
        } catch {
            stop()
            throw error
        }
    }

    private func acknowledge() throws -> Data {
        try offer?.acknowledge(at: now())
        return try host.respond(.acknowledged, now: wall())
    }

    /// A transition has no usable frame. Keep polling, refuse to act on the
    /// previous picture, and publish a new revision once the page settles.
    private func skipFrame(for command: TabCommand) throws -> Data {
        try check()
        if case .returnToAgent = command { throw TabLinkError.expired }
        guard let offer, offer.revision > 0 else { throw TabLinkError.unavailable }
        lastPicture = nil
        if localStream != nil && command != .localUpdate { return try acknowledge() }
        try self.offer?.finish(changed: false, at: now())
        return try host.respond(.unchanged, now: wall())
    }

    private func end(returning: Bool) throws -> Data {
        let data = try host.respond(.ended, now: wall())
        returnedToAgent = returning
        stop()
        return data
    }
}
#endif
