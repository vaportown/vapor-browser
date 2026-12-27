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
        let defaultGlyph: String?
        var choice = "auto"
        var pixels: Data?

        var glyph: VaporBadgeGlyph {
            let pack = VaporBadgeGlyph.all
            let id = choice == "auto" ? defaultGlyph : choice
            if let chosen = pack.first(where: { $0.id == id }) { return chosen }
            return pack[slot % pack.count]
        }

        var tint: NSColor {
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let rgb = VaporBadgeColor(slot: slot, in: contrast ? .darkContrast : .dark).rgb
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }

        var icon: HistoryIcon? { pixels.flatMap(HistoryIcon.init(rgba:)) }
    }

    private let file: URL?
    private var badges: [String: Badge] = [:]
    private var requests: [String: UUID] = [:]
    var fetch: (String) async throws -> HistoryIcon = ProfileFavicon.fetch

    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: Badge].self, from: data) {
            badges = saved.filter { (0..<Int.max).contains($0.value.slot) }
        }
    }

    func register(_ profiles: [Profile]) {
        let missing = profiles.compactMap(\.badgeKey).filter { badges[$0] == nil }
        guard !missing.isEmpty else { return }
        var used = Set(badges.values.map(\.slot))
        var slot = 0
        for key in missing {
            while used.contains(slot) { slot += 1 }
            used.insert(slot)
            let name = key.dropFirst("agent:".count).lowercased()
            let preferred = VaporBadgeGlyph.all.first { $0.id == name }?.id
            badges[key] = Badge(slot: slot, defaultGlyph: preferred)
        }
        // Defaults remain usable in a read-only home. Explicit edits report write errors.
        try? save(badges)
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

    // These static SVGs and their notices come from Vapor UI's marks directory.
    static let marks: [String: NSImage] = {
        var result: [String: NSImage] = [:]
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        for id in ["claude", "codex", "antigravity"] {
            guard let url = bundle.url(forResource: id, withExtension: "svg", subdirectory: "ProviderMarks"),
                  let image = NSImage(contentsOf: url) else { continue }
            image.size = NSSize(width: 18, height: 18)
            result[id] = image
        }
        return result
    }()
}

extension BrowserWorkspace {
    package static var iconNames: [String] { VaporBadgeGlyph.all.map(\.id) }

    package func iconName(for profile: Profile) -> String {
        profile.provider ?? badges.badge(for: profile)?.choice ?? "auto"
    }

    package func setIcon(_ choice: String, for profile: Profile) async throws {
        try await badges.set(choice, for: profile)
        refresh()
    }
}
