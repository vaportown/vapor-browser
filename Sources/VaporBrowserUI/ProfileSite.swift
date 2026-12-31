// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore

/// A profile identifies a site by name, never by whichever tab happens to be open.
/// Only known service names accept an account suffix such as "github-work".
struct ProfileSite: Sendable {
    private struct Service: Sendable {
        let mark: String
        let hosts: [String]
        let aliases: [String]

        init(_ mark: String, _ hosts: [String], aliases: [String] = []) {
            self.mark = mark
            self.hosts = hosts
            self.aliases = [mark] + aliases
        }
    }

    // Use Vapor UI and Simple Icons marks. Keep the host list narrow so a
    // customer's subdomain can't supply the icon for an entire service.
    private static let services = [
        Service("ahrefs", ["ahrefs.com", "app.ahrefs.com"]),
        Service("apple", ["apple.com", "developer.apple.com", "appstoreconnect.apple.com"]),
        Service("bluesky", ["bsky.app"], aliases: ["bsky"]),
        Service("github", ["github.com"]),
        Service("google-search-console", ["search.google.com"], aliases: ["gsc", "search-console"]),
        Service("hackernews", ["news.ycombinator.com"], aliases: ["hn", "hacker-news"]),
        Service("instagram", ["instagram.com"]),
        Service("linkedin", ["linkedin.com"]),
        Service("posthog", ["posthog.com", "us.posthog.com", "eu.posthog.com", "app.posthog.com"]),
        Service("protonmail", ["protonmail.com", "mail.proton.me"], aliases: ["proton-mail"]),
        Service("proton", ["proton.me"]),
        Service("reddit", ["reddit.com", "old.reddit.com"]),
        Service("stripe", ["stripe.com", "dashboard.stripe.com"]),
        Service("substack", ["substack.com"]),
        Service("telegram", ["telegram.org", "web.telegram.org"]),
        Service("threads", ["threads.com", "threads.net"]),
        Service("tiktok", ["tiktok.com"]),
        Service("wechat", ["wechat.com", "web.wechat.com"]),
        Service("whatsapp", ["whatsapp.com", "web.whatsapp.com"]),
        Service("x", ["x.com", "twitter.com"], aliases: ["twitter"]),
    ]
    static let markNames = services.map(\.mark)

    private let name: String
    private let service: Service?
    var mark: String? { service?.mark }

    init(_ label: String) {
        let name = label.lowercased()
        self.name = name
        let slug = name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "_", with: "-")
        let host = Self.withoutWWW(name)
        service = Self.services.first { site in
            if name.contains(".") { return site.hosts.contains(host) }
            return site.aliases.contains { alias in
                slug == alias || (alias.count > 1 && slug.hasPrefix(alias + "-") &&
                    slug.count > alias.count + 1 && slug.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" })
            }
        }
    }

    private static func withoutWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func matches(host: String) -> Bool {
        let host = Self.withoutWWW(host.lowercased())
        if name.contains(".") { return host == Self.withoutWWW(name) }
        if let service { return service.hosts.contains(host) }
        // An unfamiliar service needs a matching registrable label. A login
        // redirect or a coincidental substring in a hostname is insufficient.
        guard let site = PublicSuffixList.registrableDomain(of: host) else { return false }
        return site.split(separator: ".").first == Substring(name)
    }
}
