// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

@MainActor
final class BrowserReadTests: XCTestCase {
    private let key = String(repeating: "a", count: 64)
    private var args: [String: JSONValue] {
        ["function": .string("table.sum@1"), "profile": .string("billing"), "origin": .string("https://billing.example"),
         "pages": .array([.object(["session": .string("00000000-0000-4000-8000-000000000001"), "path": .string("/invoices")])]),
         "columns": .object(["id": .string("Invoice"), "filter": .string("Month"), "amount": .string("Cents")]),
         "equals": .string("2026-10")]
    }
    private func request(_ fields: [String: JSONValue]) throws -> BrowserRead {
        let command = try BrowserReadCommand.command(["key": .string(key), "request": .object(fields)])
        guard case let .browserRead(_, request, false) = command else { throw BrowserReadFailure.contract }
        return request
    }

    func testScopeVersionAndLimits() throws {
        let good = try request(args)
        for (key, value) in [("function","table.sum@2"),("profile","ephemeral"),("origin","https://billing.example/admin"),
                             ("origin","https://u@billing.example"),("equals",""),("equals",String(repeating:"a",count:65))] {
            var fields = args; fields[key] = .string(value)
            XCTAssertThrowsError(try request(fields))
        }
        for path in ["//elsewhere.example", "/a/../b", "/a?session=x", "/a#fragment", "/%2fsecret"] {
            var fields = args; fields["pages"] = .array([.object(["session": .string("00000000-0000-4000-8000-000000000001"), "path": .string(path)])])
            XCTAssertThrowsError(try request(fields))
        }
        var extra = args; extra["script"] = .string("unrecognized")
        XCTAssertThrowsError(try request(extra))
        let row = BrowserRead.Match(id: "INV-7", amount: 81)
        XCTAssertThrowsError(try good.evidence([.init(rows: 2, matches: [row,row])]))
        XCTAssertThrowsError(try good.evidence([.init(rows: 0, matches: [row])]))
        XCTAssertThrowsError(try good.evidence([.init(rows: 501, matches: [])]))
        XCTAssertEqual(try good.evidence([.init(rows: 2, matches: [])]).total, 0)
    }

    func testReceiptSurvivesRestartAndFencesDelayedCompletion() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("receipts.sqlite")
        let a = BrowserHistoryStore(databaseURL: url), b = BrowserHistoryStore(databaseURL: url)
        let input = try request(args)
        let first = try await a.claimRead(key: key, request: input, recover: false)
        XCTAssertNil(first)
        let busy = try await b.claimRead(key: key, request: input, recover: false)
        XCTAssertEqual(busy?.state, "reading")
        let evidence = try input.evidence([.init(rows: 1, matches: [.init(id: "INV-7", amount: 81)])])
        let saved = try await a.finishRead(key: key, request: input, outcome: .success(evidence))
        let reopened = try await b.claimRead(key: key, request: input, recover: true)
        XCTAssertEqual(saved, reopened)
        XCTAssertEqual(reopened?.result?.total, 81)
        var changed = args; changed["equals"] = .string("2026-11")
        do {
            _ = try await b.claimRead(key: key, request: request(changed), recover: false)
            XCTFail("The same key accepted different inputs")
        } catch BrowserHistoryError.conflictingRequest {}
        let other = String(repeating: "b", count: 64)
        let missing = try await b.claimRead(key: other, request: input, recover: true)
        XCTAssertEqual(missing?.state, "missing")
        let claimed = try await a.claimRead(key: other, request: input, recover: false)
        XCTAssertNil(claimed)
        let fenced = try await b.claimRead(key: other, request: input, recover: true)
        XCTAssertEqual(fenced?.reason, "interrupted")
        let late = try await a.finishRead(key: other, request: input, outcome: .success(evidence))
        XCTAssertEqual(late, fenced)
    }
}
