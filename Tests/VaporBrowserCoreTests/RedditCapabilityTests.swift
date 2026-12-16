// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import XCTest
@testable import VaporBrowserCore

final class RedditCapabilityTests: XCTestCase {
    private let writes = [
        BuiltInCapabilities.redditPostCreateV1,
        BuiltInCapabilities.redditCommentCreateV1,
        BuiltInCapabilities.redditPostEngageV1,
        BuiltInCapabilities.redditUserFollowV1,
    ]

    func testEntryPathsRespectTheRequestedView() throws {
        func path(_ package: CapabilityPackage, _ params: [String: JSONValue]) throws -> String? {
            try SiteCapabilityStore.resolveEntryPath(manifest: package.manifest, params: params)
        }

        let feed = BuiltInCapabilities.redditFeedReadV1
        XCTAssertEqual(try path(feed, [:]), "/")
        XCTAssertEqual(try path(feed, ["sort": .string("new")]), "/new/")
        XCTAssertEqual(try path(feed, ["subreddit": .string("swift")]), "/r/swift/")
        XCTAssertEqual(try path(feed, ["subreddit": .string("swift"), "sort": .string("top")]), "/r/swift/top/")
        let search = BuiltInCapabilities.redditSearchReadV1
        XCTAssertEqual(
            try path(search, ["query": .string("C++ & C"), "tab": .string("posts"), "sort": .string("new")]),
            "/search/?q=C%2B%2B%20%26%20C&type=posts&sort=new"
        )
        XCTAssertEqual(
            try path(search, ["query": .string("swift"), "tab": .string("people"), "sort": .string("relevance")]),
            "/search/?q=swift&type=people"
        )

        let target: [String: JSONValue] = ["subreddit": .string("swift"), "postId": .string("abc1234")]
        for package in [BuiltInCapabilities.redditPostReadV1, BuiltInCapabilities.redditCommentCreateV1,
                        BuiltInCapabilities.redditPostEngageV1] {
            XCTAssertEqual(try path(package, target), "/r/swift/comments/abc1234/")
        }
    }

    func testWritesUseScopedControlsAndRequireConfirmation() throws {
        for package in writes {
            let manifest = package.manifest
            let id = manifest.id.rawValue
            XCTAssertEqual(manifest.safety, .writeConfirmed, id)
            XCTAssertEqual(manifest.allowedOrigins, ["https://www.reddit.com"], id)
            XCTAssertNil(manifest.rung1, id)
            XCTAssertNotNil(manifest.writePreflightDomJS, id)
            XCTAssertNotNil(manifest.writeReadbackDomJS, id)
            for step in manifest.rung2Steps where step.kind == .click || step.kind == .fill {
                let locator = try XCTUnwrap(step.locator, id)
                // Only scopeSelector can traverse an open shadow root in the WebKit driver.
                XCTAssertFalse(locator.cssSelector?.contains(">>>") == true, id)
                XCTAssertTrue(locator.scopeSelector?.contains("{{viewerId}}") == true, id)
                for key in ["handle", "subreddit", "postId"] where manifest.parameters.contains(where: { $0.name == key }) {
                    XCTAssertTrue(locator.scopeSelector?.contains("{{" + key + "}}") == true, id)
                }
            }
        }
    }

    func testPreflightRequiresTheSameViewerAndReadbackRejectsConflicts() throws {
        var cases: [(module: String, input: JSONValue)] = []
        var checks: [(id: String, field: String, value: JSONValue)] = []
        for package in writes {
            let id = package.manifest.id.rawValue
            let pre = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["resolved"] != nil }, id)
            let applied = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["status"] == .string("applied") }, id)
            func add(_ sample: CapabilityFixture, payload: [String: JSONValue], field: String, value: JSONValue) {
                cases.append((package.moduleSource, .object([
                    "mode": .string(sample.mode), "capability": .string(id),
                    "params": .object(sample.params), "payload": .object(payload),
                ])))
                checks.append((id, field, value))
            }

            var payload = try XCTUnwrap(pre.rawPayload.objectValue)
            XCTAssertNotNil(payload["dom"], id)
            payload["viewerHandle"] = .string("@t2_different")
            add(pre, payload: payload, field: "ok", value: .bool(false))
            var noAccount = try XCTUnwrap(payload["dom"]?.objectValue)
            noAccount["viewerId"] = .string("null")
            noAccount["owner"] = .string("null")
            payload["viewerHandle"] = .string("@null")
            payload["dom"] = .object(noAccount)
            add(pre, payload: payload, field: "ok", value: .bool(false))

            let readback = try XCTUnwrap(applied.rawPayload["domReadback"]?.objectValue, id)
            for (field, value) in ["signedOut": JSONValue.bool(true), "error": .bool(true), "actorMatches": .bool(false)] {
                var conflict = readback
                conflict[field] = value
                add(applied, payload: ["domReadback": .object(conflict)], field: "status", value: .string("unknown"))
            }
        }
        let results = try runTransformsConcurrently(cases)
        XCTAssertEqual(results.count, 20)
        for (result, check) in zip(results, checks) {
            XCTAssertEqual(result[check.field], check.value, check.id)
        }
    }

    func testNetworkReadsRequireTheProbedProfileBeforeRequestingData() throws {
        for package in [BuiltInCapabilities.redditSavedReadV1, BuiltInCapabilities.redditProfileReadV1] {
            let request = try XCTUnwrap(package.fixtures.first { $0.mode == "build_fetch" })
            let payload = try XCTUnwrap(request.rawPayload.objectValue)
            XCTAssertTrue(package.manifest.rung1?.tapUrlSubstrings.isEmpty == true)
            for subject in [JSONValue.null, .string("@other")] {
                var conflict = payload
                conflict["subject"] = subject
                XCTAssertEqual(try run(package, request, payload: conflict)["ok"], .bool(false))
            }
        }
    }

    func testLargeThreadsStopAtACompleteCommentWithinTheOutputLimit() throws {
        let package = BuiltInCapabilities.redditPostReadV1
        let sample = try XCTUnwrap(package.fixtures.first)
        var page = try XCTUnwrap(sample.rawPayload.objectValue)
        let text = String(repeating: "開", count: 500)
        page["comments"] = .array((0..<200).map { index in
            .object([
                "postId": .string("t3_abc1234"), "id": .string("t1_row\(index)"),
                "permalink": .string("/r/rust/comments/abc1234/comment/row\(index)/"), "text": .string(text),
            ])
        })
        var params = sample.params
        params["maxComments"] = .int(200)
        let result = try run(package, sample, payload: page, params: params)
        let output = try XCTUnwrap(result["output"])
        let comments = try XCTUnwrap(output["comments"]?.arrayValue)
        XCTAssertEqual(output["truncated"], .bool(true))
        XCTAssertEqual(output["commentCount"], .int(Int64(comments.count)))
        XCTAssertLessThan(comments.count, 200)
        XCTAssertEqual(comments.first?["id"], .string("t1_row0"))
        XCTAssertEqual(comments.last?["text"], .string(text))
    }

    private func run(
        _ package: CapabilityPackage, _ fixture: CapabilityFixture, payload: [String: JSONValue],
        params: [String: JSONValue]? = nil
    ) throws -> JSONValue {
        try EngramSandbox.transform(module: package.moduleSource, input: .object([
            "mode": .string(fixture.mode),
            "capability": .string(package.manifest.id.rawValue),
            "params": .object(params ?? fixture.params),
            "payload": .object(payload),
        ]), maxInputBytes: EngramSandbox.maxInputJSONBytes)
    }
}
