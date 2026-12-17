// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// A favicon is 32 × 32 RGBA pixels rendered in WebKit. Neither the source
/// document, its asset URL nor a decoder for arbitrary files belongs in History.
package struct HistoryIcon: Sendable, Equatable {
    package static let side = 32
    package let rgba: Data

    package init?(rgba: Data) {
        guard rgba.count == Self.side * Self.side * 4,
              stride(from: 3, to: rgba.count, by: 4).contains(where: { rgba[rgba.startIndex + $0] > 0 })
        else { return nil }
        self.rgba = rgba
    }

    /// Include profile, visitor and port so an agent or a development server
    /// can't replace an icon used by another profile or the desktop browser.
    package struct Scope: Hashable, Sendable {
        fileprivate let digest: Data

        package init?(url: URL, source: HistorySource, profile: String) {
            guard !StoreId.isEphemeralProfile(profile),
                  let location = BrowserHistoryPrivacy.location(url),
                  var site = URLComponents(string: location) else { return nil }
            site.percentEncodedPath = ""
            guard let origin = site.string else { return nil }
            let key = [source.rawValue, profile, origin].joined(separator: "\u{0}")
            digest = Data(SHA256.hash(data: Data(key.utf8)))
        }

        package init?(_ visit: HistoryVisit) {
            guard let url = URL(string: visit.url) else { return nil }
            self.init(url: url, source: visit.source, profile: visit.profile)
        }
    }
}

extension BrowserHistoryStore {
    /// One fetch across tabs per site and profile. Throttle failed attempts
    /// in memory, without storing a negative result in browsing history.
    package func reserveIcon(for scope: HistoryIcon.Scope, now: Date = Date()) throws -> Bool {
        if let previous = iconAttempts[scope], (0..<300).contains(now.timeIntervalSince(previous)) { return false }
        guard try needsIcon(for: scope, now: now) else { return false }
        if iconAttempts.count >= 512 {
            iconAttempts = iconAttempts.filter { (0..<300).contains(now.timeIntervalSince($0.value)) }
            if iconAttempts.count >= 512, let oldest = iconAttempts.min(by: { $0.value < $1.value }) {
                iconAttempts[oldest.key] = nil
            }
        }
        iconAttempts[scope] = now
        return true
    }

    /// Only request an icon during a new visit. Keep older cached icons usable
    /// when the user opens History offline.
    func needsIcon(for scope: HistoryIcon.Scope, now: Date = Date()) throws -> Bool {
        try db().rows(
            "SELECT 1 FROM history_icons WHERE scope=? AND saved>?",
            [.blob(scope.digest), .int(Self.ms(now.addingTimeInterval(-604_800)))]
        ) { $0.number(0) }.isEmpty
    }

    package func saveIcon(_ icon: HistoryIcon, for visitID: String, session: HistorySession,
                          url: URL, now: Date = Date()) throws {
        guard let scope = HistoryIcon.Scope(url: url, source: session.source, profile: session.profile),
              let location = BrowserHistoryPrivacy.location(url) else { return }
        let db = try db()
        try db.transaction {
            let written = try db.rows(
                """
                INSERT INTO history_icons(scope,pixels,saved)
                SELECT ?,?,? FROM visits v JOIN sessions s ON s.id=v.session JOIN pages p ON p.id=v.page
                WHERE v.id=? AND s.id=? AND s.profile=? AND s.source=? AND p.url=?
                ON CONFLICT(scope) DO UPDATE SET pixels=excluded.pixels,saved=excluded.saved
                WHERE excluded.saved>history_icons.saved RETURNING scope
                """,
                [.blob(scope.digest), .blob(icon.rgba), .int(Self.ms(now)), .text(visitID),
                 .text(session.id), .text(session.profile), .text(session.source.rawValue), .text(location)]
            ) { $0.data(0) }
            guard !written.isEmpty else { return }
            // At most 2 MiB of pixels across all profiles, even after years of visits.
            try db.run("""
                DELETE FROM history_icons WHERE scope IN
                (SELECT scope FROM history_icons ORDER BY saved DESC,scope LIMIT -1 OFFSET 512)
                """)
            try db.bump()
        }
    }

    // spec[impl view.browser.profile-isolated+2]
    package func localIcons(for visits: [HistoryVisit]) throws -> [HistoryIcon.Scope: HistoryIcon] {
        try Task.checkCancellation()
        guard !visits.isEmpty else { return [:] }
        let db = try db()
        // A new cache needs no URL parsing or hashing. Check on each read
        // because another browser process can commit the first icon.
        let present = try db.rows("SELECT 1 FROM history_icons LIMIT 1") { $0.number(0) }
        try Task.checkCancellation()
        guard !present.isEmpty else { return [:] }
        var keys: [Data: HistoryIcon.Scope] = [:]
        for visit in visits {
            try Task.checkCancellation()
            if let scope = HistoryIcon.Scope(visit) { keys[scope.digest] = scope }
        }
        var icons: [HistoryIcon.Scope: HistoryIcon] = [:]
        let digests = Array(keys.keys)
        for start in stride(from: 0, to: digests.count, by: 256) {
            try Task.checkCancellation()
            let batch = digests[start..<min(start + 256, digests.count)]
            let parameters = Array(repeating: "?", count: batch.count).joined(separator: ",")
            _ = try db.rows(
                "SELECT scope,pixels FROM history_icons WHERE scope IN (\(parameters)) AND length(pixels)=4096",
                batch.map(HistorySQLite.Value.blob)
            ) { row in
                if let scope = keys[row.data(0)] { icons[scope] = HistoryIcon(rgba: row.data(1)) }
            }
        }
        return icons
    }
}
