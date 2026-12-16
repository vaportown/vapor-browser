// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if compiler(>=6.2)
import CryptoKit
import Foundation
import ImageIO
import VaporTabLink
import XCTest
@testable import VaporBrowserUI

/// In-memory peers, a synthetic frame, and a clock advanced only by the test.
@available(macOS 26, *)
@MainActor
private final class PhoneFixture {
    let id = UUID()
    let origin = "https://site.example"
    let phone = P256.Signing.PrivateKey()
    let host: TabHost
    let session: PhoneExchange
    let viewer: TabViewer
    private var time: Date { clock.wall }
    private let clock = Clock()
    private let jpeg: Data
    private(set) var renders = 0
    var version = 1
    var picture: PhonePicture?
    var taps = 0
    var paired: TabPeer?
    var interrupt: (() -> Void)?
    var denyPersistence = false
    var transitioning = false

    @MainActor private final class Clock {
        var instant = ContinuousClock.now
        var wall = Date(timeIntervalSince1970: 1_900_000_000)
    }

    init() throws {
        let signing = P256.Signing.PrivateKey()
        let hostPin = signing.publicKey.x963Representation
        host = try TabHost(hostPublicKey: hostPin, peer: nil, streaming: true) { try signing.signature(for: $0).derRepresentation }
        session = PhoneExchange(host: host, wall: { [clock] in clock.wall }, now: { [clock] in clock.instant })
        viewer = try TabViewer(hostID: "home", hostPublicKey: hostPin, viewerPublicKey: phone.publicKey.x963Representation)
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pixels = try XCTUnwrap(bitmap.makeImage())
        let data = NSMutableData()
        let out = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(out, pixels, nil)
        guard CGImageDestinationFinalize(out) else { throw TabLinkError.invalid }
        jpeg = data as Data
    }

    func advance(_ duration: Duration) { clock.instant = clock.instant.advanced(by: duration) }

    private func send(_ message: Data, phone: String = "ios", local: Bool = false) async throws -> Data {
        let envelope = try PhoneEnvelope(JSONEncoder().encode([
            "account_id": "owner", "device_id": phone, "host_id": "home",
            "host_device_id": "mac", "envelope": message.base64EncodedString(),
        ]))
        return try await session.receive(envelope, local: local, persist: { peer in
            if denyPersistence { throw TabLinkError.unavailable }
            paired = peer
        }, capture: {
            self.renders += 1
            self.interrupt?()
            guard !self.transitioning else { return nil }
            if let picture = self.picture { return picture }
            return PhonePicture(jpeg: self.jpeg, width: 16, height: 16, stamp: String(self.version))
        }, apply: { command, _ in
            if case .tap = command { self.taps += 1 }
        })
    }

    func pair() async throws {
        let enrollment = try TabPairing(qr: session.invite(), hostID: "home",
                                        viewerPublicKey: phone.publicKey.x963Representation, now: time)
        let message = try enrollment.request(signature: phone.signature(for: enrollment.statement).derRepresentation)
        let answer = try await send(message)
        let pin = try enrollment.accept(answer, now: time)
        XCTAssertEqual(pin, paired?.hostPublicKey)
        XCTAssertFalse(session.isOpen)
        XCTAssertNil(host.activeHandoff)
        XCTAssertEqual(renders, 0)
    }

    func connect() async throws {
        try await pair()
        let challenge = try viewer.challenge()
        do {
            _ = try await send(challenge)
            XCTFail("Pairing alone offered a tab")
        } catch {}
        try session.share(id, origin: origin)
        do {
            _ = try await send(challenge, phone: "other")
            XCTFail("Accepted a different device")
        } catch {}
        let reply = try await send(challenge)
        let proof = try viewer.prepare(reply, now: time)
        let signed = try viewer.open(signature: phone.signature(for: proof).derRepresentation, now: time)
        let answer = try await send(signed)
        try viewer.accept(answer, now: time)
        XCTAssertEqual(host.activeHandoff, id)
        XCTAssertTrue(session.isOpen)
    }

    func command(_ command: TabCommand) async throws -> TabReply {
        clock.wall.addTimeInterval(0.21)
        let sealed = try await send(viewer.request(command, now: time), local: command == .localUpdate)
        XCTAssertNil(sealed.range(of: jpeg))
        XCTAssertNil(sealed.range(of: Data(origin.utf8)))
        return try viewer.receive(sealed, now: time)
    }
}

final class PhoneExchangeTests: XCTestCase {
    /// spec[verify view.remote.biometric-presence+2] spec[verify view.remote.stills-sealed]
    @MainActor func testPairingIsSeparateFromOfferingAndTheAuthenticatedReturnIsExplicit() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let d = try PhoneFixture()
        try await d.connect()
        guard case .frame(let first) = try await d.command(.poll) else { return XCTFail("Expected a frame") }
        d.version += 1
        guard case .frame(let fresh) = try await d.command(.tap(x: 0.2, y: 0.5, revision: first.revision))
        else { return XCTFail("Expected a refresh") }
        XCTAssertEqual(d.taps, 0)
        let tap = try await d.command(.tap(x: 0.2, y: 0.5, revision: fresh.revision))
        XCTAssertEqual(d.taps, 1)
        XCTAssertEqual(tap, .unchanged)
        let end = try await d.command(.returnToAgent(revision: fresh.revision))
        XCTAssertEqual(end, .ended)
        XCTAssertTrue(d.session.returnedToAgent)
        XCTAssertTrue(d.session.stopped)
    }

    // spec[verify view.remote.stills-sealed] spec[verify view.remote.input-confined]
    @MainActor func testIncrementalFramesRequireTheDisplayedBaseAndStopOnTakeover() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        for local in [false, true] {
            let d = try PhoneFixture()
            try await d.connect()
            XCTAssertNil(d.session.localStream)
            d.picture = try await PhonePictureTests.picture(nil)
            let refresh: TabCommand = local ? .localUpdate : .updates
            if local {
                let start = try await d.command(.startLocal)
                let heartbeat = try await d.command(.heartbeat)
                XCTAssertEqual(start, .acknowledged)
                XCTAssertEqual(heartbeat, .acknowledged)
                XCTAssertEqual(d.renders, 0)
            }
            guard case .frame(let first) = try await d.command(refresh)
            else { return XCTFail("Missing keyframe") }
            XCTAssertEqual(d.session.localStream != nil, local)
            XCTAssertNil(first.region)
            let base = try TabImage(first)
            d.picture = try await PhonePictureTests.picture(CGRect(x: 53, y: 33, width: 42, height: 27))
            guard case .frame(let change) = try await d.command(refresh)
            else { return XCTFail("Missing update") }
            XCTAssertEqual(change.region?.base, first.revision)
            XCTAssertLessThan(change.jpeg.count, first.jpeg.count / 2)
            let updated = try TabImage(change, over: base)
            XCTAssertEqual(updated.pixels.width, first.width)
            XCTAssertEqual(updated.revision, 2)
            d.picture = try await PhonePictureTests.picture(nil)
            let stale = try await d.command(.tap(x: 0.2, y: 0.5, revision: change.revision))
            if local { XCTAssertEqual(stale, .acknowledged) }
            let result = local ? try await d.command(refresh) : stale
            guard case .frame(let latest) = result else { return XCTFail("The old tap must refresh the changed tab") }
            XCTAssertEqual(latest.region != nil, local)
            XCTAssertEqual(d.taps, 0)
            let tap = try await d.command(.tap(x: 0.2, y: 0.5, revision: latest.revision))
            XCTAssertEqual(tap, local ? .acknowledged : .unchanged)
            XCTAssertEqual(d.taps, 1)
            d.interrupt = { [weak d] in d?.session.stop() }
            do {
                _ = try await d.command(refresh)
                XCTFail("Sent an update after local takeover")
            } catch {}
            XCTAssertTrue(d.session.stopped)
            XCTAssertNil(d.session.localStream)
        }
    }

    // spec[verify view.remote.stills-sealed]
    @MainActor func testRelayCanTakeOverBeforeTheFirstImageOrAfterOneInput() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        for afterInput in [false, true] {
            let d = try PhoneFixture()
            try await d.connect()
            let accepted = try await d.command(.startLocal)
            XCTAssertEqual(accepted, .acknowledged)
            XCTAssertEqual(d.renders, 0)
            if afterInput {
                _ = try await d.command(.localUpdate)
                let tap = try await d.command(.tap(x: 0.2, y: 0.3, revision: 1))
                XCTAssertEqual(tap, .acknowledged)
                d.version += 1
            }
            guard case .frame(let frame) = try await d.command(.updates) else { return XCTFail("No relay frame") }
            XCTAssertNil(d.session.localStream)
            XCTAssertEqual(frame.revision, afterInput ? 2 : 1)
            XCTAssertEqual(d.taps, afterInput ? 1 : 0)
            let returned = try await d.command(.returnToAgent(revision: frame.revision))
            XCTAssertEqual(returned, .ended)
            XCTAssertTrue(d.session.returnedToAgent)
        }
    }

    @MainActor func testScreenUpdatesCannotKeepAnUnreachableRelayAlive() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let d = try PhoneFixture()
        try await d.connect()
        _ = try await d.command(.startLocal)
        d.advance(.seconds(7))
        _ = try await d.command(.localUpdate)
        // The signed clock advanced by less than a second. Continuous
        // time on the Mac must stop the view independently.
        d.advance(.seconds(1))
        XCTAssertThrowsError(try d.session.check())
        XCTAssertTrue(d.session.stopped)
        XCTAssertNil(d.session.localStream)
        XCTAssertEqual(d.taps, 0)
    }

    @MainActor func testStopAndExpiredPairingNeverCompleteTheHandoff() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let d = try PhoneFixture()
        try await d.connect()
        let end = try await d.command(.stop)
        XCTAssertEqual(end, .ended)
        XCTAssertFalse(d.session.returnedToAgent)
        let unpaired = try PhoneFixture()
        _ = try unpaired.session.invite()
        unpaired.advance(.seconds(120))
        XCTAssertThrowsError(try unpaired.session.check())
        XCTAssertNil(unpaired.paired)
    }

    /// spec[verify view.remote.input-confined]
    @MainActor func testTornFrameKeepsTheViewButDisarmsThePreviousPicture() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let d = try PhoneFixture()
        try await d.connect()
        guard case .frame(let first) = try await d.command(.poll) else { return XCTFail("Expected a frame") }
        d.transitioning = true
        let during = try await d.command(.tap(x: 0.2, y: 0.1, revision: first.revision))
        XCTAssertEqual(during, .unchanged)
        XCTAssertEqual(d.taps, 0)
        XCTAssertTrue(d.session.isOpen)
        d.transitioning = false
        guard case .frame(let second) = try await d.command(.tap(x: 0.2, y: 0.1, revision: first.revision))
        else { return XCTFail("Expected a new revision") }
        XCTAssertGreaterThan(second.revision, first.revision)
        XCTAssertEqual(d.taps, 0)
        _ = try await d.command(.tap(x: 0.2, y: 0.1, revision: second.revision))
        XCTAssertEqual(d.taps, 1)
    }

    @MainActor func testAChangedOrLoadingTabCannotBeReturnedByAnOldFrame() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        for loading in [false, true] {
            let d = try PhoneFixture()
            try await d.connect()
            _ = try await d.command(.poll)
            d.version += 1
            d.transitioning = loading
            do {
                _ = try await d.command(.returnToAgent(revision: 1))
                XCTFail("Acknowledged a return without seeing the latest page")
            } catch {}
            XCTAssertFalse(d.session.returnedToAgent)
            XCTAssertTrue(d.session.stopped)
        }
    }

    @MainActor func testFailedPersistenceNeverAuthorizesAView() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        let d = try PhoneFixture()
        d.denyPersistence = true
        do {
            try await d.pair()
            XCTFail("Confirmed a pairing without saving the pin")
        } catch {}
        XCTAssertNil(d.paired)
        XCTAssertTrue(d.session.stopped)
        XCTAssertThrowsError(try d.session.share(d.id, origin: d.origin))
    }

    /// spec[verify view.remote.input-confined]
    @MainActor func testLocalTakeoverAndHungCaptureDiscardPendingInput() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires macOS 26") }
        for hang in [true, false] {
            let d = try PhoneFixture()
            try await d.connect()
            _ = try await d.command(.poll)
            d.interrupt = { [weak d] in
                if hang { d?.advance(.seconds(3)) } else { d?.session.stop() }
            }
            do {
                _ = try await d.command(.tap(x: 0.5, y: 0.2, revision: 1))
                XCTFail("Acted on a revoked view")
            } catch {}
            XCTAssertEqual(d.taps, 0)
            XCTAssertTrue(d.session.stopped)
            XCTAssertFalse(d.session.returnedToAgent)
        }
    }
}
#endif
