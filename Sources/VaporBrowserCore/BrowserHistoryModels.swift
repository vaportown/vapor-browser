// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

public enum HistorySource: String, Codable, Sendable { case human, agent }

public struct HistorySession: Codable, Equatable, Sendable, Identifiable {
    public static let desktopProfile = "@desktop"
    public let id: String
    public let profile: String
    public let source: HistorySource
    public let tabID: String?
    public let agentSessionID: String?
    public let reason: String?
    public let startedAt: Date

    public init(
        id: String, profile: String, source: HistorySource, tabID: String? = nil,
        agentSessionID: String? = nil, reason: String? = nil, startedAt: Date = Date()
    ) {
        self.id = id
        self.profile = profile
        self.source = source
        self.tabID = tabID
        self.agentSessionID = agentSessionID
        self.reason = reason
        self.startedAt = startedAt
    }
}

public struct HistoryVisit: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let sessionID: String
    public let profile: String
    public let source: HistorySource
    public let reason: String?
    public let agentSessionID: String?
    public let url: String
    public let title: String
    public let metadata: [String: String]
    public let visitedAt: Date
}

public struct HistorySessionSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String { session.id }
    public let session: HistorySession
    public let lastVisit: HistoryVisit?
    public let visitCount: Int
    public let lastActivity: Date
}

public enum HistoryHandoffStatus: String, Codable, Sendable { case needsYou, done, cancelled, interrupted }

public struct HistoryHandoff: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let sessionID: String
    public let tabID: String?
    public let profile: String
    public let ownerID: String
    public let message: String
    public let status: HistoryHandoffStatus
    public let requestedAt: Date
    public let finishedAt: Date?

    public init(id: String, sessionID: String, tabID: String?, profile: String, ownerID: String,
                message: String, status: HistoryHandoffStatus, requestedAt: Date, finishedAt: Date? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.tabID = tabID
        self.profile = profile
        self.ownerID = ownerID
        self.message = message
        self.status = status
        self.requestedAt = requestedAt
        self.finishedAt = finishedAt
    }

}

public enum BrowserHistoryError: Error, Equatable, LocalizedError, Sendable {
    case storage(Int32)
    case invalidSession, conflictingRequest, invalidHandoff, unsupportedSchema
    public var errorDescription: String? {
        switch self {
        case .storage(let code): "Local browser history is unavailable (SQLite \(code))."
        case .invalidSession: "Invalid history session or visit identity."
        case .conflictingRequest: "A different request already owns this session."
        case .invalidHandoff: "Invalid handoff request or transition."
        case .unsupportedSchema: "A newer version of Vapor Browser owns this history database."
        }
    }
}

/// Only HTTP page locations and bounded publisher-supplied discovery metadata enter the local index.
public enum BrowserHistoryPrivacy {
    static let allowedFields: Set<String> = [
        "og:title", "og:type", "og:description", "og:url", "og:site_name", "og:locale", "og:locale:alternate",
        "og:image", "og:image:url", "og:image:secure_url", "og:image:type", "og:image:width", "og:image:height",
        "og:image:alt",
        "og:video", "og:video:url", "og:video:secure_url", "og:video:width", "og:video:height", "og:video:type",
        "og:audio", "og:updated_time", "og:country-name", "og:audio:url", "og:audio:secure_url", "og:audio:type",
        "og:determiner",
        "article:published_time", "article:modified_time", "article:expiration_time", "article:author",
        "article:section",
        "article:tag", "book:author", "book:isbn", "book:release_date", "book:tag", "product:price:amount",
        "product:price:currency", "product:availability", "product:brand", "product:retailer_item_id",
        "music:duration", "music:album", "music:album:disc", "music:album:track", "music:musician",
        "music:song", "music:song:disc", "music:song:track", "music:release_date", "music:creator",
        "video:actor", "video:actor:role", "video:director", "video:writer", "video:duration", "video:release_date",
        "video:tag", "video:series", "profile:first_name", "profile:last_name", "profile:username", "profile:gender",
        "description", "keywords", "canonical", "lang",
    ]
    public static var metadataNames: [String] { allowedFields.sorted() }

    private static let mailHosts = [
        "protonmail.com", "mail.proton.me", "gmail.com", "mail.google.com",
        "outlook.office.com", "outlook.office365.com", "outlook.live.com",
        "fastmail.com", "mail.yahoo.com", "mail.aol.com", "mailbox.org",
        "tuta.com", "tutanota.com", "hey.com", "mail.zoho.com",
    ]
    private static let privateSegments: Set<String> = [
        "mail", "webmail", "inbox", "mailbox", "owa", "roundcube", "squirrelmail", "zimbra",
        "oauth", "oauth2", "authorize", "saml", "callback", "reset-password", "password-reset", "magic-link",
        "access_token", "id_token", "token", "tokens", "confirm-email", "verify-email", "recover", "reset", "magic",
    ]

    public static func location(_ url: URL) -> String? {
        guard url.absoluteString.utf8.count <= 8192,
            var c = URLComponents(url: url, resolvingAgainstBaseURL: true),
            let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
            c.user == nil, c.password == nil, let domain = c.host?.lowercased(), !domain.isEmpty
        else { return nil }
        // Ignore dots for mailbox exclusions only. The stored address and
        // favicon must retain the original web origin, including a final dot.
        let host = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let labels = host.split(separator: ".")
        let path = c.path.lowercased().split(separator: "/").map(String.init)
        // Some mail clients encode the mailbox route in a fragment or a query-only route.
        let route = [c.path, c.fragment ?? "", c.query ?? ""].joined(separator: "/").lowercased()
        let mailRoute = route.split(whereSeparator: { "/#?=&:".contains($0) }).contains {
            ["inbox", "webmail", "mailbox", "roundcube", "squirrelmail", "owa", "zimbra"].contains($0)
        }
        let mailParameter =
            c.queryItems?.contains {
                $0.name.lowercased() == "_mbox" || ($0.name.lowercased() == "_task" && $0.value?.lowercased() == "mail")
            } ?? false
        guard !mailRoute, !mailParameter, !mailHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
            !labels.contains(where: { ["mail", "webmail", "inbox", "outlook", "roundcube"].contains($0) }),
            !path.contains(where: { privateSegments.contains($0) || $0.hasPrefix("roundcube.") }),
            !(host.hasSuffix("icloud.com") && path.contains("mail"))
        else { return nil }
        c.scheme = scheme
        c.host = domain
        if c.port == (scheme == "https" ? 443 : 80) { c.port = nil }
        c.query = nil
        c.fragment = nil
        guard let cleaned = c.string, cleaned.utf8.count <= 3072 else { return nil }
        return cleaned
    }

    /// Titles or descriptions sometimes echo the address bar. Remove signed queries from embedded URLs too.
    private static let webAddresses = try! NSRegularExpression(pattern: #"(?i)https?://[^\s<>"']+"#)

    public static func canStoreHandoffMessage(_ message: String) -> Bool {
        text(message, max: 2048) != nil
    }

    static func text(_ raw: String?, max: Int) -> String? {
        guard let raw else { return nil }
        let limited = String(decoding: raw.utf8.prefix(max), as: UTF8.self)
        let result = NSMutableString(string: limited)
        for match in webAddresses.matches(in: limited, range: NSRange(limited.startIndex..., in: limited)).reversed() {
            let address = result.substring(with: match.range)
            let safe = URL(string: address).flatMap(location) ?? ""
            result.replaceCharacters(in: match.range, with: safe)
        }
        let value = (result as String).components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func metadata(_ fields: [String: String], url: URL) -> [String: String] {
        var result: [String: String] = [:]
        var bytes = 0
        for key in fields.keys.sorted().prefix(128) {
            let components = key.lowercased().split(separator: "#", omittingEmptySubsequences: false)
            guard let base = components.first.map(String.init), allowedFields.contains(base), components.count <= 2,
                components.count == 1 || ((2...8).contains(Int(components[1]) ?? 0)),
                var value = text(fields[key], max: 1024)
            else { continue }
            if ["canonical", "og:url", "og:image", "og:audio", "og:video"].contains(base) || base.hasSuffix(":url")
                || base.hasSuffix(":secure_url") || value.hasPrefix("https://") || value.hasPrefix("http://")
            {
                guard let target = URL(string: value, relativeTo: url)?.absoluteURL, let safe = location(target) else {
                    continue
                }
                value = safe
            }
            let size = key.utf8.count + value.utf8.count
            guard bytes + size <= 12_288 else { continue }
            bytes += size
            result[key.lowercased()] = value
        }
        return result
    }
}
