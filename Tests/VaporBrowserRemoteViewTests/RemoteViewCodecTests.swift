// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import CoreVideo
import CryptoKit
import XCTest
@testable import VaporBrowserRemoteView

/// No window, page, capture or input injection. A moving marker and a fixed
/// reference patch make a stale, blank or incorrectly decoded frame observable.
final class RemoteViewCodecTests: XCTestCase {
    #if compiler(>=6.2)
    // spec[verify view.remote.biometric-presence+2]
    func testWatchStatementsMatchRust() throws {
        let pair = try ViewLabFingerprints(Data(repeating: 1, count: 32) + Data(repeating: 2, count: 32))
        let pin = try ViewLabOpening(pair).pin
        let nonce = Data(repeating: 7, count: 32)
        let presence = ViewLabOpening.presence(pin, challenge: nonce, offer: pair.offer,
                                               key: Data("viewer-key".utf8), time: 5)
        let answer = ViewLabOpening.opened(pin, view: Data("v7".utf8), challenge: nonce, fingerprints: pair,
                                           key: Data("host-key".utf8), payload: Data("test-answer".utf8))
        func sha256(_ bytes: Data) -> String {
            SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
        // Produced by vapor_view::wire::{presence_statement, host_open_statement}.
        XCTAssertEqual(sha256(presence), "53ef25508892156560541c412481b6f1fc17f199d645853c185165f53da38570")
        XCTAssertEqual(sha256(answer), "cb86b50b60a0e9ffdd92a4c678103ae09dbbc287184368a14908996e0984f434")
    }

    func testWatchRefusesAChangedSelectionAndConsumesAnInterruptedOpening() throws {
        let record = Data(repeating: 1, count: 32) + Data(repeating: 2, count: 32)
        let pair = try ViewLabFingerprints(record)
        for invalid in [record.dropLast(), record + Data([0]), pair.offer + pair.offer,
                        Data(count: 32) + pair.answer, pair.offer + Data(count: 32)] {
            XCTAssertThrowsError(try ViewLabFingerprints(invalid))
        }
        var reads = 0
        func read() -> Data {
            reads += 1
            return Data()
        }
        for change in [\ViewLabOpening.Pin.session, \.tab, \.handoff] {
            let visit = try ViewLabOpening(pair)
            var other = visit.pin
            other[keyPath: change].append(0x31)
            XCTAssertThrowsError(try visit.read(other, at: 5, connected: pair, frame: read))
            XCTAssertThrowsError(try visit.read(visit.pin, at: 5, connected: pair, frame: read))
        }
        let withdrawn = try ViewLabOpening(pair)
        XCTAssertThrowsError(try withdrawn.read(nil, at: 5, connected: pair, frame: read))
        let replaced = try ViewLabOpening(pair)
        XCTAssertThrowsError(try replaced.read(ViewLabOpening(pair).pin, at: 5, connected: pair, frame: read))
        for time: UInt64 in [4, 60_005] {
            let stale = try ViewLabOpening(pair)
            XCTAssertThrowsError(try stale.read(stale.pin, at: time, connected: pair, frame: read))
        }
        let changed = try ViewLabOpening(pair)
        changed.payload.append(0)
        XCTAssertThrowsError(try changed.read(changed.pin, at: 5, connected: pair, frame: read))
        let interrupted = try ViewLabOpening(pair)
        XCTAssertThrowsError(try interrupted.read(interrupted.pin, at: 5, connected: pair) {
            throw CocoaError(.fileReadUnknown)
        })
        XCTAssertThrowsError(try interrupted.read(interrupted.pin, at: 5, connected: pair, frame: read))
        XCTAssertEqual(reads, 0)
    }

    /// Pass the verified frame through the hosted peers even when the pinned
    /// helper predates B. An explicit B request must use the connected pair.
    func testWatchVerifiesBothFingerprintsBeforeReadingOneKeyframe() throws {
        let peer = try ViewLabPeer.fromEnvironment()
        defer { peer?.stop() }
        let observed = try peer?.checkedBinding()
        let connected = try observed ?? ViewLabFingerprints(Data(repeating: 1, count: 32) + Data(repeating: 2, count: 32))
        var reads = 0
        let encoder = try RemoteViewEncoder(width: 320, height: 192)
        let markerFrame = try Self.markerFrame(light: false, sequence: 0x8123)
        let frame = try encoder.encodeAccessUnit(markerFrame, forceKeyframe: true).annexB
        func send() throws -> Data {
            reads += 1
            return try peer?.frame(frame) ?? frame
        }
        for offset in [0, 32] {
            var changed = connected.offer + connected.answer
            changed[offset] ^= 1
            let wrong = try ViewLabOpening(ViewLabFingerprints(changed))
            XCTAssertThrowsError(try wrong.read(wrong.pin, at: 6, connected: connected, frame: send))
        }
        XCTAssertEqual(reads, 0)
        let visit = try ViewLabOpening(connected)
        let current = try peer?.checkedBinding() ?? connected
        let received = try visit.read(visit.pin, at: 60_004, connected: current, frame: send)
        XCTAssertEqual(received, frame)
        let decoded = try ViewLabDecoder(keyframe: received).decode(received)
        XCTAssertEqual(ProbeMarker.decode(decoded, points: CGSize(width: 320, height: 192)), 0x8123)
        XCTAssertThrowsError(try visit.read(visit.pin, at: 60_004, connected: connected, frame: send))
        XCTAssertEqual(reads, 1)
        try peer?.checkDisconnect(frame: frame)
        if let observed { try checkReplacement(of: observed, frame: frame) }
    }

    /// Two independent connections must not satisfy one another's signatures.
    /// Combine their digests to isolate the viewer and the host checks.
    private func checkReplacement(of previous: ViewLabFingerprints, frame: Data) throws {
        let peer = try XCTUnwrap(ViewLabPeer.fromEnvironment())
        defer { peer.stop() }
        let current = try XCTUnwrap(peer.checkedBinding())
        guard previous.offer != current.offer, previous.answer != current.answer else {
            return XCTFail("A replacement connection reused a fingerprint.")
        }
        var reads = 0
        func send() throws -> Data {
            reads += 1
            return try peer.frame(frame)
        }
        for pair in [previous, try ViewLabFingerprints(previous.offer + current.answer),
                     try ViewLabFingerprints(current.offer + previous.answer)] {
            let old = try ViewLabOpening(pair)
            XCTAssertThrowsError(try old.read(old.pin, at: 6, connected: current, frame: send))
            XCTAssertThrowsError(try old.read(old.pin, at: 6, connected: pair, frame: send))
        }
        XCTAssertEqual(reads, 0)
        let fresh = try ViewLabOpening(current)
        let connected = try XCTUnwrap(peer.checkedBinding())
        let received = try fresh.read(fresh.pin, at: 6, connected: connected, frame: send)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(received, frame)
        let decoded = try ViewLabDecoder(keyframe: received).decode(received)
        XCTAssertEqual(ProbeMarker.decode(decoded, points: CGSize(width: 320, height: 192)), 0x8123)
        try peer.checkDisconnect(frame: frame)
    }
    #endif

    /// Exercise the WebKit probe's eight-point cells without opening WebKit.
    /// The hosted test reads the same pattern after a click and a text edit.
    func testProbeMarkerSurvivesKeyAndDeltaCompression() throws {
        let encoder = try RemoteViewEncoder(width: 320, height: 192)
        let peer = try ViewLabPeer.fromEnvironment()
        defer { peer?.stop() }
        var decoder: ViewLabDecoder?
        for sequence in [0, 2, 0x8123] {
            let frame = try Self.markerFrame(light: false, sequence: sequence)
            let encoded = try encoder.encodeAccessUnit(frame, forceKeyframe: decoder == nil)
            let bytes = try peer?.frame(encoded.annexB) ?? encoded.annexB
            if decoder == nil { decoder = try ViewLabDecoder(keyframe: bytes) }
            let decoded = try XCTUnwrap(decoder).decode(bytes)
            XCTAssertEqual(ProbeMarker.decode(decoded, points: CGSize(width: 320, height: 192)), sequence)
        }
    }

    func testSyntheticKeyAndDeltaFramesReachTheDecoder() throws {
        let encoder = try RemoteViewEncoder(width: 320, height: 192)
        let peer = try ViewLabPeer.fromEnvironment()
        defer { peer?.stop() }
        let key = try encoder.encodeAccessUnit(Self.markerFrame(light: false), forceKeyframe: true)
        XCTAssertTrue(key.keyframe)
        XCTAssertGreaterThan(key.annexB.count, 1500)
        let first = try peer?.frame(key.annexB) ?? key.annexB
        XCTAssertEqual(first, key.annexB)
        let decoder = try ViewLabDecoder(keyframe: first)
        try decoder.check(first, light: false)

        if let peer {
            let point = CGPoint(x: 91.5, y: 64)
            for down in [true, false] {
                let input = ViewLabInput.pointer(point, down: down, epoch: 3)
                XCTAssertEqual(try peer.input(input), input.message)
            }
            XCTAssertEqual(try peer.input(.text("café")), .text("café"))
            XCTAssertThrowsError(try peer.input(.text(String(repeating: "a", count: 12 * 1024))))
        }
        let delta = try encoder.encodeAccessUnit(Self.markerFrame(light: true))
        XCTAssertFalse(delta.keyframe)
        let second = try peer?.frame(delta.annexB) ?? delta.annexB
        XCTAssertEqual(second, delta.annexB)
        try decoder.check(second, light: true)

        // A viewer joining later can start at the next requested keyframe.
        let restart = try encoder.encodeAccessUnit(Self.markerFrame(light: false), forceKeyframe: true)
        XCTAssertTrue(restart.keyframe)
        let third = try peer?.frame(restart.annexB) ?? restart.annexB
        XCTAssertEqual(third, restart.annexB)
        try ViewLabDecoder(keyframe: third).check(third, light: false)
        try peer?.checkDisconnect(frame: delta.annexB)
        if peer != nil {
            print("WebRTC key, delta, and restart bytes: \(first.count), \(second.count), \(third.count). Input and disconnect checks completed.")
        }
    }

    static func markerFrame(light: Bool, sequence: Int? = nil) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        let properties = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        let made = CVPixelBufferCreate(nil, 320, 192, kCVPixelFormatType_32BGRA, properties, &output)
        XCTAssertEqual(made, kCVReturnSuccess)
        let buffer = try XCTUnwrap(output)
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Failure.buffer }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let pixels = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<192 {
            let row = pixels.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<320 {
                // Enough detail to exercise fragmented video packets.
                let stripe = ((x / 7) + (y / 5)).isMultiple(of: 2)
                row[x] = stripe ? 0xff333333 : 0xff999999
                if let sequence, x < 128, y < 8 {
                    row[x] = (sequence >> (15 - x / 8)) & 1 == 1 ? 0xff000000 : 0xffffffff
                }
                if (64..<128).contains(y) {
                    if (32..<96).contains(x) { row[x] = light ? 0xffeeeeee : 0xff111111 }
                    if (224..<288).contains(x) { row[x] = 0xffeeeeee }
                }
            }
        }
        return buffer
    }

    private enum Failure: Error { case buffer }

    func testConversionPreservesSlicesAndDropsTheAccessUnitDelimiter() throws {
        for prefix in [1, 2, 4] {
            let input: [[UInt8]] = [[9, 16], [6, 3], [0x65, 1], [0x65, 2]]
            var avcc = Data()
            for nalu in input {
                avcc.append(contentsOf: Array(repeating: UInt8(0), count: prefix - 1))
                avcc.append(UInt8(nalu.count))
                avcc.append(contentsOf: nalu)
            }
            let unit = try RemoteViewAccessUnit(avcc: avcc, prefix: prefix, sets: [Data([0x68, 2]), Data([0x67, 1])], keyframe: true)
            XCTAssertEqual(unit.annexB, Data([0,0,0,1,0x67,1, 0,0,0,1,0x68,2, 0,0,0,1,6,3, 0,0,0,1,0x65,1, 0,0,0,1,0x65,2]))
        }
    }

    func testConversionRefusesTruncatedMismatchedAndOversizedSamples() {
        let sets = [Data([0x67]), Data([0x68])]
        for avcc: [UInt8] in [[], [0], [0,0], [0,4,0x65], [0,1,0x41], [0,1,9], [0,1,0xe5]] {
            XCTAssertThrowsError(try RemoteViewAccessUnit(avcc: Data(avcc), prefix: 2, sets: sets, keyframe: true))
        }
        XCTAssertThrowsError(try RemoteViewAccessUnit(avcc: Data([1, 0x65]), prefix: 1, sets: [], keyframe: true))
        for invalid in [sets + [sets[0]], [sets[0], sets[0]], [Data(repeating: 0x67, count: 1024), sets[1]]] {
            XCTAssertThrowsError(try RemoteViewAccessUnit(avcc: Data([1, 0x65]), prefix: 1, sets: invalid, keyframe: true))
        }
        XCTAssertThrowsError(try RemoteViewAccessUnit(avcc: Data([1, 0x65]), prefix: 1, sets: [], keyframe: false))
        XCTAssertThrowsError(try RemoteViewAccessUnit(avcc: Data([1, 0x65]), prefix: 3, sets: sets, keyframe: true))
        var large = Data([0, 31, 255, 252, 0x65])
        large.append(Data(repeating: 1, count: RemoteViewAccessUnit.limit - large.count))
        XCTAssertThrowsError(try RemoteViewAccessUnit(avcc: large, prefix: 4, sets: sets, keyframe: true))
    }
}
#endif
