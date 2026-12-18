// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest

@testable import VaporBrowserCore

@MainActor
final class HistorySessionContextTests: XCTestCase {
    private let endpoint = URL(string: "http://127.0.0.1:7846/rpc")!
    private let environment = ["VAPOR_SESSION_ID": "wrap-7", "VAPOR_TASK_ID": "task", "VAPOR_SESSION_TOKEN": "fixture"]
    private let page = URL(string: "https://example.org/guide?token=discard")!
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var database: URL { directory.appendingPathComponent("history.sqlite") }
    private var history: BrowserHistoryStore { BrowserHistoryStore(databaseURL: database, embedding: { _ in nil }) }
    private let session = HistorySession(id: UUID().uuidString, profile: "work", source: .agent,
                                         tabID: "tab_4", reason: "Check departures")

    private func response(sessionID: String = "wrap-7", task: String = "task") -> JSONValue {
        .object([
            "session_id": .string(sessionID), "project": .string("Atlas"), "title": .string("Compare train routes"),
            "panel": .object(["id": .string(task), "host_id": .string("local"), "kind": .string("session"),
                              "revision": .int(1), "tabs": .array([])]),
        ])
    }

    // spec[verify field.agent.own-session-only]
    func testPersistentOpenAddsVerifiedLocalLabelsOnlyToDesktopHistory() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = history
        try await store.recordVisit(session: session, id: "visit", url: page, title: "Guide")
        let before = try await store.revision()
        let client = try XCTUnwrap(SessionPanel(endpoint: endpoint, environment: environment) { args, body in
            if args == ["panel", "context"] {
                XCTAssertNil(body)
                return self.response()
            }
            XCTAssertEqual(args, ["panel", "set", "--json-stdin"])
            for key in ["session_id", "project", "title", "panel"] { XCTAssertNil(body?[key]) }
            return body ?? .null
        })
        XCTAssertTrue(client.pinBrowser(tabId: "tab_4", historySessionID: session.id, databaseURL: database))
        let replacement = try XCTUnwrap(HistorySessionContext(sessionID: "other", project: "Wrong", title: nil))
        try await store.attachLocalContext(replacement, sessionID: session.id, tabID: "tab_4")
        let after = try await store.revision()
        XCTAssertEqual(after, before + 1)
        let keys = (0..<600).map { "missing-\($0)" } + [session.id, session.id]
        let contexts = try await history.localContext(sessionIDs: keys)
        XCTAssertEqual(contexts.count, 1)
        XCTAssertEqual(contexts[session.id], HistorySessionContext(sessionID: "wrap-7", project: "Atlas", title: "Compare train routes"))
        let timeline = try await store.timeline(profile: "work")
        let visit = try XCTUnwrap(timeline.first?.lastVisit)
        XCTAssertNil(visit.agentSessionID)
        XCTAssertEqual(visit.reason, "Check departures")
        XCTAssertEqual(visit.url, "https://example.org/guide")
        for term in ["Atlas", "Compare", "wrap"] {
            let found = try await store.agentSearch(query: term, profile: "work")
            XCTAssertTrue(found.isEmpty)
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(timeline), as: UTF8.self).contains(term))
        }
    }

    func testManualLabelsKeepReadableReasonsButNeverIndexCredentialAssignments() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = history
        for (index, label) in ["Compare routes token=hiddenvalue", "vapor-session-hiddenvalue",
                               "Check https://example.org/route?token=hiddenvalue"].enumerated() {
            let record = HistorySession(id: "manual\(index)", profile: "work", source: .agent,
                                        tabID: "tab_\(index)", agentSessionID: "vapor-wrapper-hiddenvalue", reason: label)
            try await store.recordVisit(session: record, id: "visit\(index)", url: page, title: "Trains")
        }
        let timeline = try await store.timeline(profile: "work")
        XCTAssertEqual(timeline.count, 3)
        XCTAssertTrue(timeline.allSatisfy { $0.lastVisit?.agentSessionID == nil })
        XCTAssertEqual(timeline.compactMap { $0.lastVisit?.reason }, ["Check https://example.org/route"])
        let leaked = try await store.agentSearch(query: "hiddenvalue", profile: "work")
        XCTAssertTrue(leaked.isEmpty)
    }

    func testLabelsCannotCreateHistoryOrCrossSessionsOrTabs() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = try XCTUnwrap(HistorySessionContext(sessionID: "wrap-7", project: "Atlas", title: nil))
        XCTAssertThrowsError(try context.attach(to: database, sessionID: session.id, tabID: "tab_4"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let store = history
        let human = HistorySession(id: "human", profile: HistorySession.desktopProfile, source: .human, tabID: "tab_4")
        let other = HistorySession(id: "other", profile: "personal", source: .agent, tabID: "tab_4", agentSessionID: "wrap-2")
        let mail = HistorySession(id: "mail", profile: "work", source: .agent, tabID: "tab_4")
        for item in [human, other, session, mail] {
            let url = item == mail ? URL(string: "https://example.org/inbox")! : page
            try await store.recordVisit(session: item, id: "visit-" + item.id, url: url, title: "Guide")
            try await store.attachLocalContext(context, sessionID: item.id, tabID: item == session ? "tab_1" : "tab_4")
        }
        let result = try await store.localContext(sessionIDs: [human.id, other.id, session.id, mail.id])
        XCTAssertTrue(result.isEmpty)
    }

    // spec[verify field.agent.own-session-only]
    func testWrongSessionOrTaskAndOlderHostLeaveHistoryUnchanged() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = history
        try await store.recordVisit(session: session, id: "visit", url: page, title: "Guide")
        for reply in [response(sessionID: "wrong"), response(task: "wrong"), JSONValue.null] {
            let client = try XCTUnwrap(SessionPanel(endpoint: endpoint, environment: environment) { args, _ in
                XCTAssertEqual(args, ["panel", "context"])
                return reply
            })
            XCTAssertFalse(client.pinBrowser(tabId: "tab_4", historySessionID: session.id, databaseURL: database))
        }
        let old = try XCTUnwrap(SessionPanel(endpoint: endpoint, environment: environment) { args, body in
            if args == ["panel", "context"] { throw SessionPanel.MissingContextCommand() }
            if args == ["panel", "read"] { return self.response()["panel"] ?? .null }
            return body ?? .null
        })
        XCTAssertTrue(old.pinBrowser(tabId: "tab_4", historySessionID: session.id, databaseURL: database))
        let result = try await store.localContext(sessionIDs: [session.id])
        XCTAssertTrue(result.isEmpty)
    }

    func testContextRejectsPathsAddressesAndHiddenCharacters() {
        XCTAssertNil(HistorySessionContext(sessionID: "/private/path", project: nil, title: nil))
        XCTAssertNil(HistorySessionContext(sessionID: "vapor-session-fixture", project: nil, title: nil))
        for unsafe in [
            "test@example.org", "/Users/person", "https://example.org/path?a=b", "x\ny", "x\u{202E}y",
            "Bearer xyz", "vapor-wrapper-fixture", String(repeating: "a", count: 97),
        ] {
            let context = HistorySessionContext(sessionID: "wrap-7", project: unsafe, title: unsafe)
            XCTAssertNil(context?.project)
            XCTAssertNil(context?.title)
        }
        XCTAssertNil(SessionPanel.historyID("session", address: "https://example.org/inbox"))
        XCTAssertNil(SessionPanel.historyID("session", address: "about:blank"))
    }
}
