// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// H.264 through VideoToolbox: High profile, real time, no frame reordering, keyframes on
/// demand. The hardware encoder runs in a system service; no codec is linked here.
public final class RemoteViewEncoder: @unchecked Sendable {
    public struct Output: Sendable {
        public let bytes: Int
        public let keyframe: Bool
        public let seconds: Double
    }

    public enum EncoderError: Error, Equatable {
        case create(OSStatus)
        case encode(OSStatus)
        case noOutput
    }

    public let width: Int32
    public let height: Int32
    private let session: VTCompressionSession
    private var frameIndex: Int64 = 0

    public init(width: Int, height: Int, bitrate: Int = 3_000_000) throws {
        self.width = Int32(width)
        self.height = Int32(height)
        let specification = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: specification,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { throw EncoderError.create(status) }
        session = created
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 600,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
        ]
        for (key, value) in properties { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit {
        VTCompressionSessionInvalidate(session)
    }

    /// Whether VideoToolbox chose the hardware encoder for this session.
    public var usesHardware: Bool {
        var value: CFTypeRef?
        let status = withUnsafeMutablePointer(to: &value) {
            VTSessionCopyProperty(session, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                  allocator: nil, valueOut: $0)
        }
        return status == noErr && (value as? Bool ?? false)
    }

    /// Encode one frame and wait for its output.
    public func encode(_ buffer: CVPixelBuffer, forceKeyframe: Bool = false) throws -> Output {
        frameIndex += 1
        let time = CMTime(value: frameIndex, timescale: 60)
        let properties = forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        final class Box: @unchecked Sendable {
            var result: Output?
            var failure: OSStatus = noErr
        }
        let box = Box()
        let started = DispatchTime.now().uptimeNanoseconds
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time,
                                                     duration: .invalid, frameProperties: properties,
                                                     infoFlagsOut: nil) { status, _, sample in
            guard status == noErr, let sample else { box.failure = status; return }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            box.result = Output(bytes: CMSampleBufferGetTotalSampleSize(sample), keyframe: !notSync,
                            seconds: Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9)
        }
        guard status == noErr else { throw EncoderError.encode(status) }
        // Real-time sessions without reordering emit each frame on completion.
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: time)
        if box.failure != noErr { throw EncoderError.encode(box.failure) }
        guard let result = box.result else { throw EncoderError.noOutput }
        return result
    }
}
#endif
