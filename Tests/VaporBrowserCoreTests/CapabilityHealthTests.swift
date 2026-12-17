// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import SQLite3
import XCTest

@testable import VaporBrowserCore

@MainActor
final class CapabilityHealthTests: XCTestCase {
    private var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private let revision = String(repeating: "a", count: 64)
    private let instagram = "https://www.instagram.com"
    private let threads = "https://www.threads.com"

    private func store(_ dir: URL) -> BrowserHistoryStore {
        BrowserHistoryStore(databaseURL: dir.appendingPathComponent("history.sqlite"), embedding: { _ in nil })
    }

    private func begin(
        _ history: BrowserHistoryStore, profile: String = "work", origin: String = "https://www.instagram.com",
        id: String = "instagram.profile.read@1", version: String? = nil, phase: CapabilityPhase = .read,
        at time: UInt64 = 1_000, policy: CapabilityPacing = .standard
    ) async throws -> CapabilityPermit {
        try await history.beginOperation(
            profile: profile, origin: origin, capability: CapabilityId(validating: id),
            revision: version ?? revision, phase: phase, nowMs: time, policy: policy
        )
    }

    private func finish(
        _ history: BrowserHistoryStore, _ permit: CapabilityPermit, _ outcome: CapabilityOutcome = .success,
        at time: UInt64 = 1_000, degraded: Bool = false, retryAfter: UInt64? = nil
    ) async throws {
        try await history.finishOperation(
            permit, outcome: outcome, degraded: degraded, retryAfterMs: retryAfter, nowMs: time
        )
    }

    private func deferred(
        _ wait: UInt64?, spacingOnly: Bool = false, file: StaticString = #filePath, line: UInt = #line,
        _ attempt: () async throws -> Void
    ) async throws {
        do {
            try await attempt()
            XCTFail("Expected a deferral before the provider call", file: file, line: line)
        } catch let refusal as CapabilityDeferral {
            XCTAssertEqual(refusal.retryAfterMs, wait, file: file, line: line)
            XCTAssertEqual(refusal.spacingOnly, spacingOnly, file: file, line: line)
        }
    }

    // spec[verify view.browser.profile-isolated+2]
    func testOnlyOneCallRunsInAProfileAcrossInstagramAndThreads() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = store(dir), second = store(dir)
        let reading = try await begin(first, profile: " work ")
        for phase in [CapabilityPhase.read, .prepare, .confirm, .reconcile, .recover] {
            try await deferred(nil) {
                _ = try await self.begin(
                    second, origin: self.threads, id: "threads.post.read@1",
                    version: String(repeating: "b", count: 64), phase: phase, at: 9_000_000
                )
            }
        }
        let anotherProfile = try await begin(second, profile: "Work", origin: threads)
        let anotherSite = try await begin(second, origin: "https://social.example.co.uk")
        try await deferred(nil) { _ = try await self.begin(first, origin: "https://app.example.co.uk") }
        try await finish(second, anotherProfile)
        try await finish(second, anotherSite)
        try await finish(first, reading, at: 8_000)
        try await deferred(1_999, spacingOnly: true) {
            _ = try await self.begin(second, origin: self.threads, at: 8_001)
        }
        let recovered = try await begin(second, origin: threads, phase: .recover, at: 8_001)
        try await deferred(nil) { _ = try await self.begin(first, phase: .recover, at: 8_002) }
        try await finish(second, recovered, at: 8_002)
        let permitted = try await begin(second, origin: threads, id: "threads.profile.read@1", at: 10_000)
        try await finish(second, permitted, at: 10_000)
        let health = try await first.operationHealth(profile: "work", nowMs: 10_000)
        XCTAssertEqual(health.count, 3)
        XCTAssertEqual(Set(health.map(\.site)), ["threads.com", "instagram.com", "example.co.uk"])
        XCTAssertTrue(health.allSatisfy { $0.observations == 1 && $0.profile == "work" })
    }

    func testViewerLocksAcrossProfilesPersistWithoutSavingTheHandleOrSubject() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = store(dir), second = store(dir)
        let viewer = ViewerSubjectSnapshot(
            origin: instagram, url: instagram + "/private-profile-url",
            signedOut: false, subject: "only-in-memory-identifier", handle: "@DistinctiveViewer"
        )
        let alias = ViewerSubjectSnapshot(
            origin: threads, url: threads, signedOut: false, subject: nil, handle: "distinctiveviewer"
        )
        let active = try await begin(first)
        try await first.bindViewer(active, viewer: viewer, nowMs: 1_000)
        let differentProfile = try await begin(second, profile: "personal", origin: threads)
        try await deferred(nil) {
            try await second.bindViewer(differentProfile, viewer: alias, nowMs: 1_000)
        }
        try await finish(second, differentProfile, .cancelled)
        try await finish(first, active, .rateLimited, retryAfter: 3_600_000)
        let restarted = store(dir)
        try await deferred(3_598_000) {
            _ = try await self.begin(restarted, profile: "personal", origin: self.threads, at: 3_000)
        }
        let empty = try await restarted.operationHealth(profile: "personal", nowMs: 3_000)
        XCTAssertTrue(empty.isEmpty)
        let unbound = try await begin(restarted, profile: "new", at: 3_000)
        let matchingID = ViewerSubjectSnapshot(
            origin: instagram, url: instagram, signedOut: false, subject: viewer.subject
        )
        try await deferred(3_598_000) {
            try await restarted.bindViewer(unbound, viewer: matchingID, nowMs: 3_000)
        }
        try await finish(restarted, unbound, .cancelled, at: 3_000)
        let row = try await restarted.operationHealth(profile: "work", nowMs: 3_000)
        XCTAssertEqual(row.first?.lastOutcome, .rateLimited)
        XCTAssertEqual(row.first?.retryAfterMs, 3_598_000)
        XCTAssertEqual(row.first?.successRate, 0)
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        where file.lastPathComponent.hasPrefix("history.sqlite") {
            let data = try Data(contentsOf: file)
            for sentinel in ["distinctiveviewer", "DistinctiveViewer", "only-in-memory-identifier", "private-profile-url"] {
                XCTAssertNil(data.range(of: Data(sentinel.utf8)))
            }
        }
    }

    func testSpacingStartsAtCompletionAndErrorsBackOffAcrossOperationAndRevisionChanges() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let approved = try await begin(history, phase: .confirm)
        try await finish(history, approved, at: 60_000)
        try await deferred(5_000, spacingOnly: true) { _ = try await self.begin(history, at: 60_000) }
        var clock: UInt64 = 65_000
        for expected in [30_000, 60_000, 120_000, 240_000, 480_000, 960_000, 1_800_000, 1_800_000] as [UInt64] {
            let call = try await begin(history, at: clock)
            try await finish(history, call, .serviceError, at: clock)
            let freshProcess = store(dir)
            try await deferred(expected) {
                _ = try await self.begin(
                    freshProcess, origin: self.threads, id: "threads.post.read@1",
                    version: String(repeating: "f", count: 64), at: clock
                )
            }
            clock += expected
        }
        let success = try await begin(history, at: clock)
        try await finish(history, success, at: clock)
        clock += 2_000
        let failed = try await begin(history, at: clock)
        try await finish(history, failed, .failed, at: clock - 50_000)
        try await deferred(30_000) { _ = try await self.begin(history, at: clock) }
        let current = try await history.operationHealth(profile: "work", nowMs: clock)
        XCTAssertEqual(current.first(where: { $0.phase == .read })?.consecutiveFailures, 1)
        XCTAssertEqual(current.first(where: { $0.phase == .read })?.lastAtMs, clock)
    }

    func testUnfinishedOperationReleasesItsLockAndReservesOnlyTheMinimumGap() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        var call: CapabilityPermit? = try await begin(history, at: 10_000)
        let recovered = store(dir)
        try await deferred(nil) { _ = try await self.begin(recovered, phase: .recover, at: 500_000) }
        XCTAssertNotNil(call)
        call = nil
        let recovery = try await begin(recovered, phase: .recover, at: 10_100)
        try await finish(recovered, recovery, .cancelled, at: 10_100)
        try await deferred(1_900, spacingOnly: true) { _ = try await self.begin(history, at: 10_100) }
        let results = try await recovered.operationHealth(profile: "work", nowMs: 10_100)
        XCTAssertTrue(results.isEmpty)
        let normal = try await begin(recovered, at: 12_000)
        try await finish(recovered, normal, at: 12_000)
    }

    func testInterruptedStopProtectsLinkedProfilesBeforeAnyReceiptOrSample() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = store(dir), second = store(dir)
        let viewer = ViewerSubjectSnapshot(origin: instagram, url: instagram, signedOut: false, handle: "@linked")
        let personal = try await begin(second, profile: "personal")
        try await second.bindViewer(personal, viewer: viewer, nowMs: 1_000)
        try await finish(second, personal)
        let previous = try await begin(first, at: 3_000)
        try await finish(first, previous, .failed, at: 3_000)

        do {
            let call = try await begin(first, phase: .confirm, at: 33_000)
            try await first.bindViewer(call, viewer: viewer, nowMs: 33_000)
            try await first.reserveStop(call, outcome: .rateLimited, retryAfterMs: nil, nowMs: 34_000)
            let observed = try await second.operationHealth(profile: "work", nowMs: 34_000)
            XCTAssertEqual(observed.map(\.observations), [1])
            XCTAssertEqual(observed.first?.cooldownUntilMs, 154_000)
            let database = try HistorySQLite(at: dir.appendingPathComponent("history.sqlite"), existingOnly: true)
            let failures = try database.rows("SELECT failures FROM site_operation_limits ORDER BY failures") { $0.number(0) }
            XCTAssertEqual(failures, [0, 0, 1])
            try await deferred(nil) { _ = try await self.begin(second, phase: .recover, at: 35_000) }
            withExtendedLifetime(call) {}
            // Interrupt before finalization releases the permit or publishes an outcome.
        }

        let restarted = store(dir)
        for profile in ["work", "personal"] {
            try await deferred(118_000) {
                _ = try await self.begin(restarted, profile: profile, origin: self.threads, at: 36_000)
            }
        }
        let fresh = try await begin(restarted, at: 154_000)
        try await finish(restarted, fresh, .serviceError, at: 154_000)
        try await deferred(60_000) { _ = try await self.begin(second, at: 154_000) }
    }

    func testStopAndFinishUseOneProviderDeadlineAndOneFailure() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = store(dir), second = store(dir)
        let call = try await begin(first)
        try await first.reserveStop(call, outcome: .rateLimited, retryAfterMs: 3_600_000, nowMs: 2_000)
        try await first.reserveStop(call, outcome: .rateLimited, retryAfterMs: 3_600_000, nowMs: 3_000)
        try await finish(first, call, .rateLimited, at: 4_000, retryAfter: 3_600_000)
        let observed = try await second.operationHealth(profile: "work", nowMs: 4_000)
        XCTAssertEqual(observed.first?.observations, 1)
        XCTAssertEqual(observed.first?.cooldownUntilMs, 3_602_000)
        try await deferred(3_598_000) { _ = try await self.begin(second, at: 4_000) }
        let next = try await begin(second, at: 3_602_000)
        try await finish(second, next, .serviceError, at: 3_602_000)
        try await deferred(60_000) { _ = try await self.begin(first, at: 3_602_000) }
    }

    func testShorterCleanupWaitDoesNotReclassifyAReservedStopAsSpacing() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let call = try await begin(history)
        try await history.reserveStop(call, outcome: .serviceError, retryAfterMs: 90_000, nowMs: 4_000)
        try await finish(history, call, .cancelled, at: 500)
        try await deferred(1_000) { _ = try await self.begin(history, at: 93_000) }
        let observed = try await history.operationHealth(profile: "work", nowMs: 93_000)
        XCTAssertEqual(observed.first?.cooldownUntilMs, 94_000)
        XCTAssertEqual(observed.first?.lastAtMs, 4_000)
    }

    func testHealthRollbackRetainsTheStopAndReleasesThePermit() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = store(dir), second = store(dir)
        let call = try await begin(first)
        let database = try HistorySQLite(at: dir.appendingPathComponent("history.sqlite"), existingOnly: true)
        try database.run("""
            CREATE TRIGGER refuse_sample BEFORE INSERT ON site_operation_samples
            BEGIN SELECT RAISE(ABORT, 'simulate a failed sample'); END
            """)
        try await first.reserveStop(call, outcome: .rateLimited, retryAfterMs: nil, nowMs: 2_000)
        do {
            try await finish(first, call, .rateLimited, at: 4_000)
            XCTFail("The failing sample must roll back the outcome")
        } catch BrowserHistoryError.storage(SQLITE_CONSTRAINT) {}
        try await deferred(58_000) { _ = try await self.begin(second, at: 4_000) }
        let observed = try await second.operationHealth(profile: "work", nowMs: 4_000)
        XCTAssertTrue(observed.isEmpty)
        XCTAssertEqual(try database.rows("SELECT failures FROM site_operation_limits") { $0.number(0) }, [0])
        do {
            try await first.reserveStop(call, outcome: .rateLimited, retryAfterMs: .max, nowMs: 4_000)
            XCTFail("A released permit cannot extend its deadline")
        } catch is SiteCapabilityProblem {}
    }

    func testOnlyAttemptsCountTowardTheSuccessRateAndEachRevisionHasItsOwnWindow() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let outcomes: [CapabilityOutcome] = [
            .cancelled, .wrongViewer, .signIn, .unavailable, .success, .drift, .unknown, .rateLimited, .serviceError
        ]
        for (offset, outcome) in outcomes.enumerated() {
            let time = UInt64(1_000 + offset)
            let permit = try await begin(history, at: time, policy: .testing)
            try await finish(history, permit, outcome, at: time, degraded: outcome == .success)
        }
        let next = String(repeating: "c", count: 64)
        let changed = try await begin(history, version: next, at: 2_000, policy: .testing)
        try await finish(history, changed, .signIn, at: 2_000)
        let staged = try await begin(history, version: next, phase: .prepare, at: 2_000, policy: .testing)
        try await finish(history, staged, .prepared, at: 2_000)
        let rows = try await history.operationHealth(profile: "work", nowMs: 2_000)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first(where: { $0.phase == .prepare })?.successRate, 1)
        let first = try XCTUnwrap(rows.first(where: { $0.revision == revision }))
        XCTAssertEqual(first.observations, 9)
        XCTAssertEqual(first.attempts, 5)
        XCTAssertEqual(first.successes, 1)
        XCTAssertEqual(first.successRate, 0.2)
        XCTAssertEqual(first.degraded, 1)
        XCTAssertEqual(first.drift, 1)
        XCTAssertEqual(first.consecutiveFailures, 4)
        let fresh = try XCTUnwrap(rows.first(where: { $0.revision == next && $0.phase == .read }))
        XCTAssertEqual(fresh.observations, 1)
        XCTAssertNil(fresh.successRate)
        XCTAssertEqual(try JSONDecoder().decode([CapabilityHealth].self, from: JSONEncoder().encode(rows)), rows)
    }

    func testWindowDropsOldSamplesByInsertionOrderAndAge() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let database = try HistorySQLite(at: dir.appendingPathComponent("history.sqlite"))
        try database.run("""
            WITH RECURSIVE entries(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM entries WHERE n<100)
            INSERT INTO site_operation_samples(profile,site,capability,revision,phase,outcome,degraded,observed)
                SELECT 'work','instagram.com','instagram.profile.read@1',?,'read',
                       CASE WHEN n=1 THEN 'failed' ELSE 'success' END,0,1000 FROM entries
            """, [.text(revision)])
        let permit = try await begin(history)
        try await finish(history, permit)
        let rows = try await history.operationHealth(profile: "work", nowMs: 1_000)
        XCTAssertEqual(rows.first?.observations, 100)
        XCTAssertEqual(rows.first?.successRate, 1)
        XCTAssertEqual(rows.first?.retryAfterMs, 2_000)
        XCTAssertNil(rows.first?.cooldownUntilMs)
        let expired = try await history.operationHealth(profile: "work", nowMs: 32 * 86_400_000)
        XCTAssertTrue(expired.isEmpty)
    }

    func testMalformedInputsAndStalePermitsCannotAdvanceOrRecordAnotherCall() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        for (profile, origin, version) in [
            ("../work", instagram, revision), ("work", "https://example.org/path", revision),
            ("work", "file:///bad", revision), ("work", instagram, "bad")
        ] {
            do {
                _ = try await begin(history, profile: profile, origin: origin, version: version)
                XCTFail("Accepted an invalid scope")
            } catch is CapabilityDeferral {
                XCTFail("Malformed input must fail before checking timing")
            } catch {}
        }
        let call = try await begin(history)
        do {
            try await finish(store(dir), call)
            XCTFail("A different actor finished the operation")
        } catch is SiteCapabilityProblem {}
        try await deferred(nil) { _ = try await self.begin(history, phase: .recover) }
        try await finish(history, call, .rateLimited, retryAfter: .max)
        do {
            try await finish(history, call)
            XCTFail("A second completion removed a provider deadline")
        } catch is SiteCapabilityProblem {}
        let rows = try await history.operationHealth(profile: "work", nowMs: 1_000)
        XCTAssertEqual(rows.first?.observations, 1)
        XCTAssertEqual(rows.first?.nextAllowedAtMs, UInt64(Int64.max))
    }

    func testAChangedViewerKeepsTheLockWithoutChargingTheOldAccount() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let old = ViewerSubjectSnapshot(origin: instagram, url: instagram, signedOut: false, handle: "@old")
        let next = ViewerSubjectSnapshot(origin: instagram, url: instagram, signedOut: false, handle: "@new")
        let start = try await begin(history)
        try await history.bindViewer(start, viewer: old, nowMs: 1_000)
        try await finish(history, start)
        let changed = try await begin(history, at: 3_000)
        try await history.bindViewer(changed, viewer: next, nowMs: 3_000)
        let other = try await begin(history, profile: "other", at: 3_000)
        try await deferred(nil) { try await history.bindViewer(other, viewer: old, nowMs: 3_000) }
        try await finish(history, other, .cancelled, at: 3_000)
        try await finish(history, changed, .rateLimited, at: 3_000)
        let restarted = store(dir)
        let fresh = try await begin(restarted, profile: "other", at: 5_000)
        try await finish(restarted, fresh, at: 5_000)
        try await deferred(58_000) { _ = try await self.begin(history, at: 5_000) }
    }

    func testAProviderDeadlineSurvivesSampleExpiryAndRestart() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let viewer = ViewerSubjectSnapshot(origin: instagram, url: instagram, signedOut: false, handle: "@viewer")
        let linked = try await begin(history, profile: "linked")
        try await history.bindViewer(linked, viewer: viewer, nowMs: 1_000)
        try await finish(history, linked)
        let active = try await begin(history, at: 3_000)
        try await history.bindViewer(active, viewer: viewer, nowMs: 3_000)
        let day: UInt64 = 86_400_000
        try await finish(history, active, .rateLimited, at: 3_000, retryAfter: 45 * day)
        let later = 3_000 + 33 * day
        let unrelated = try await begin(history, origin: "https://example.org", at: later)
        try await finish(history, unrelated, at: later)
        let restarted = store(dir)
        try await deferred(12 * day) { _ = try await self.begin(restarted, profile: "linked", at: later) }
        let rows = try await restarted.operationHealth(profile: "work", nowMs: later)
        XCTAssertEqual(rows.map(\.site), ["example.org"])
    }

    func testReportCoversOnlyTheMostRecentGroups() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let database = try HistorySQLite(at: dir.appendingPathComponent("history.sqlite"))
        try database.transaction {
            for index in 0...128 {
                try database.run("""
                    INSERT INTO site_operation_samples(profile,site,capability,revision,phase,outcome,degraded,observed)
                        VALUES('work','example.org',?,?,'read','success',0,1000)
                    """, [.text("example.post\(index).read@1"), .text(revision)])
            }
        }
        let rows = try await history.operationHealth(profile: "work", nowMs: 1_000)
        XCTAssertEqual(rows.count, 128)
        XCTAssertEqual(rows.first?.capability.rawValue, "example.post128.read@1")
        XCTAssertEqual(rows.last?.capability.rawValue, "example.post1.read@1")
        XCTAssertLessThan(try JSONEncoder().encode(rows).count, ToolOutputCap.defaultMaxBytes)
    }

    func testRefusesASymlinkInPlaceOfAnAccountLock() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let first = try await begin(history)
        try await finish(history, first)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let lock = try XCTUnwrap(files.first(where: { $0.lastPathComponent.hasPrefix(".op-") }))
        let target = dir.appendingPathComponent("unrelated")
        try FileManager.default.moveItem(at: lock, to: target)
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: target)
        do {
            _ = try await begin(history, at: 3_000)
            XCTFail("Followed a lock symlink")
        } catch let failure as CocoaError {
            XCTAssertEqual(failure.code, .fileLocking)
        }
    }

    func testProviderHintsAndSignInApplyBeyondNormalSpacing() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let scenarios: [(CapabilityOutcome, UInt64?, UInt64)] = [
            (.rateLimited, 100, 60_000), (.serviceError, 400_000, 400_000), (.drift, nil, 60_000),
            (.signIn, nil, 60_000), (.unknown, nil, 60_000),
        ]
        for (index, scenario) in scenarios.enumerated() {
            let profile = "group\(index)"
            let call = try await begin(history, profile: profile)
            try await finish(history, call, scenario.0, retryAfter: scenario.1)
            try await deferred(scenario.2) { _ = try await self.begin(history, profile: profile) }
            let rows = try await history.operationHealth(profile: profile, nowMs: 1_000)
            XCTAssertEqual(rows.first?.cooldownUntilMs, 1_000 + scenario.2)
            let later = try await history.operationHealth(profile: profile, nowMs: 1_000 + scenario.2)
            XCTAssertNil(later.first?.cooldownUntilMs)
        }
    }

    func testAnInvalidViewerCannotCreateAnAccountAssociation() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let permit = try await begin(history)
        for (origin, subject) in [("https://unrelated.example", "fake"), (instagram, "bad\u{0}viewer")] {
            let viewer = ViewerSubjectSnapshot(origin: origin, url: origin, signedOut: false, subject: subject)
            do {
                try await history.bindViewer(permit, viewer: viewer, nowMs: 1_000)
                XCTFail("Accepted a malformed viewer")
            } catch is SiteCapabilityProblem {}
        }
        try await finish(history, permit, .cancelled)
        let database = try HistorySQLite(at: dir.appendingPathComponent("history.sqlite"), existingOnly: true)
        let aliases = try database.rows("SELECT COUNT(*) FROM site_operation_aliases") { $0.number(0) }
        XCTAssertEqual(aliases, [0])
    }

    func testPartialViewerObservationsRetainVerifiedLinksAcrossSitesAndRestarts() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = store(dir)
        let instagramViewer = ViewerSubjectSnapshot(
            origin: instagram, url: instagram, signedOut: false, subject: "subject-one", handle: "@linked"
        )
        let threadsViewer = ViewerSubjectSnapshot(
            origin: threads, url: threads, signedOut: false, subject: "subject-two", handle: "linked"
        )
        let partial = ViewerSubjectSnapshot(
            origin: instagram, url: instagram, signedOut: false, handle: "linked"
        )
        for (viewer, time) in [(instagramViewer, UInt64(1_000)), (threadsViewer, 3_000)] {
            let call = try await begin(first, origin: viewer.origin, at: time)
            try await first.bindViewer(call, viewer: viewer, nowMs: time)
            try await finish(first, call, at: time)
        }
        let work = store(dir)
        let active = try await begin(work, at: 5_000)
        try await work.bindViewer(active, viewer: partial, nowMs: 5_000)
        for (profile, viewer) in [("one", instagramViewer), ("two", threadsViewer)] {
            let sameSubject = ViewerSubjectSnapshot(
                origin: viewer.origin, url: viewer.origin, signedOut: false, subject: viewer.subject
            )
            let competing = try await begin(first, profile: profile, origin: viewer.origin, at: 5_000)
            try await deferred(nil) { try await first.bindViewer(competing, viewer: sameSubject, nowMs: 5_000) }
            try await finish(first, competing, .cancelled, at: 5_000)
            try await deferred(nil) { _ = try await self.begin(first, profile: profile, at: 10_000) }
        }
        try await finish(work, active, .rateLimited, at: 5_000)
        let restarted = store(dir)
        for profile in ["one", "two"] {
            try await deferred(58_000) { _ = try await self.begin(restarted, profile: profile, at: 7_000) }
        }
    }

    func testBindingTheSameAccountTwiceDoesNotWaitOnItselfOrShortenACooldown() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let active = try await begin(history)
        let viewer = ViewerSubjectSnapshot(origin: instagram, url: instagram, signedOut: false, subject: "viewer")
        try await history.bindViewer(active, viewer: viewer, nowMs: 70_000)
        try await history.bindViewer(active, viewer: viewer, nowMs: 70_001)
        try await finish(history, active, .rateLimited, at: 10_000)
        try await deferred(60_000) { _ = try await self.begin(history, at: 70_001) }
        let rows = try await history.operationHealth(profile: "work", nowMs: 70_001)
        XCTAssertEqual(rows.first?.lastAtMs, 70_001)
    }

    func testAliasesLearnedWhileBusyRetainLongDeadlinesThroughSamplePruning() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = store(dir)
        let active = try await begin(history)
        let subject = ViewerSubjectSnapshot(
            origin: instagram, url: instagram, signedOut: false, subject: "id"
        )
        try await history.bindViewer(active, viewer: subject, nowMs: 1_000)
        for (profile, id) in [("both", "id"), ("handle", nil)] {
            let viewer = ViewerSubjectSnapshot(
                origin: instagram, url: instagram, signedOut: false, subject: id, handle: "same-person"
            )
            let competing = try await begin(history, profile: profile)
            try await deferred(nil) { try await history.bindViewer(competing, viewer: viewer, nowMs: 1_000) }
            try await finish(history, competing, .cancelled)
        }
        let day: UInt64 = 86_400_000
        try await finish(history, active, .rateLimited, retryAfter: 45 * day)
        try await deferred(44 * day) { _ = try await self.begin(history, profile: "handle", at: 1_000 + day) }
        let later = 1_000 + 33 * day
        let unrelated = try await begin(history, origin: "https://example.org", at: later)
        try await finish(history, unrelated, at: later)
        let restarted = store(dir)
        try await deferred(12 * day) { _ = try await self.begin(restarted, profile: "handle", at: later) }
        let expired = 1_000 + 46 * day
        let cleanup = try await begin(history, origin: "https://example.org", at: expired)
        try await finish(history, cleanup, at: expired)
        let database = try HistorySQLite(at: dir.appendingPathComponent("history.sqlite"), existingOnly: true)
        let remaining = try database.rows("SELECT COUNT(*) FROM site_operation_aliases") { $0.number(0) }
        XCTAssertEqual(remaining, [0])
    }

    func testVersionOneHistoryKeepsReceiptsWhenHealthTablesAreInstalled() throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("history.sqlite")
        do {
            var legacy: OpaquePointer?
            defer { sqlite3_close_v2(legacy) }
            let result = sqlite3_open(file.path, &legacy)
            guard result == SQLITE_OK else { throw BrowserHistoryError.storage(result) }
            let schema = """
                PRAGMA user_version=1;
                CREATE TABLE site_capability_receipts(
                    key TEXT PRIMARY KEY, signature TEXT NOT NULL, capability TEXT NOT NULL,
                    profile TEXT NOT NULL, origin TEXT NOT NULL, state TEXT NOT NULL,
                    receipt_json TEXT NOT NULL, created INTEGER NOT NULL
                );
                INSERT INTO site_capability_receipts VALUES(
                    'key','signature','instagram.profile.read@1','work','https://www.instagram.com','running','{}',300
                );
                """
            XCTAssertEqual(sqlite3_exec(legacy, schema, nil, nil, nil), SQLITE_OK)
        }
        let reader = try HistorySQLite(at: file, existingOnly: true)
        let count = "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name LIKE 'site_operation_%'"
        XCTAssertEqual(try reader.rows(count) { $0.number(0) }, [0])
        let upgraded = try HistorySQLite(at: file)
        XCTAssertEqual(try upgraded.rows(count) { $0.number(0) }, [3])
        XCTAssertEqual(try upgraded.rows("PRAGMA user_version") { $0.number(0) }, [1])
        let query = "SELECT state FROM site_capability_receipts WHERE key='key'"
        XCTAssertEqual(try reader.rows(query) { $0.string(0) }, ["running"])
    }
}
