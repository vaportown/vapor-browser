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
        let fresh = try await reader.needsIcon(for: scope)
        let stale = try await reader.needsIcon(for: scope, now: Date().addingTimeInterval(604_801))
        XCTAssertFalse(fresh)
        XCTAssertTrue(stale)
        await history.waitForIndex()
        await reader.waitForIndex()
    }
}
