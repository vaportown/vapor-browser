// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

@MainActor
final class HistoryIconTests: XCTestCase {
    func testFixedPixelFormatAndVisitEligibility() throws {
        XCTAssertNil(HistoryIcon(rgba: Data(repeating: 1, count: 4095)))
        XCTAssertNil(HistoryIcon(rgba: Data(repeating: 1, count: 4097)))
        XCTAssertNil(HistoryIcon(rgba: Data(repeating: 0, count: 4096)))
        for name in ["https://mail.example.invalid/", "https://example.invalid/oauth", "file:///tmp/fixture"] {
            let url = try XCTUnwrap(URL(string: name))
            XCTAssertNil(HistoryIcon.Scope(url: url, source: .agent, profile: "work"))
        }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/"))
        XCTAssertNil(HistoryIcon.Scope(url: url, source: .agent, profile: "ephemeral:1"))
    }

    func testDottedHostsKeepTheirOriginAndPrivateRoutesStayExcluded() throws {
        let dotted = try XCTUnwrap(URL(string: "https://Rail.Example.invalid.:443/trips?token=omit#details"))
        let ordinary = try XCTUnwrap(URL(string: "https://rail.example.invalid/trips"))
        let stored = try XCTUnwrap(BrowserHistoryPrivacy.location(dotted))
        XCTAssertEqual(stored, "https://rail.example.invalid./trips")
        let scope = try XCTUnwrap(HistoryIcon.Scope(url: dotted, source: .agent, profile: "work"))
        let reopened = try XCTUnwrap(URL(string: stored))
        XCTAssertEqual(scope, HistoryIcon.Scope(url: reopened, source: .agent, profile: "work"))
        XCTAssertNotEqual(scope, HistoryIcon.Scope(url: ordinary, source: .agent, profile: "work"))
        for address in [
            "https://protonmail.com./messages", "https://mail.example.invalid./messages",
            "https://example.invalid./oauth/callback", "https://example.invalid./app/#/inbox/42",
            "https://user:password@example.invalid./trips",
        ] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertNil(BrowserHistoryPrivacy.location(url))
            XCTAssertNil(HistoryIcon.Scope(url: url, source: .agent, profile: "work"))
        }
    }

    func testCancelledLookupStopsBeforeOpeningAnEmptyCache() async throws {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("history.sqlite")
        defer { try? FileManager.default.removeItem(at: database.deletingLastPathComponent()) }
        let history = BrowserHistoryStore(databaseURL: database, embedding: { _ in nil })
        let lookup = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await history.localIcons(for: [])
        }
        do {
            _ = try await lookup.value
            XCTFail("A cancelled lookup must stop even with no eligible visits")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: database.path))
    }

    // spec[verify view.browser.profile-isolated+2]
    func testCacheIsLocalScopedAndRequiresTheSameCommittedVisit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("history.sqlite")
        let history = BrowserHistoryStore(databaseURL: database, embedding: { _ in nil })
        let session = HistorySession(id: "test", profile: "work", source: .agent)
        let url = try XCTUnwrap(URL(string: "https://a.example.invalid:443/start?token=not-saved"))
        let next = try XCTUnwrap(URL(string: "https://a.example.invalid/page"))
        let other = try XCTUnwrap(URL(string: "https://a.example.invalid:8443/start"))
        let scope = try XCTUnwrap(HistoryIcon.Scope(url: next, source: .agent, profile: "work"))
        XCTAssertNotEqual(scope, HistoryIcon.Scope(url: next, source: .agent, profile: "personal"))
        XCTAssertNotEqual(scope, HistoryIcon.Scope(url: next, source: .human, profile: "work"))
        XCTAssertNotEqual(scope, HistoryIcon.Scope(url: other, source: .agent, profile: "work"))
        let icon = try XCTUnwrap(HistoryIcon(rgba: Data(repeating: 255, count: 4096)))
        try await history.saveIcon(icon, for: "a", session: session, url: url)
        try await history.recordVisit(session: session, id: "a", url: url, title: "A")
        try await history.recordVisit(session: session, id: "b", url: next, title: "B")
        try await history.saveIcon(icon, for: "a", session: session, url: next)
        let missing = try await history.needsIcon(for: scope)
        XCTAssertTrue(missing)
        let now = Date()
        let attempt = try await history.reserveIcon(for: scope, now: now)
        let repeated = try await history.reserveIcon(for: scope, now: now.addingTimeInterval(299))
        let retry = try await history.reserveIcon(for: scope, now: now.addingTimeInterval(300))
        XCTAssertTrue(attempt)
        XCTAssertFalse(repeated)
        XCTAssertTrue(retry)
        let reader = BrowserHistoryStore(databaseURL: database, embedding: { _ in nil })
        let visits = try await reader.visits(sessionID: session.id, profile: nil)
        XCTAssertTrue(visits.allSatisfy { $0.metadata.isEmpty && !$0.url.contains("token") })
        let empty = try await reader.localIcons(for: visits)
        XCTAssertTrue(empty.isEmpty)
        let revision = try await history.revision()
        try await history.saveIcon(icon, for: "a", session: session, url: url)
        let updated = try await history.revision()
        XCTAssertEqual(updated, revision + 1)
        let cached = try await reader.localIcons(for: visits)
        XCTAssertEqual(cached, [scope: icon])
        let tabIcon = try await reader.cachedIcon(for: scope)
        let personal = try XCTUnwrap(HistoryIcon.Scope(url: next, source: .human, profile: "work"))
        let otherIcon = try await reader.cachedIcon(for: personal)
        XCTAssertEqual(tabIcon, icon)
        XCTAssertNil(otherIcon)
        let fresh = try await reader.needsIcon(for: scope)
        let stale = try await reader.needsIcon(for: scope, now: Date().addingTimeInterval(604_801))
        XCTAssertFalse(fresh)
        XCTAssertTrue(stale)
        await history.waitForIndex()
        await reader.waitForIndex()
    }
    // spec[verify view.browser.profile-isolated+2]
    func testProfileLookupIsLocalAndOnlyReadsMatchingAgentVisits() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("history.sqlite")
        let history = BrowserHistoryStore(databaseURL: database, embedding: { _ in nil })
        let empty = try await history.cachedProfileIcon(for: "site") { _ in true }
        XCTAssertNil(empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: database.path))
        let host = "example.com"
        for bad in ["http://example.com", "https://localhost", "https://127.0.0.1", "https://example.local",
                    "https://example.com:8080", "https://mail.example.com", "https://example.com/oauth/callback",
                    "https://private:password@example.com", "https://co.uk"] {
            XCTAssertNil(HistoryIcon.profileHost(try XCTUnwrap(URL(string: bad))), bad)
        }
        let desired = try XCTUnwrap(HistoryIcon(rgba: Data(repeating: 120, count: 4096)))
        let other = try XCTUnwrap(HistoryIcon(rgba: Data(repeating: 255, count: 4096)))
        let agent = HistorySession(id: "agent", profile: "site", source: .agent)
        let second = HistorySession(id: "second", profile: "second", source: .agent)
        let human = HistorySession(id: "human", profile: HistorySession.desktopProfile, source: .human)
        for (id, session, address) in [
            ("a", second, "https://example.com"), ("b", human, "https://example.com"),
            ("c", agent, "http://example.com"), ("d", agent, "https://example.com:8443"),
            ("e", agent, "https://other.com"),
        ] {
            let url = try XCTUnwrap(URL(string: address))
            try await history.recordVisit(session: session, id: id, url: url, title: "Page")
            try await history.saveIcon(other, for: id, session: session, url: url)
        }
        let absent = try await history.cachedProfileIcon(for: agent.profile) { $0 == host }
        XCTAssertNil(absent)
        let url = try XCTUnwrap(URL(string: "https://Example.com:443/path"))
        try await history.recordVisit(session: agent, id: "f", url: url, title: "Example")
        try await history.saveIcon(desired, for: "f", session: agent, url: url)
        try await history.recordVisit(session: agent, id: "g", url: XCTUnwrap(URL(string: "https://other.com/login")), title: "Other")
        let found = try await history.cachedProfileIcon(for: agent.profile) { $0 == host }
        XCTAssertEqual(found, desired)
        let secondIcon = try await history.cachedProfileIcon(for: second.profile) { $0 == host }
        XCTAssertEqual(secondIcon, other)
        let temporary = try await history.cachedProfileIcon(for: "ephemeral:one") { _ in true }
        XCTAssertNil(temporary)
    }

    func testMonogramUsesTheRegistrableDomainAndReadableColours() {
        let cases: [(String?, String?)] = [
            ("news.ycombinator.com", "Y"), ("dashboard.stripe.com", "S"), ("web.wechat.com", "W"),
            ("www.example.co.uk", "E"), ("Rail.Example.invalid.", "E"), ("1password.com", "1"),
            ("alice.github.io", "A"), ("localhost", "L"), ("192.168.1.20", nil), ("::1", nil),
            ("cdn.xn--bcher-kva.com", nil), ("", nil), (nil, nil),
        ]
        for (host, letter) in cases {
            XCTAssertEqual(SiteMonogram(host: host).letter, letter, host ?? "nil")
        }
        // Subdomains of one site share a colour across launches.
        XCTAssertEqual(SiteMonogram(host: "dashboard.stripe.com"), SiteMonogram(host: "stripe.com"))
        XCTAssertEqual(SiteMonogram(host: "stripe.com").hue, 7)
        XCTAssertGreaterThan(Set(["stripe.com", "ycombinator.com", "wechat.com", "telegram.org", "whatsapp.com",
                                  "ahrefs.com", "github.com"].map { SiteMonogram(host: $0).hue }).count, 3)
        let surface: SiteMonogram.RGB = (20 / 255, 20 / 255, 21 / 255)
        for hue in 0..<SiteMonogram.hueCount {
            let monogram = (0...).lazy.map { SiteMonogram(host: "site\($0).example") }.first { $0.hue == hue }!
            XCTAssertGreaterThanOrEqual(SiteMonogram.contrast(monogram.ink, monogram.fill), 5, "hue \(hue)")
            XCTAssertGreaterThanOrEqual(SiteMonogram.contrast(monogram.fill, surface), 1.5, "hue \(hue)")
        }
    }

    func testOnlyDarkMarksOnATransparentGroundGetALightPlate() throws {
        func icon(_ pixel: (Int, Int) -> [UInt8]) throws -> HistoryIcon {
            try XCTUnwrap(HistoryIcon(rgba: Data((0..<1024).flatMap { pixel($0 % 32, $0 / 32) })))
        }
        let mark = { (x: Int, y: Int) in (6..<26).contains(x) && (6..<26).contains(y) }
        XCTAssertTrue(try icon { mark($0, $1) ? [0, 0, 0, 255] : [0, 0, 0, 0] }.needsLightPlate)
        XCTAssertTrue(try icon { mark($0, $1) ? [30, 30, 36, 255] : [255, 255, 255, 0] }.needsLightPlate)
        XCTAssertTrue(try icon { mark($0, $1) ? [100, 100, 100, 255] : [0, 0, 0, 0] }.needsLightPlate)
        XCTAssertFalse(try icon { mark($0, $1) ? [255, 102, 0, 255] : [0, 0, 0, 0] }.needsLightPlate)
        XCTAssertFalse(try icon { _, _ in [0, 0, 0, 255] }.needsLightPlate, "A full-bleed icon keeps its own ground")
        XCTAssertFalse(try icon { mark($0, $1) ? [255, 255, 255, 255] : [0, 0, 0, 0] }.needsLightPlate)
    }
    func testCandidatesRankDeclaredSizesBeforeTheOriginFallback() throws {
        typealias Link = HistoryIconCandidates.Link
        let page = try XCTUnwrap(URL(string: "https://web.example.org/k/?chat=1#top"))
        let png = "data:image/png;base64,iVBORw0KGgo="
        let links = [
            Link(rel: "mask-icon", href: "https://web.example.org/stencil.svg"),
            Link(rel: "apple-touch-icon", href: "https://web.example.org/touch.png", sizes: "180x180"),
            Link(rel: "icon", href: "https://web.example.org/16.png?v=2#x", sizes: "16x16"),
            Link(rel: "icon", href: "https://web.example.org/192.png", sizes: "192x192"),
            Link(rel: "shortcut icon", href: "https://web.example.org/32.png", sizes: "32x32"),
            Link(rel: "icon", href: "https://web.example.org/32.png", sizes: "32x32"),
            Link(rel: "alternate icon", href: "https://cdn.example.net/logo.svg", type: "image/svg+xml"),
            Link(rel: "icon", href: "https://web.example.org/splash.png", sizes: "2048x2048"),
            Link(rel: "icon", href: png),
            Link(rel: "icon", href: "data:text/html,<b>no</b>"),
            Link(rel: "icon", href: "http://web.example.org/insecure.png", sizes: "32x32"),
            Link(rel: "icon", href: "https://user:pass@web.example.org/secret.png"),
        ]
        let ranked = HistoryIconCandidates.ranked(links, page: page, network: true)
        XCTAssertEqual(ranked.map(\.href), [
            "https://web.example.org/32.png", "https://cdn.example.net/logo.svg", "https://web.example.org/192.png",
            png, "https://web.example.org/favicon.ico",
        ])
        XCTAssertEqual(ranked.map(\.crossOrigin), [false, true, false, false, false])
        XCTAssertEqual(ranked.map(\.svg), [false, true, false, false, false])
        // Past the five-candidate limit: the 16 px icon follows /favicon.ico and precedes the home screen icon.
        let small = HistoryIconCandidates.ranked(Array(links[1...2]), page: page, network: true)
        XCTAssertEqual(small.map(\.href), ["https://web.example.org/favicon.ico", "https://web.example.org/16.png?v=2",
                                           "https://web.example.org/touch.png"])
        // A temporary profile or an http page reads only embedded icons.
        XCTAssertEqual(HistoryIconCandidates.ranked(links, page: page, network: false).map(\.href), [png])
        let plain = try XCTUnwrap(URL(string: "http://web.example.org/"))
        XCTAssertEqual(HistoryIconCandidates.ranked(links, page: plain, network: true).map(\.href), [png])
    }

    func testCandidatesNeverPointAPublicPageAtThisMacOrTheLocalNetwork() throws {
        let page = try XCTUnwrap(URL(string: "https://public.example.org/"))
        for host in ["localhost", "printer.local", "app.localhost", "127.0.0.1", "10.1.2.3", "172.20.0.1", "192.168.1.1",
                     "169.254.169.254", "100.64.0.1", "0.0.0.0", "[::1]", "[fe80::1]", "[fd00::1]", "[::ffff:127.0.0.1]", "2130706433"] {
            XCTAssertTrue(HistoryIconCandidates.isPrivate(host: host), host)
            let link = HistoryIconCandidates.Link(rel: "icon", href: "https://\(host)/icon.png")
            XCTAssertEqual(HistoryIconCandidates.ranked([link], page: page, network: true).map(\.href),
                           ["https://public.example.org/favicon.ico"], host)
        }
        for host in ["example.org", "172.32.0.1", "8.8.8.8", "[2001:db8::1]", "local.example.org"] {
            XCTAssertFalse(HistoryIconCandidates.isPrivate(host: host), host)
        }
        // A page served from this Mac may use its own icons.
        let local = try XCTUnwrap(URL(string: "https://localhost:8443/app"))
        let own = HistoryIconCandidates.Link(rel: "icon", href: "https://localhost:8443/icon.png")
        XCTAssertEqual(HistoryIconCandidates.ranked([own], page: local, network: true).map(\.href),
                       ["https://localhost:8443/icon.png", "https://localhost:8443/favicon.ico"])
    }
}
