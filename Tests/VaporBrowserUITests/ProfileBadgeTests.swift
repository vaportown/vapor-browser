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
        XCTAssertEqual(next.badge(for: work)?.glyph.id, "chart")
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
