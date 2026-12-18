// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Chooses which icons to try for a visit, in order. The page reports its
/// `<link>` elements with `href` already resolved against any `<base>`.
package enum HistoryIconCandidates {
    /// One `<link>` element as the page declares it.
    package struct Link: Sendable, Equatable {
        package let rel: String
        package let href: String
        package let sizes: String
        package let type: String

        package init(rel: String, href: String, sizes: String = "", type: String = "") {
            self.rel = rel
            self.href = href
            self.sizes = sizes
            self.type = type
        }
    }

    package struct Candidate: Sendable, Equatable {
        package let href: String
        package let svg: Bool
        /// Another origin's image is read only when it allows CORS.
        package let crossOrigin: Bool
        package let rank: Int
    }

    package static let limit = 5
    static let dataCap = 131_072
    /// An icon declared only larger than this is a splash image, not an icon.
    static let largestSide = 1024

    /// Rank by distance above 32 px. An SVG ranks as a 182 px icon and an
    /// unsized one as 232 px, both ahead of `/favicon.ico` at 400. An icon
    /// declared below 32 px follows `/favicon.ico`, which usually holds a
    /// 32 px frame, because upscaling a 16 px icon blurs it. Home screen
    /// icons come last because they often carry their own background.
    package static func ranked(_ links: [Link], page: URL, network: Bool) -> [Candidate] {
        let secure = network && page.scheme?.lowercased() == "https"
        let pageOrigin = origin(page)
        var best: [String: Candidate] = [:]
        var order: [String] = []
        func add(_ candidate: Candidate) {
            if let existing = best[candidate.href], existing.rank <= candidate.rank { return }
            if best[candidate.href] == nil { order.append(candidate.href) }
            best[candidate.href] = candidate
        }
        for link in links.prefix(128) {
            let rel = Set(link.rel.lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
            let touch = !rel.isDisjoint(with: ["apple-touch-icon", "apple-touch-icon-precomposed"])
            // "shortcut icon" and "alternate icon" count. "mask-icon" is a monochrome stencil.
            guard touch || rel.contains("icon"), !link.href.isEmpty, link.href.count <= dataCap else { continue }
            var href = link.href
            var svg = link.type.lowercased() == "image/svg+xml"
            var crossOrigin = false
            if href.lowercased().hasPrefix("data:") {
                let header = href.dropFirst(5).prefix { $0 != "," && $0 != ";" }.lowercased()
                let types = ["image/png", "image/webp", "image/gif", "image/jpeg", "image/x-icon",
                             "image/vnd.microsoft.icon", "image/svg+xml"]
                guard types.contains(header) else { continue }
                svg = header == "image/svg+xml"
            } else {
                guard secure, href.count <= 2048, var parts = URLComponents(string: href),
                      parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
                      let host = parts.host, !host.isEmpty,
                      host.lowercased() == page.host?.lowercased() || !isPrivate(host: host) else { continue }
                parts.fragment = nil
                guard let resolved = parts.url else { continue }
                href = resolved.absoluteString
                svg = svg || resolved.pathExtension.lowercased() == "svg"
                crossOrigin = origin(resolved) != pageOrigin
            }
            let sides = link.sizes.lowercased().split(whereSeparator: \.isWhitespace).compactMap { size -> Int? in
                let parts = size.split(separator: "x")
                guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]),
                      width > 0, height > 0 else { return nil }
                return min(width, height)
            }
            if let smallest = sides.min(), smallest > largestSide { continue }
            var rank = sides.map { $0 >= 32 ? $0 - 32 : 400 + 32 - $0 }.min()
                ?? (svg || link.sizes.lowercased().split(separator: " ").contains("any") ? 150 : 200)
            if touch { rank += 600 }
            add(Candidate(href: href, svg: svg, crossOrigin: crossOrigin, rank: rank))
        }
        if secure, var root = URLComponents(url: page, resolvingAgainstBaseURL: false) {
            root.percentEncodedPath = "/favicon.ico"
            root.percentEncodedQuery = nil
            root.fragment = nil
            root.user = nil
            root.password = nil
            if let url = root.url { add(Candidate(href: url.absoluteString, svg: false, crossOrigin: false, rank: 400)) }
        }
        let found: [(position: Int, candidate: Candidate)] = order.enumerated().compactMap { index, href in
            guard let candidate = best[href] else { return nil }
            return (index, candidate)
        }
        let sorted = found.sorted { first, second in
            if first.candidate.rank != second.candidate.rank { return first.candidate.rank < second.candidate.rank }
            return first.position < second.position
        }
        return sorted.prefix(limit).map(\.candidate)
    }

    private static func origin(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port.map { ":\($0)" } ?? ""
        return scheme + "://" + (url.host?.lowercased() ?? "") + port
    }

    /// A public page must not steer an icon request to this Mac or the
    /// local network: loopback, `.local`, private, and link-local addresses.
    package static func isPrivate(host raw: String) -> Bool {
        var host = raw.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if host.contains(":") {
            // IPv6 literals: loopback, unspecified, unique local, link-local, and mapped IPv4.
            if host == "::1" || host == "::" { return true }
            if host.hasPrefix("fc") || host.hasPrefix("fd") { return true }
            if ["fe8", "fe9", "fea", "feb"].contains(where: host.hasPrefix) { return true }
            if host.hasPrefix("::ffff:") { return isPrivate(host: String(host.dropFirst(7))) || !host.contains(".") }
            return false
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ $0.map { (0...255).contains($0) } ?? false }) else {
            // A name that is all digits and dots is an address WebKit may still parse.
            return !host.isEmpty && host.allSatisfy { $0.isNumber || $0 == "." }
        }
        let a = octets[0] ?? 0, b = octets[1] ?? 0
        if a == 0 || a == 10 || a == 127 { return true }
        if a == 169 && b == 254 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        return a == 100 && (64...127).contains(b)
    }
}
