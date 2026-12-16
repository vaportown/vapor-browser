// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import VideoToolbox
import XCTest

/// The viewer derives everything from the received bytes. No format
/// description, sample buffer or pixel buffer is shared with the encoder.
final class ViewLabDecoder {
    private let format: CMVideoFormatDescription
    private let session: VTDecompressionSession
    private var nextTime: Int64 = 1
    private enum Failure: Error { case invalidFrame, codec(OSStatus), timeout }

    private static func units(_ bytes: Data) throws -> [Data] {
        let start = Data([0, 0, 0, 1])
        guard bytes.starts(with: start) else { throw Failure.invalidFrame }
        var units: [Data] = []
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            cursor += start.count
            let end = bytes.range(of: start, in: cursor..<bytes.endIndex)?.lowerBound ?? bytes.endIndex
            guard end > cursor else { throw Failure.invalidFrame }
            units.append(bytes.subdata(in: cursor..<end))
            cursor = end
        }
        return units
    }

    init(keyframe: Data) throws {
        let units = try Self.units(keyframe)
        guard units.count >= 3, units[0][0] & 31 == 7, units[1][0] & 31 == 8,
              units.contains(where: { $0[0] & 31 == 5 }) else { throw Failure.invalidFrame }
        var description: CMVideoFormatDescription?
        let status = units[0].withUnsafeBytes { sps in
            units[1].withUnsafeBytes { pps in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: [sps.bindMemory(to: UInt8.self).baseAddress!, pps.bindMemory(to: UInt8.self).baseAddress!],
                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }
        }
        guard status == noErr, let description else { throw Failure.codec(status) }
        format = description
        var created: VTDecompressionSession?
        let properties = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        let result = VTDecompressionSessionCreate(allocator: nil, formatDescription: description, decoderSpecification: nil,
                                                   imageBufferAttributes: properties, outputCallback: nil, decompressionSessionOut: &created)
        guard result == noErr, let created else { throw Failure.codec(result) }
        session = created
    }

    deinit { VTDecompressionSessionInvalidate(session) }

    private func sample(_ bytes: Data, keyframe: Bool) throws -> CMSampleBuffer {
        var avcc = Data()
        var slice = false
        for nalu in try Self.units(bytes) {
            let type = nalu[0] & 31
            if type == 7 || type == 8 {
                guard keyframe else { throw Failure.invalidFrame }
                continue
            }
            if type == 1 || type == 5 {
                guard (type == 5) == keyframe else { throw Failure.invalidFrame }
                slice = true
            }
            var count = UInt32(nalu.count).bigEndian
            withUnsafeBytes(of: &count) { avcc.append(contentsOf: $0) }
            avcc.append(nalu)
        }
        guard slice else { throw Failure.invalidFrame }
        var block: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: avcc.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &block)
        guard status == noErr, let block else { throw Failure.codec(status) }
        let copied = avcc.withUnsafeBytes { source in
            CMBlockBufferReplaceDataBytes(with: source.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: source.count)
        }
        guard copied == noErr else { throw Failure.codec(copied) }
        var result: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
                                        presentationTimeStamp: CMTime(value: nextTime, timescale: 60), decodeTimeStamp: .invalid)
        var size = avcc.count
        let made = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                              sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                              sampleSizeArray: &size, sampleBufferOut: &result)
        guard made == noErr, let result else { throw Failure.codec(made) }
        return result
    }

    private final class Decoded: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var result: Result<CVPixelBuffer, Failure>?
    }

    func decode(_ bytes: Data) throws -> CVPixelBuffer {
        let packet = try sample(bytes, keyframe: nextTime == 1)
        nextTime += 1
        let output = Decoded()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: packet, flags: [], infoFlagsOut: nil) {
            result, _, image, _, _ in
            if result == noErr, let image { output.result = .success(image) }
            else { output.result = .failure(.codec(result)) }
            output.ready.signal()
        }
        guard status == noErr else { throw Failure.codec(status) }
        guard output.ready.wait(timeout: .now() + 5) == .success else { throw Failure.timeout }
        let image = try XCTUnwrap(output.result).get()
        guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA else { throw Failure.invalidFrame }
        return image
    }

    func check(_ bytes: Data, light: Bool) throws {
        let image = try decode(bytes)
        guard CVPixelBufferGetWidth(image) == 320, CVPixelBufferGetHeight(image) == 192,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw Failure.invalidFrame }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let pixels = try XCTUnwrap(CVPixelBufferGetBaseAddress(image))
        let row = pixels.advanced(by: CVPixelBufferGetBytesPerRow(image) * 96).assumingMemoryBound(to: UInt8.self)
        for channel in 0..<3 {
            XCTAssertLessThan(abs(Int(row[64 * 4 + channel]) - (light ? 238 : 17)), 35)
            XCTAssertLessThan(abs(Int(row[256 * 4 + channel]) - 238), 35)
        }
    }
}
#endif
