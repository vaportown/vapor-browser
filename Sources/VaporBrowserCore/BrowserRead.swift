// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// A read function revision fixes its DOM contract, output shape, and limits.
public struct BrowserRead: Codable, Equatable, Sendable {
    public static let revision = "table.sum@1"
    public struct Page: Codable, Equatable, Sendable {
        public let session: String
        public let path: String
    }
    public struct Columns: Codable, Equatable, Sendable {
        public let id: String
        public let filter: String
        public let amount: String
    }
    public let function: String
    public let profile: String
    public let origin: String
    public let pages: [Page]
    public let columns: Columns
    public let equals: String

    public func validate() throws {
        let names = [columns.id, columns.filter, columns.amount]
        guard function == Self.revision, !profile.isEmpty, (try? StoreId.normalizeProfile(profile)) == profile,
              origin.utf8.count <= 255, (try? LearnedWorkflow.origin(of: URL(string: origin))) == origin,
              (1...8).contains(pages.count), Set(pages.map { $0.session.lowercased() }).count == pages.count,
              Set(pages.map(\.path)).count == pages.count,
              pages.allSatisfy({ $0.session.utf8.count == 36 && UUID(uuidString: $0.session) != nil && Self.validPath($0.path) }),
              Set(names).count == 3, (names + [equals]).allSatisfy(Self.label) else {
            throw WorkflowProblem("Give a supported function, a named profile, an exact origin, distinct tab paths, and three column names.")
        }
    }

    static func label(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy { (32...126).contains($0) }
            && text == text.trimmingCharacters(in: .whitespaces)
    }

    private static func validPath(_ path: String) -> Bool {
        guard path.first == "/", path.utf8.count <= 256, !path.contains("//"),
              path.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || [45, 46, 47, 95, 126].contains($0) }) else { return false }
        return !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    func signature() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try LearnedWorkflow.digest(String(decoding: encoder.encode(self), as: UTF8.self))
    }

    /// One bounded page projection from an isolated WebKit content world.
    public struct Slice: Codable, Sendable {
        public let rows: Int
        public let matches: [Match]
    }
    public struct Match: Codable, Equatable, Sendable {
        public let id: String
        public let amount: Int
    }
    public struct Evidence: Codable, Equatable, Sendable {
        public let function: String
        public let pages: Int
        public let rows: Int
        public let matches: [Match]
        public let total: Int
    }

    public func evidence(_ slices: [Slice]) throws -> Evidence {
        guard slices.count == pages.count,
              slices.allSatisfy({ (0...500).contains($0.rows) && $0.matches.count <= $0.rows }) else {
            throw BrowserReadFailure.contract
        }
        let matches = slices.flatMap(\.matches)
        guard matches.count <= 100, Set(matches.map(\.id)).count == matches.count,
              matches.allSatisfy({ Self.identifier($0.id) && (0...1_000_000_000).contains($0.amount) }) else {
            throw BrowserReadFailure.contract
        }
        return Evidence(function: function, pages: pages.count, rows: slices.reduce(0) { $0 + $1.rows },
                        matches: matches.sorted { $0.id < $1.id }, total: matches.reduce(0) { $0 + $1.amount })
    }

    static func identifier(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }
    }
}

public enum BrowserReadFailure: String, Error, Sendable {
    case scope, contract, interrupted
}

public struct BrowserReadReceipt: Codable, Equatable, Sendable {
    public let key: String
    public let state: String
    public let result: BrowserRead.Evidence?
    public let reason: String?
}

/// The first claimant may read. A recovering host fences an interrupted
/// read in the same database as publication. A delayed reader then gets that receipt.
extension BrowserHistoryStore {
    private static func readReceipt(_ db: HistorySQLite, key: String, signature: String) throws -> BrowserReadReceipt? {
        try db.rows("SELECT signature, state, result, reason FROM browser_reads WHERE key=?", [.text(key)]) { row in
            guard row.string(0) == signature else { throw BrowserHistoryError.conflictingRequest }
            return BrowserReadReceipt(key: key, state: row.string(1),
                result: try row.optional(2).map { try JSONDecoder().decode(BrowserRead.Evidence.self, from: Data($0.utf8)) },
                reason: row.optional(3))
        }.first
    }

    /// Nil grants this caller the read. Recovery never grants a read.
    public func claimRead(key: String, request: BrowserRead, recover: Bool) throws -> BrowserReadReceipt? {
        guard LearnedWorkflow.isDigest(key) else { throw WorkflowProblem("Expected a 64-character lowercase hex receipt key.") }
        try request.validate()
        let signature = try request.signature()
        let db = try db()
        return try db.transaction {
            if let prior = try Self.readReceipt(db, key: key, signature: signature) {
                guard recover && prior.state == "reading" else { return prior }
                try db.run("UPDATE browser_reads SET state='failed', reason='interrupted' WHERE key=?", [.text(key)])
            } else {
                // A different browser installation or an expired receipt cannot prove the read failed.
                if recover { return BrowserReadReceipt(key: key, state: "missing", result: nil, reason: nil) }
                let at = Self.ms(Date())
                // Mission request receipts have a 30-day minimum. New calls fail closed at capacity.
                try db.run("DELETE FROM browser_reads WHERE created < ?", [.int(at - 31 * 86_400_000)])
                guard (try db.rows("SELECT count(*) FROM browser_reads", map: { $0.number(0) }).first ?? 0) < 4096 else {
                    throw WorkflowProblem("Browser read receipt capacity reached.")
                }
                try db.run("INSERT INTO browser_reads(key, signature, state, reason, created) VALUES(?, ?, ?, ?, ?)",
                           [.text(key), .text(signature), .text("reading"), .null, .int(at)])
                return nil
            }
            guard let saved = try Self.readReceipt(db, key: key, signature: signature) else { throw BrowserHistoryError.conflictingRequest }
            return saved
        }
    }

    public func finishRead(key: String, request: BrowserRead,
                           outcome: Result<BrowserRead.Evidence, BrowserReadFailure>) throws -> BrowserReadReceipt {
        let signature = try request.signature()
        let db = try db()
        let result: String?
        let reason: String?
        switch outcome {
        case .success(let evidence):
            result = String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
            reason = nil
        case .failure(let failure):
            result = nil
            reason = failure.rawValue
        }
        return try db.transaction {
            try db.run("UPDATE browser_reads SET state=?, result=?, reason=? WHERE key=? AND signature=? AND state='reading'",
                       [.text(reason == nil ? "ok" : "failed"), .optional(result), .optional(reason), .text(key), .text(signature)])
            guard let saved = try Self.readReceipt(db, key: key, signature: signature) else { throw BrowserHistoryError.conflictingRequest }
            return saved
        }
    }
}
