// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import Foundation
import VaporTabLink

/// One explicit offer belongs to one handoff. Use continuous time as well as the
/// signed wall clock so a clock adjustment cannot extend permission.
/// spec[impl view.remote.input-confined]
@available(macOS 26, *)
struct PhoneOffer {
    typealias Instant = ContinuousClock.Instant
    let handoff: UUID
    let origin: String
    private let deadline: Instant
    private var heartbeat: Instant?
    private var idle: Instant?
    private var pending = false
    private(set) var revision: UInt64 = 0

    init(handoff: UUID, origin: String, now: Instant) {
        self.handoff = handoff
        self.origin = origin
        deadline = now.advanced(by: .seconds(600))
    }

    var isOpen: Bool { heartbeat != nil }
    func valid(at now: Instant) -> Bool {
        now < deadline && now < (heartbeat ?? deadline) && now < (idle ?? deadline)
    }

    mutating func open(at now: Instant) throws {
        guard valid(at: now), !isOpen else { throw TabLinkError.expired }
        heartbeat = now.advanced(by: .seconds(8))
        idle = now.advanced(by: .seconds(120))
    }

    mutating func begin(_ command: TabCommand, for id: UUID, at now: Instant) throws {
        guard !pending, isOpen, valid(at: now), handoff == id else { throw TabLinkError.expired }
        switch command {
        case .poll, .updates, .startLocal, .heartbeat, .localUpdate, .stop: break
        case .tap(let x, let y, let frame):
            guard frame > 0, revision == frame, (0..<1).contains(x), (0..<1).contains(y) else { throw TabLinkError.invalid }
            idle = now.advanced(by: .seconds(120))
        case .scroll(let fraction, let frame):
            guard frame > 0, revision == frame, fraction != 0, abs(fraction) <= 1 else { throw TabLinkError.invalid }
            idle = now.advanced(by: .seconds(120))
        case .returnToAgent(let frame):
            guard frame > 0, frame == revision else { throw TabLinkError.invalid }
        }
        if command != .localUpdate { heartbeat = now.advanced(by: .seconds(8)) }
        pending = true
    }

    mutating func acknowledge(at now: Instant) throws {
        guard pending, valid(at: now) else { throw TabLinkError.expired }
        pending = false
    }

    mutating func finish(changed: Bool, at now: Instant) throws {
        guard changed || revision > 0 else { throw TabLinkError.expired }
        try acknowledge(at: now)
        if changed { revision += 1 }
    }

    /// Never transmit a URL path, query, fragment, or user information.
    static func origin(of url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty, host.utf8.count <= 253,
              host.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 })
        else { return nil }
        guard let port = url.port, port != 443 else { return "https://" + host }
        guard (1...65_535).contains(port) else { return nil }
        return "https://\(host):\(port)"
    }
}
#endif
