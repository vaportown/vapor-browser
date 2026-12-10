// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Darwin
import Foundation
import VaporBrowserCore
import WebKit

struct CookieKey: Hashable, Comparable, Sendable {
    let domain: String
    let path: String
    let name: String

    init(_ cookie: HTTPCookie) {
        domain = cookie.domain.lowercased()
        path = cookie.path
        name = cookie.name
    }

    var host: String { String(domain.drop(while: { $0 == "." })) }

    var website: URL? {
        guard !host.isEmpty, host.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (97...122).contains(byte) || [45, 46, 58, 91, 93].contains(byte)
        }) else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = host
        url.path = "/"
        return url.url
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.host, lhs.name, lhs.path, lhs.domain) < (rhs.host, rhs.name, rhs.path, rhs.domain)
    }

    // Some sites supply paths too long for a native confirmation sheet, or invisible
    // formatting characters. Use a reference visible in the detail in those cases.
    var reviewUsesReference: Bool {
        [domain, path, name].contains { field in
            field.utf8.count > 96 || field.unicodeScalars.contains { scalar in
                [.control, .format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
            }
        }
    }

    // Null is not legal in an HTTP cookie name, path or domain.
    var fingerprint: String {
        Data(SHA256.hash(data: Data([domain, path, name].joined(separator: "\0").utf8))).base64EncodedString()
    }
}

struct CookieVisit: Codable, Equatable, Sendable {
    let sessionID: String
    let host: String
}

struct CookieOrigin: Codable, Equatable, Sendable {
    let firstSeen: Date
    let inBaseline: Bool
    let visit: CookieVisit?
}

struct CookieItem: Equatable, Sendable {
    let key: CookieKey
    let secure: Bool
    let httpOnly: Bool
    let sessionOnly: Bool
    let expires: Date?
    let sameSite: String?
    var count: Int = 1
    var origin: CookieOrigin?

    init(_ cookie: HTTPCookie) {
        key = CookieKey(cookie)
        secure = cookie.isSecure
        httpOnly = cookie.isHTTPOnly
        sessionOnly = cookie.isSessionOnly
        expires = cookie.expiresDate
        sameSite = cookie.sameSitePolicy?.rawValue
    }

    // A group has no portable per-partition identity. Never carry its provenance into
    // the eventual sole survivor, which could be a different partition.
    var observationID: String { (count > 1 ? "group:" : "") + key.fingerprint }

    static func group(_ cookies: [HTTPCookie]) -> [Self] {
        var unique: [CookieKey: Self] = [:]
        for cookie in cookies {
            let key = CookieKey(cookie)
            if unique[key] != nil {
                unique[key]?.count += 1
            } else {
                unique[key] = Self(cookie)
            }
        }
        return unique.values.sorted { $0.key < $1.key }
    }
}

// Independently written descriptions of named-cookie facts from the providers' own documentation.
// https://support.google.com/analytics/answer/11397207
// https://developers.cloudflare.com/fundamentals/reference/policies-compliances/cloudflare-cookies/
// https://stripe.com/legal/privacy-center
// https://learn.microsoft.com/clarity/cookie-list
// https://matomo.org/faq/general/faq_146/
// https://knowledge.hubspot.com/privacy-and-consent/what-cookies-does-hubspot-set-in-a-visitor-s-browser
struct CookieAttribution {
    let vendor: String
    let purpose: String
    let basis: String

    init(_ key: CookieKey) {
        let name = key.name
        if name == "_ga" || (name.hasPrefix("_ga_") && name.count > 4) {
            vendor = "Google Analytics"
            purpose = name == "_ga" ? "Distinguishes visitors for site analytics." : "Keeps track of an analytics session."
            basis = "Name matches Google’s published analytics cookies."
        } else if name == "__cf_bm" || name == "cf_clearance" {
            vendor = "Cloudflare"
            purpose = name == "__cf_bm" ? "Helps the site distinguish people from bots." : "Remembers a completed security challenge."
            basis = "Name matches Cloudflare’s published security cookies."
        } else if name == "__stripe_mid" || name == "__stripe_sid" || (name == "m" && key.host == "m.stripe.com") {
            vendor = "Stripe"
            purpose = "Helps detect fraudulent payment activity."
            basis = "Matches Stripe’s published fraud prevention cookie names."
        } else if name == "_clck" || name == "_clsk" {
            vendor = "Microsoft Clarity"
            purpose = name == "_clck" ? "Recognizes a returning browser on this site." : "Groups page views in a session recording."
            basis = "Name matches Microsoft’s published Clarity cookies."
        } else if name == "_pk_id" || name.hasPrefix("_pk_id.") || name == "_pk_ses" || name.hasPrefix("_pk_ses.") {
            vendor = "Matomo"
            purpose = name.hasPrefix("_pk_id") ? "Recognizes visitors for site analytics." : "Groups activity into a site visit."
            basis = "Name matches Matomo’s published analytics cookies."
        } else if ["hubspotutk", "__hstc", "__hssc", "__hssrc"].contains(name) {
            vendor = "HubSpot"
            purpose = "Helps the site recognize visits or associate them with a contact."
            basis = "Name matches HubSpot’s published visitor cookies."
        } else {
            let hosts = [("github.com", "GitHub"), ("google.com", "Google"), ("apple.com", "Apple"),
                         ("stripe.com", "Stripe"), ("cloudflare.com", "Cloudflare"), ("microsoft.com", "Microsoft")]
            vendor = hosts.first { key.host == $0.0 || key.host.hasSuffix("." + $0.0) }?.1 ?? key.host
            basis = "Site identified by the domain reported by WebKit."
            switch name.lowercased() {
            case "csrftoken", "xsrf-token", "_csrf":
                purpose = "Name suggests protection against forged form submissions."
            case "phpsessid", "jsessionid", "asp.net_sessionid", "sessionid":
                purpose = "Name suggests a site session."
            case "locale", "language", "timezone", "theme":
                purpose = "Name suggests a site preference."
            default:
                purpose = "The site has not supplied a purpose."
            }
        }
    }
}

enum CookieScope: Hashable, Sendable {
    case desktop
    case profile(String)

    init(_ profile: String?) { self = profile.map(Self.profile) ?? .desktop }

    var title: String {
        switch self {
        case .desktop: "Personal browser"
        case .profile(let name): "Agent · " + name
        }
    }

    var filename: String {
        switch self {
        case .desktop: "desktop"
        case .profile(let name): StoreId.uuid(for: name).uuidString
        }
    }
}

/// Contains only opaque cookie identities, first observations and possible local visit references.
/// A private, per-store binary plist keeps delete/recreate distinct after an observed absence.
/// The file lock also serializes the standalone desktop process with the LaunchAgent.
actor CookieOriginArchive {
    let directory: URL
    init(directory: URL) { self.directory = directory }
    private struct Archive: Codable {
        var observedAt: Date
        var entries: [String: CookieOrigin]
    }

    func reconcile(scope: CookieScope, candidates: [String: CookieOrigin], observedAt: Date) throws -> [String: CookieOrigin] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent(scope.filename + ".plist")
        let lock = open(directory.appendingPathComponent(scope.filename + ".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw POSIXError(.EACCES) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(lock, LOCK_UN) }

        let prior: Archive?
        do {
            prior = try PropertyListDecoder().decode(Archive.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            prior = nil
        }
        // A newer *unchanged* inventory also supersedes slower replies from another process.
        // Keep that watermark in the lock file so value-only WebKit notifications need no plist rewrite.
        var watermark = TimeInterval.zero
        let width = MemoryLayout<TimeInterval>.size
        let bytes = pread(lock, &watermark, width, 0)
        guard bytes == 0 || bytes == width else { throw POSIXError(.EIO) }
        let lastSnapshot = max(prior?.observedAt ?? .distantPast,
                               bytes == width ? Date(timeIntervalSinceReferenceDate: watermark) : .distantPast)
        if lastSnapshot > observedAt { return prior?.entries ?? [:] }

        var entries = [String: CookieOrigin](minimumCapacity: candidates.count)
        for (key, candidate) in candidates {
            if let recorded = prior?.entries[key] {
                entries[key] = recorded
            } else if candidate.firstSeen <= lastSnapshot {
                // Another observer saw this key absent after our cached origin. The cookie
                // now present starts a new lifetime with no evidence of its setting session.
                entries[key] = CookieOrigin(firstSeen: observedAt, inBaseline: false, visit: nil)
            } else {
                entries[key] = candidate
            }
        }
        if prior?.entries != entries {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(Archive(observedAt: observedAt, entries: entries))
            try data.write(to: file, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        watermark = observedAt.timeIntervalSinceReferenceDate
        guard pwrite(lock, &watermark, width, 0) == width else { throw POSIXError(.EIO) }
        return entries
    }
}
