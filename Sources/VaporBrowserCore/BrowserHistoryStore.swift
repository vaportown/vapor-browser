// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import CryptoKit
import Foundation

/// The desktop process and every daemon share this local WAL database. Calls are isolated per connection.
public actor BrowserHistoryStore {
    public static let shared = BrowserHistoryStore(databaseURL: defaultDatabaseURL)
    public static var defaultDatabaseURL: URL {
        let home =
            ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Application Support/VaporBrowser/History/history.sqlite")
    }

    let databaseURL: URL
    private var database: HistorySQLite?
    let embedding: @Sendable (String) async -> HistoryVector?
    var indexTask: Task<Void, Never>?
    var checkedModels: Set<String> = []
    var iconAttempts: [HistoryIcon.Scope: Date] = [:]

    public init(databaseURL: URL) {
        self.databaseURL = databaseURL
        embedding = { await LocalHistoryEmbedding.shared.vector($0) }
    }
    init(databaseURL: URL, embedding: @escaping @Sendable (String) async -> HistoryVector?) {
        self.databaseURL = databaseURL
        self.embedding = embedding
    }
    func db() throws -> HistorySQLite {
        if let database { return database }
        let connection = try HistorySQLite(at: databaseURL)
        database = connection
        scheduleIndex()
        return connection
    }
    public func revision() throws -> Int64 {
        try db().rows("SELECT revision FROM changes") { $0.number(0) }.first ?? 0
    }

    static func ms(_ date: Date) -> Int64 {
        Int64(max(-62_135_596_800_000, min(253_402_300_799_000, date.timeIntervalSince1970 * 1000)).rounded())
    }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
    static func validID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 256 && s.rangeOfCharacter(from: .controlCharacters) == nil
    }
    static let maxPageSize = 200
    static func pageBounds(_ limit: Int, _ offset: Int) -> [HistorySQLite.Value] {
        [.int(Int64(max(0, min(maxPageSize, limit)))), .int(Int64(max(0, offset)))]
    }

    private static func touch(_ session: HistorySession, at: Int64, db: HistorySQLite) throws {
        guard Self.validID(session.id), (try? StoreId.normalizeProfile(session.profile)) == session.profile,
            session.source != .human || session.profile == HistorySession.desktopProfile
        else {
            throw BrowserHistoryError.invalidSession
        }
        let existing = try db.rows("SELECT profile,source,tab FROM sessions WHERE id=?", [.text(session.id)]) {
            ($0.string(0), $0.string(1), $0.optional(2))
        }.first
        if let existing {
            guard existing.0 == session.profile, existing.1 == session.source.rawValue, existing.2 == session.tabID
            else {
                throw BrowserHistoryError.invalidSession
            }
            try db.run(
                "UPDATE sessions SET updated=max(updated,?) WHERE id=? AND updated<?",
                [.int(at), .text(session.id), .int(at)])
        } else {
            try db.run(
                "INSERT INTO sessions(id,profile,source,tab,agent,reason,started,updated) VALUES(?,?,?,?,?,?,?,?)",
                [
                    .text(session.id), .text(session.profile), .text(session.source.rawValue),
                    .optional(session.tabID), .optional(BrowserHistoryPrivacy.agentLabel(session.agentSessionID, max: 256)),
                    .optional(BrowserHistoryPrivacy.agentLabel(session.reason, max: 1024)), .int(Self.ms(session.startedAt)),
                    .int(at),
                ])
        }
    }

    public func recordVisit(
        session: HistorySession, id: String, url: URL, title: String,
        metadata: [String: String] = [:], at: Date = Date()
    ) throws {
        guard !StoreId.isEphemeralProfile(session.profile), let location = BrowserHistoryPrivacy.location(url) else {
            return
        }
        guard Self.validID(id) else { throw BrowserHistoryError.invalidSession }
        let db = try db()
        let instant = Self.ms(at)
        let supplied = BrowserHistoryPrivacy.metadata(metadata, url: url)
        try db.transaction {
            let old = try db.rows(
                """
                SELECT v.session,v.page,p.url,p.title,p.meta,p.digest,v.at FROM visits v
                JOIN pages p ON p.id=v.page WHERE v.id=?
                """, [.text(id)]
            ) { row in
                (
                    session: row.string(0), page: row.number(1), url: row.string(2), title: row.string(3),
                    metadata: row.data(4), digest: row.data(5), visited: row.number(6)
                )
            }.first
            if let old, old.session != session.id || old.url != location { throw BrowserHistoryError.invalidSession }
            try Self.touch(session, at: old?.visited ?? instant, db: db)
            var fields = old.map { Self.fields($0.metadata) } ?? [:]
            fields.merge(supplied) { _, new in new }
            fields = BrowserHistoryPrivacy.metadata(fields, url: url)
            let preferredTitle = BrowserHistoryPrivacy.text(title, max: 768)
            let display =
                preferredTitle ?? supplied["og:title"] ?? old?.title ?? fields["og:title"] ?? url.host ?? location
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let meta = try encoder.encode(fields)
            var hash = SHA256()
            for part in [Data(location.utf8), Data(display.utf8), meta] {
                hash.update(data: part)
                hash.update(data: Data([0]))
            }
            let digest = Data(hash.finalize())
            if old?.digest == digest { return }
            try db.run(
                "INSERT INTO pages(digest,url,title,meta) VALUES(?,?,?,?) ON CONFLICT(digest) DO NOTHING",
                [.blob(digest), .text(location), .text(display), .blob(meta)])
            try db.run(
                """
                INSERT INTO visits(id,session,page,at) SELECT ?,?,p.id,? FROM pages p WHERE p.digest=?
                ON CONFLICT(id) DO UPDATE SET page=excluded.page
                """, [.text(id), .text(session.id), .int(instant), .blob(digest)])
            if let old {
                try db.run(
                    "DELETE FROM pages WHERE id=? AND NOT EXISTS(SELECT 1 FROM visits WHERE page=?)",
                    [.int(old.page), .int(old.page)])
            }
            try db.bump()
        }
        scheduleIndex()
    }

    static func fields(_ bytes: Data) -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: bytes)) ?? [:]
    }
    static let visitColumns = "v.id,v.session,s.profile,s.source,s.reason,s.agent,p.url,p.title,p.meta,v.at"
    static let visitJoin = "FROM visits v JOIN pages p ON p.id=v.page JOIN sessions s ON s.id=v.session"
    static func visit(_ r: HistorySQLite.Row, start: Int32 = 0) -> HistoryVisit {
        HistoryVisit(
            id: r.string(start), sessionID: r.string(start + 1), profile: r.string(start + 2),
            source: HistorySource(rawValue: r.string(start + 3)) ?? .human, reason: r.optional(start + 4),
            agentSessionID: r.optional(start + 5), url: r.string(start + 6), title: r.string(start + 7),
            metadata: fields(r.data(start + 8)), visitedAt: date(r.number(start + 9)))
    }
    public func visits(sessionID: String, profile: String?, limit: Int = 50, offset: Int = 0,
                       after cursor: HistoryVisit? = nil) throws -> [HistoryVisit] {
        let scope = profile == nil ? "" : "AND s.profile=?"
        let position = cursor == nil ? "" : "AND v.at<=? AND (v.at<? OR v.id>?)"
        var parameters: [HistorySQLite.Value] = [.text(sessionID)]
        if let profile { parameters.append(.text(profile)) }
        if let cursor {
            let stamp = Self.ms(cursor.visitedAt)
            parameters += [.int(stamp), .int(stamp), .text(cursor.id)]
        }
        return try db().rows(
            """
            SELECT \(Self.visitColumns) \(Self.visitJoin) WHERE v.session=? \(scope) \(position)
            ORDER BY v.at DESC,v.id LIMIT ? OFFSET ?
            """, parameters + Self.pageBounds(limit, offset)
        ) { Self.visit($0) }
    }
    /// The desktop and an agent can have the same profile name. Require
    /// the agent source even when a caller already knows a session ID.
    package func agentSessions(profile: String, session: String?, limit: Int, offset: Int) throws -> JSONValue {
        if let session {
            let matches = try visits(sessionID: session, profile: profile, limit: limit, offset: offset)
            return try JSONValue.fromEncodable(matches.filter { $0.source == .agent }, dateEncoding: .iso8601)
        }
        let recent = try timeline(profile: profile, limit: limit, offset: offset, source: .agent)
        return try JSONValue.fromEncodable(recent, dateEncoding: .iso8601)
    }

    public func timeline(profile: String? = nil, limit: Int = 50, offset: Int = 0,
                         source: HistorySource? = nil, after cursor: HistorySessionSummary? = nil) throws -> [HistorySessionSummary] {
        var predicates: [String] = []
        var parameters: [HistorySQLite.Value] = []
        if let profile {
            predicates.append("s.profile=?")
            parameters.append(.text(profile))
        }
        if let source {
            predicates.append("s.source=?")
            parameters.append(.text(source.rawValue))
        }
        // Sessions can appear at the head while the person scrolls. Continue
        // past the last visible (timestamp, ID), including ties to the millisecond.
        if let cursor {
            predicates.append("s.updated<=? AND (s.updated<? OR s.id>?)")
            let stamp = Self.ms(cursor.lastActivity)
            parameters += [.int(stamp), .int(stamp), .text(cursor.id)]
        }
        let scope = predicates.isEmpty ? "" : "WHERE " + predicates.joined(separator: " AND ")
        return try db().rows(
            """
            SELECT s.id,s.profile,s.source,s.tab,s.agent,s.reason,s.started,s.updated,
                   (SELECT count(*) FROM visits WHERE session=s.id), \(Self.visitColumns)
            FROM sessions s LEFT JOIN visits v ON v.id=(
                SELECT id FROM visits WHERE session=s.id ORDER BY at DESC,id LIMIT 1)
            LEFT JOIN pages p ON p.id=v.page \(scope) ORDER BY s.updated DESC,s.id LIMIT ? OFFSET ?
            """, parameters + Self.pageBounds(limit, offset)
        ) { r in
            let session = HistorySession(
                id: r.string(0), profile: r.string(1), source: HistorySource(rawValue: r.string(2)) ?? .human,
                tabID: r.optional(3), agentSessionID: r.optional(4), reason: r.optional(5),
                startedAt: Self.date(r.number(6)))
            return HistorySessionSummary(
                session: session, lastVisit: r.optional(9) == nil ? nil : Self.visit(r, start: 9),
                visitCount: Int(r.number(8)), lastActivity: Self.date(r.number(7)))
        }
    }

    private static let requestColumns = """
        SELECT h.id,s.id,s.tab,s.profile,h.owner,h.msg,h.state,h.requested,h.finished
        FROM handoffs h JOIN sessions s ON s.id=h.session
        """
    private static func request(_ r: HistorySQLite.Row) throws -> HistoryHandoff {
        guard let status = HistoryHandoffStatus(rawValue: r.string(6)) else { throw BrowserHistoryError.invalidHandoff }
        return HistoryHandoff(
            id: r.string(0), sessionID: r.string(1), tabID: r.optional(2), profile: r.string(3),
            ownerID: r.string(4), message: r.string(5), status: status, requestedAt: date(r.number(7)),
            finishedAt: r.optional(8) == nil ? nil : date(r.number(8)))
    }
    private static func handoff(_ id: String, in db: HistorySQLite) throws -> HistoryHandoff? {
        try db.rows(requestColumns + " WHERE h.id=?", [.text(id)], map: request).first
    }
    public func handoff(id: String) throws -> HistoryHandoff? {
        try Self.handoff(id, in: db())
    }
    public func pendingHandoffs(profile: String? = nil) throws -> [HistoryHandoff] {
        let scope = profile == nil ? "" : "AND s.profile=?"
        return try db().rows(
            Self.requestColumns + " WHERE h.state='needsYou' \(scope) ORDER BY h.requested,h.id",
            profile.map { [.text($0)] } ?? [], map: Self.request)
    }
    public func beginHandoff(
        id: String, session: HistorySession, message: String, ownerID: String,
        at: Date = Date()
    ) throws -> HistoryHandoff {
        guard Self.validID(id), Self.validID(ownerID), session.source == .agent,
            let msg = BrowserHistoryPrivacy.text(message, max: 2048)
        else { throw BrowserHistoryError.invalidHandoff }
        let db = try db()
        let instant = Self.ms(at)
        return try db.transaction {
            if let existing = try Self.handoff(id, in: db) {
                let original = try db.rows("SELECT original FROM handoffs WHERE id=?", [.text(id)]) { $0.data(0) }.first
                guard existing.sessionID == session.id, existing.tabID == session.tabID,
                    existing.profile == session.profile, existing.ownerID == ownerID,
                    original == Data(SHA256.hash(data: Data(msg.utf8)))
                else {
                    throw BrowserHistoryError.conflictingRequest
                }
                return existing
            }
            let active = try db.rows(
                "SELECT id FROM handoffs WHERE session=? AND state='needsYou'", [.text(session.id)]
            ) { $0.string(0) }
            guard active.isEmpty else { throw BrowserHistoryError.conflictingRequest }
            try Self.touch(session, at: instant, db: db)
            try db.run(
                "INSERT INTO handoffs(id,session,owner,msg,original,state,requested) VALUES(?,?,?,?,?,'needsYou',?)",
                [
                    .text(id), .text(session.id), .text(ownerID), .text(msg),
                    .blob(Data(SHA256.hash(data: Data(msg.utf8)))), .int(instant),
                ])
            try db.bump()
            guard let request = try Self.handoff(id, in: db) else { throw BrowserHistoryError.invalidHandoff }
            return request
        }
    }
    public func updateHandoff(id: String, message: String) throws -> HistoryHandoff {
        let db = try db()
        return try db.transaction {
            guard let existing = try Self.handoff(id, in: db) else { throw BrowserHistoryError.invalidHandoff }
            guard existing.status == .needsYou else { return existing }
            guard let msg = BrowserHistoryPrivacy.text(message, max: 2048) else {
                throw BrowserHistoryError.invalidHandoff
            }
            if msg == existing.message { return existing }
            try db.run("UPDATE handoffs SET msg=? WHERE id=? AND state='needsYou'", [.text(msg), .text(id)])
            try db.bump()
            guard let changed = try Self.handoff(id, in: db) else { throw BrowserHistoryError.invalidHandoff }
            return changed
        }
    }
    @discardableResult
    public func finishHandoff(id: String, status: HistoryHandoffStatus, at: Date = Date()) throws -> HistoryHandoff? {
        guard status != .needsYou else { throw BrowserHistoryError.invalidHandoff }
        let db = try db()
        return try db.transaction {
            guard let existing = try Self.handoff(id, in: db) else { return nil }
            guard existing.status == .needsYou else { return existing }
            let instant = max(Self.ms(at), Self.ms(existing.requestedAt))
            try db.run(
                "UPDATE handoffs SET state=?,finished=? WHERE id=? AND state='needsYou'",
                [.text(status.rawValue), .int(instant), .text(id)])
            try db.run(
                "UPDATE sessions SET updated=max(updated,?) WHERE id=?", [.int(instant), .text(existing.sessionID)])
            try db.bump()
            return try Self.handoff(id, in: db)
        }
    }
    public func interruptHandoffs(ownerID: String, at: Date = Date()) throws {
        let db = try db()
        try db.transaction {
            let pending = try db.rows(
                "SELECT id,session,requested FROM handoffs WHERE owner=? AND state='needsYou'",
                [.text(ownerID)]
            ) { ($0.string(0), $0.string(1), $0.number(2)) }
            for (id, session, requested) in pending {
                let instant = max(requested, Self.ms(at))
                try db.run("UPDATE handoffs SET state='interrupted',finished=? WHERE id=?", [.int(instant), .text(id)])
                try db.run("UPDATE sessions SET updated=max(updated,?) WHERE id=?", [.int(instant), .text(session)])
            }
            if !pending.isEmpty { try db.bump() }
        }
    }
}
