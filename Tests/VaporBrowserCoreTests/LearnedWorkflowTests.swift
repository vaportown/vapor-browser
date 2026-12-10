// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
@testable import VaporBrowserCore
import XCTest

final class LearnedWorkflowTests: XCTestCase {
    private let origin = "https://example.test"

    private func workflow() throws -> LearnedWorkflow {
        let step = WorkflowStep(kind: .fill, tag: "input", attribute: "id", key: "search", signature: LearnedWorkflow.digest("control"))
        let button = WorkflowStep(kind: .click, tag: "button", attribute: "id", key: "apply", signature: LearnedWorkflow.digest("button"))
        return try LearnedWorkflow(name: "catalog.search", profile: "work", origin: origin,
                                   documentDigest: LearnedWorkflow.digest(origin + "/catalog"), steps: [step, button])
    }

    private func withLibrary(_ body: (WorkflowLibrary) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(WorkflowLibrary(root: root))
    }

    func testTeachCompileEditAndRunOnFreshInputs() throws {
        let record = try workflow()
        try withLibrary { library in
            let dir = try library.install(record)
            XCTAssertThrowsError(try library.install(record))
            let (reloaded, source) = try library.load(profile: "work", origin: origin, name: record.name)
            XCTAssertEqual(record, reloaded)
            let inputs: JSONValue = .object(["input1": .string("paper")])
            let actions = try reloaded.actions(from: EngramSandbox.transform(module: source, input: inputs))
            XCTAssertEqual(actions, [WorkflowAction(step: 0, value: "paper"), WorkflowAction(step: 1, value: nil)])
            let custom = "export function transform(input) { return [{step:0,value:input.input1.toUpperCase()}]; }"
            try Data(custom.utf8).write(to: dir.appendingPathComponent("transform.js"))
            let edited = try library.load(profile: "work", origin: origin, name: record.name).1
            let result = try reloaded.actions(from: EngramSandbox.transform(module: edited, input: inputs))
            XCTAssertEqual(result, [WorkflowAction(step: 0, value: "PAPER")])
            XCTAssertEqual(try library.list(profile: "personal", origin: origin), [])
            XCTAssertEqual(try library.list(profile: "work", origin: "https://other.test"), [])
            XCTAssertEqual(try library.list(profile: "work", origin: origin), [record])
            XCTAssertThrowsError(try library.directory(profile: "work", origin: origin, name: "../escape"))
        }
    }

    func testPlanCannotInventReorderOrDuplicateStepsOrHideArguments() throws {
        let record = try workflow()
        let click: JSONValue = .object(["step": .int(1)])
        let fill: JSONValue = .object(["step": .int(0), "value": .string("x")])
        for bad: JSONValue in [.array([]), .array([click, click]), .array([click, fill]), .array([.object(["step": .int(2)])]),
                               .array([.object(["step": .int(1), "value": .string("x")])]),
                               .array([.object(["step": .int(0), "value": .string("\u{202E}spoof")])]),
                               .array([.object(["step": .int(0)])])] {
            XCTAssertThrowsError(try record.actions(from: bad))
        }
        XCTAssertEqual(try LearnedWorkflow.origin(of: URL(string: "https://EXAMPLE.TEST:443/a?q=x")), origin)
        XCTAssertThrowsError(try LearnedWorkflow.origin(of: URL(string: "https://user:password@example.test")))
    }

    func testReadbackScopeRequiresOriginalDocumentProfileAndModuleRevision() throws {
        let record = try workflow()
        let url = try XCTUnwrap(URL(string: origin + "/catalog"))
        let original = try record.writeScope(liveProfile: "work", liveURL: url, module: record.module)
        XCTAssertThrowsError(try record.writeScope(liveProfile: "work", liveURL: url.appendingPathComponent("other"), module: record.module))
        XCTAssertThrowsError(try record.writeScope(liveProfile: "personal", liveURL: url, module: record.module))
        let edited = try record.writeScope(liveProfile: "work", liveURL: url, module: record.module + "// edited")
        XCTAssertNotEqual(original, edited)
    }

    func testCrashLeavesIntentAndSecondCoordinatorCannotClaimIt() throws {
        let record = try workflow()
        try withLibrary { library in
            let dir = try library.install(record)
            let scope = try EngramWriteScope(profile: "work", origin: origin, subject: record.documentDigest,
                                             capability: record.name, revision: LearnedWorkflow.digest(record.module))
            let plan = EngramWritePlan(scope: scope, requestDigest: LearnedWorkflow.digest("exact request"), expiresAt: 100)
            var ledger = EngramLedger()
            try ledger.prepare(plan, now: 10)
            try ledger.approve(plan, now: 20)
            try ledger.beginDispatch(id: plan.id, liveScope: scope, requestDigest: plan.requestDigest, now: 30)
            do {
                let first = try WorkflowJournal(directory: dir)
                _ = try first.begin(signature: LearnedWorkflow.digest("run"), actionCount: 1)
                XCTAssertNil(try first.pending())
                XCTAssertThrowsError(try WorkflowJournal(directory: dir))
                _ = try first.record(plan, step: 1, actionIndex: 0, ledger: ledger)
                XCTAssertThrowsError(try first.record(plan, step: 1, actionIndex: 0, ledger: ledger))
            }
            let restored = try WorkflowJournal(directory: dir)
            let pending = try XCTUnwrap(restored.pending())
            XCTAssertEqual(pending.plan, plan)
            XCTAssertThrowsError(try restored.resolve(pending, scope: scope, evidence: .unknown))
            XCTAssertNotNil(try restored.pending())
            try restored.resolve(pending, scope: scope, evidence: .applied)
            XCTAssertNil(try restored.pending())
        }
    }
}
