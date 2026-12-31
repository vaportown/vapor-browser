// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import VaporUITokens

extension BrowserWorkspace.Profile {
    // spec[impl ui.provider.marks]
    var provider: String? {
        guard case .named(let name) = self, let colon = name.firstIndex(of: ":"),
              name.index(after: colon) < name.endIndex else { return nil }
        switch name[..<colon].lowercased() {
        case "claude": return "claude"
        case "codex": return "codex"
        case "agy", "antigravity": return "antigravity"
        default: return nil
        }
    }

    var badgeKey: String? {
        switch self {
        case .personal: return "desktop"
        case let .named(name) where provider == nil: return "agent:" + name
        default: return nil
        }
    }
}

package enum ProfileIconError: LocalizedError {
    case unknownProfile, unknownIcon, domain, download, superseded

    package var errorDescription: String? {
        switch self {
        case .unknownProfile: "Choose a saved profile without a provider prefix."
        case .unknownIcon: "Choose an icon from profiles, auto, or favicon:example.com."
        case .domain: "Enter a public domain such as example.com without a path or port."
        case .download: "Couldn’t load the site icon. Try another domain or choose a symbol."
        case .superseded: "The icon changed during download. Choose again to replace it."
        }
    }
}

/// The stored slot belongs to an identity, independent of sidebar ordering,
/// open tabs, and the icon a person or agent chooses for it.
@MainActor
final class ProfileBadges {
    typealias Profile = BrowserWorkspace.Profile
    struct Badge: Codable, Equatable {
        let slot: Int
        var choice = "auto"
        var pixels: Data?

        var tint: NSColor {
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let rgb = VaporBadgeColor(slot: slot, in: contrast ? .darkContrast : .dark).rgb
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }

        var icon: HistoryIcon? { pixels.flatMap(HistoryIcon.init(rgba:)) }
    }

    enum Artwork: Equatable {
        case symbol(VaporBadgeGlyph)
        case favicon(HistoryIcon)
        case mark(String)
        case monogram(SiteMonogram)
    }

    private let file: URL?
    private let history: BrowserHistoryStore?
    // Only explicit choices belong in profile-icons.json. Resolve auto for
    // old slots and new profiles alike, without copying history to another file.
    private var automatic: [String: Artwork] = [:]
    private var sites: [String: ProfileSite] = [:]
    var didLoadIcon: ((Profile) -> Void)?
    private var badges: [String: Badge] = [:]
    private var requests: [String: UUID] = [:]
    var fetch: (String) async throws -> HistoryIcon = ProfileFavicon.fetch

    init(file: URL?, history: BrowserHistoryStore? = nil) {
        self.file = file
        self.history = history
        if let file, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: Badge].self, from: data) {
            badges = saved.filter { (0..<Int.max).contains($0.value.slot) }
        }
    }

    func register(_ profiles: [Profile]) {
        let added = profiles.filter { profile in
            guard let key = profile.badgeKey else { return false }
            return automatic[key] == nil
        }
        guard !added.isEmpty else { return }
        var used = Set(badges.values.map(\.slot))
        var slot = 0
        var changed = false
        var lookups: [(String, ProfileSite)] = []
        for profile in added {
            guard let key = profile.badgeKey else { continue }
            if badges[key] == nil {
                while used.contains(slot) { slot += 1 }
                used.insert(slot)
                badges[key] = Badge(slot: slot)
                changed = true
            }
            let name = profile.name.lowercased()
            let symbol = profile == .personal ? "person" : Self.roles[name] ?? name
            if let glyph = VaporBadgeGlyph.all.first(where: { $0.id == symbol }) {
                automatic[key] = .symbol(glyph)
            } else {
                let site = ProfileSite(name)
                sites[key] = site
                automatic[key] = site.mark.map(Artwork.mark) ?? .monogram(SiteMonogram(profileName: name))
                lookups.append((profile.name, site))
            }
        }
        // Defaults remain usable in a read-only home. Explicit edits report write errors.
        if changed { try? save(badges) }
        guard let history, !lookups.isEmpty else { return }
        Task { [weak self] in
            for (name, site) in lookups {
                guard self != nil else { return }
                if let icon = try? await history.cachedProfileIcon(for: name, matching: site.matches) {
                    self?.load(icon, for: .named(name), fromCache: true)
                }
            }
        }
    }

    private static let roles = [
        "default": "globe", "personal": "person", "staging": "lab", "qa": "lab",
        "development": "code", "production": "server", "seo": "search",
    ]

    func record(_ icon: HistoryIcon, for profile: Profile, url: URL) {
        guard let key = profile.badgeKey, let site = sites[key], let host = HistoryIcon.profileHost(url),
              site.matches(host: host) else { return }
        load(icon, for: profile, fromCache: false)
    }

    private func load(_ icon: HistoryIcon, for profile: Profile, fromCache: Bool) {
        guard let key = profile.badgeKey else { return }
        if case let .favicon(current) = automatic[key], fromCache || current == icon { return }
        automatic[key] = .favicon(icon)
        if badges[key]?.choice == "auto" { didLoadIcon?(profile) }
    }

    func artwork(for profile: Profile) -> Artwork? {
        guard let key = profile.badgeKey, let badge = badges[key] else { return nil }
        if badge.choice == "auto" { return automatic[key] }
        if let icon = badge.icon { return .favicon(icon) }
        return VaporBadgeGlyph.all.first { $0.id == badge.choice }.map(Artwork.symbol)
    }

    func display(_ profile: Profile, on button: BrowserActionButton) {
        button.contentTintColor = nil
        switch artwork(for: profile) {
        case .symbol(let glyph):
            button.image = NSImage(systemSymbolName: glyph.symbol, accessibilityDescription: nil)
            button.contentTintColor = badge(for: profile)?.tint
        case .favicon(let icon):
            button.image = SiteIconTile.image(.init(icon: icon, host: nil), side: 20)
        case .mark(let name):
            if let mark = Self.siteMarks[name] {
                button.image = SiteIconTile.image(mark, side: 20)
            } else {
                button.image = SiteIconTile.image(.monogram(.init(profileName: profile.name)), side: 20)
            }
        case .monogram(let monogram):
            button.image = SiteIconTile.image(.monogram(monogram), side: 20)
        case nil:
            button.image = SiteIconTile.image(.monogram(.init(profileName: profile.name)), side: 20)
        }
    }

    func badge(for profile: Profile) -> Badge? {
        profile.badgeKey.flatMap { badges[$0] }
    }

    func set(_ choice: String, for profile: Profile) async throws {
        guard let key = profile.badgeKey, var badge = badges[key] else { throw ProfileIconError.unknownProfile }
        let id = UUID()
        requests[key] = id
        defer { if requests[key] == id { requests[key] = nil } }
        badge.pixels = nil
        badge.choice = choice
        if choice.hasPrefix("favicon:") {
            let domain = try ProfileFavicon.domain(String(choice.dropFirst("favicon:".count)))
            badge.choice = "favicon:" + domain
            badge.pixels = try await fetch(domain).rgba
        } else if choice != "auto", !VaporBadgeGlyph.all.contains(where: { $0.id == choice }) {
            throw ProfileIconError.unknownIcon
        }
        try Task.checkCancellation()
        guard requests[key] == id else { throw ProfileIconError.superseded }
        var next = badges
        next[key] = badge
        try save(next)
        badges = next
    }

    private func save(_ values: [String: Badge]) throws {
        guard let file else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: file, options: .atomic)
    }

    // The static SVGs and their source notices ship together in ProviderMarks.
    static let marks = loadMarks(["claude", "codex", "antigravity"])
    // Measure contrast once using the same rule as a cached favicon.
    // Keep the original vector image for drawing at any display scale.
    static let siteMarks = loadMarks(ProfileSite.markNames).compactMapValues { mark -> SiteIconTile.Content? in
        guard let image = mark.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let sample = ProfileFavicon.bitmap(image) else { return nil }
        return .favicon(mark, lightPlate: sample.needsLightPlate)
    }

    private static func loadMarks(_ names: [String]) -> [String: NSImage] {
        var result: [String: NSImage] = [:]
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        for id in names {
            guard let url = bundle.url(forResource: id, withExtension: "svg", subdirectory: "ProviderMarks"),
                  let image = NSImage(contentsOf: url) else { continue }
            image.size = NSSize(width: 18, height: 18)
            result[id] = image
        }
        return result
    }
}

extension BrowserWorkspace {
    package static var iconNames: [String] { VaporBadgeGlyph.all.map(\.id) }

    package func iconName(for profile: Profile) -> String {
        profile.provider ?? badges.badge(for: profile)?.choice ?? "auto"
    }

    package func recordProfileIcon(_ icon: HistoryIcon, for profile: String, url: URL) {
        badges.record(icon, for: .named(profile), url: url)
    }

    package func setIcon(_ choice: String, for profile: Profile) async throws {
        try await badges.set(choice, for: profile)
        refresh()
    }
}
