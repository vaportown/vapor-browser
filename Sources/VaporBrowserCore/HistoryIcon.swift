// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// A favicon is 32 × 32 RGBA pixels rendered in WebKit. Neither the source
/// document, its asset URL nor a decoder for arbitrary files belongs in History.
package struct HistoryIcon: Sendable, Equatable {
    package static let side = 32
    package let rgba: Data
    /// A dark mark on a transparent ground, such as a black logo, disappears
    /// on Browser's charcoal surface. Such an icon gets a light plate.
    /// Computed once here, not on every row update.
    package let needsLightPlate: Bool

    package init?(rgba: Data) {
        guard rgba.count == Self.side * Self.side * 4,
              stride(from: 3, to: rgba.count, by: 4).contains(where: { rgba[rgba.startIndex + $0] > 0 })
        else { return nil }
        self.rgba = rgba
        var covered = 0
        var luminance = 0.0
        rgba.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count, by: 4) where bytes[offset + 3] > 127 {
                covered += 1
                luminance += SiteMonogram.luminance(Double(bytes[offset]) / 255, Double(bytes[offset + 1]) / 255,
                                                    Double(bytes[offset + 2]) / 255)
            }
        }
        // The charcoal tile has luminance near 0.026. Below 0.18, even a
        // mid-grey mark falls short of 3:1. Full-bleed icons supply a background.
        needsLightPlate = covered > 0 && covered < Self.side * Self.side * 9 / 10 && luminance / Double(covered) < 0.18
    }

    /// A site must be eligible for history before its icon can represent a profile.
    package static func profileHost(_ url: URL) -> String? {
        guard let location = BrowserHistoryPrivacy.location(url),
              let site = URLComponents(string: location), site.scheme == "https", site.port == nil,
              let host = site.host, let suffix = host.split(separator: ".").last,
              PublicSuffixList.hasListedTopLevelDomain(String(suffix)),
              PublicSuffixList.registrableDomain(of: host) != nil else { return nil }
        return host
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

    package func cachedIcon(for scope: HistoryIcon.Scope) throws -> HistoryIcon? {
        try db().rows("SELECT pixels FROM history_icons WHERE scope=? AND length(pixels)=4096",
                      [.blob(scope.digest)]) { $0.data(0) }.first.flatMap(HistoryIcon.init(rgba:))
    }

    /// Look up only the named agent's recent origins, on the history actor.
    /// No metadata, titles, or addresses leave the store.
    // spec[impl view.browser.profile-isolated+2]
    package func cachedProfileIcon(for profile: String, matching matches: @Sendable (String) -> Bool) throws -> HistoryIcon? {
        try Task.checkCancellation()
        guard !StoreId.isEphemeralProfile(profile), FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }
        let locations = try db().rows("""
            SELECT p.url FROM sessions s JOIN visits v ON v.session=s.id JOIN pages p ON p.id=v.page
            WHERE s.profile=? AND s.source='agent'
            ORDER BY s.updated DESC,s.id,v.at DESC,v.id LIMIT 64
            """, [.text(profile)]) { $0.string(0) }
        var seen = Set<String>()
        for location in locations {
            try Task.checkCancellation()
            guard let url = URL(string: location), let host = HistoryIcon.profileHost(url),
                  seen.insert(host).inserted, matches(host),
                  let scope = HistoryIcon.Scope(url: url, source: .agent, profile: profile) else { continue }
            if let icon = try cachedIcon(for: scope) { return icon }
        }
        return nil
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

/// Stands in for a site without a cached icon. The letter comes from the
/// registrable domain, so `news.ycombinator.com` shows Y and
/// `dashboard.stripe.com` shows S, and every page of one site shares a
/// letter and colour. An address or an unreadable name shows a globe.
package struct SiteMonogram: Equatable, Sendable {
    package typealias RGB = (red: Double, green: Double, blue: Double)
    package static let hueCount = 12

    /// One uppercase letter or digit, or nil for a globe.
    package let letter: String?
    /// One of `hueCount` evenly spaced hues, stable across launches.
    package let hue: Int

    package init(host: String?) {
        var name = (host ?? "").lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        let address = name.contains(":") || (!name.isEmpty && name.allSatisfy { $0.isNumber || $0 == "." })
        let site = address ? name : (PublicSuffixList.registrableDomain(of: name) ?? name)
        let label = site.split(separator: ".").first.map(String.init) ?? ""
        if address || label.hasPrefix("xn--") {
            letter = nil
        } else {
            letter = label.unicodeScalars.first
                .flatMap { ("a"..."z").contains($0) || ("0"..."9").contains($0) ? String($0).uppercased() : nil }
        }
        hue = Self.hue(for: site)
    }

    /// Profile names can contain spaces, punctuation, and non-Latin initials.
    package init(profileName: String) {
        letter = profileName.first(where: { $0.isLetter || $0.isNumber }).map { String($0.uppercased().prefix(1)) }
        hue = Self.hue(for: profileName.lowercased())
    }

    private static func hue(for site: String) -> Int {
        // FNV-1a: Swift's hashValue changes with every launch.
        var hash: UInt32 = 2_166_136_261
        for byte in site.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Int(hash % UInt32(Self.hueCount))
    }

    /// A muted tile that stays distinct from the charcoal surface.
    package var fill: RGB { Self.rgb(hue: hue, lightness: 0.30, saturation: 0.42) }
    /// The letter, at least 5:1 against `fill` for every hue.
    package var ink: RGB { Self.rgb(hue: hue, lightness: 0.88, saturation: 0.70) }

    private static func rgb(hue index: Int, lightness: Double, saturation: Double) -> RGB {
        let hue = (Double(index) + 0.5) / Double(hueCount)
        let chroma = (1 - abs(2 * lightness - 1)) * saturation
        func channel(_ shift: Double) -> Double {
            let k = (shift + hue * 12).truncatingRemainder(dividingBy: 12)
            return lightness - chroma / 2 * max(-1, min(k - 3, 9 - k, 1))
        }
        return (channel(0), channel(8), channel(4))
    }

    /// WCAG relative luminance of sRGB components.
    package static func luminance(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        func linear(_ value: Double) -> Double { value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    package static func contrast(_ first: RGB, _ second: RGB) -> Double {
        let a = luminance(first.red, first.green, first.blue), b = luminance(second.red, second.green, second.blue)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
