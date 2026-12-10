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
}
