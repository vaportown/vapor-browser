// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import CoreVideo
import XCTest
@testable import VaporBrowserRemoteView

/// No window, page, capture or input injection. A moving marker and a fixed
/// reference patch make a stale, blank or incorrectly decoded frame observable.
final class RemoteViewCodecTests: XCTestCase {
    func testSyntheticKeyAndDeltaFramesReachTheDecoder() throws {
        let encoder = try RemoteViewEncoder(width: 320, height: 192)
        let peer = try ViewLabPeer.fromEnvironment()
        defer { peer?.stop() }
        let key = try encoder.encodeAccessUnit(marker(light: false), forceKeyframe: true)
        XCTAssertTrue(key.keyframe)
        XCTAssertGreaterThan(key.annexB.count, 1500)
        let first = try peer?.frame(key.annexB) ?? key.annexB
        XCTAssertEqual(first, key.annexB)
        let decoder = try ViewLabDecoder(keyframe: first)
        try decoder.check(first, light: false)

        try peer?.input("pointer-down")
        try peer?.input("pointer-up")
        let delta = try encoder.encodeAccessUnit(marker(light: true))
        XCTAssertFalse(delta.keyframe)
        let second = try peer?.frame(delta.annexB) ?? delta.annexB
        XCTAssertEqual(second, delta.annexB)
        try decoder.check(second, light: true)

        // A viewer joining later can start at the next requested keyframe.
        let restart = try encoder.encodeAccessUnit(marker(light: false), forceKeyframe: true)
        XCTAssertTrue(restart.keyframe)
        let third = try peer?.frame(restart.annexB) ?? restart.annexB
        XCTAssertEqual(third, restart.annexB)
        try ViewLabDecoder(keyframe: third).check(third, light: false)
        try peer?.checkDisconnect(frame: delta.annexB)
        if peer != nil {
            print("WebRTC key, delta, and restart bytes: \(first.count), \(second.count), \(third.count). Input and disconnect checks completed.")
        }
    }

    private func marker(light: Bool) throws -> CVPixelBuffer {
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
