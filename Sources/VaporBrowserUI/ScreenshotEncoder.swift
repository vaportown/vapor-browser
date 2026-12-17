// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import ImageIO

/// Serialize full-resolution captures away from WebKit's main thread.
/// Only the immutable pixels cross actors. Keep the image's point size on
/// Retina displays without round-tripping through an intermediate TIFF.
package actor ScreenshotEncoder {
    package static let shared = ScreenshotEncoder()

    package func base64PNG(_ pixels: CGImage, pointSize: CGSize) -> String? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            if let png = OpaqueScreenshotPNG.encode(pixels, pointSize: pointSize) {
                return Task.isCancelled ? nil : png.base64EncodedString()
            }
            guard !Task.isCancelled else { return nil }
            let data = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
                return nil
            }
            var options: [CFString: CGFloat] = [:]
            if pointSize.width > 0, pointSize.height > 0 {
                options[kCGImagePropertyDPIWidth] = 72 * CGFloat(pixels.width) / pointSize.width
                options[kCGImagePropertyDPIHeight] = 72 * CGFloat(pixels.height) / pointSize.height
            }
            CGImageDestinationAddImage(target, pixels, options as CFDictionary)
            guard CGImageDestinationFinalize(target), !Task.isCancelled else { return nil }
            // Foundation's Objective-C string needs a full conversion when
            // JSONEncoder reads its UTF-8. Encode from Swift Data directly.
            return (data as Data).base64EncodedString()
        }
    }
}
