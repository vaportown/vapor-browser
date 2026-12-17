// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if compiler(>=6.2)
import CryptoKit
import Foundation
@testable import VaporTabLink

/// Values shared locally by two synthetic endpoints. The test never uses a
/// real device key, tab, profile, or signaling connection.
struct ViewLabScope {
    let pin: ViewLabOpening.Pin
    let visit: UUID
    let connection: UUID
    let task, document, profile: Data
    let origin: String
    let view, challenge, viewerKey: Data

    func media(_ pair: ViewLabFingerprints, hostKey: Data, payload: Data) -> ViewLabMedia {
        let context = pin.peer.context
        let binding = digest(transcript("watch-binding",
            Data(context.ownerID.utf8), Data(context.hostID.utf8),
            Data(context.hostDeviceID.utf8), Data(context.deviceID.utf8),
            pin.peer.hostPublicKey, pin.peer.viewerPublicKey, Data(visit.uuidString.utf8),
            pin.session, pin.tab, pin.handoff, task, document, profile, Data(origin.utf8),
            Data(connection.uuidString.utf8), view, challenge, viewerKey, hostKey,
            pair.offer, pair.answer, digest(payload)))
        return ViewLabMedia(binding: binding)
    }
}

struct ViewLabMedia {
    let binding: Data

    func pulse(_ nonce: Data) -> Data {
        transcript("watch-pulse", binding, nonce)
    }

    func picture(_ nonce: Data, revision: UInt64, timestamp: UInt32, annexB: Data) -> Data {
        transcript("watch-picture", binding, nonce, bytes(revision), bytes(timestamp), digest(annexB))
    }
}

/// One read-only synthetic connection. The helper owns both in-memory WebRTC
/// peers. Only the signed responses travel through the reliable data channel.
/// The test supplies each challenge locally to the sender.
// spec[ref view.remote.biometric-presence+2]
// spec[ref view.browser.embedded]
final class ViewLabWatch {
    struct Opening {
        let answer: ViewLabAnswer
        let hostKey, signature: Data
    }

    struct Picture {
        let timestamp: UInt32
        let metadata, annexB: Data
    }

    let offer: Data
    private let pipe: ViewLabPipe
    private let signer = P256.Signing.PrivateKey()
    private let started = ContinuousClock.now
    private var media: ViewLabMedia?
    private var pulse: Data?
    private var revision: UInt64 = 0
    private var ended = false

    static func fromEnvironment() throws -> ViewLabWatch? {
        guard let path = ProcessInfo.processInfo.environment["VAPOR_WATCH_LAB_BRIDGE"] else { return nil }
        let pipe = try ViewLabPipe(path: path, name: "watch_lab")
        do {
            return try ViewLabWatch(pipe)
        } catch {
            pipe.stop()
            throw error
        }
    }

    private init(_ pipe: ViewLabPipe) throws {
        self.pipe = pipe
        guard try pipe.receive("R", size: 4) == Data("VWW1".utf8) else { throw TabLinkError.invalid }
        try pipe.send("O", Data())
        offer = try ViewLabAnswer.offer(pipe.receive("O", sizes: 33...8224))
    }

    func stop() {
        guard !ended else { return }
        ended = true
        media = nil
        pulse = nil
        pipe.stop()
    }

    private func attempt<T>(_ action: () throws -> T) throws -> T {
        guard !ended else { throw TabLinkError.expired }
        do { return try action() }
        catch {
            stop()
            throw error
        }
    }

    func open(_ scope: ViewLabScope, proof: Data, time: UInt64, host: P256.Signing.PrivateKey) throws -> Opening {
        try attempt {
            let peer = scope.pin.peer
            let hostKey = signer.publicKey.x963Representation
            let pins = try Pins(hostID: peer.context.hostID, host: peer.hostPublicKey, viewer: peer.viewerPublicKey)
            guard media == nil, ContinuousClock.now - started < .seconds(60),
                  scope.challenge.count == 32, scope.challenge.contains(where: { $0 != 0 }),
                  (1...64).contains(scope.view.count), host.publicKey.x963Representation == peer.hostPublicKey,
                  Set([hostKey, scope.viewerKey, peer.hostPublicKey, peer.viewerPublicKey]).count == 4
            else { throw TabLinkError.unauthorized }
            _ = try Pins.key(scope.viewerKey)
            let message = ViewLabOpening.presence(scope.pin, challenge: scope.challenge, offer: offer,
                                                  key: scope.viewerKey, time: time)
            try Pins.verify(proof, for: message, by: pins.viewer)
            try pipe.send("A", offer + hostKey + scope.view)
            let record = try pipe.receive("A", sizes: 70...(68 + 8192 + 12_288))
            let answer = try ViewLabAnswer(record, offer: offer, hostKey: hostKey, view: scope.view)
            let signed = ViewLabOpening.opened(scope.pin, view: scope.view, challenge: scope.challenge,
                                                fingerprints: answer.fingerprints, key: hostKey, payload: answer.payload)
            let signature = try host.signature(for: signed).derRepresentation
            try Pins.verify(signature, for: signed, by: pins.host)
            try pipe.send("V", answer.confirmation)
            guard try pipe.receive("V", size: 96) == answer.confirmation,
                  ContinuousClock.now - started < .seconds(60) else { throw TabLinkError.unauthorized }
            media = scope.media(answer.fingerprints, hostKey: hostKey, payload: answer.payload)
            return Opening(answer: answer, hostKey: hostKey, signature: signature)
        }
    }

    func heartbeat(_ nonce: Data) throws -> Data {
        try attempt {
            guard let media, nonce.count == 32, nonce.contains(where: { $0 != 0 }), nonce != pulse
            else { throw TabLinkError.unauthorized }
            let message = media.pulse(nonce)
            let signature = try signer.signature(for: message).derRepresentation
            try pipe.send("H", signature)
            let received = try pipe.receive("H", size: signature.count)
            try Pins.verify(received, for: message, by: signer.publicKey)
            pulse = nonce
            return received
        }
    }

    /// The sender gets a tick only after an SRTP write. It signs that tick and
    /// the original bytes. Compare both with what the receiving peer observed.
    func picture(_ frame: Data, revision next: UInt64) throws -> Picture {
        try attempt {
            guard let media, let pulse, next > revision else { throw TabLinkError.unauthorized }
            let start = ContinuousClock.now
            try pipe.send("F", frame)
            let tick = try pipe.receive("F", size: 4)
            var clock = Reader(tick)
            let timestamp = try clock.number(UInt32.self)
            let message = media.picture(pulse, revision: next, timestamp: timestamp, annexB: frame)
            let metadata = try bytes(next) + signer.signature(for: message).derRepresentation
            try pipe.send("M", tick + metadata)
            var reply = try Reader(pipe.receive("M", size: 8 + metadata.count + frame.count))
            let stamp = try reply.number(UInt32.self)
            let size = try reply.number(UInt32.self)
            guard bytes(stamp) == tick, size == metadata.count else { throw TabLinkError.unauthorized }
            let delivered = try reply.take(Int(size))
            let annexB = try reply.rest(limit: frame.count)
            var receipt = Reader(delivered)
            guard try receipt.number(UInt64.self) == next, annexB == frame,
                  ContinuousClock.now - start < .seconds(3) else { throw TabLinkError.unauthorized }
            try Pins.verify(receipt.rest(limit: 72), for: message, by: signer.publicKey)
            revision = next
            return Picture(timestamp: stamp, metadata: delivered, annexB: annexB)
        }
    }

    func disconnect() throws {
        try attempt {
            try pipe.send("D", Data())
            try pipe.receive("D", size: 0)
            try pipe.send("E", Data())
            try pipe.receive("E", size: 0)
            stop()
        }
    }
}
#endif
#endif
