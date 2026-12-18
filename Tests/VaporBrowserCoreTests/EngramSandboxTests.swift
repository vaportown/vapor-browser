// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import XCTest

final class EngramSandboxTests: XCTestCase {
    private func run(_ body: String, _ input: JSONValue = .null) throws -> JSONValue {
        try EngramSandbox.transform(module: "export function transform(input) { \(body) }", input: input)
    }

    func testNestedPureJSONTransformAndFreshContext() throws {
        let input: JSONValue = .object(["demo rows": .array([.object(["名": .string("a\u{0}b")])])])
        let body = "globalThis.invocations = (globalThis.invocations ?? 0) + 1; return [invocations, ...input['demo rows'].map(r => r.名)];"
        let expected: JSONValue = .array([.int(1), .string("a\u{0}b")])
        XCTAssertEqual(try run(body, input), expected)
        XCTAssertEqual(try run(body, input), expected)
    }

    func testClockRandomNetworkAndSystemModulesAreUnavailable() throws {
        XCTAssertEqual(try run("return [typeof Date, typeof performance, typeof Math.random, typeof fetch, typeof process, typeof std, typeof os];"),
                       .array(Array(repeating: .string("undefined"), count: 7)))
        XCTAssertThrowsError(try EngramSandbox.transform(module: "import 'os'; export function transform() {return 1}", input: .null))
        XCTAssertThrowsError(try EngramSandbox.transform(module: "export const answer = 1", input: .null)) { error in
            XCTAssertEqual(error as? EngramSandboxError, .missingTransform)
        }
    }

    func testRejectsLossyValuesAccessorsAndOversizedResults() {
        for body in ["return {missing: undefined};", "return [NaN];", "return [ , 1 ];", "return {get data(){return 1}};",
                     "return Promise.resolve(1);", "return '🦢'.repeat(70000);", "return 2**60;",
                     #"return {["e\u0301"]: 1, ["é"]: 2};"#] {
            XCTAssertThrowsError(try run(body), body) { error in XCTAssertEqual(error as? EngramSandboxError, .invalidResult, body) }
        }
        XCTAssertThrowsError(try run("return input;", .int(.max)))
        XCTAssertThrowsError(try run("return input;", .double(.nan)))
        XCTAssertThrowsError(try run("return input;", .string(String(repeating: "s", count: EngramSandbox.maxJSONBytes + 1))))
    }

    func testInterruptsModuleInitializationAndTransformAndCanRecover() throws {
        for module in ["while(true) {} export function transform() {}", "export function transform() {while(true) {}}"] {
            XCTAssertThrowsError(try EngramSandbox.transform(module: module, input: .null)) { error in
                XCTAssertEqual(error as? EngramSandboxError, .limitExceeded)
            }
        }
        XCTAssertEqual(try run("return 3;"), .int(3))
    }

    func testBatchGivesEachInputAFreshRuntimeAndTheSingleRequestOutcome() throws {
        let module = """
        let calls = 0;
        export function transform(input) {
          globalThis.invocations = (globalThis.invocations ?? 0) + 1;
          calls += 1;
          if (input.kind === 'pollute') { Object.prototype.polluted = 'yes'; return ({}).polluted; }
          if (input.kind === 'loop') { while (true) {} }
          if (input.kind === 'lossy') { return [NaN]; }
          if (input.kind === 'throw') { throw new Error('no'); }
          if (input.kind === 'large') { return input.rows.length; }
          if (input.kind === 'wide') { return 'w'.repeat(200000); }
          return [invocations, calls, ({}).polluted ?? null, input.kind];
        }
        """
        let large: JSONValue = .object(["kind": .string("large"), "rows": .array((0..<300).map { _ in
            .string(String(repeating: "r", count: 1_000))
        })])
        let inputs: [JSONValue] = [
            .object(["kind": .string("a")]), .object(["kind": .string("loop")]), .object(["kind": .string("pollute")]),
            .object(["kind": .string("b")]),
            .object(["kind": .string("lossy")]), .int(.max), .object(["kind": .string("throw")]), large,
            .object(["kind": .string("wide")]), .object(["kind": .string("wide")]), .object(["kind": .string("c")]),
        ]
        let batch = try EngramSandbox.transform(module: module, inputs: inputs, maxInputBytes: EngramSandbox.maxInputJSONBytes)
        XCTAssertEqual(batch.count, inputs.count)
        for (input, outcome) in zip(inputs, batch) where input != .object(["kind": .string("loop")]) {
            let single = Result { try EngramSandbox.transform(module: module, input: input, maxInputBytes: EngramSandbox.maxInputJSONBytes) }
            switch (outcome, single) {
            case (.success(let a), .success(let b)): XCTAssertEqual(a, b)
            case (.failure(let a), .failure(let b)): XCTAssertEqual(a, b as? EngramSandboxError)
            default: XCTFail("Batch \(outcome) differs from single \(single) for \(input)")
            }
        }
        // A polluted prototype and a module-level binding never reach the next input.
        XCTAssertEqual(try batch[2].get(), .string("yes"))
        XCTAssertEqual(try batch[3].get(), .array([.int(1), .int(1), .null, .string("b")]))
        XCTAssertEqual(batch[1], .failure(.limitExceeded))
        XCTAssertEqual(batch[4], .failure(.invalidResult))
        XCTAssertEqual(batch[5], .failure(.invalidInput))
        XCTAssertEqual(batch[6], .failure(.invalidModule))
        XCTAssertEqual(try batch[7].get(), .int(300))
        XCTAssertEqual(try batch[9].get(), .string(String(repeating: "w", count: 200_000)))
        XCTAssertEqual(try batch[10].get(), .array([.int(1), .int(1), .null, .string("c")]))
        XCTAssertEqual(try EngramSandbox.transform(module: module, inputs: []).count, 0)
        XCTAssertEqual(try EngramSandbox.transform(module: "export const answer = 1", inputs: [.null, .null]),
                       [.failure(.missingTransform), .failure(.missingTransform)])
    }

    func testLargeMultiPageInputProjectionAndRepeatedLargePayloadsNeverDeadlock() throws {
        // Exercises payloads > Darwin's 8 KiB AF_UNIX send buffer across repeated calls
        // to confirm writer closure delivers EOF cleanly without hanging the worker.
        let paddedModule = "/* " + String(repeating: "a", count: 12_000) + " */\nexport function transform(input) { return { count: input.items.length, first: input.items[0].id }; }"
        let batchInput: JSONValue = .object([
            "items": .array((0..<40).map { i in
                .object(["id": .string("item-\(i)"), "body": .string(String(repeating: "x", count: 250))])
            })
        ])
        for _ in 0..<8 {
            let out = try EngramSandbox.transform(
                module: paddedModule,
                input: batchInput,
                maxInputBytes: EngramSandbox.maxInputJSONBytes
            )
            XCTAssertEqual(out, .object(["count": .int(40), "first": .string("item-0")]))
        }

        // Verify a >256 KiB network JSON payload (e.g. X HomeTimeline) projects cleanly
        // when maxInputBytes is elevated, while output remains capped at 256 KiB.
        let largeItems: [JSONValue] = (0..<280).map { i in
            .object([
                "id": .string("t-\(i)"),
                "text": .string(String(repeating: "timeline-payload-", count: 60)),
            ])
        }
        let largeInput: JSONValue = .object(["entries": .array(largeItems)])
        let projected = try EngramSandbox.transform(
            module: "export function transform(input) { return { count: input.entries.length, head: input.entries[0].id }; }",
            input: largeInput,
            maxInputBytes: EngramSandbox.maxInputJSONBytes
        )
        XCTAssertEqual(projected, .object(["count": .int(280), "head": .string("t-0")]))
        XCTAssertThrowsError(try EngramSandbox.transform(
            module: "export function transform(input) { return input; }",
            input: largeInput,
            maxInputBytes: EngramSandbox.maxInputJSONBytes
        )) { error in
            XCTAssertEqual(error as? EngramSandboxError, .invalidResult)
        }
    }
}
