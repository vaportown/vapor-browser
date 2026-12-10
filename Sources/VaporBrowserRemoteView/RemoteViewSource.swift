// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import CoreVideo
import WebKit

public enum RemoteViewSourceKind: String, Sendable {
    /// `WKWebView.takeSnapshot`: a software paint in the web content process. Needs no permission.
    case snapshot
    /// ScreenCaptureKit window capture. Needs the Screen Recording permission; a later opt-in.
    case capture
    /// The web view's layer tree shown in the Vapor app on the same host. Private interfaces.
    case layer
}

/// One frame of the web view alone: never the footer, never an approval sheet.
public struct RemoteViewFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let pointSize: CGSize
    public let pixelSize: CGSize
    public let number: UInt64
    public let geometryEpoch: UInt64
    /// Time spent in `takeSnapshot`, and in copying its image into the pixel buffer.
    public let paintSeconds: Double
    public let copySeconds: Double
}

/// Every frame source produces pixel buffers for one encoder.
@MainActor
public protocol RemoteViewFrameSource: AnyObject {
    var kind: RemoteViewSourceKind { get }
    /// Take a frame now.
    func frame() async throws -> RemoteViewFrame
}

public enum RemoteViewSourceError: Error, Equatable {
    case noImage
    case pixelBuffer(CVReturn)
}

/// The snapshot source. `scale` is output pixels per view point, capped at 2.
@MainActor
public final class SnapshotFrameSource: RemoteViewFrameSource {
    public let kind = RemoteViewSourceKind.snapshot
    public let webView: WKWebView
    public var scale: CGFloat
    public var geometryEpoch: UInt64 = 1
    private var number: UInt64 = 0
    private var lastThumbnail: UInt64?

    public init(webView: WKWebView, scale: CGFloat) {
        self.webView = webView
        self.scale = min(scale, 2)
    }

    public func frame() async throws -> RemoteViewFrame {
        let bounds = webView.bounds
        let configuration = WKSnapshotConfiguration()
        configuration.rect = bounds
        // `snapshotWidth` is in points at the window's backing scale; ask for the pixel
        // width this source wants.
        let backing = webView.window?.backingScaleFactor ?? 1
        configuration.snapshotWidth = NSNumber(value: Double(bounds.width * scale / backing))
        configuration.afterScreenUpdates = true
        let started = DispatchTime.now().uptimeNanoseconds
        let image = try await webView.takeSnapshot(configuration: configuration)
        let painted = DispatchTime.now().uptimeNanoseconds
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw RemoteViewSourceError.noImage
        }
        let buffer = try Self.pixelBuffer(from: cgImage)
        let copied = DispatchTime.now().uptimeNanoseconds
        number += 1
        return RemoteViewFrame(pixelBuffer: buffer, pointSize: bounds.size,
                               pixelSize: CGSize(width: cgImage.width, height: cgImage.height),
                               number: number, geometryEpoch: geometryEpoch,
                               paintSeconds: Double(painted - started) / 1e9,
                               copySeconds: Double(copied - painted) / 1e9)
    }

    /// The floor timer's check: a frame only when a 64 by 64 thumbnail differs from the last
    /// one this source returned, so a still page sends nothing.
    public func frameIfChanged() async throws -> RemoteViewFrame? {
        let next = try await frame()
        let hash = Self.thumbnailHash(next.pixelBuffer)
        defer { lastThumbnail = hash }
        return hash == lastThumbnail ? nil : next
    }

    /// Copy an image into an IOSurface-backed BGRA buffer that VideoToolbox can take.
    public static func pixelBuffer(from image: CGImage) throws -> CVPixelBuffer {
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, image.width, image.height,
                                         kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw RemoteViewSourceError.pixelBuffer(status) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw RemoteViewSourceError.pixelBuffer(kCVReturnError)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    /// FNV-1a over a 64 by 64 nearest-neighbour thumbnail.
    public static func thumbnailHash(_ buffer: CVPixelBuffer) -> UInt64 {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var hash: UInt64 = 0xcbf29ce484222325
        for ty in 0..<64 {
            for tx in 0..<64 {
                let offset = (ty * height / 64) * row + (tx * width / 64) * 4
                for channel in 0..<3 {
                    hash = (hash ^ UInt64(base[offset + channel])) &* 0x100000001b3
                }
            }
        }
        return hash
    }
}
#endif
