// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import XCTest
@testable import VaporBrowserUI

@MainActor
final class ProfileBadgeTests: XCTestCase {
    // spec[verify ui.provider.marks]
    func testOnlyRecognizedPrefixesGetProviderMarks() {
        typealias Profile = BrowserWorkspace.Profile
        XCTAssertEqual(Profile.named("claude:studio").provider, "claude")
        XCTAssertEqual(Profile.named("AGY:one").provider, "antigravity")
        XCTAssertEqual(Profile.named("codex:two").provider, "codex")
        for name in ["codex", "claude:", "team:one", "agy-studio", "x:claude:name"] {
            XCTAssertNil(Profile.named(name).provider)
        }
    }

    func testAddressKeepsTheHostAndPortWithoutCredentialsOrLoginData() {
        func bar(_ link: String) -> String { WorkspaceChrome.addressText(URL(string: link)) }
        XCTAssertEqual(bar("https://example.org:8443/team/view?key=private#secret"), "https://example.org:8443/team/view")
        XCTAssertEqual(bar("https://example.org/oauth/callback/private"), "https://example.org")
        XCTAssertEqual(bar("https://user:pass@example.org/page"), "")
        XCTAssertEqual(bar("file:///private/tmp/report"), "Local file")
        XCTAssertEqual(bar("data:text/plain,private"), "")
    }

    func testAutomaticArtworkMatchesSitesWithoutPartialHostMatches() throws {
        XCTAssertEqual(Set(ProfileBadges.siteMarks.keys), Set(ProfileSite.markNames))
        XCTAssertTrue(Set(ProfileBadges.siteMarks.keys).isDisjoint(with: ProfileBadges.marks.keys))
        guard case .favicon(_, true) = ProfileBadges.siteMarks["github"],
              case .favicon(_, false) = ProfileBadges.siteMarks["ahrefs"] else {
            return XCTFail("Give dark marks a light background and preserve bright marks on charcoal")
        }
        for (label, host, mark) in [
            ("GitHub-work", "github.com", "github"), ("apple-developer", "developer.apple.com", "apple"),
            ("hn", "news.ycombinator.com", "hackernews"), ("bsky", "bsky.app", "bluesky"),
            ("WWW.LINKEDIN.COM", "linkedin.com", "linkedin"), ("threads", "www.threads.net", "threads"),
            ("x", "x.com", "x"), ("Google Search Console", "search.google.com", "google-search-console"),
        ] {
            let site = ProfileSite(label)
            XCTAssertTrue(site.matches(host: host), label)
            XCTAssertEqual(site.mark, mark)
            XCTAssertFalse(site.matches(host: host + ".example.org"), label)
            XCTAssertFalse(site.matches(host: "signin." + host), label)
        }
        for label in ["octocat", "githubish", "github.com.example.org", "x-ray", "github-", "substack@work"] {
            XCTAssertNil(ProfileSite(label).mark, label)
        }
        XCTAssertTrue(ProfileSite("example").matches(host: "app.example.co.uk"))
        XCTAssertFalse(ProfileSite("example").matches(host: "example.other.com"))
        XCTAssertFalse(ProfileSite("example.org").matches(host: "example.net"))
        XCTAssertFalse(ProfileSite("docs.example.org").matches(host: "shop.example.org"))
    }

    func testOldAutomaticSlotsGetSitesAndRolesWithoutChangingSavedChoices() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("profile-icons.json")
        let legacy = Data(#"""
            {"desktop":{"choice":"auto","slot":19},
             "agent:hn":{"choice":"auto","slot":1},
             "agent:github":{"choice":"leaf","slot":3},
             "agent:work":{"defaultGlyph":"work","slot":5,"choice":"auto"},
             "agent:Atlas":{"choice":"auto","slot":4}}
            """#.utf8)
        try legacy.write(to: file)
        let store = ProfileBadges(file: file)
        store.fetch = { _ in XCTFail("Automatic must stay offline"); throw ProfileIconError.download }
        store.register([.personal, .named("github"), .named("work"), .named("hn"), .named("Atlas")])
        XCTAssertEqual(try Data(contentsOf: file), legacy)
        XCTAssertEqual(store.artwork(for: .named("hn")), .mark("hackernews"))
        XCTAssertEqual(store.artwork(for: .named("Atlas")), .monogram(.init(profileName: "Atlas")))
        for (profile, symbol) in [(BrowserWorkspace.Profile.personal, "person"), (.named("work"), "work"), (.named("github"), "leaf")] {
            guard case .symbol(let glyph) = store.artwork(for: profile) else { return XCTFail(profile.name) }
            XCTAssertEqual(glyph.id, symbol)
        }
        try await store.set("auto", for: .named("github"))
        XCTAssertEqual(store.artwork(for: .named("github")), .mark("github"))
        XCTAssertEqual(store.badge(for: .named("github"))?.slot, 3)
        store.register([.named("linkedin"), .named("default"), .named("codex:one"), .temporary])
        XCTAssertEqual(store.artwork(for: .named("linkedin")), .mark("linkedin"))
        XCTAssertNil(store.artwork(for: .named("codex:one")))
        XCTAssertNil(store.artwork(for: .temporary))
        XCTAssertEqual(store.badge(for: .named("hn"))?.slot, 1)
        XCTAssertEqual(SiteMonogram(profileName: "qa:one").letter, "Q")
        XCTAssertEqual(SiteMonogram(profileName: "東京").letter, "東")
    }

    func testCachedSiteAndNewVisitsRespectTheProfileAndManualOverrides() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = BrowserHistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite"))
        let file = directory.appendingPathComponent("profile-icons.json")
        let profile = BrowserWorkspace.Profile.named("example")
        let url = try XCTUnwrap(URL(string: "https://app.example.org/"))
        let cached = try XCTUnwrap(HistoryIcon(rgba: Data(repeating: 200, count: 4096)))
        let fresh = try XCTUnwrap(HistoryIcon(rgba: Data(repeating: 255, count: 4096)))
        let session = HistorySession(id: "site", profile: profile.name, source: .agent)
        try await history.recordVisit(session: session, id: "visit", url: url, title: "Example")
        try await history.saveIcon(cached, for: "visit", session: session, url: url)

        let store = ProfileBadges(file: file, history: history)
        store.register([.personal, profile, .named("github")])
        let deadline = ContinuousClock.now + .seconds(2)
        while store.artwork(for: profile) != .favicon(cached), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(store.artwork(for: profile), .favicon(cached))
        XCTAssertEqual(store.badge(for: profile)?.choice, "auto")
        XCTAssertNil(store.badge(for: profile)?.pixels)
        for address in ["https://accounts.test.org", "https://example.org.evil.com", "https://app.example.org/oauth/callback",
                        "https://mail.example.org", "http://app.example.org", "https://app.example.org:8443"] {
            store.record(fresh, for: profile, url: try XCTUnwrap(URL(string: address)))
            XCTAssertEqual(store.artwork(for: profile), .favicon(cached), address)
        }
        try await store.set("chart", for: profile)
        store.record(fresh, for: profile, url: url)
        guard case .symbol(let glyph) = store.artwork(for: profile) else { return XCTFail("Lost manual symbol") }
        XCTAssertEqual(glyph.id, "chart")
        try await store.set("auto", for: profile)
        XCTAssertEqual(store.artwork(for: profile), .favicon(fresh))
        let reopened = ProfileBadges(file: file, history: history)
        reopened.register([profile])
        reopened.record(fresh, for: profile, url: url)
        reopened.fetch = { _ in cached }
        try await reopened.set("favicon:example.org", for: profile)
        reopened.record(fresh, for: profile, url: url)
        XCTAssertEqual(reopened.artwork(for: profile), .favicon(cached))
        try await reopened.set("auto", for: profile)
        XCTAssertEqual(reopened.artwork(for: profile), .favicon(fresh))
    }

    func testDomainsAndImagesAreBounded() throws {
        XCTAssertEqual(try ProfileFavicon.domain("Ahrefs.COM"), "ahrefs.com")
        for raw in ["", "co.uk", "host.local", "foo.internal", "docs.corp", "portal.unknownsuffix", "localhost", "127.0.0.1", "192.168.1.1",
                    "https://example.org", "a.com#fragment", "a.com?x", "a.com:443", "a.com/path", "a.com@b.org",
                    "a..com", ".org", "a.com\n", "-bad.org", "a-.org", String(repeating: "a", count: 64) + ".org"] {
            XCTAssertThrowsError(try ProfileFavicon.domain(raw), raw)
        }
        XCTAssertNil(ProfileFavicon.decode(Data("<svg/>".utf8)))
        XCTAssertNil(ProfileFavicon.decode(Data([137, 80, 78, 71, 13, 10, 26, 10])))
    }

    func testEditsPersistWithoutMovingOtherSlotsOrFetchingOnReopen() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("icons.json")
        let store = ProfileBadges(file: file)
        let work = BrowserWorkspace.Profile.named("work")
        store.register([.personal, .named("Personal"), .temporary, work, .named("agy:one")])
        XCTAssertNil(store.badge(for: .temporary))
        XCTAssertNil(store.badge(for: .named("agy:one")))
        XCTAssertNotEqual(store.badge(for: .personal)?.slot, store.badge(for: .named("Personal"))?.slot)
        let slot = try XCTUnwrap(store.badge(for: work)?.slot)
        try await store.set("chart", for: work)
        let icon = try XCTUnwrap(HistoryIcon(rgba: Data(repeating: 255, count: 4096)))
        store.fetch = { host in
            XCTAssertEqual(host, "example.org")
            return icon
        }
        try await store.set("favicon:example.org", for: .personal)
        let next = ProfileBadges(file: file)
        next.register([.personal, .named("first"), work])
        XCTAssertEqual(next.badge(for: work)?.slot, slot)
        XCTAssertEqual(next.badge(for: work)?.choice, "chart")
        XCTAssertEqual(next.badge(for: .personal)?.icon, icon)
        try await next.set("auto", for: .personal)
        XCTAssertNil(next.badge(for: .personal)?.icon)
    }

    func testInterruptedDownloadCannotReplaceNewerIcon() async throws {
        let store = ProfileBadges(file: nil)
        store.register([.personal])
        store.fetch = { [weak store] _ in
            try await store?.set("leaf", for: .personal)
            return try XCTUnwrap(HistoryIcon(rgba: Data(repeating: 255, count: 4096)))
        }
        do {
            try await store.set("favicon:example.org", for: .personal)
            XCTFail("A late download replaced the new choice")
        } catch ProfileIconError.superseded {}
        XCTAssertEqual(store.badge(for: .personal)?.choice, "leaf")
    }
}
