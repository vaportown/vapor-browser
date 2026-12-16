// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import CoreVideo
import XCTest
@testable import VaporBrowserRemoteView

/// Hosted runners only. The viewer reads the page marker from H.264 bytes
/// delivered by WebRTC. The host acts only on input returned by the other peer.
final class RemoteViewPeerTests: ProbeTestCase {
    @MainActor
    func testWebKitInputChangesTheDecodedWebRTCFrame() async throws {
        let peer = try XCTUnwrap(ViewLabPeer.fromEnvironment(), "The hosted test requires the pinned view_lab example.")
        defer { peer.stop() }
        let servers = try ProbeServers()
        defer { servers.stop() }
        try await servers.start()
        let viewport = CGSize(width: 640, height: 384)
        let tab = ProbeTab(size: viewport, visibility: .hidden, scale: 1)
        defer { tab.close() }
        try await tab.load(servers)
        let before = HostFocus.now()
        let first = try await tab.source.frame()
        let encoder = try RemoteViewEncoder(width: Int(first.pixelSize.width), height: Int(first.pixelSize.height))
        let key = try encoder.encodeAccessUnit(first.pixelBuffer, forceKeyframe: true)
        XCTAssertTrue(key.keyframe)
        let received = try peer.frame(key.annexB)
        let decoder = try ViewLabDecoder(keyframe: received)
        let initial = try decoder.decode(received)
        XCTAssertEqual(ProbeMarker.decode(initial, points: viewport), 0)

        let point = try await tab.center(of: "text")
        let press = ViewLabInput.pointer(point, down: true, epoch: first.geometryEpoch)
        let release = ViewLabInput.pointer(point, down: false, epoch: first.geometryEpoch)
        for input in [press, release] {
            XCTAssertEqual(tab.injector.send(try peer.input(input)), .injected)
            XCTAssertEqual(HostFocus.now(), before)
        }
        let focused = try await tab.until { try await tab.js("document.activeElement.id") as? String == "text" }
        guard focused else { return XCTFail("The WebRTC click missed the field.") }
        let text = "café 東京"
        XCTAssertEqual(tab.injector.send(try peer.input(.text(text))), .injected)
        let arrived = try await tab.until { try await tab.js("document.getElementById('text').value") as? String == text }
        guard arrived else { return XCTFail("The WebRTC text did not arrive.") }
        let events = try await tab.log().filter { ["mousedown", "mouseup", "input"].contains($0["type"] as? String ?? "") }
        XCTAssertEqual(events.compactMap { $0["type"] as? String }, ["mousedown", "mouseup", "input"])
        XCTAssertTrue(events.allSatisfy { $0["trusted"] as? Bool == true && $0["target"] as? String == "text" })
        XCTAssertEqual(events.last?["data"] as? String, text)

        // The page increments its marker on mousedown and input. Wait for
        // WebKit to paint both, then check the marker after decoding.
        var updated: RemoteViewFrame?
        let painted = try await tab.until {
            let frame = try await tab.source.frame()
            guard ProbeMarker.decode(frame) == 2 else { return false }
            updated = frame
            return true
        }
        guard painted, let updated else { return XCTFail("WebKit did not paint both events.") }
        let delta = try encoder.encodeAccessUnit(updated.pixelBuffer)
        XCTAssertFalse(delta.keyframe)
        let delivered = try peer.frame(delta.annexB)
        let image = try decoder.decode(delivered)
        let marker = try XCTUnwrap(ProbeMarker.decode(image, points: viewport))
        XCTAssertEqual(marker, 2)

        tab.resize(to: CGSize(width: 512, height: 384))
        XCTAssertEqual(tab.injector.send(try peer.input(press)), .dropped("stale geometry"))
        try peer.checkDisconnect(frame: delta.annexB)
        let final = try await tab.seq()
        XCTAssertEqual(final, marker)
        XCTAssertEqual(HostFocus.now(), before)
        XCTAssertFalse(HostFocus.thisProcessIsFrontmost)
        QualificationRecord.set("webrtc_webkit", ["key_bytes": received.count, "delta_bytes": delivered.count,
                                                   "decoded_marker": marker, "events": events.count])
    }
}
#endif
