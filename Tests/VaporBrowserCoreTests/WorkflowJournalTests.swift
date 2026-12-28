// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
@testable import VaporBrowserCore
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class WorkflowJournalTests: XCTestCase {
    private let signature = LearnedWorkflow.digest("manifest revision + compiled ordered actions + supplied values")

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func writeScope() throws -> EngramWriteScope {
        try EngramWriteScope(profile: "work", origin: "https://example.test",
                             subject: LearnedWorkflow.digest("https://example.test/trip"),
                             capability: "trip", revision: LearnedWorkflow.digest("revision"))
    }

    private func dispatch(_ journal: WorkflowJournal, at index: Int, step: Int) throws -> WorkflowJournal.Intent {
        let scope = try writeScope()
        let plan = EngramWritePlan(scope: scope, requestDigest: LearnedWorkflow.digest("exact-\(step)"), expiresAt: 100)
        var ledger = EngramLedger()
        try ledger.prepare(plan, now: 10)
        try ledger.approve(plan, now: 20)
        try ledger.beginDispatch(id: plan.id, liveScope: scope, requestDigest: plan.requestDigest, now: 30)
        return try journal.record(plan, step: step, actionIndex: index, ledger: ledger)
    }

    func testRestartSkipsSettledPrefixAndLostCompletionRequiresExplicitFreshRun() throws {
        try withDirectory { dir in
            let id: UUID
            do {
                let journal = try WorkflowJournal(directory: dir)
                id = try journal.begin(signature: signature, actionCount: 2).id
                let intent = try dispatch(journal, at: 0, step: 2)
                try journal.resolve(intent, scope: intent.plan.scope, evidence: .applied)
            }
            do {
                let journal = try WorkflowJournal(directory: dir)
                XCTAssertThrowsError(try journal.begin(signature: LearnedWorkflow.digest("different input"), actionCount: 2))
                let resumed = try journal.begin(signature: signature, actionCount: 2)
                XCTAssertEqual(resumed.id, id)
                XCTAssertEqual(resumed.nextAction, 1)
                XCTAssertThrowsError(try dispatch(journal, at: 0, step: 2))
                _ = try dispatch(journal, at: 1, step: 4)
            }
            do {
                let journal = try WorkflowJournal(directory: dir)
                let pending = try XCTUnwrap(journal.pending())
                XCTAssertEqual(pending.step, 4)
                XCTAssertThrowsError(try journal.abandon(runID: id))
                XCTAssertThrowsError(try dispatch(journal, at: 1, step: 4))
                XCTAssertThrowsError(try journal.resolve(pending, scope: pending.plan.scope, evidence: .unknown))
                try journal.resolve(pending, scope: pending.plan.scope, evidence: .applied)
                XCTAssertThrowsError(try journal.resolve(pending, scope: pending.plan.scope, evidence: .applied))
            }
            let journal = try WorkflowJournal(directory: dir)
            let terminal = try XCTUnwrap(journal.progress())
            XCTAssertEqual(terminal.status, .completed)
            XCTAssertEqual(terminal.nextAction, 2)
            XCTAssertThrowsError(try journal.begin(signature: signature, actionCount: 2))
            XCTAssertThrowsError(try journal.begin(signature: signature, actionCount: 2, replacing: UUID()))
            let fresh = try journal.begin(signature: signature, actionCount: 2, replacing: id)
            XCTAssertNotEqual(fresh.id, id)
            XCTAssertEqual(fresh.nextAction, 0)
        }
    }

    func testSettledActionsBelongOnlyToTheOriginalDocument() throws {
        let url = try XCTUnwrap(URL(string: "https://example.test/trip"))
        let scope = try writeScope()
        let inputs = JSONValue.object(["input1": .string("Tacoma"), "input2": .string("Everett")])
        let actions = [WorkflowAction(step: 0, value: "Tacoma"), WorkflowAction(step: 1, value: "Everett")]
        func signature(_ page: SessionBrowserDocument) throws -> String {
            try WorkflowJournal.signature(documentID: page.id, scope: scope, inputs: inputs, actions: actions)
        }
        var original = SessionBrowserDocument()
        original.observe(url)
        var other = SessionBrowserDocument()
        other.observe(url)
        var reloaded = original
        reloaded.leave()
        reloaded.observe(url)

        // Earlier releases signed these three fields without identifying the tab document.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let old = try encoder.encode(JSONValue.object([
            "scope": try .fromEncodable(scope), "inputs": inputs, "actions": try .fromEncodable(actions),
        ]))
        XCTAssertNotEqual(try signature(original), LearnedWorkflow.digest(String(decoding: old, as: UTF8.self)))

        try withDirectory { dir in
            let id: UUID
            do {
                let journal = try WorkflowJournal(directory: dir)
                id = try journal.begin(signature: signature(original), actionCount: 2).id
                let first = try dispatch(journal, at: 0, step: 0)
                try journal.resolve(first, scope: first.plan.scope, evidence: .applied)
            }
            let journal = try WorkflowJournal(directory: dir)
            for replacement in [other, reloaded] {
                XCTAssertThrowsError(try journal.begin(signature: signature(replacement), actionCount: 2))
                XCTAssertEqual(try journal.progress()?.id, id)
                XCTAssertEqual(try journal.progress()?.status, .running)
                XCTAssertEqual(try journal.progress()?.nextAction, 1)
                XCTAssertNil(try journal.pending())
            }
            XCTAssertEqual(try journal.begin(signature: signature(original), actionCount: 2).nextAction, 1)
            try journal.abandon(runID: id)
            let fresh = try journal.begin(signature: signature(other), actionCount: 2, replacing: id)
            XCTAssertEqual(fresh.nextAction, 0)
        }
    }

    func testDefinitiveAbsenceAndExplicitAbandonPreserveCompletedPrefix() throws {
        try withDirectory { dir in
            let journal = try WorkflowJournal(directory: dir)
            let run = try journal.begin(signature: signature, actionCount: 2)
            let intent = try dispatch(journal, at: 0, step: 3)
            try journal.resolve(intent, scope: intent.plan.scope, evidence: .definitivelyAbsent)
            XCTAssertEqual(try journal.progress()?.nextAction, 0)
            let newAttempt = try dispatch(journal, at: 0, step: 3)
            XCTAssertNotEqual(newAttempt.plan.id, intent.plan.id)
            try journal.resolve(newAttempt, scope: newAttempt.plan.scope, evidence: .applied)
            XCTAssertThrowsError(try journal.abandon(runID: UUID()))
            try journal.abandon(runID: run.id)
            XCTAssertEqual(try journal.progress()?.status, .abandoned)
            XCTAssertEqual(try journal.progress()?.nextAction, 1)
            XCTAssertThrowsError(try journal.begin(signature: signature, actionCount: 2))
        }
    }

    func testJournalRejectsUnsafeFilesAndCorruptPendingStepAndPlan() throws {
        try withDirectory { dir in
            let journal = try WorkflowJournal(directory: dir)
            let file = dir.appendingPathComponent("pending.json")
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: dir.appendingPathComponent("missing"))
            XCTAssertThrowsError(try journal.progress())
            try FileManager.default.removeItem(at: file)
            XCTAssertEqual(mkfifo(file.path, 0o600), 0)
            XCTAssertThrowsError(try journal.progress())
            try FileManager.default.removeItem(at: file)
            _ = try journal.begin(signature: signature, actionCount: 2)
            _ = try dispatch(journal, at: 0, step: 1)
            let disk = try Data(contentsOf: file)
            let original = try XCTUnwrap(JSONSerialization.jsonObject(with: disk) as? [String: Any])
            let intent = try XCTUnwrap(original["pending"] as? [String: Any])
            for key in ["step", "plan"] {
                var corrupt = intent
                if key == "step" { corrupt[key] = Int.max }
                else {
                    var plan = try XCTUnwrap(corrupt[key] as? [String: Any]); plan["requestDigest"] = LearnedWorkflow.digest("other")
                    corrupt[key] = plan
                }
                var envelope = original; envelope["pending"] = corrupt
                try JSONSerialization.data(withJSONObject: envelope).write(to: file)
                XCTAssertThrowsError(try journal.pending())
            }
            try Data(repeating: 0, count: 16_385).write(to: file)
            XCTAssertThrowsError(try journal.progress())
        }
    }
}
