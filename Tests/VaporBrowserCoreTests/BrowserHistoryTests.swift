// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest

@testable import VaporBrowserCore

@MainActor
final class BrowserHistoryTests: XCTestCase {
    private let url = URL(string: "https://example.test/reading?access_token=discard-me#fragment")!
    private let epoch = Date(timeIntervalSince1970: 1_000)
    private var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func store(_ dir: URL) -> BrowserHistoryStore {
        BrowserHistoryStore(databaseURL: dir.appendingPathComponent("history.sqlite"), embedding: { _ in nil })
    }

    func testVisitorAndVisitCursorsSurviveInsertionsAndTiedTimestamps() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = store(dir), writer = store(dir)
        let agent = HistorySession(id: "b", profile: "work", source: .agent)
        let human = HistorySession(id: "a", profile: HistorySession.desktopProfile, source: .human)
        for id in ["1", "2", "3", "4"] {
            try await writer.recordVisit(session: agent, id: id, url: url, title: "Guide", at: epoch)
        }
        try await writer.recordVisit(session: human, id: "5", url: url, title: "Guide", at: epoch)
        let first = try await reader.timeline(limit: 1)
        XCTAssertEqual(first.map(\.id), ["a"])
        let next = try await reader.visits(sessionID: agent.id, profile: nil, limit: 2)
        XCTAssertEqual(next.map(\.id), ["1", "2"])
        let fresh = HistorySession(id: "c", profile: "other", source: .agent)
        try await writer.recordVisit(session: fresh, id: "6", url: url, title: "Guide", at: epoch.addingTimeInterval(1))
        let rest = try await reader.timeline(after: first.last)
        XCTAssertEqual(rest.map(\.id), ["b"])
        try await writer.recordVisit(session: agent, id: "new", url: url, title: "Guide", at: epoch.addingTimeInterval(2))
        let remaining = try await reader.visits(sessionID: agent.id, profile: "work", limit: 2, after: next.last)
        XCTAssertEqual(remaining.map(\.id), ["3", "4"])
        let humans = try await reader.timeline(source: .human)
        XCTAssertEqual(humans.map(\.id), ["a"])
        let agents = try await reader.timeline(profile: "work", source: .agent)
        XCTAssertEqual(agents.map(\.id), ["b"])
        let results = try await reader.localResults(.init(query: "Guide", source: .human), limit: 50, offset: 0)
        XCTAssertEqual(results.map(\.id), ["5"])
    }

    func testLargeLocalSearchKeepsItsLookaheadAndPublicPageLimits() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let agent = HistorySession(id: "work", profile: "work", source: .agent)
        let human = HistorySession(id: "personal", profile: HistorySession.desktopProfile, source: .human)
        try await history.recordVisit(session: agent, id: "0000", url: url, title: "Guide", at: epoch)
        try await history.recordVisit(session: human, id: "personal", url: url, title: "Guide", at: epoch)
        await history.waitForIndex()
        let db = try HistorySQLite(at: dir.appendingPathComponent("history.sqlite"))
        let depth = BrowserHistoryStore.localResultWindow
        // Duplicate a visit in one statement so that all ranks and times tie.
        try db.run("""
            WITH RECURSIVE seq(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM seq WHERE i<?)
            INSERT INTO visits(id,session,page,at)
            SELECT printf('%04d',i),session,page,at FROM seq,visits WHERE id='0000'
            """, [.int(Int64(depth + 1))])
        try db.bump()
        let expected = (0...depth).map { String(format: "%04d", $0) }
        for query in ["Guide", "   "] {
            let first = try await history.localResults(.init(query: query, source: .agent), limit: .max, offset: 0)
            XCTAssertEqual(first.map(\.id), expected)
            let next = try await history.localResults(.init(query: query, source: .agent), limit: 48, offset: depth)
            XCTAssertEqual(next.map(\.id), [expected[depth], String(format: "%04d", depth + 1)])
            let page = try await history.agentSearch(query: query, profile: "work", limit: .max)
            XCTAssertEqual(page.map(\.id), Array(expected.prefix(200)))
            let personal = try await history.desktopSearch(query: query, limit: .max)
            XCTAssertEqual(personal.map(\.id), ["personal"])
        }
    }

    func testVisitEnrichmentRepetitionProvenanceAndReopen() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let reopened = store(dir)
        let session = HistorySession(
            id: "s", profile: "work", source: .agent, tabID: "t", agentSessionID: "thread42", reason: "Plan workshop",
            startedAt: epoch)
        try await history.recordVisit(session: session, id: "v1", url: url, title: "", at: epoch)
        try await history.recordVisit(
            session: session, id: "v1", url: url, title: "Guide",
            metadata: [
                "og:site_name": "Atlas", "og:image": "/art.png?signature=discard-me", "og:image:alt": "chart",
                "article:tag#2": "Astronomy",
                "description": "Read https://example.test/path?access_token=discard-me", "script": "discard-me",
            ], at: epoch.addingTimeInterval(1))
        try await reopened.recordVisit(
            session: session, id: "v1", url: url, title: "", at: epoch.addingTimeInterval(10))
        try await history.recordVisit(
            session: session, id: "v2", url: url, title: "Revisit", at: epoch.addingTimeInterval(2))
        let first = try await reopened.visits(sessionID: session.id, profile: "work", limit: 1, offset: 1)
        let visit = try XCTUnwrap(first.first)
        XCTAssertEqual(visit.visitedAt, epoch)
        XCTAssertEqual(visit.title, "Guide")
        XCTAssertEqual(visit.source, .agent)
        XCTAssertEqual(visit.reason, "Plan workshop")
        XCTAssertEqual(visit.agentSessionID, "thread42")
        XCTAssertEqual(visit.url, "https://example.test/reading")
        XCTAssertEqual(visit.metadata["og:image"], "https://example.test/art.png")
        XCTAssertEqual(visit.metadata["description"], "Read https://example.test/path")
        XCTAssertNil(visit.metadata["script"])
        let timeline = try await reopened.timeline()
        XCTAssertEqual(timeline.first?.visitCount, 2)
        XCTAssertEqual(timeline.first?.lastVisit?.id, "v2")
        XCTAssertEqual(timeline.first?.lastActivity, epoch.addingTimeInterval(2))
        let lexical = try await history.agentSearch(query: "astro", profile: "work")
        let reason = try await history.agentSearch(query: "workshop", profile: "work")
        let thread = try await history.agentSearch(query: "thread42", profile: "work")
        let secret = try await history.search(query: "discard", profile: nil)
        XCTAssertEqual(lexical.map(\.id), ["v1"])
        XCTAssertEqual(reason.map(\.id), ["v2", "v1"])
        let suggestions = try await history.textSuggestions(query: "workshop", limit: 8)
        XCTAssertEqual(suggestions.visits, reason)
        XCTAssertFalse(suggestions.canExpand)
        XCTAssertEqual(thread.map(\.id), ["v2", "v1"])
        XCTAssertTrue(secret.isEmpty)
        await history.waitForIndex()
        await reopened.waitForIndex()
    }

    func testAgentAndHumanScopesAndExcludedVisits() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let desktop = HistorySession(id: "desktop", profile: HistorySession.desktopProfile, source: .human)
        let named = HistorySession(id: "agent", profile: HistorySession.desktopProfile, source: .agent)
        let ephemeral = HistorySession(id: "temporary", profile: "ephemeral:123", source: .agent)
        for session in [desktop, named, ephemeral] {
            try await history.recordVisit(
                session: session, id: session.id, url: url, title: "Shared headline", at: epoch)
        }
        for address in [
            "https://mail.proton.me/u/0/inbox/abc", "https://mail.google.com/mail/u/0",
            "https://outlook.live.com/mail/", "https://webmail.tenant.test/a", "https://example.test/owa/",
            "https://example.test/app/#/inbox/42", "https://example.test/oauth/callback?code=123",
            "https://user:password@example.test/path", "file:///Users/example/document.txt",
        ] {
            let url = try XCTUnwrap(URL(string: address))
            try await history.recordVisit(session: desktop, id: UUID().uuidString, url: url, title: "Never index this")
        }
        let recent = try await history.agentSessions(profile: named.profile, session: nil, limit: 10, offset: 0)
        XCTAssertEqual(recent.arrayValue?.compactMap { $0["session"]?["id"]?.stringValue }, ["agent"])
        let own = try await history.agentSessions(profile: named.profile, session: named.id, limit: 10, offset: 0)
        XCTAssertEqual(own.arrayValue?.compactMap { $0["id"]?.stringValue }, ["agent"])
        let personal = try await history.agentSessions(profile: named.profile, session: desktop.id, limit: 10, offset: 0)
        let other = try await history.agentSessions(profile: "other", session: named.id, limit: 10, offset: 0)
        XCTAssertEqual(personal, .array([]))
        XCTAssertEqual(other, .array([]))
        let humanResults = try await history.desktopSearch(query: "shared")
        let agentResults = try await history.agentSearch(query: "shared", profile: HistorySession.desktopProfile)
        let wrongProfile = try await history.agentSearch(query: "shared", profile: "other")
        let all = try await history.search(query: "", profile: nil)
        XCTAssertEqual(humanResults.map(\.id), ["desktop"])
        XCTAssertEqual(agentResults.map(\.id), ["agent"])
        XCTAssertTrue(wrongProfile.isEmpty)
        XCTAssertEqual(Set(all.map(\.id)), ["desktop", "agent"])
        await history.waitForIndex()
    }

    func testSearchPagesMergeTextSessionAndVectorHitsAfterScoping() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = BrowserHistoryStore(databaseURL: dir.appendingPathComponent("history.sqlite")) { _ in
            HistoryVector(model: "fixture/en/v1", values: [1, 0])
        }
        let work = HistorySession(id: "work", profile: "work", source: .agent, reason: "Route planner")
        let other = HistorySession(id: "other", profile: "work", source: .agent)
        let personal = HistorySession(id: "home", profile: HistorySession.desktopProfile, source: .human)
        // More recent visits to the same page are out of scope. The work
        // visits tie on time and match the page, session and vector at once.
        for index in 0..<5 {
            try await history.recordVisit(
                session: personal, id: "home\(index)", url: url, title: "Route map", at: epoch.addingTimeInterval(60))
        }
        for id in ["c", "a", "b"] {
            try await history.recordVisit(session: work, id: id, url: url, title: "Route map", at: epoch)
        }
        try await history.recordVisit(session: work, id: "d", url: url, title: "Train", at: epoch.addingTimeInterval(2))
        try await history.recordVisit(session: other, id: "e", url: url, title: "Station", at: epoch.addingTimeInterval(3))
        await history.waitForIndex()
        let all = try await history.agentSearch(query: "rou", profile: "work")
        XCTAssertEqual(all.map(\.id), ["a", "b", "c", "d", "e"])
        var paged: [HistoryVisit] = []
        for offset in [0, 2, 4, 6] {
            paged += try await history.agentSearch(query: "rou", profile: "work", limit: 2, offset: offset)
        }
        XCTAssertEqual(paged, all)
        let suggestions = try await history.textSuggestions(query: "rou", limit: 2)
        XCTAssertEqual(suggestions.visits.map(\.id), ["home0", "home1"])
        let recent = try await history.agentSearch(query: "  ", profile: "work", limit: 3, offset: 1)
        XCTAssertEqual(recent.map(\.id), ["d", "a", "b"])
        let beyond = try await history.desktopSearch(query: "rou", limit: Int.max, offset: Int.max)
        XCTAssertTrue(beyond.isEmpty)
        let (before, after) = try await history.semanticMatches(adding: other, url: url, at: epoch.addingTimeInterval(4))
        XCTAssertEqual(before, all)
        XCTAssertEqual(after.map(\.id), ["f", "e"])
    }

    func testSemanticSearchCountsBandsAndScopesPagesBeforeBothLimits() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("history.sqlite")
        let vector = try XCTUnwrap(HistoryVector(model: "fixture/en/v1", values: [1, 0]))
        let db = try HistorySQLite(at: file)
        try db.transaction {
            try db.run("""
                INSERT INTO sessions(id,profile,source,started,updated) VALUES
                  ('mine','work','agent',0,0), ('other','private','agent',0,0)
                """)
            // The oldest page matches all four bands. It competes with
            // 384 newer one-band hits and 384 private four-band hits.
            try db.run("""
                WITH RECURSIVE seq(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM seq WHERE i<770)
                INSERT INTO pages(id,digest,url,title,meta,model,vector)
                SELECT i,CAST(i AS BLOB),'https://example.test/'||i,'Page',x'7b7d',?,
                    CASE WHEN i IN (1,2,386) OR i>386 THEN ? ELSE x'007f' END FROM seq
                """, [.text(vector.model), .blob(vector.bytes)])
            try db.run("""
                INSERT INTO visits(id,session,page,at)
                SELECT 'v'||id,CASE WHEN id<=386 THEN 'mine' ELSE 'other' END,id,id FROM pages
                """)
            // Page 386 can enter only via the recent set. Page 2 loses
            // the one-band tie. Count neighbors as well as exact hits.
            for (index, bucket) in vector.bands.enumerated() {
                try db.run("""
                    INSERT INTO buckets(model,band,bucket,page)
                    SELECT model,?,?,id FROM pages WHERE id=1 OR id>386 OR (?=0 AND id<386)
                    """, [.int(Int64(index)), .int(bucket ^ 1), .int(Int64(index))])
            }
        }
        let history = BrowserHistoryStore(databaseURL: file) { _ in vector }
        let results = try await history.agentSearch(query: "unlisted", profile: "work")
        XCTAssertEqual(results.map(\.id), ["v386", "v1"])
    }

    func testCompleteTextPagesDoNotWaitForRelatedVisits() async throws {
        actor Model {
            var queries = 0
            func embed(_ text: String) -> HistoryVector? {
                if text == "route" { queries += 1 }
                return HistoryVector(model: "fixture/en/v1", values: [1, 0])
            }
        }
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = Model()
        let history = BrowserHistoryStore(databaseURL: dir.appendingPathComponent("history.sqlite")) {
            await model.embed($0)
        }
        let work = HistorySession(id: "work", profile: "work", source: .agent, reason: "Route planner")
        let other = HistorySession(id: "other", profile: "work", source: .agent)
        let home = HistorySession(id: "home", profile: HistorySession.desktopProfile, source: .human)
        // The page and session both match a and b. Only the session matches c.
        for id in ["b", "a"] {
            try await history.recordVisit(session: work, id: id, url: url, title: "Route map", at: epoch)
        }
        try await history.recordVisit(session: work, id: "c", url: url, title: "Rail", at: epoch)
        try await history.recordVisit(session: other, id: "d", url: url, title: "Station", at: epoch)
        try await history.recordVisit(session: home, id: "e", url: url, title: "Route map", at: epoch)
        await history.waitForIndex()

        let page = try await history.agentSearch(query: "route", profile: "work", limit: 2, offset: 1)
        XCTAssertEqual(page.map(\.id), ["b", "c"])
        let full = try await history.localResults(.init(query: "route", source: .agent), limit: 3, offset: 0)
        XCTAssertEqual(full.map(\.id), ["a", "b", "c"])
        let personal = try await history.desktopSearch(query: "route", limit: 1)
        XCTAssertEqual(personal.map(\.id), ["e"])
        let direct = await model.queries
        XCTAssertEqual(direct, 0)

        // A fourth distinct agent visit needs the model. The personal visit
        // and overlapping hits cannot fill that place or suppress the query.
        let expanded = try await history.localResults(.init(query: "route", source: .agent), limit: 4, offset: 0)
        XCTAssertEqual(expanded.map(\.id), ["a", "b", "c", "d"])
        let related = await model.queries
        XCTAssertEqual(related, 1)
    }

    func testCancellingAnActiveSearchInterruptsSQLiteAndRestoresTheConnection() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistorySQLite(at: dir.appendingPathComponent("history.sqlite"))
        // Use the same connection in the same cancelled task. A lingering
        // progress callback would interrupt the second statement too.
        let work = Task { @MainActor in
            let sql = """
                WITH RECURSIVE seq(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM seq WHERE i<4000)
                SELECT i FROM seq
                """
            var seen = 0
            do {
                _ = try db.searchRows(sql) { row in
                    seen += 1
                    if seen == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                    return row.number(0)
                }
                XCTFail("A superseded search finished scanning")
            } catch is CancellationError {}
            XCTAssertLessThan(seen, 4000)
            XCTAssertEqual(try db.rows(sql) { $0.number(0) }.count, 4000)
        }
        try await work.value
    }

    func testRequestsSurviveRestartAndTerminalResultsWinAcrossConnections() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = store(dir)
        let b = store(dir)
        let s = HistorySession(id: "s", profile: "work", source: .agent, tabID: "t", startedAt: epoch)
        let original = try await a.beginHandoff(id: "id", session: s, message: "Review", ownerID: "worker1", at: epoch)
        let repeatBegin = try await b.beginHandoff(
            id: "id", session: s, message: "Review", ownerID: "worker1", at: epoch)
        XCTAssertEqual(repeatBegin, original)
        let previousRevision = try await a.revision()
        let updated = try await b.updateHandoff(id: "id", message: "Review invoice")
        let nextRevision = try await a.revision()
        let redelivered = try await b.beginHandoff(id: "id", session: s, message: "Review", ownerID: "worker1")
        XCTAssertEqual(redelivered, updated)
        XCTAssertEqual(updated.message, "Review invoice")
        XCTAssertEqual(updated.id, original.id)
        XCTAssertGreaterThan(nextRevision, previousRevision)
        do {
            _ = try await b.beginHandoff(id: "next", session: s, message: "Other", ownerID: "worker2")
            XCTFail("A second pending request for the same session must fail")
        } catch { XCTAssertEqual(error as? BrowserHistoryError, .conflictingRequest) }
        async let done = a.finishHandoff(id: "id", status: .done)
        async let cancelled = b.finishHandoff(id: "id", status: .cancelled)
        let terminals = try await (done, cancelled)
        XCTAssertEqual(terminals.0, terminals.1)
        XCTAssertTrue(terminals.0?.status == .done || terminals.0?.status == .cancelled)
        let unchanged = try await a.updateHandoff(id: "id", message: "Late update")
        XCTAssertEqual(unchanged, terminals.0)
        _ = try await a.beginHandoff(id: "next", session: s, message: "Other", ownerID: "worker2", at: epoch)
        try await a.interruptHandoffs(ownerID: "worker1")
        var pending = try await b.pendingHandoffs(profile: "work")
        XCTAssertEqual(pending.map(\.id), ["next"])
        try await b.interruptHandoffs(ownerID: "worker2")
        pending = try await a.pendingHandoffs()
        let interrupted = try await a.handoff(id: "next")
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(interrupted?.status, .interrupted)
        XCTAssertNotNil(interrupted?.finishedAt)
        await a.waitForIndex()
        await b.waitForIndex()
    }

    func testUnavailableEmbeddingsWriteRetriesTogetherAndKeepTextSearch() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("history.sqlite")
        let history = BrowserHistoryStore(databaseURL: file) { body in
            if body.hasPrefix("Page 8\n") || body.hasPrefix("Page 9\n") {
                do {
                    let reader = try HistorySQLite(at: file, existingOnly: true)
                    let delayed = try reader.rows("SELECT count(*) FROM pages WHERE retry>0") { $0.number(0) }
                    XCTAssertEqual(delayed, [body.hasPrefix("Page 8\n") ? 0 : 8])
                } catch { XCTFail("Cannot read the pending index: \(error)") }
            }
            return nil
        }
        let before = BrowserHistoryStore.ms(Date().addingTimeInterval(86400))
        try await history.seedIndex(url: url, count: 9)
        await history.waitForIndex()
        let reader = try HistorySQLite(at: file, existingOnly: true)
        let retries = try reader.rows("SELECT retry FROM pages WHERE model IS NULL") { $0.number(0) }
        XCTAssertEqual(retries.count, 9)
        XCTAssertTrue(retries.allSatisfy { $0 >= before })
        let results = try await history.search(query: "page", profile: nil)
        XCTAssertEqual(results.count, 9)
    }

    func testLateUnavailableEmbeddingCannotDelayAnotherWritersIndexOrEnrichedPage() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("history.sqlite")
        let peer = BrowserHistoryStore(databaseURL: file) { _ in HistoryVector(model: "fixture/en/v1", values: [1, 0]) }
        let address = url
        let history = BrowserHistoryStore(databaseURL: file) { body in
            if body.hasPrefix("Page 2\n") {
                do {
                    let session = HistorySession(id: "list", profile: "work", source: .agent)
                    try await peer.recordVisit(session: session, id: "2", url: address, title: "Enriched")
                    await peer.waitForIndex()
                } catch { XCTFail("Cannot update history from the other connection: \(error)") }
            }
            return nil
        }
        try await history.seedIndex(url: address, count: 2)
        await history.waitForIndex()
        let reader = try HistorySQLite(at: file, existingOnly: true)
        let titles = try reader.rows("SELECT title FROM pages WHERE model='fixture/en/v1' AND retry=0 ORDER BY id") { $0.string(0) }
        XCTAssertEqual(titles, ["Page 1", "Enriched"])
        let bands = try reader.rows("SELECT count(*) FROM buckets") { $0.number(0) }
        XCTAssertEqual(bands, [8])
    }

    func testModelChangeRequeuesAnEarlierMissEvenWhenThePageDigestIsUnchanged() async throws {
        actor Model {
            var available = false
            func embed(_ body: String, peer: BrowserHistoryStore) async -> HistoryVector? {
                if !available {
                    guard body.hasPrefix("Page 2\n") else { return nil }
                    available = true
                    // Opening the other connection queues both pages for the old model.
                    do { _ = try await peer.revision() } catch { XCTFail("Cannot open the peer index: \(error)") }
                    await peer.waitForIndex()
                }
                return HistoryVector(model: "apple-sentence/en/2/2", values: [0, 1])
            }
        }
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("history.sqlite")
        let peer = BrowserHistoryStore(databaseURL: file) { _ in HistoryVector(model: "apple-sentence/en/1/2", values: [1, 0]) }
        let model = Model()
        let history = BrowserHistoryStore(databaseURL: file) { await model.embed($0, peer: peer) }
        try await history.seedIndex(url: url, count: 2)
        await history.waitForIndex()
        let reader = try HistorySQLite(at: file, existingOnly: true)
        let indexed = try reader.rows("SELECT title FROM pages WHERE model='apple-sentence/en/2/2' AND retry=0 ORDER BY id") { $0.string(0) }
        XCTAssertEqual(indexed, ["Page 1", "Page 2"])
        let models = try reader.rows("SELECT DISTINCT model FROM buckets") { $0.string(0) }
        XCTAssertEqual(models, ["apple-sentence/en/2/2"])
    }

    func testCancelledIndexLeavesUnfinishedPagesDueWithoutDiscardingCompletedVectors() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("history.sqlite")
        let history = BrowserHistoryStore(databaseURL: file) { body in
            if body.hasPrefix("Page 1\n") { return HistoryVector(model: "fixture/en/v1", values: [1, 0]) }
            XCTAssertTrue(body.hasPrefix("Page 2\n"))
            withUnsafeCurrentTask { $0?.cancel() }
            return nil
        }
        try await history.seedIndex(url: url, count: 3)
        await history.waitForIndex()
        let reader = try HistorySQLite(at: file, existingOnly: true)
        let due = try reader.rows("SELECT title FROM pages WHERE model IS NULL AND retry=0 ORDER BY id") { $0.string(0) }
        XCTAssertEqual(due, ["Page 2", "Page 3"])
        let indexed = try reader.rows("SELECT title FROM pages WHERE model='fixture/en/v1'") { $0.string(0) }
        XCTAssertEqual(indexed, ["Page 1"])
    }

    func testCosinePreservesSignedScoresForSlicesAndMaximumDimensions() throws {
        for width in [1, 7, 31, 512, 4096] {
            let values = (0..<width).map { $0.isMultiple(of: 3) ? -1.0 : 1.0 }
            let vector = try XCTUnwrap(HistoryVector(model: "fixture", values: values))
            let data = Data([1, 2, 3] + (0..<width).map { UInt8(truncatingIfNeeded: $0 * 131 + 128) })
            let slice = data.dropFirst(3)
            var dot = 0, left = 0, right = 0
            for (a, b) in zip(vector.bytes, slice) {
                let x = Int(Int8(bitPattern: a)), y = Int(Int8(bitPattern: b))
                dot += x * y
                left += x * x
                right += y * y
            }
            let expected = Double(dot) / sqrt(Double(left) * Double(right))
            XCTAssertEqual(vector.cosine(slice).bitPattern, expected.bitPattern)
            XCTAssertEqual(vector.cosine(vector.bytes), 1)
            XCTAssertEqual(vector.cosine(Data(count: width)), 0)
            XCTAssertEqual(vector.cosine(data), 0)
        }
        let longest = try XCTUnwrap(HistoryVector(model: "fixture", values: Array(repeating: 1, count: 4096)))
        XCTAssertEqual(longest.cosine(Data(repeating: 128, count: 4096)), -1)
    }

    func testPersistedQuantizedSemanticSearchAndModelIsolation() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let location = dir.appendingPathComponent("index.sqlite")
        let encoder: @Sendable (String) async -> HistoryVector? = { text in
            let t = text.lowercased()
            // Apple's installed English model scored the related sentences around 0.40,
            // between an unrelated outerwear page (0.27) and identical text (1.0).
            let values: [Double]
            if t.contains("kitten") { values = [1, 0] }
            else if t.contains("feline") { values = [0.4, 0.917] }
            else { values = [0.27, 0.963] }
            return HistoryVector(model: "fixture/en/v1", values: values)
        }
        let history = BrowserHistoryStore(databaseURL: location, embedding: encoder)
        let session = HistorySession(id: "animals", profile: "work", source: .agent)
        try await history.recordVisit(session: session, id: "a", url: url, title: "Feline behavior")
        try await history.recordVisit(session: session, id: "b", url: url, title: "Woodworking")
        await history.waitForIndex()
        let reader = BrowserHistoryStore(databaseURL: location, embedding: encoder)
        let textOnly = BrowserHistoryStore(databaseURL: location, embedding: { _ in
            XCTFail("The first suggestions must not run the sentence model")
            return nil
        })
        let full = try await textOnly.textSuggestions(query: "feline", limit: 1)
        XCTAssertEqual(full.visits.map(\.id), ["a"])
        XCTAssertFalse(full.canExpand)
        let expandable = try await textOnly.textSuggestions(query: "kitten", limit: 8)
        XCTAssertTrue(expandable.visits.isEmpty)
        XCTAssertTrue(expandable.canExpand)
        let semantic = try await reader.agentSearch(query: "kitten", profile: "work")
        XCTAssertEqual(semantic.map(\.id), ["a"])
        let other = BrowserHistoryStore(
            databaseURL: location, embedding: { _ in HistoryVector(model: "fixture/fr/v1", values: [0.3, 1, -0.7]) })
        let incompatible = try await other.agentSearch(query: "kitten", profile: "work")
        let lexical = try await other.agentSearch(query: "woodwork", profile: "work")
        XCTAssertTrue(incompatible.isEmpty)
        XCTAssertEqual(lexical.map(\.id), ["b"])
        await reader.waitForIndex()
        await other.waitForIndex()
    }
}

private extension BrowserHistoryStore {
    func semanticMatches(adding session: HistorySession, url: URL, at: Date) async throws -> ([HistoryVisit], [HistoryVisit]) {
        let search = LocalSearch(query: "rou", source: .agent)
        let first = try await localResults(search, limit: 4, offset: 0)
        let rest = try await localResults(search, limit: 2, offset: 4)
        // This page matches only through its vector. Reusing scores after
        // the index changes would omit it from the next read.
        try recordVisit(session: session, id: "f", url: url, title: "Platform", at: at)
        await waitForIndex()
        let updated = try await localResults(search, limit: 2, offset: 4)
        return (first + rest, updated)
    }

    /// Insert a complete queue before the index task takes its first snapshot.
    func seedIndex(url: URL, count: Int) throws {
        let session = HistorySession(id: "list", profile: "work", source: .agent)
        for index in 1...count {
            try recordVisit(session: session, id: String(index), url: url, title: "Page \(index)")
        }
    }
}
