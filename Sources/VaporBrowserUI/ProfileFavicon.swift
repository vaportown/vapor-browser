// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import ImageIO
import UniformTypeIdentifiers
import VaporBrowserCore

/// Only an explicit profile choice reaches Google. Never send a tab URL, cookie,
/// or profile name. Persist a fixed-size bitmap so reopening a window stays offline.
enum ProfileFavicon {
    static func domain(_ raw: String) throws -> String {
        let host = raw.lowercased()
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard raw.utf8.count <= 253, raw.utf8.allSatisfy({ $0 < 128 }), parts.count >= 2,
              let last = parts.last, last.count >= 2, last.allSatisfy(\.isLetter),
              last != "arpa", last != "onion", PublicSuffixList.hasListedTopLevelDomain(String(last)),
              parts.allSatisfy({ part in
                  (1...63).contains(part.count) && part.first != "-" && part.last != "-" &&
                  part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }), PublicSuffixList.registrableDomain(of: host) != nil
        else { throw ProfileIconError.domain }
        return host
    }

    private final class Redirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, url.scheme == "https", url.port == nil,
                  url.user == nil, url.password == nil, url.path == "/faviconV2",
                  ["t0.gstatic.com", "t1.gstatic.com", "t2.gstatic.com", "t3.gstatic.com"].contains(url.host)
            else { completionHandler(nil); return }
            completionHandler(request)
        }
    }

    static func fetch(_ domain: String) async throws -> HistoryIcon {
        let host = try self.domain(domain)
        guard let url = URL(string: "https://www.google.com/s2/favicons?sz=64&domain=" + host) else {
            throw ProfileIconError.domain
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 8
        let service = URLSession(configuration: config, delegate: Redirect(), delegateQueue: nil)
        defer { service.invalidateAndCancel() }
        let (bytes, response) = try await service.bytes(from: url)
        let limit = 128 * 1024
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType == "image/png",
              response.expectedContentLength <= limit else { throw ProfileIconError.download }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw ProfileIconError.download }
            data.append(byte)
        }
        guard let icon = decode(data) else { throw ProfileIconError.download }
        return icon
    }

    static func decode(_ data: Data) -> HistoryIcon? {
        guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...256).contains(w), (1...256).contains(h),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return bitmap(image)
    }

    static func bitmap(_ image: CGImage) -> HistoryIcon? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let side = HistoryIcon.side
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let rendered = rgba.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard rendered else { return nil }
        // HistoryIcon expects unpremultiplied RGBA.
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = Int(rgba[i + 3])
            if alpha > 0 && alpha < 255 {
                for c in i...i+2 { rgba[c] = UInt8(clamping: Int(rgba[c]) * 255 / alpha) }
            }
        }
        return HistoryIcon(rgba: Data(rgba))
    }
}
