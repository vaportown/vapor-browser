// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
#if compiler(>=6.2)
import CryptoKit
import XCTest
@testable import VaporBrowserRemoteView
@testable import VaporTabLink

extension RemoteViewCodecTests {
    /// Shared with VaporTabLink. The four disposable X9.63 public keys
    /// and independent SHA-256 vectors fix the byte order across both packages.
    func testWatchMediaTranscriptMatchesBothPackages() throws {
        let host = try XCTUnwrap(Data(base64Encoded: "BAsMkz3GhPo1uuHZEDmyQbs7mzelhc9ad5sQe3uFBeT7+1h4iIn4kr3sN1hDEn3atGSjhdpky/9yL2aooZoGMZY="))
        let viewer = try XCTUnwrap(Data(base64Encoded: "BFbrwvqqznLzJvTw8LCEdsoIXoXQP2rU47aAa8jCdz2yM5FeeYtzKEWgQGDfQMg4GzEbNiEhXI2BJj4x3XyyIqs="))
        let viewerKey = try XCTUnwrap(Data(base64Encoded: "BNgWs/Tr727xc6CcPL60IjsNc8McDzzwvbqeflCXL7/yBzfVvHZdDww85GOJk09fnlyzV/x0wnJ6tbzlCN9mG0Y="))
        let hostKey = try XCTUnwrap(Data(base64Encoded: "BAEA3ocRj9xKmBEOX76GJBdSEiEjjDX2z+YZkqgGqYhKF1sgpzHUP3fyATny/R0DcTIH1nU1VBVl3TsBnFpQzpY="))
        let context = try TabContext(ownerID: "sample", hostID: "studio", hostDeviceID: "dev_host", deviceID: "dev_phone")
        let peer = try TabPeer(context: context, hostPublicKey: host, viewerPublicKey: viewer)
        let visit = try XCTUnwrap(UUID(uuidString: "12345678-9ABC-4DEF-ABCD-0123456789AB"))
        let id = try XCTUnwrap(UUID(uuidString: "ABCDEF12-3456-4789-A123-456789ABCDEF"))
        let handoff = "ABCDEFFF-1234-4A56-8AB0-0123456789AB"
        let view = Data("v7".utf8)
        let challenge = Data(repeating: 7, count: 32)
        let offer = Data(repeating: 1, count: 32)
        let answer = Data(repeating: 2, count: 32)
        let payload = Data("test-answer".utf8)
        let pin = ViewLabOpening.Pin(peer: peer, session: Data("s7".utf8), tab: Data("t7".utf8),
                                     handoff: Data(handoff.utf8))
        let scope = ViewLabScope(pin: pin, visit: visit, connection: id, task: Data("task7".utf8),
                                 document: Data("doc7".utf8), profile: Data("café".utf8), origin: "https://example.invalid",
                                 view: view, challenge: challenge, viewerKey: viewerKey)
        let media = try scope.media(ViewLabFingerprints(offer + answer), hostKey: hostKey, payload: payload)
        let nonce = Data(repeating: 8, count: 32)
        let picture = media.picture(nonce, revision: 0x0102_0304_0506_0708, timestamp: 0x90ab_cdef,
                                    annexB: Data([0, 0, 0, 1, 0x65, 0xab]))
        func hex(_ bytes: Data) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex(media.binding), "b1295e2c42055619527dcda61cf3ee9406dd30b213ae6af01b42b80f6620a506")
        XCTAssertEqual(hex(digest(media.pulse(nonce))), "b5c313ce1851e228303dd672408ad6bf89891c346f5de67ad24006f11347807e")
        XCTAssertEqual(hex(digest(picture)), "5bc732b8e36b579e5a0a082a2849abab8acd5db2a0dd7a762084d508fc066c50")
    }

    func testWatchRejectsMissingConflictingAndSubstitutedFingerprints() throws {
        let hash = Array(repeating: "af", count: 32).joined(separator: ":")
        let first = "a=fingerprint:SHA-256 " + hash + "\r\n"
        let second = "a=fingerprint:sha-256 " + hash.uppercased() + "\r\n"
        let known = digest(Data(("sha-256 " + hash.uppercased()).utf8))
        let record = known + Data((first + second).utf8)
        XCTAssertTrue(try ViewLabAnswer.offer(record) == known)
        for broken in [known + Data("v=0\r\n".utf8), random32() + Data(first.utf8),
                       known + Data((first + second.replacingOccurrences(of: "AF", with: "AE")).utf8),
                       known + Data(first.replacingOccurrences(of: "SHA-256", with: "SHA-1").utf8),
                       known + Data(first.replacingOccurrences(of: "af", with: "ag").utf8)] {
            XCTAssertThrowsError(try ViewLabAnswer.offer(broken))
        }
    }
}

// spec[ref view.remote.biometric-presence+2]
// spec[ref view.browser.embedded]
final class ViewLabWatchTests: XCTestCase {
    private let host = P256.Signing.PrivateKey()
    private let viewer = P256.Signing.PrivateKey()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let environment = ProcessInfo.processInfo.environment
        guard environment["VAPOR_WATCH_LAB_BRIDGE"] == nil else { return }
        if environment["VAPOR_VIEW_HOST_TESTS"] == "1" { throw TabLinkError.unavailable }
        throw XCTSkip("Set VAPOR_WATCH_LAB_BRIDGE to the pinned watch_lab executable.")
    }

    private func scope() throws -> ViewLabScope {
        let context = try TabContext(ownerID: "sample", hostID: "studio", hostDeviceID: "dev_host", deviceID: "dev_phone")
        let peer = try TabPeer(context: context, hostPublicKey: host.publicKey.x963Representation,
                               viewerPublicKey: viewer.publicKey.x963Representation)
        let pin = ViewLabOpening.Pin(peer: peer, session: Data("s7".utf8), tab: Data("t7".utf8),
                                     handoff: Data(UUID().uuidString.utf8))
        return ViewLabScope(pin: pin, visit: UUID(), connection: UUID(), task: Data("task".utf8), document: Data("doc".utf8),
                            profile: Data("sample".utf8), origin: "https://example.invalid",
                            view: Data("v7".utf8), challenge: random32(),
                            viewerKey: P256.Signing.PrivateKey().publicKey.x963Representation)
    }

    private func proof(_ selection: ViewLabScope, offer: Data) throws -> Data {
        let message = ViewLabOpening.presence(selection.pin, challenge: selection.challenge, offer: offer,
                                              key: selection.viewerKey, time: 5)
        return try viewer.signature(for: message).derRepresentation
    }

    /// Even a freshly recomputed carrier digest must not bless a different
    /// payload, an unnegotiated SDP, or an ambiguous duplicate JSON member.
    private func checkAnswer(_ opening: ViewLabWatch.Opening, view: Data) throws {
        let payload = opening.answer.payload
        let pair = opening.answer.fingerprints
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let body = try XCTUnwrap(json["body"] as? [String: Any])
        let sdp = try Data(XCTUnwrap(body["answer"] as? String).utf8)
        func parse(_ exact: Data, negotiated: Data) throws -> ViewLabAnswer {
            var record = pair.answer + digest(exact) + bytes(UInt32(negotiated.count))
            record += negotiated
            record += exact
            return try ViewLabAnswer(record, offer: pair.offer, hostKey: opening.hostKey, view: view)
        }
        XCTAssertNoThrow(try parse(payload, negotiated: sdp))
        XCTAssertThrowsError(try parse(payload + Data([32]), negotiated: sdp))
        XCTAssertThrowsError(try parse(Data(#"{"seq":1,"#.utf8) + payload.dropFirst(), negotiated: sdp))
        XCTAssertThrowsError(try parse(payload, negotiated: sdp + Data("a=inactive\r\n".utf8)))
    }

    func testFreshPulsesAndSignedPicturesCrossTheSameConnection() throws {
        let peer = try XCTUnwrap(ViewLabWatch.fromEnvironment())
        defer { peer.stop() }
        let selection = try scope()
        let proof = try proof(selection, offer: peer.offer)
        let opened = try peer.open(selection, proof: proof, time: 5, host: host)
        try checkAnswer(opened, view: selection.view)
        _ = try peer.heartbeat(random32())
        let encoder = try RemoteViewEncoder(width: 320, height: 192)
        var decoder: ViewLabDecoder?
        var last: UInt32?
        for (revision, light) in [(1, false), (2, true), (9, false)] {
            if revision == 9 { _ = try peer.heartbeat(random32()) }
            let frame = try encoder.encodeAccessUnit(RemoteViewCodecTests.markerFrame(light: light), forceKeyframe: !light)
            XCTAssertEqual(frame.keyframe, !light)
            let delivered = try peer.picture(frame.annexB, revision: UInt64(revision))
            XCTAssertNotEqual(last, delivered.timestamp)
            last = delivered.timestamp
            if !light { decoder = try ViewLabDecoder(keyframe: delivered.annexB) }
            try XCTUnwrap(decoder).check(delivered.annexB, light: light)
        }
        try peer.disconnect()
        XCTAssertThrowsError(try peer.heartbeat(random32()))
    }

    func testRefusalConsumesTheOfferAndFramesRequireTheFirstPulse() throws {
        for wrong in [true, false] {
            let peer = try XCTUnwrap(ViewLabWatch.fromEnvironment())
            defer { peer.stop() }
            let selection = try scope()
            let signed = try proof(selection, offer: peer.offer)
            if wrong {
                let stale = try proof(selection, offer: random32())
                XCTAssertThrowsError(try peer.open(selection, proof: stale, time: 5, host: host))
            } else {
                _ = try peer.open(selection, proof: signed, time: 5, host: host)
                XCTAssertThrowsError(try peer.picture(Data([0, 0, 0, 1, 5]), revision: 1))
            }
            XCTAssertThrowsError(try peer.open(selection, proof: signed, time: 5, host: host))
        }
    }
}
#endif
#endif
