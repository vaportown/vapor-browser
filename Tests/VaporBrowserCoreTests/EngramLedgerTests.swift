// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
@testable import VaporBrowserCore
import XCTest

final class EngramLedgerTests: XCTestCase {
    private let digest = String(repeating: "a", count: 64)
    private let otherDigest = String(repeating: "b", count: 64)

    private func scope(profile: String = "work", origin: String = "https://example.test", subject: String = "account",
                       capability: String = "items.add", revision: String? = nil) throws -> EngramWriteScope {
        try EngramWriteScope(profile: profile, origin: origin, subject: subject, capability: capability,
                             revision: revision ?? digest)
    }

    private func checkError<T>(_ expected: EngramLedgerError, _ action: @autoclosure () throws -> T,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) {
            XCTAssertEqual($0 as? EngramLedgerError, expected, file: file, line: line)
        }
    }

    func testScopeUsesCanonicalOriginAndImmutableRevision() throws {
        XCTAssertEqual(try scope(origin: "HTTPS://Example.Test:443/").origin, "https://example.test")
        XCTAssertEqual(try scope(origin: "http://example.test:080").origin, "http://example.test")
        XCTAssertEqual(try scope(origin: "https://example.test:444").origin, "https://example.test:444")
        for invalid in ["*", "null", "file:///accounts", "https://user@example.test", "https://example.test/path",
                        "https://example.test:65536", "https://example.test:0", "https://example.test?token=t"] {
            checkError(.invalidScope, try scope(origin: invalid))
        }
        checkError(.invalidScope, try scope(subject: ""))
        checkError(.invalidScope, try scope(revision: "latest"))
        checkError(.invalidScope, try scope(profile: "ephemeral:test"))
        checkError(.invalidScope, try scope(profile: ""))
    }

    func testExactApprovalBindsRequestExpiryIdentityAndRevisionAtDispatch() throws {
        var ledger = EngramLedger()
        let original = try scope()
        let plan = EngramWritePlan(scope: original, requestDigest: digest, expiresAt: 100)
        let altered = EngramWritePlan(id: plan.id, scope: original, requestDigest: otherDigest, expiresAt: 100)
        checkError(.expired, try ledger.prepare(plan, now: 100))
        checkError(.invalidRequestDigest, try ledger.prepare(.init(scope: original, requestDigest: "", expiresAt: 100), now: 0))
        try ledger.prepare(plan, now: 5)
        checkError(.duplicatePlan, try ledger.prepare(altered, now: 5))
        checkError(.wrongPhase, try ledger.beginDispatch(id: plan.id, liveScope: original, requestDigest: digest, now: 5))
        checkError(.planMismatch, try ledger.approve(altered, now: 10))
        checkError(.planMismatch, try ledger.approve(.init(id: plan.id, scope: original, requestDigest: digest,
                                                         expiresAt: 101), now: 10))
        checkError(.expired, try ledger.approve(plan, now: 100))
        try ledger.approve(plan, now: 10)
        for drifted in try [scope(profile: "other"), scope(origin: "https://other.test"), scope(subject: "other"),
                            scope(capability: "items.remove"), scope(revision: otherDigest)] {
            checkError(.planMismatch, try ledger.beginDispatch(id: plan.id, liveScope: drifted, requestDigest: digest, now: 20))
        }
        checkError(.planMismatch, try ledger.beginDispatch(id: plan.id, liveScope: original, requestDigest: otherDigest, now: 20))
        checkError(.expired, try ledger.beginDispatch(id: plan.id, liveScope: original, requestDigest: digest, now: 100))
        XCTAssertEqual(ledger.phase(of: plan.id), .approved)
        try ledger.cancel(id: plan.id)
        checkError(.wrongPhase, try ledger.approve(plan, now: 20))
    }

    func testReadbackFencesAcrossProfilesAndRevisionsEvenAfterRestart() throws {
        var ledger = EngramLedger()
        let first = EngramWritePlan(scope: try scope(), requestDigest: digest, expiresAt: 100)
        let second = EngramWritePlan(scope: try scope(profile: "other", revision: otherDigest), requestDigest: otherDigest, expiresAt: 100)
        for plan in [first, second] {
            try ledger.prepare(plan, now: 0)
            try ledger.approve(plan, now: 1)
        }
        try ledger.beginDispatch(id: first.id, liveScope: first.scope, requestDigest: digest, now: 2)
        checkError(.unresolvedWrite, try ledger.beginDispatch(id: second.id, liveScope: second.scope, requestDigest: otherDigest, now: 3))

        ledger = try EngramLedger(restoring: ledger.checkpoint())
        XCTAssertEqual(ledger.phase(of: first.id), .indeterminate)
        XCTAssertEqual(ledger.phase(of: second.id), .prepared)
        try ledger.approve(second, now: 4)
        try ledger.reconcile(first, liveScope: first.scope, evidence: .unknown)
        checkError(.wrongPhase, try ledger.cancel(id: first.id))
        checkError(.planMismatch, try ledger.reconcile(first, liveScope: second.scope, evidence: .applied))
        checkError(.unresolvedWrite, try ledger.beginDispatch(id: second.id, liveScope: second.scope, requestDigest: otherDigest, now: 5))
        try ledger.reconcile(first, liveScope: first.scope, evidence: .definitivelyAbsent)
        checkError(.duplicatePlan, try ledger.prepare(first, now: 6))
        try ledger.beginDispatch(id: second.id, liveScope: second.scope, requestDigest: otherDigest, now: 7)
        try ledger.reconcile(second, liveScope: second.scope, evidence: .applied)
        ledger = try EngramLedger(restoring: ledger.checkpoint())
        XCTAssertEqual(ledger.phase(of: first.id), .cancelled)
        XCTAssertEqual(ledger.phase(of: second.id), .settled)
        checkError(.wrongPhase, try ledger.beginDispatch(id: second.id, liveScope: second.scope, requestDigest: otherDigest, now: 8))
    }

    func testJournalOrderMatchesCanonicalUUIDText() throws {
        var ledger = EngramLedger()
        let ids = [
            "80000000-0000-0000-0000-000000000000",
            "00000000-0000-0000-0000-000000000001",
            "00000000-0000-0000-0001-000000000000",
            "7FFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF",
            "00000001-0000-0000-0000-000000000000",
        ]
        for id in ids {
            let plan = try EngramWritePlan(id: XCTUnwrap(UUID(uuidString: id)), scope: scope(),
                                           requestDigest: digest, expiresAt: 200)
            try ledger.prepare(plan, now: 100)
        }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: ledger.checkpoint()) as? [String: Any])
        let entries = try XCTUnwrap(root["entries"] as? [[String: Any]])
        let actual = try entries.map { try XCTUnwrap(($0["plan"] as? [String: Any])?["id"] as? String) }
        XCTAssertEqual(actual, ids.sorted())
    }

    func testLedgerReadsFollowTheCurrentTransactionIncludingOtherConnectionsAndRollback() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("history.sqlite")
        let reader = try HistorySQLite(at: file)
        let writer = try HistorySQLite(at: file, existingOnly: true)
        let key = "__engram_ledger_checkpoint__"
        func put(_ data: Data, in db: HistorySQLite) throws {
            try db.run("""
                INSERT OR REPLACE INTO site_capability_receipts(
                    key, signature, capability, profile, origin, state, receipt_json, created
                ) VALUES(?, '__checkpoint__', '__ledger__', 'default', 'internal://engram', 'checkpoint', CAST(? AS TEXT), 1)
                """, [.text(key), .blob(data)])
        }
        func read() throws -> EngramLedger { try BrowserHistoryStore.loadEngramLedger(reader) }

        var live = EngramLedger()
        let plan = EngramWritePlan(scope: try scope(), requestDigest: digest, expiresAt: 200)
        try live.prepare(plan, now: 1)
        try live.approve(plan, now: 2)
        let approved = try live.checkpoint().base64EncodedData()
        try put(approved, in: writer)
        var changed = try read()
        XCTAssertEqual(changed.phase(of: plan.id), .prepared)
        try changed.cancel(id: plan.id)
        XCTAssertEqual(try read().phase(of: plan.id), .prepared)

        var replacement = EngramLedger()
        let other = EngramWritePlan(scope: plan.scope, requestDigest: digest, expiresAt: 200)
        try replacement.prepare(other, now: 1)
        try replacement.approve(other, now: 2)
        let swapped = try replacement.checkpoint().base64EncodedData()
        XCTAssertEqual(swapped.count, approved.count)
        try put(swapped, in: writer)
        XCTAssertNil(try read().phase(of: plan.id))
        XCTAssertEqual(try read().phase(of: other.id), .prepared)

        try live.beginDispatch(id: plan.id, liveScope: plan.scope, requestDigest: digest, now: 3)
        let pending = try live.checkpoint().base64EncodedData()
        try put(pending, in: writer)
        XCTAssertEqual(try read().phase(of: plan.id), .indeterminate)
        XCTAssertTrue(try read().hasUnresolvedWrite(in: plan.scope))

        enum Rollback: Error { case intentional }
        XCTAssertThrowsError(try reader.transaction {
            try put(approved, in: reader)
            XCTAssertEqual(try read().phase(of: plan.id), .prepared)
            throw Rollback.intentional
        }) { XCTAssertTrue($0 is Rollback) }
        XCTAssertEqual(try read().phase(of: plan.id), .indeterminate)

        try put(pending + Data([0, 65, 66, 67]), in: writer)
        XCTAssertThrowsError(try read())
        try put(Data("{}".utf8).base64EncodedData(), in: writer)
        XCTAssertThrowsError(try read())
        try writer.run("DELETE FROM site_capability_receipts WHERE key=?", [.text(key)])
        XCTAssertNil(try read().phase(of: plan.id))
    }

    func testRestorationRejectsConflictingOrMalformedJournal() throws {
        var ledger = EngramLedger()
        let plan = EngramWritePlan(scope: try scope(), requestDigest: digest, expiresAt: 10)
        try ledger.prepare(plan, now: 0)
        try ledger.approve(plan, now: 0)
        try ledger.beginDispatch(id: plan.id, liveScope: plan.scope, requestDigest: digest, now: 0)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: ledger.checkpoint()) as? [String: Any])
        let row = try XCTUnwrap((root["entries"] as? [[String: Any]])?.first)
        var second = row
        var secondPlan = try XCTUnwrap(second["plan"] as? [String: Any])
        secondPlan["id"] = UUID().uuidString
        second["plan"] = secondPlan
        for malformed in [["version": 2, "entries": [row]], ["version": 1, "entries": [row, row]],
                          ["version": 1, "entries": [row, second]]] {
            checkError(.invalidCheckpoint, try EngramLedger(restoring: JSONSerialization.data(withJSONObject: malformed)))
        }
        XCTAssertThrowsError(try EngramLedger(restoring: Data("{}".utf8)))
    }

    /// Check the transition table and every rejected operation against an independent phase
    /// array. Fixed seeds exercise repeated claims, expired plans, uncertain readbacks and restarts.
    func testOneHundredDeterministicWriteHistories() throws {
        let sharedScope = try scope()
        let plans = (1...3).map { index in
            EngramWritePlan(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)")!,
                            scope: sharedScope, requestDigest: digest, expiresAt: 65)
        }
        var dispatchCount = 0
        var fenceRejections = 0
        for seed in 1...100 {
            var rng = UInt64(seed)
            var ledger = EngramLedger()
            var phases = [EngramWritePhase?](repeating: nil, count: plans.count)
            var dispatched: Set<UUID> = []
            for now in UInt64(0)..<80 {
                rng = rng &* 6364136223846793005 &+ 1442695040888963407
                let index = Int((rng >> 32) % UInt64(plans.count))
                let action = (rng >> 48) % 8
                let plan = plans[index]
                let phase = phases[index]
                let inFlight = phase == .dispatched || phase == .indeterminate
                let anyInFlight = phases.contains(.dispatched) || phases.contains(.indeterminate)
                var expected: EngramWritePhase?
                let operation: () throws -> Void
                switch action {
                case 0:
                    expected = phase == nil && now < plan.expiresAt ? .prepared : nil
                    operation = { try ledger.prepare(plan, now: now) }
                case 1:
                    expected = phase == .prepared && now < plan.expiresAt ? .approved : nil
                    operation = { try ledger.approve(plan, now: now) }
                case 2, 3:
                    expected = phase == .approved && !anyInFlight && now < plan.expiresAt ? .dispatched : nil
                    if phase == .approved && anyInFlight && now < plan.expiresAt { fenceRejections += 1 }
                    operation = { try ledger.beginDispatch(id: plan.id, liveScope: plan.scope, requestDigest: plan.requestDigest, now: now) }
                case 4:
                    expected = inFlight ? .indeterminate : nil
                    operation = { try ledger.reconcile(plan, liveScope: plan.scope, evidence: .unknown) }
                case 5:
                    expected = inFlight ? .settled : nil
                    operation = { try ledger.reconcile(plan, liveScope: plan.scope, evidence: .applied) }
                case 6:
                    expected = phase == .approved || phase == .prepared ? .cancelled : nil
                    operation = { try ledger.cancel(id: plan.id) }
                default:
                    // Restart only in a short window of each history to keep this within the core process budget.
                    guard now > 30 && now < 40 && rng & 3 == 0 else { continue }
                    ledger = try EngramLedger(restoring: ledger.checkpoint())
                    phases = phases.map { phase in
                        if phase == .approved { return .prepared }
                        if phase == .dispatched { return .indeterminate }
                        return phase
                    }
                    for (known, phase) in zip(plans, phases) { XCTAssertEqual(ledger.phase(of: known.id), phase) }
                    continue
                }
                do {
                    try operation()
                    XCTAssertNotNil(expected, "Unexpected success at seed \(seed), step \(now)")
                    phases[index] = expected
                    if expected == .dispatched {
                        XCTAssertTrue(dispatched.insert(plan.id).inserted)
                        dispatchCount += 1
                    }
                } catch {
                    XCTAssertNil(expected, "Unexpected rejection at seed \(seed), step \(now): \(error)")
                }
                for (known, phase) in zip(plans, phases) { XCTAssertEqual(ledger.phase(of: known.id), phase) }
            }
        }
        XCTAssertGreaterThan(dispatchCount, 0)
        XCTAssertGreaterThan(fenceRejections, 0)
    }
}
