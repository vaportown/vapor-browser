// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import CoreMedia
import Foundation

/// A single H.264 picture for the peer's frame channel. VideoToolbox puts
/// parameter sets in the format description and length prefixes on slices.
/// The peer expects inline SPS/PPS at each IDR and four-byte start codes.
public struct RemoteViewAccessUnit: Sendable {
    public let annexB: Data
    public let keyframe: Bool
    static let limit = 2 * 1024 * 1024
    private enum Failure: Error { case malformed, tooLarge }

    init(sample: CMSampleBuffer, keyframe: Bool) throws {
        guard sample.isValid, sample.dataReadiness == .ready, sample.numSamples == 1,
              let format = sample.formatDescription, format.mediaSubType == .h264,
              let block = sample.dataBuffer else { throw Failure.malformed }
        let count = CMBlockBufferGetDataLength(block)
        guard count > 0, count <= Self.limit else { throw Failure.tooLarge }
        var avcc = Data(count: count)
        let copied = avcc.withUnsafeMutableBytes { dest in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: dest.baseAddress!)
        }
        guard copied == noErr else { throw Failure.malformed }

        var sets: [Data] = []
        var total = 0
        var prefix: Int32 = 0
        var index = 0
        repeat {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size, parameterSetCountOut: &total, nalUnitHeaderLengthOut: &prefix)
            guard status == noErr, let pointer, total == 2, (1...1024).contains(size)
            else { throw Failure.malformed }
            if keyframe { sets.append(Data(bytes: pointer, count: size)) }
            index += 1
        } while keyframe && index < total
        try self.init(avcc: avcc, prefix: Int(prefix), sets: sets, keyframe: keyframe)
    }

    init(avcc: Data, prefix: Int, sets: [Data], keyframe: Bool) throws {
        guard [1, 2, 4].contains(prefix), avcc.count <= Self.limit else { throw Failure.malformed }
        var result = Data()
        result.reserveCapacity(avcc.count)
        func append(_ nalu: Data) throws {
            guard nalu.count + 4 <= Self.limit - result.count else { throw Failure.tooLarge }
            result.append(contentsOf: [0, 0, 0, 1])
            result.append(nalu)
        }
        if keyframe {
            // The peer keeps one SPS and one PPS. It emits the pair in a
            // single STAP-A packet, with a header and two 16-bit lengths.
            guard sets.count == 2,
                  let sps = sets.first(where: { $0.first.map { $0 & 0x9f } == 7 }),
                  let pps = sets.first(where: { $0.first.map { $0 & 0x9f } == 8 }),
                  sps.count + pps.count + 5 <= 1024 else { throw Failure.malformed }
            try append(sps)
            try append(pps)
        }
        var cursor = avcc.startIndex
        var picture = false
        while cursor < avcc.endIndex {
            guard prefix <= avcc.endIndex - cursor else { throw Failure.malformed }
            let size = avcc[cursor..<(cursor + prefix)].reduce(0) { $0 << 8 | Int($1) }
            cursor += prefix
            guard size > 0, size <= avcc.endIndex - cursor, avcc[cursor] & 0x80 == 0 else { throw Failure.malformed }
            let type = avcc[cursor] & 0x1f
            switch type {
            case 1, 5:
                guard (type == 5) == keyframe else { throw Failure.malformed }
                picture = true
            case 6: break // Preserve supplemental information.
            case 7, 8:
                // The format description supplies the sets. Reject a conflicting in-band update.
                guard sets.contains(avcc[cursor..<(cursor + size)]) else { throw Failure.malformed }
            case 9: break // The RTP packetizer discards access unit delimiters.
            default: throw Failure.malformed
            }
            if type != 7 && type != 8 && type != 9 { try append(avcc[cursor..<(cursor + size)]) }
            cursor += size
        }
        guard picture else { throw Failure.malformed }
        self.annexB = result
        self.keyframe = keyframe
    }
}
#endif
