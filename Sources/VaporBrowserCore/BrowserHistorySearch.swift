// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

extension BrowserHistoryStore {
    func scheduleIndex() {
        guard indexTask == nil else { return }
        indexTask = Task(priority: .utility) { [weak self] in await self?.drainIndex() }
    }

    func waitForIndex() async { await indexTask?.value }

    private func drainIndex() async {
        defer { indexTask = nil }
        do {
            let db = try db()
            func dataVersion() throws -> Int64? {
                try db.rows("PRAGMA data_version") { $0.number(0) }.first
            }
            var batchSize: Int64 = 8
            while !Task.isCancelled {
                // Start watching peer commits before selecting the batch.
                // A peer can write a vector even before our first await.
                let version = batchSize > 1 ? try dataVersion() : nil
                let pending = try db.rows(
                    """
                    SELECT id,digest,title,meta,url,retry FROM pages WHERE model IS NULL AND retry<=?
                    ORDER BY retry,id LIMIT ?
                    """, [.int(Self.ms(Date())), .int(batchSize)]
                ) { ($0.number(0), $0.data(1), $0.string(2), $0.data(3), $0.string(4), $0.number(5)) }
                if pending.isEmpty { return }
                var unavailable: [(id: Int64, digest: Data, retry: Int64, next: Int64)] = []
                for (id, digest, title, metadata, url, retry) in pending {
                    if Task.isCancelled { break }
                    let body = Self.embeddingText(title: title, metadata: Self.fields(metadata), url: url)
                    guard let vector = await embedding(body) else {
                        if Task.isCancelled { break }
                        unavailable.append((id, digest, retry, Self.ms(Date().addingTimeInterval(86400))))
                        continue
                    }
                    try refreshModel(vector.model, using: db)
                    try db.transaction {
                        // Another process may have enriched, deleted, indexed or reused this page ID while we awaited.
                        let live = try db.rows(
                            "SELECT 1 FROM pages WHERE id=? AND digest=? AND model IS NULL",
                            [.int(id), .blob(digest)]
                        ) { $0.number(0) }
                        guard !live.isEmpty else { return }
                        try db.run(
                            "UPDATE pages SET model=?,vector=? WHERE id=?",
                            [.text(vector.model), .blob(vector.bytes), .int(id)])
                        for (band, bucket) in vector.bands.enumerated() {
                            try db.run(
                                "INSERT INTO buckets(model,band,bucket,page) VALUES(?,?,?,?)",
                                [.text(vector.model), .int(Int64(band)), .int(bucket), .int(id)])
                        }
                        try db.bump()
                    }
                }
                if !unavailable.isEmpty {
                    // Batch only retry dates. A peer may have indexed a page
                    // and invalidated its model again while we awaited another
                    // vector. Re-read those pages one at a time under contention.
                    try db.transaction {
                        if let version, try dataVersion() != version {
                            batchSize = 1
                            return
                        }
                        for item in unavailable {
                            try db.run(
                                "UPDATE pages SET retry=? WHERE id=? AND digest=? AND retry=? AND model IS NULL",
                                [.int(item.next), .int(item.id), .blob(item.digest), .int(item.retry)])
                        }
                    }
                }
                await Task.yield()
            }
        } catch {
            // Pending rows survive crashes or contention and are retried when the store is next used.
        }
    }

    private static func embeddingText(title: String, metadata: [String: String], url: String) -> String {
        let lead = ["og:title", "og:description", "description", "og:site_name", "article:section", "keywords"]
        var parts = [title]
        var seen: Set<String> = [title]
        for key in lead + metadata.keys.sorted() {
            if let value = metadata[key], seen.insert(value).inserted { parts.append(value) }
        }
        parts.append(url)
        return String(parts.joined(separator: "\n").prefix(2400))
    }

    /// Apple's sentence vectors are comparable only within a language and model revision. When the
    /// OS changes the installed model, queue the corresponding old pages for a background rebuild.
    private func refreshModel(_ model: String, using db: HistorySQLite) throws {
        guard !checkedModels.contains(model) else { return }
        let parts = model.split(separator: "/")
        guard parts.count == 4, parts[0] == "apple-sentence" else { return }
        let family = parts.prefix(2).joined(separator: "/") + "/"
        let outdated = try db.rows(
            "SELECT DISTINCT model FROM pages WHERE model GLOB ? AND model<>?",
            [.text(family + "*"), .text(model)]
        ) { $0.string(0) }
        if !outdated.isEmpty {
            try db.transaction {
                for old in outdated {
                    try db.run("DELETE FROM buckets WHERE model=?", [.text(old)])
                    try db.run("UPDATE pages SET vector=NULL,model=NULL,retry=0 WHERE model=?", [.text(old)])
                }
            }
            scheduleIndex()
        }
        checkedModels.insert(model)
    }

    private enum Scope {
        case timeline(String?)
        case visitor(HistorySource)
        case agent(String)
        case desktop
        var predicate: String {
            switch self {
            case .timeline(nil): "1"
            case .timeline(.some): "s.profile=?"
            case .visitor: "s.source=?"
            case .agent: "s.profile=? AND s.source='agent'"
            case .desktop: "s.profile=? AND s.source='human'"
            }
        }
        var bindings: [HistorySQLite.Value] {
            switch self {
            case .timeline(nil): []
            case .timeline(.some(let profile)), .agent(let profile): [.text(profile)]
            case .visitor(let source): [.text(source.rawValue)]
            case .desktop: [.text(HistorySession.desktopProfile)]
            }
        }
    }

    public func search(query: String, profile: String?, limit: Int = 30, offset: Int = 0) async throws -> [HistoryVisit]
    {
        try await ranked(query: query, scope: .timeline(profile), limit: limit, offset: offset)
    }

    /// One read of a local results list can require several pages from SQLite.
    /// Keep the bounded semantic scores with that read, never on the store.
    package final class LocalSearch {
        fileprivate let query: String
        fileprivate let source: HistorySource?
        fileprivate var scores: (store: BrowserHistoryStore, revision: Int64, sql: String)?

        package init(query: String, source: HistorySource?) {
            self.query = query
            self.source = source
        }
    }

    // Restoring an already loaded list can rank a longer prefix in one
    // statement. Only the local history window supplies a LocalSearch.
    // Keep one extra visit to tell the window whether more results exist.
    package static let localResultWindow = 3072

    package func localResults(_ search: LocalSearch, limit: Int, offset: Int) async throws -> [HistoryVisit] {
        try await ranked(query: search.query, scope: search.source.map(Scope.visitor) ?? .timeline(nil),
                         limit: limit, offset: offset, local: search)
    }

    public func agentSearch(query: String, profile: String, limit: Int = 30, offset: Int = 0) async throws
        -> [HistoryVisit]
    {
        guard (try? StoreId.normalizeProfile(profile)) == profile else { throw BrowserHistoryError.invalidSession }
        return try await ranked(query: query, scope: .agent(profile), limit: limit, offset: offset)
    }
    public func desktopSearch(query: String, limit: Int = 30, offset: Int = 0) async throws -> [HistoryVisit] {
        try await ranked(query: query, scope: .desktop, limit: limit, offset: offset)
    }

    /// A page or session text hit scores at least 1500. A vector can add visits below
    /// those hits (at most 1000), so a full first page needs no model call.
    package func textSuggestions(query: String, limit: Int) async throws -> (visits: [HistoryVisit], canExpand: Bool) {
        let visits = try await ranked(query: query, scope: .timeline(nil), limit: limit, offset: 0, useVectors: false)
        guard visits.count < limit else { return (visits, false) }
        return (visits, try hasVectors(in: db()))
    }

    private func hasVectors(in db: HistorySQLite) throws -> Bool {
        try db.rows("SELECT 1 FROM buckets LIMIT 1") { $0.number(0) }.first != nil
    }

    private func ranked(query: String, scope: Scope, limit: Int, offset: Int, useVectors: Bool = true,
                        local: LocalSearch? = nil) async throws -> [HistoryVisit] {
        try Task.checkCancellation()
        let db = try db()
        guard limit > 0 else { return [] }
        let count = min(local == nil ? Self.maxPageSize : Self.localResultWindow + 1, limit)
        let bounds: [HistorySQLite.Value] = [.int(Int64(count)), .int(Int64(max(0, offset)))]
        let words = String(query.prefix(256)).split { !$0.isLetter && !$0.isNumber }.prefix(12)
        guard !words.isEmpty else {
            guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            // One profile can span many sessions. Find its newest visits
            // before opening the page and decoding metadata for each result.
            return try db.searchRows(
                """
                WITH recent AS (
                    SELECT v.id FROM visits v JOIN sessions s ON s.id=v.session
                    WHERE \(scope.predicate) ORDER BY v.at DESC,v.id LIMIT ? OFFSET ?)
                SELECT \(Self.visitColumns) \(Self.visitJoin) JOIN recent r ON r.id=v.id
                ORDER BY v.at DESC,v.id
                """, scope.bindings + bounds
            ) { Self.visit($0) }
        }
        let fts = words.map { "\"\($0)\"*" }.joined(separator: " AND ")
        // Each source has at most one hit per visit. Below the first K hits
        // there are K distinct visits ahead of this one, even after taking
        // their best scores. Apply the scope and identical tie breaks first.
        let end = min(max(0, offset), Int.max - count) + count
        let window = scope.bindings + [HistorySQLite.Value.int(Int64(end))]
        let textWindow = [HistorySQLite.Value.text(fts)] + window
        let sessionJoin = scope.bindings.isEmpty ? "" : "JOIN sessions s ON s.id=v.session"

        func results(_ vectors: String) throws -> [HistoryVisit] {
            return try db.searchRows(
                """
                WITH semantic(page,score) AS (\(vectors)),
                page_hits AS (
                    SELECT v.id AS visit,v.at,2000 - f.rank AS score
                    FROM pages_fts f JOIN visits v ON v.page=f.rowid \(sessionJoin)
                    WHERE pages_fts MATCH ? AND \(scope.predicate)
                    ORDER BY score DESC,v.at DESC,v.id LIMIT ?),
                session_hits AS (
                    SELECT v.id AS visit,v.at,1500 - f.rank AS score
                    FROM sessions_fts f JOIN sessions s ON s.rowid=f.rowid JOIN visits v ON v.session=s.id
                    WHERE sessions_fts MATCH ? AND \(scope.predicate)
                    ORDER BY score DESC,v.at DESC,v.id LIMIT ?),
                related AS (
                    SELECT v.id AS visit,v.at,m.score
                    FROM semantic m JOIN visits v ON v.page=m.page \(sessionJoin)
                    WHERE \(scope.predicate)
                    ORDER BY m.score DESC,v.at DESC,v.id LIMIT ?),
                hits AS (SELECT * FROM page_hits UNION ALL SELECT * FROM session_hits UNION ALL SELECT * FROM related),
                ranked AS (
                    SELECT visit,max(score) AS score FROM hits GROUP BY visit,at
                    ORDER BY score DESC,at DESC,visit LIMIT ? OFFSET ?)
                SELECT \(Self.visitColumns) \(Self.visitJoin) JOIN ranked r ON r.visit=v.id
                ORDER BY r.score DESC,v.at DESC,v.id
                """, textWindow + textWindow + window + bounds
            ) { Self.visit($0) }
        }

        guard useVectors, try hasVectors(in: db) else { return try results(Self.noScores) }
        // A text hit scores at least 1500. A related page scores at most
        // 1000. A full text page, including any lookahead, can return before
        // the model runs. Always check the ranked page in case a peer wrote
        // between the sample and the read.
        if end <= Self.maxPageSize, try textCanFill(end, fts: fts, scope: scope, db: db) {
            let text = try results(Self.noScores)
            if text.count == count { return text }
        }
        // Writes can occur while the model runs. Rank both sources together
        // from one SQLite snapshot, including any new text matches.
        let vectors = try await semanticScores(query: query, scope: scope, db: db, local: local)
        return try results(vectors)
    }

    private func textCanFill(_ end: Int, fts: String, scope: Scope, db: HistorySQLite) throws -> Bool {
        // Sample up to four hits per requested position from each source.
        // Limit before filtering so a sparse profile cannot force two full
        // scans. When the sample falls short, use the complete ranking.
        let sample: [HistorySQLite.Value] = [.text(fts), .int(Int64(end * 4))]
        let join = scope.bindings.isEmpty ? "" : "JOIN sessions s ON s.id=v.session"
        return try db.searchRows(
            """
            WITH page_sample AS (
                SELECT v.id,v.session FROM pages_fts f JOIN visits v ON v.page=f.rowid
                WHERE pages_fts MATCH ? LIMIT ?),
            session_sample AS (
                SELECT v.id,v.session FROM sessions_fts f JOIN sessions s ON s.rowid=f.rowid
                JOIN visits v ON v.session=s.id WHERE sessions_fts MATCH ? LIMIT ?),
            hits AS (SELECT * FROM page_sample UNION SELECT * FROM session_sample)
            SELECT 1 FROM hits v \(join) WHERE \(scope.predicate) LIMIT 1 OFFSET ?
            """, sample + sample + scope.bindings + [.int(Int64(end - 1))]
        ) { _ in true }.first ?? false
    }

    private static let noScores = "SELECT NULL,0 WHERE 0"

    private func semanticScores(query: String, scope: Scope, db: HistorySQLite, local: LocalSearch?) async throws -> String {
        // A peer can replace a page while we await the model. Save the
        // revision from before that await so a later chunk recomputes it.
        let version = try local.map { _ in try revision() }
        if let scores = local?.scores, scores.store === self, scores.revision == version {
            return scores.sql
        }
        // Search remains available when the platform has no sentence model for this language.
        var neighbors: [(Int64, Int64)] = []
        try Task.checkCancellation()
        if let vector = await embedding(String(query.prefix(256))) {
            try Task.checkCancellation()
            try refreshModel(vector.model, using: db)
            let bands = vector.bands
            // Seek on (model, band, bucket) even before SQLite has statistics.
            // A page gets one vote per matching band. Check its visits once,
            // before an out-of-scope page can take a place in the top 384.
            let hits = bands.enumerated().map { band, bucket in
                let values = [bucket] + (0..<8).map { bucket ^ (1 << $0) }
                let buckets = values.map(String.init).joined(separator: ",")
                return "SELECT page FROM buckets WHERE model=? AND band=\(band) AND bucket IN (\(buckets))"
            }.joined(separator: " UNION ALL ")
            let models = Array(repeating: HistorySQLite.Value.text(vector.model), count: bands.count)
            let candidates = try db.searchRows(
                """
                WITH hits AS (\(hits)),
                candidates AS (
                    SELECT b.page,count(*) AS matches FROM hits b GROUP BY b.page
                    HAVING EXISTS(SELECT 1 FROM visits v JOIN sessions s ON s.id=v.session WHERE v.page=b.page AND \(scope.predicate))
                    ORDER BY matches DESC,b.page DESC LIMIT 384),
                recent AS (
                    SELECT p.id FROM pages p WHERE p.model=? AND EXISTS(
                        SELECT 1 FROM visits v JOIN sessions s ON s.id=v.session WHERE v.page=p.id AND \(scope.predicate))
                    ORDER BY p.id DESC LIMIT 96),
                selected AS (SELECT page FROM candidates UNION SELECT id FROM recent)
                SELECT p.id,p.vector FROM selected c JOIN pages p ON p.id=c.page
                """, models + scope.bindings + [.text(vector.model)] + scope.bindings
            ) { ($0.number(0), $0.data(1)) }
            for (page, bytes) in candidates {
                try Task.checkCancellation()
                let score = vector.cosine(bytes)
                if score >= 0.35 { neighbors.append((page, Int64((score * 1000).rounded()))) }
            }
        }
        try Task.checkCancellation()
        // Only integer page IDs from SQLite and integer cosine scores are interpolated here.
        let vectors = neighbors.isEmpty
            ? Self.noScores : "VALUES " + neighbors.map { "(\($0.0),\($0.1))" }.joined(separator: ",")
        if let version { local?.scores = (self, version, vectors) }
        return vectors
    }
}
