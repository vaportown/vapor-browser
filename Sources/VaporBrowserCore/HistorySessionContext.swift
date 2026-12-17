// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Local attribution for the desktop history view. Keep it separate from
/// searchable visit metadata and the session records returned to agents.
package struct HistorySessionContext: Equatable, Sendable {
    package let sessionID: String
    package let project: String?
    package let title: String?

    package init?(sessionID: String, project: String?, title: String?) {
        guard (1...256).contains(sessionID.utf8.count), !Self.containsPrivateText(sessionID), sessionID.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "-_.:".utf8.contains($0)
        }) else { return nil }
        self.sessionID = sessionID
        self.project = Self.label(project)
        self.title = Self.label(title)
    }

    private static func containsPrivateText(_ value: String) -> Bool {
        TelemetryScrubber.scrub(value) != value || BrowserHistoryPrivacy.containsVaporKey(value)
    }

    private static func label(_ value: String?) -> String? {
        guard let value, value.utf16.count <= 96, !containsPrivateText(value),
              BrowserHistoryPrivacy.text(value, max: 384) == value,
              value.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\?@#=").union(.newlines)) == nil
        else { return nil }
        return value
    }

    /// Only the client that initiated this open receives the authenticated
    /// context. Never start an indexing worker or create history in that client.
    package func attach(to url: URL, sessionID: String, tabID: String) throws {
        try attach(to: HistorySQLite(at: url, existingOnly: true), sessionID: sessionID, tabID: tabID)
    }

    fileprivate func attach(to db: HistorySQLite, sessionID: String, tabID: String) throws {
        guard BrowserHistoryStore.validID(sessionID), BrowserHistoryStore.validID(tabID) else { return }
        // Tab numbers can repeat after a restart. Require both IDs and an
        // eligible committed visit. A handoff alone never qualifies.
        try db.transaction {
            let added = try db.rows(
                """
                INSERT INTO history_session_context(session,wrapper,project,title)
                SELECT s.id,?,?,? FROM sessions s
                WHERE s.id=? AND s.tab=? AND s.source='agent' AND (s.agent IS NULL OR s.agent=?)
                    AND EXISTS(SELECT 1 FROM visits WHERE session=s.id)
                ON CONFLICT(session) DO NOTHING RETURNING session
                """,
                [.text(self.sessionID), .optional(project), .optional(title),
                 .text(sessionID), .text(tabID), .text(self.sessionID)]
            ) { $0.string(0) }
            if !added.isEmpty { try db.bump() }
        }
    }
}

extension BrowserHistoryPrivacy {
    fileprivate static func containsVaporKey(_ value: String) -> Bool {
        ["vapor-session-", "vapor-wrapper-", "vapor-fuel-", "vapor-view-"].contains(where: value.contains)
    }

    /// Reasons may include a public link. Strip URL credentials and queries
    /// first, then omit labels containing secrets before writing the FTS row.
    static func agentLabel(_ raw: String?, max: Int) -> String? {
        guard let text = text(raw, max: max), !containsVaporKey(text),
              !TelemetryScrubber.containsCredential(text) else { return nil }
        return text
    }
}

extension BrowserHistoryStore {
    package func attachLocalContext(_ context: HistorySessionContext, sessionID: String, tabID: String) throws {
        try context.attach(to: db(), sessionID: sessionID, tabID: tabID)
    }

    /// The lookup key is the browser's persistent session ID. The stored
    /// wrapper ID identifies the invoking Vapor session across harness changes.
    package func localContext(sessionIDs: [String]) throws -> [String: HistorySessionContext] {
        let keys = Array(Set(sessionIDs.filter(Self.validID)))
        var result: [String: HistorySessionContext] = [:]
        for start in stride(from: 0, to: keys.count, by: 256) {
            try Task.checkCancellation()
            let batch = keys[start..<min(start + 256, keys.count)]
            let parameters = Array(repeating: "?", count: batch.count).joined(separator: ",")
            _ = try db().rows(
                "SELECT session,wrapper,project,title FROM history_session_context WHERE session IN (\(parameters))",
                batch.map(HistorySQLite.Value.text)
            ) { row in
                result[row.string(0)] = HistorySessionContext(
                    sessionID: row.string(1), project: row.optional(2), title: row.optional(3))
            }
        }
        return result
    }
}
