// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Darwin
import Foundation
import SQLite3

/// Owned by BrowserHistoryStore's actor. Each process has its own connection.
final class HistorySQLite {
    enum Value {
        case blob(Data)
        case int(Int64)
        case null
        case text(String)
        static func optional(_ value: String?) -> Self { value.map(Self.text) ?? .null }
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func string(_ i: Int32) -> String { optional(i) ?? "" }
        func optional(_ i: Int32) -> String? {
            guard let pointer = sqlite3_column_text(statement, i) else { return nil }
            return String(cString: pointer)
        }
        func number(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func data(_ i: Int32) -> Data {
            guard let pointer = sqlite3_column_blob(statement, i) else { return Data() }
            return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, i)))
        }
    }

    // A connection only reuses a ledger restored from the very same bytes.
    var writeLedger = WriteLedgerReader()

    private let connection: OpaquePointer
    init(at url: URL, existingOnly: Bool = false) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        if !existingOnly {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Apple's SQLite checks every component for NOFOLLOW, including /var -> /private/var.
        // Resolve the existing directory only. Retain NOFOLLOW for the database itself.
        guard let resolvedDirectory = realpath(directory.path, nil) else {
            throw BrowserHistoryError.storage(SQLITE_CANTOPEN)
        }
        defer { free(resolvedDirectory) }
        let file = URL(fileURLWithPath: String(cString: resolvedDirectory), isDirectory: true)
            .appendingPathComponent(url.lastPathComponent)
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | (existingOnly ? 0 : SQLITE_OPEN_CREATE)
        let code = sqlite3_open_v2(file.path, &db, flags, nil)
        guard code == SQLITE_OK, let db else {
            sqlite3_close_v2(db)
            throw BrowserHistoryError.storage(code)
        }
        connection = db
        // A client adding context after navigation never initializes or upgrades the daemon's database.
        if existingOnly {
            sqlite3_busy_timeout(db, 100)
            try exec("PRAGMA foreign_keys=ON")
            guard try rows("PRAGMA user_version", map: { $0.number(0) }).first == 1 else {
                throw BrowserHistoryError.unsupportedSchema
            }
            return
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        sqlite3_busy_timeout(db, 3000)
        try exec("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY")
        try transaction {
            let version = try rows("PRAGMA user_version") { $0.number(0) }.first
            guard version == 0 || version == 1 else { throw BrowserHistoryError.unsupportedSchema }
            if version == 0 { try exec(Self.schema) }
            try exec("""
                CREATE TABLE IF NOT EXISTS history_session_context(
                    session TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
                    wrapper TEXT NOT NULL, project TEXT, title TEXT
                );
                CREATE TABLE IF NOT EXISTS history_icons(
                    scope BLOB PRIMARY KEY, pixels BLOB NOT NULL CHECK(length(pixels)=4096),
                    saved INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS history_icons_age ON history_icons(saved);
                CREATE TABLE IF NOT EXISTS browser_reads(key TEXT PRIMARY KEY, signature TEXT NOT NULL,
                    state TEXT NOT NULL, result TEXT, reason TEXT, created INTEGER NOT NULL);
                CREATE INDEX IF NOT EXISTS browser_reads_age ON browser_reads(created);
                CREATE TABLE IF NOT EXISTS site_capability_receipts(
                    key TEXT PRIMARY KEY,
                    signature TEXT NOT NULL,
                    capability TEXT NOT NULL,
                    profile TEXT NOT NULL,
                    origin TEXT NOT NULL,
                    state TEXT NOT NULL,
                    receipt_json TEXT NOT NULL,
                    created INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS site_capability_receipts_age ON site_capability_receipts(created);
                CREATE TABLE IF NOT EXISTS site_capability_writes(
                    plan_id TEXT PRIMARY KEY,
                    receipt_key TEXT NOT NULL UNIQUE,
                    capability TEXT NOT NULL,
                    revision_digest TEXT NOT NULL,
                    profile TEXT NOT NULL,
                    origin TEXT NOT NULL,
                    subject TEXT NOT NULL,
                    phase TEXT NOT NULL,
                    params_json TEXT NOT NULL,
                    attachments_json TEXT NOT NULL DEFAULT '[]',
                    preflight_json TEXT NOT NULL DEFAULT '',
                    summary TEXT NOT NULL,
                    created INTEGER NOT NULL,
                    updated INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS site_capability_writes_fence
                    ON site_capability_writes(origin, subject, capability, phase);
                """)
            try exec(Self.capabilityHealthSchema)
            let writeColumns = try rows("PRAGMA table_info(site_capability_writes)") { $0.string(1) }
            if !writeColumns.contains("attachments_json") {
                try exec("ALTER TABLE site_capability_writes ADD COLUMN attachments_json TEXT NOT NULL DEFAULT '[]';")
            }
            if !writeColumns.contains("preflight_json") {
                try exec("ALTER TABLE site_capability_writes ADD COLUMN preflight_json TEXT NOT NULL DEFAULT '';")
            }
        }
    }

    deinit { sqlite3_close_v2(connection) }

    private func exec(_ sql: String) throws {
        let code = sqlite3_exec(connection, sql, nil, nil, nil)
        if code != SQLITE_OK { throw BrowserHistoryError.storage(code) }
    }
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
    /// A new keystroke can cancel the old search while SQLite is still
    /// ranking its first row. Only install the handler for this synchronous
    /// read on the history actor's connection. Writes must finish normally.
    func searchRows<T>(_ sql: String, _ values: [Value] = [], map: (Row) throws -> T) throws -> [T] {
        try Task.checkCancellation()
        sqlite3_progress_handler(connection, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(connection, 0, nil, nil) }
        do {
            let result = try rows(sql, values, map: map)
            try Task.checkCancellation()
            return result
        } catch BrowserHistoryError.storage(SQLITE_INTERRUPT) where Task.isCancelled {
            throw CancellationError()
        }
    }

    func rows<T>(_ sql: String, _ values: [Value] = [], map: (Row) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(connection, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw BrowserHistoryError.storage(code) }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            let code: Int32
            switch value {
            case .text(let s): code = sqlite3_bind_text(statement, i, s, -1, transient)
            case .int(let n): code = sqlite3_bind_int64(statement, i, n)
            case .blob(let data):
                code = data.withUnsafeBytes {
                    sqlite3_bind_blob(statement, i, $0.baseAddress, Int32($0.count), transient)
                }
            case .null: code = sqlite3_bind_null(statement, i)
            }
            if code != SQLITE_OK { throw BrowserHistoryError.storage(code) }
        }
        var result: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(try map(Row(statement: statement)))
            case SQLITE_DONE: return result
            case let error: throw BrowserHistoryError.storage(error)
            }
        }
    }
    func run(_ sql: String, _ values: [Value] = []) throws {
        _ = try rows(sql, values) { _ in () }
    }
    func bump() throws { try run("UPDATE changes SET revision=revision+1") }

    private static let schema = """
        CREATE TABLE changes(revision INTEGER NOT NULL);
        INSERT INTO changes VALUES(0);
        CREATE TABLE sessions(id TEXT PRIMARY KEY, profile TEXT NOT NULL, source TEXT NOT NULL, tab TEXT,
            agent TEXT, reason TEXT, started INTEGER NOT NULL, updated INTEGER NOT NULL);
        CREATE INDEX session_recent ON sessions(updated DESC,id);
        CREATE INDEX session_scope ON sessions(profile,source,updated DESC,id);
        CREATE TABLE pages(id INTEGER PRIMARY KEY, digest BLOB NOT NULL UNIQUE, url TEXT NOT NULL, title TEXT NOT NULL,
            meta BLOB NOT NULL, model TEXT, vector BLOB, retry INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX page_model ON pages(model) WHERE model IS NOT NULL;
        CREATE INDEX embedding_queue ON pages(retry,id) WHERE model IS NULL;
        CREATE TABLE buckets(model TEXT NOT NULL, band INTEGER NOT NULL, bucket INTEGER NOT NULL,
            page INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
            PRIMARY KEY(model,band,bucket,page)) WITHOUT ROWID;
        CREATE INDEX buckets_page ON buckets(page);
        CREATE TABLE visits(id TEXT PRIMARY KEY, session TEXT NOT NULL REFERENCES sessions(id),
            page INTEGER NOT NULL REFERENCES pages(id), at INTEGER NOT NULL);
        CREATE INDEX visit_recent ON visits(at DESC,id);
        CREATE INDEX visit_session ON visits(session,at DESC,id);
        CREATE INDEX visit_page ON visits(page,session);
        CREATE VIEW page_text AS SELECT id,title,url,
            (SELECT group_concat(value,char(10)) FROM json_each(CAST(meta AS TEXT))) AS terms FROM pages;
        CREATE VIRTUAL TABLE pages_fts USING fts5(title,url,terms,content='page_text',content_rowid='id',tokenize='unicode61 remove_diacritics 2');
        CREATE TRIGGER page_index AFTER INSERT ON pages BEGIN
            INSERT INTO pages_fts(rowid,title,url,terms) SELECT id,title,url,terms FROM page_text WHERE id=new.id;
        END;
        CREATE TRIGGER page_unindex AFTER DELETE ON pages BEGIN
            INSERT INTO pages_fts(pages_fts,rowid,title,url,terms) VALUES('delete',old.id,old.title,old.url,
                (SELECT group_concat(value,char(10)) FROM json_each(CAST(old.meta AS TEXT))));
        END;
        CREATE VIRTUAL TABLE sessions_fts USING fts5(agent,reason,content='sessions',content_rowid='rowid');
        CREATE TRIGGER session_index AFTER INSERT ON sessions BEGIN
            INSERT INTO sessions_fts(rowid,agent,reason) VALUES(new.rowid,new.agent,new.reason);
        END;
        CREATE TABLE handoffs(id TEXT PRIMARY KEY,session TEXT NOT NULL REFERENCES sessions(id),owner TEXT NOT NULL,
            msg TEXT NOT NULL,original BLOB NOT NULL,state TEXT NOT NULL,requested INTEGER NOT NULL,finished INTEGER);
        CREATE UNIQUE INDEX pending_session ON handoffs(session) WHERE state='needsYou';
        CREATE INDEX pending_owner ON handoffs(owner) WHERE state='needsYou';
        PRAGMA user_version=1;
        """
}
