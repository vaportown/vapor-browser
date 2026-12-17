// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import CryptoKit
import Foundation
#if compiler(>=6.2)
@testable import VaporTabLink
#endif

struct ViewLabFingerprints: Equatable {
    let offer: Data
    let answer: Data

    init(_ record: Data) throws {
        guard record.count == 64 else { throw CocoaError(.fileReadCorruptFile) }
        offer = record.prefix(32)
        answer = Data(record.suffix(32))
        guard offer != answer, !offer.allSatisfy({ $0 == 0 }), !answer.allSatisfy({ $0 == 0 })
        else { throw CocoaError(.fileReadCorruptFile) }
    }
}

#if compiler(>=6.2)
/// Watch a single synthetic frame. These disposable keys exercise byte binding
/// only. The fixture has no biometric key, page, input method, or live route.
final class ViewLabOpening {
    struct Pin: Equatable {
        let peer: TabPeer
        var session: Data
        var tab: Data
        var handoff: Data
    }

    // Match vapor-view/src/wire.rs. Every field, including the timestamp,
    // is prefixed with its length as an unsigned big-endian 32-bit integer.
    private static func statement(_ fields: Data...) -> Data {
        var result = Data()
        for field in fields {
            result.append(bytes(UInt32(field.count)))
            result.append(field)
        }
        return result
    }

    static func presence(_ pin: Pin, challenge: Data, offer: Data, key: Data, time: UInt64) -> Data {
        let context = pin.peer.context
        return statement(Data("vapor-view-presence-v2".utf8), Data(context.hostDeviceID.utf8),
                         Data(context.deviceID.utf8), challenge, Data("open".utf8), Data("watch".utf8),
                         Data("handoff".utf8), pin.handoff, offer, key, bytes(time))
    }

    static func opened(_ pin: Pin, view: Data, challenge: Data, fingerprints: ViewLabFingerprints,
                       key: Data, payload: Data) -> Data {
        let context = pin.peer.context
        return statement(Data("vapor-view-host-open-v1".utf8), Data(context.hostDeviceID.utf8),
                         Data(context.deviceID.utf8), view, challenge, fingerprints.offer, fingerprints.answer,
                         key, payload)
    }

    let pin: Pin
    private let view = Data(UUID().uuidString.utf8)
    private let issued: UInt64 = 5
    private let viewerKey = P256.Signing.PrivateKey().publicKey.x963Representation
    private let hostKey = P256.Signing.PrivateKey().publicKey.x963Representation
    private var challenge: Data?
    private let presenceSignature: Data
    private let openSignature: Data
    var payload = Data("synthetic-answer".utf8)

    init(_ fingerprints: ViewLabFingerprints) throws {
        let viewer = P256.Signing.PrivateKey()
        let host = P256.Signing.PrivateKey()
        let context = try TabContext(ownerID: "sample", hostID: "studio",
                                     hostDeviceID: "dev_host", deviceID: "dev_phone")
        let peer = try TabPeer(context: context, hostPublicKey: host.publicKey.x963Representation,
                               viewerPublicKey: viewer.publicKey.x963Representation)
        pin = Pin(peer: peer, session: Data("s7".utf8), tab: Data("t7".utf8), handoff: Data("h7".utf8))
        let nonce = random32()
        challenge = nonce
        let presence = Self.presence(pin, challenge: nonce, offer: fingerprints.offer, key: viewerKey, time: issued)
        presenceSignature = try viewer.signature(for: presence).derRepresentation
        let opened = Self.opened(pin, view: view, challenge: nonce, fingerprints: fingerprints,
                                 key: hostKey, payload: payload)
        openSignature = try host.signature(for: opened).derRepresentation
    }

    /// Consume the attempt even on refusal or an interrupted read.
    func read(_ selection: Pin?, at time: UInt64, connected: ViewLabFingerprints,
              frame: () throws -> Data) throws -> Data {
        guard let nonce = challenge else { throw TabLinkError.expired }
        challenge = nil
        guard time >= issued, time - issued < 60_000 else { throw TabLinkError.expired }
        guard let selection, selection == pin else { throw TabLinkError.unauthorized }
        let peer = selection.peer
        let keys = try Pins(hostID: peer.context.hostID, host: peer.hostPublicKey, viewer: peer.viewerPublicKey)
        let presence = Self.presence(selection, challenge: nonce, offer: connected.offer, key: viewerKey, time: issued)
        try Pins.verify(presenceSignature, for: presence, by: keys.viewer)
        let opened = Self.opened(selection, view: view, challenge: nonce, fingerprints: connected,
                                 key: hostKey, payload: payload)
        try Pins.verify(openSignature, for: opened, by: keys.host)
        return try frame()
    }
}
#endif
#endif
