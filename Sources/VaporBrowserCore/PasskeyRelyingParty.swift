// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// The Public Suffix List algorithm (https://publicsuffix.org/list/) over the vendored rules in
/// `PublicSuffixListData.swift`, which `scripts/update-public-suffix-list.py` regenerates.
/// Hosts are matched in lowercase ASCII (punycode), the form WebKit reports.
public enum PublicSuffixList {
    private struct Rules {
        var normal: Set<String> = []
        var wildcard: Set<String> = []
        var exception: Set<String> = []
    }

    private static let rules: Rules = {
        var rules = Rules()
        for line in publicSuffixListRules.split(separator: "\n") {
            if line.hasPrefix("!") {
                rules.exception.insert(String(line.dropFirst()))
            } else if line.hasPrefix("*.") {
                rules.wildcard.insert(String(line.dropFirst(2)))
            } else {
                rules.normal.insert(String(line))
            }
        }
        return rules
    }()

    /// The public suffix of `host`. An unlisted top-level label is its own suffix (the `*` rule).
    public static func publicSuffix(of host: String) -> String? {
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !labels.isEmpty, !labels.contains(where: \.isEmpty) else { return nil }
        let rules = Self.rules
        // Walk from the longest candidate to the shortest; the first match is the longest rule.
        for start in labels.indices {
            let candidate = labels[start...].joined(separator: ".")
            if rules.exception.contains(candidate) {
                // An exception rule's suffix is the rule minus its leftmost label.
                return labels[(start + 1)...].joined(separator: ".")
            }
            if rules.normal.contains(candidate) {
                return candidate
            }
            if start + 1 < labels.count, rules.wildcard.contains(labels[(start + 1)...].joined(separator: ".")) {
                return candidate
            }
        }
        return labels.last
    }

    /// Explicit rules only. The implicit "*" used for site boundaries
    /// cannot tell a private suffix from a public one.
    package static func hasListedTopLevelDomain(_ label: String) -> Bool {
        rules.normal.contains(label) || rules.wildcard.contains(label)
    }

    public static func isPublicSuffix(_ host: String) -> Bool {
        publicSuffix(of: host) == host.lowercased()
    }

    /// The public suffix plus one label, or nil when `host` is itself a public suffix.
    public static func registrableDomain(of host: String) -> String? {
        let host = host.lowercased()
        guard let suffix = publicSuffix(of: host), suffix != host else { return nil }
        let prefix = host.dropLast(suffix.count + 1)
        guard let label = prefix.split(separator: ".").last else { return nil }
        return "\(label).\(suffix)"
    }
}

/// A web origin as WebKit reports it for the frame that called the WebAuthn API.
public struct PasskeyOrigin: Equatable, Hashable, Sendable {
    public let scheme: String
    public let host: String
    /// Nil or 0 means the scheme's default port.
    public let port: Int?

    public init(scheme: String, host: String, port: Int?) {
        self.scheme = scheme.lowercased()
        self.host = host.lowercased()
        let defaultPort = self.scheme == "https" ? 443 : (self.scheme == "http" ? 80 : nil)
        self.port = (port == 0 || port == defaultPort) ? nil : port
    }

    /// The origin of a calling frame, from WebKit's `WKSecurityOrigin` parts. Nil for an opaque
    /// origin (empty protocol or host: sandboxed frames, `data:` pages) and for any scheme but
    /// http and https; WebAuthn answers those with NotAllowedError.
    public static func calling(protocol scheme: String, host: String, port: Int) -> PasskeyOrigin? {
        let origin = PasskeyOrigin(scheme: scheme, host: host, port: port)
        guard origin.scheme == "https" || origin.scheme == "http", !origin.host.isEmpty else { return nil }
        return origin
    }

    public init?(url: URL) {
        guard let scheme = url.scheme, let host = url.host, !host.isEmpty else { return nil }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    /// The ASCII serialization used in `clientDataJSON`, e.g. `https://example.com:8443`.
    public var serialized: String {
        let host = self.host.contains(":") ? "[\(self.host)]" : self.host
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }
}

/// Origin and relying party ID rules from WebAuthn Level 3 §5.1.3 and §5.1.4.
public enum PasskeyRelyingParty {
    /// The effective domain for a WebAuthn call: an https origin's host, or `localhost` over http
    /// (a secure context in WebKit). IP addresses, opaque origins, and other schemes are refused.
    public static func effectiveDomain(of origin: PasskeyOrigin) throws -> String {
        let host = origin.host
        let secure = origin.scheme == "https" || (origin.scheme == "http" && host == "localhost")
        guard secure else {
            throw PasskeyError.security("Passkeys need an https page; this one is \(origin.scheme).")
        }
        guard isValidDomain(host) else {
            throw PasskeyError.security("Passkeys need a domain name, not \(host.isEmpty ? "an opaque origin" : "an address").")
        }
        return host
    }

    /// Approval applies only to the requesting origin and the site whose document named it.
    public struct RelatedOrigin: Sendable {
        package let origin: PasskeyOrigin
        fileprivate let rpID: String
    }

    /// The relying party ID to use: the page's effective domain when the page names none, or the
    /// ID it names when that is the effective domain or a registrable domain suffix of it
    /// (HTML's "is a registrable domain suffix of or is equal to"). A public suffix is never one.
    public static func resolveRPID(
        _ requested: String?, origin: PasskeyOrigin, relatedOrigin: RelatedOrigin? = nil
    ) throws -> String {
        let domain = try effectiveDomain(of: origin)
        guard let requested else { return domain }
        guard let rpID = normalize(requested), isValidDomain(rpID) else {
            throw PasskeyError.security("The relying party ID is not a valid domain.")
        }
        if isRegistrableSuffix(rpID, of: domain) {
            return rpID
        }
        if let relatedOrigin, relatedOrigin.origin == origin, relatedOrigin.rpID == rpID {
            return rpID
        }
        throw PasskeyError.security("The relying party ID \(rpID) is not valid for \(domain).")
    }

    /// Returns a normalized relying party ID only when `origin` is `https`, `requested` is a valid
    /// non-public-suffix domain (excluding local-only `.localhost` and `.local` hosts), and
    /// `requested` is not already a registrable suffix of `origin`: the exact case where a Related
    /// Origin Requests lookup (`/.well-known/webauthn`) applies.
    package static func candidateRelatedRPID(_ requested: String?, origin: PasskeyOrigin) -> String? {
        guard origin.scheme == "https",
              let domain = try? effectiveDomain(of: origin),
              let requested,
              let rpID = normalize(requested),
              isValidDomain(rpID),
              !PublicSuffixList.isPublicSuffix(rpID),
              !rpID.hasSuffix(".localhost"),
              !rpID.hasSuffix(".local"),
              !isRegistrableSuffix(rpID, of: domain)
        else { return nil }
        return rpID
    }

    package static let relatedOriginsByteLimit = 65_536

    /// WebAuthn Level 3 §5.11.1. Different public suffixes can share one registrable label.
    /// A malformed list invalidates the document. Unparseable URLs within a string list are skipped.
    package static func validateRelatedOrigins(
        origin: PasskeyOrigin, rpID: String, documentData: Data
    ) -> RelatedOrigin? {
        struct Document: Decodable { let origins: [String] }
        guard documentData.count <= relatedOriginsByteLimit,
              let candidate = candidateRelatedRPID(rpID, origin: origin),
              let document = try? JSONDecoder().decode(Document.self, from: documentData)
        else { return nil }

        var labels: Set<Substring> = []
        for entry in document.origins {
            guard let parsed = parseRelatedOriginEntry(entry),
                  let registrable = PublicSuffixList.registrableDomain(of: parsed.host),
                  let label = registrable.split(separator: ".").first,
                  labels.count < 5 || labels.contains(label)
            else { continue }
            if parsed == origin { return RelatedOrigin(origin: origin, rpID: candidate) }
            labels.insert(label)
        }
        return nil
    }

    /// Parses one entry of a `/.well-known/webauthn` `origins` array as a strict `https://` origin
    /// with no userinfo, path beyond `/`, query, fragment, or port 0, normalizing IDN hosts to punycode.
    private static func parseRelatedOriginEntry(_ raw: String) -> PasskeyOrigin? {
        guard !raw.isEmpty, raw.utf8.count <= 512,
              let url = URL(string: raw),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              (1...65535).contains(components.port ?? 443),
              let rawHost = url.host,
              let host = normalize(rawHost),
              isValidDomain(host)
        else { return nil }
        return PasskeyOrigin(scheme: "https", host: host, port: components.port)
    }

    public static func isRegistrableSuffix(_ suffix: String, of host: String) -> Bool {
        if suffix == host { return true }
        guard host.hasSuffix("." + suffix) else { return false }
        if PublicSuffixList.isPublicSuffix(suffix) { return false }
        // The suffix may not reach into the host's public suffix (e.g. `appspot.com` for
        // `a.b.appspot.com`, where `appspot.com` is listed).
        if let hostSuffix = PublicSuffixList.publicSuffix(of: host),
           hostSuffix == suffix || hostSuffix.hasSuffix("." + suffix) { return false }
        guard let registrable = PublicSuffixList.registrableDomain(of: host) else { return false }
        return registrable == PublicSuffixList.registrableDomain(of: suffix)
    }

    /// Lowercase ASCII; a Unicode ID is converted to punycode through URL parsing.
    static func normalize(_ rpID: String) -> String? {
        let trimmed = rpID.lowercased()
        guard !trimmed.isEmpty, trimmed.utf8.count <= 253 else { return nil }
        if trimmed.allSatisfy(\.isASCII) { return trimmed }
        guard let host = URL(string: "https://\(trimmed)/")?.host, host.allSatisfy(\.isASCII) else { return nil }
        return host.lowercased()
    }

    static func isValidDomain(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253, !host.hasSuffix("."), !host.hasPrefix(".") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }) else { return false }
        // An all-numeric last label is an IPv4 address, not a domain.
        if let last = labels.last, last.allSatisfy(\.isNumber) { return false }
        return true
    }
}
