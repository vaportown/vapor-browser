// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

final class SubstackCapabilityTests: XCTestCase {
    private let origin = "https://substack.com"

    private func makeStore(_ package: CapabilityPackage) throws -> SiteCapabilityStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return SiteCapabilityStore(
            capabilitiesRootURL: directory.appendingPathComponent("capabilities"),
            historyStore: BrowserHistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite")),
            builtInPackages: [package],
            pacing: .testing
        )
    }

    private func transform(
        _ package: CapabilityPackage, _ mode: String, _ params: [String: JSONValue], _ payload: JSONValue
    ) throws -> JSONValue {
        try EngramSandbox.transform(module: package.moduleSource, input: .object([
            "mode": .string(mode),
            "capability": .string(package.manifest.id.rawValue),
            "params": .object(params),
            "payload": payload,
        ]))
    }

    func testNetworkReadsRejectMismatchedQueriesAndStaleResults() throws {
        let package = BuiltInCapabilities.substackSearchReadV1
        let params: [String: JSONValue] = ["query": .string("C++ & Rust"), "tab": .string("posts")]
        let path = "/api/v1/top/search?query=C%2B%2B%20%26%20Rust"
        let request = try transform(package, "build_fetch", params, .object([
            "origin": .string(origin), "handle": .string("@reader"), "subject": .string("@reader"),
        ]))
        XCTAssertEqual(request["method"], .string("GET"))
        XCTAssertEqual(request["path"], .string(path))

        func response(_ url: String, status: Int64 = 200) -> JSONValue {
            .object([
                "url": .string(url), "method": .string("GET"), "status": .int(status),
                "body": .object(["items": .array([])]),
            ])
        }
        for exchanges in [
            [response(origin + path + "-book")],
            [response(origin + path + "&query=other")],
            [response("https://example.org" + path)],
            [response(origin + path), response(origin + path, status: 403)],
        ] {
            let result = try transform(package, "project_network", params, .array(exchanges))
            XCTAssertEqual(result["ok"], .bool(false))
        }
    }

    func testUnreadCountRequiresASignedInViewerAndNeverReturnsNotificationBodies() async throws {
        let package = BuiltInCapabilities.substackNotificationsUnreadV1
        let store = try makeStore(package)
        let driver = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin + "/", signedOut: true, subject: nil, handle: nil
        ))
        func read(_ key: String) async throws -> CapabilityReceipt {
            try await store.run(
                request: CapabilityRunRequest(
                    key: String(repeating: key, count: 64), capability: package.manifest.id, profile: "substack"
                ),
                driver: driver
            )
        }
        let signedOut = try await read("a")
        XCTAssertEqual(signedOut.state, .handoffRequired)
        XCTAssertEqual(signedOut.reason, "signed_out")
        await driver.setSnapshot(ViewerSubjectSnapshot(
            origin: origin, url: origin + "/", signedOut: false, subject: "@other", handle: "@reader"
        ))
        let wrongAccount = try await read("b")
        XCTAssertEqual(wrongAccount.state, .failed)
        let before = await driver.counters()
        XCTAssertEqual(before.totalRungExecutions, 0)

        await driver.setSnapshot(ViewerSubjectSnapshot(
            origin: origin, url: origin + "/", signedOut: false, subject: "@reader", handle: "@reader"
        ))
        let body = #"{"count":0,"activityItems":[{"body":"This text stays in the browser."}]}"#
        for status in [403, 200] {
            await driver.configureReadFaults(
                webMcpOutcome: .nilOutput, networkTapExchanges: [],
                warmFetchResponse: WarmFetchResponse(status: status, mimeType: "application/json", body: body),
                uiMacroSlice: .object([:])
            )
            let result = try await read(status == 403 ? "c" : "d")
            if status == 403 {
                XCTAssertEqual(result.state, .failed)
                XCTAssertNil(result.output)
            } else {
                XCTAssertEqual(result.state, .ok)
                XCTAssertEqual(result.rungUsed, .warmFetch)
                XCTAssertEqual(result.output, .object(["count": .int(0), "max": .null, "lastViewedAt": .null]))
            }
        }
        let after = await driver.counters()
        XCTAssertEqual(after.lastEntryPath, "/")
        XCTAssertEqual(after.warmFetchCalls, 2)
        XCTAssertEqual(after.totalRungExecutions, 2)
    }

    func testFeedDOMMustMatchTheAccountThatOpenedTheTab() async throws {
        let feed = BuiltInCapabilities.substackFeedReadV1
        let store = try makeStore(feed)
        let fixture = try XCTUnwrap(feed.fixtures.first { $0.name == "home_notes_on_selected_feed" })
        let driver = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin + "/", signedOut: false, subject: "@reader", handle: "@reader"
        ))
        for (key, viewer) in [("a", "other"), ("b", ""), ("c", "reader")] {
            var payload = try XCTUnwrap(fixture.rawPayload.objectValue)
            payload["viewer"] = viewer.isEmpty ? .null : .string(viewer)
            payload["observedViewerHandle"] = payload["viewer"]
            await driver.configureReadFaults(
                webMcpOutcome: .nilOutput, networkTapExchanges: [],
                warmFetchResponse: WarmFetchResponse(status: 200, mimeType: "application/json", body: "{}"),
                uiMacroSlice: .object(payload)
            )
            let result = try await store.run(request: CapabilityRunRequest(
                key: String(repeating: key, count: 64), capability: feed.manifest.id,
                profile: "substack", expectedSubject: "@reader"
            ), driver: driver)
            if viewer == "reader" {
                XCTAssertEqual(result.state, .ok)
                XCTAssertEqual(result.rungUsed, .uiMacro)
                XCTAssertEqual(result.output?["count"], .int(1))
            } else {
                XCTAssertEqual(result.state, .failed)
                XCTAssertEqual(result.reason, "subject_mismatch")
                XCTAssertNil(result.output)
            }
        }
    }

    func testFilteredReadsNeverUseAnUnrelatedPageAsTheRequestedList() throws {
        let feed = BuiltInCapabilities.substackFeedReadV1
        let fixture = try XCTUnwrap(feed.fixtures.first { $0.name == "home_notes_on_selected_feed" })
        let payload = fixture.rawPayload
        let current = try transform(feed, "project_dom", [:], payload)
        XCTAssertEqual(current["ok"], .bool(true))
        XCTAssertEqual(current["output"]?["notesOnly"], .bool(true))
        XCTAssertEqual(current["output"]?["tab"], .string("for-you"))
        for (package, params) in [
            (BuiltInCapabilities.substackSavedReadV1, ["tab": JSONValue.string("saved")]),
            (feed, ["tab": .string("following")]),
            (feed, ["cursor": .string("next")]),
            (BuiltInCapabilities.substackNotificationsReadV1, ["filter": .string("replies")]),
        ] {
            let result = try transform(package, "project_dom", params, payload)
            XCTAssertEqual(result["ok"], .bool(false), package.manifest.id.rawValue)
        }
        for (field, value) in [
            ("tab", JSONValue.null), ("tab", .string("unknown")), ("viewer", .null),
            ("pathname", .string("/inbox")), ("signedOut", .bool(true)),
        ] {
            var changed = try XCTUnwrap(payload.objectValue)
            changed[field] = value
            let result = try transform(feed, "project_dom", [:], .object(changed))
            XCTAssertEqual(result["ok"], .bool(false), field)
        }
        var following = try XCTUnwrap(payload.objectValue)
        following["pathname"] = .string("/home")
        following["tab"] = .string("following")
        let legacy = try transform(feed, "project_dom", ["tab": .string("following")], .object(following))
        XCTAssertEqual(legacy["ok"], .bool(true))
        XCTAssertEqual(legacy["output"]?["tab"], .string("following"))
    }

    func testNoteTargetRequiresExactDigitsAndAuthor() throws {
        let package = BuiltInCapabilities.substackPostReadV1
        let params: [String: JSONValue] = ["handle": .string("writer"), "noteId": .string("12345")]
        XCTAssertEqual(
            try SiteCapabilityStore.resolveEntryPath(manifest: package.manifest, params: params),
            "/@writer/note/c-12345"
        )
        let otherAuthor: JSONValue = .array([.object([
            "method": .string("GET"), "url": .string(origin + "/api/v1/reader/comment/12345"),
            "status": .int(200),
            "body": .object(["item": .object([
                "type": .string("comment"),
                "comment": .object(["id": .int(12345), "handle": .string("another"), "body": .string("Hello")]),
            ])]),
        ])])
        XCTAssertEqual(try transform(package, "project_network", params, otherAuthor)["ok"], .bool(false))
        let neighbor: JSONValue = .object([
            "origin": .string(origin), "signedOut": .bool(false),
            "pathname": .string("/@writer/note/c-123456"), "text": .string("Other note"),
        ])
        XCTAssertEqual(try transform(package, "project_dom", params, neighbor)["ok"], .bool(false))
    }

    func testAnInterruptedWriteKeepsAnUnknownOutcome() throws {
        let controls: [(CapabilityPackage, [String: JSONValue], JSONValue)] = [
            (BuiltInCapabilities.substackNoteCreateV1, ["text": .string("Draft")], .object([
                "dialogOpen": .bool(false), "errorToast": .string(""),
            ])),
            (BuiltInCapabilities.substackNoteEngageV1, [
                "action": .string("unlike"), "handle": .string("writer"), "noteId": .string("12345"),
            ], .object([
                "pathname": .string("/@writer/note/c-12345"), "liked": .bool(false),
            ])),
        ]
        for (package, params, dom) in controls {
            let manifest = package.manifest
            XCTAssertEqual(manifest.safety, .writeConfirmed)
            XCTAssertNil(manifest.rung1)
            let actions = manifest.rung2Steps.filter { $0.kind != .waitFor }
            if params["noteId"] != nil {
                XCTAssertEqual(actions.map(\.kind), Array(repeating: .checkedClick, count: 4))
                XCTAssertEqual(Set(actions.compactMap(\.whenEquals)), ["like", "unlike", "save", "unsave"])
            } else {
                XCTAssertEqual(actions.map(\.kind), [.checkedClick, .checkedClick, .checkedFill, .checkedClick])
                XCTAssertEqual(actions.first { $0.kind == .checkedFill }?.paramName, "text")
            }
            for action in actions {
                XCTAssertNil(action.locator?.matchIndex)
                XCTAssertFalse(try XCTUnwrap(action.targetCheckJS).isEmpty)
            }
            for step in manifest.rung2Steps {
                let scope = try XCTUnwrap(step.locator?.scopeSelector)
                XCTAssertTrue(scope.contains("/@{{viewer}}"))
                if params["noteId"] != nil {
                    XCTAssertTrue(scope.contains("/@{{handle}}/note/c-{{noteId}}"))
                }
            }
            let result = try transform(package, "verify_readback", params, .object(["domReadback": dom]))
            XCTAssertEqual(result["status"], .string("unknown"), package.manifest.id.rawValue)
        }
    }

    func testAccountChangeDuringApprovalBlocksDispatchAndAnUnverifiedClickCannotRepeat() async throws {
        let package = BuiltInCapabilities.substackNoteEngageV1
        let fixture = try XCTUnwrap(package.fixtures.first { $0.name == "exact_note" })
        let store = try makeStore(package)
        func viewer(_ handle: String) -> ViewerSubjectSnapshot {
            ViewerSubjectSnapshot(
                origin: origin, url: origin + "/@writer/note/c-12345",
                signedOut: false, subject: handle, handle: handle
            )
        }
        let driver = SimulatedCapabilityHostDriver(snapshot: viewer("@reader"))
        await driver.configureWriteFaults(
            throwOnWarmFetch: false,
            warmFetchStatus: 200,
            readbackDomValue: try XCTUnwrap(fixture.rawPayload["dom"])
        )
        let prepared = try await store.prepare(
            request: CapabilityPrepareRequest(
                key: String(repeating: "a", count: 64), capability: package.manifest.id,
                profile: "substack", params: fixture.params
            ),
            driver: driver, nowMs: 1_000_000
        )
        XCTAssertEqual(prepared.state, .confirmRequired)
        let approval = CapabilityConfirmRequest(
            planId: try XCTUnwrap(prepared.planId), approve: true, promptInWindow: true
        )
        let other = viewer("@other")
        await driver.setPromptHook { await driver.setSnapshot(other) }
        do {
            _ = try await store.confirm(request: approval, driver: driver, nowMs: 1_001_000)
            XCTFail("The account changed during approval.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("subject_mismatch"), error.localizedDescription)
        }
        let blocked = await driver.counters()
        XCTAssertEqual(blocked.uiMacroCalls, 0)
        XCTAssertTrue(blocked.lastPromptSummary?.contains("note c-12345 by @writer as @reader") == true)

        await driver.setPromptHook(nil)
        await driver.setSnapshot(viewer("@reader"))
        let unverified = try await store.confirm(request: approval, driver: driver, nowMs: 1_002_000)
        XCTAssertEqual(unverified.state, .unknown)
        do {
            _ = try await store.confirm(request: approval, driver: driver, nowMs: 1_003_000)
            XCTFail("A click without readback evidence cannot be repeated.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("cannot dispatch"), error.localizedDescription)
        }
        let dispatched = await driver.counters()
        XCTAssertEqual(dispatched.lastEntryPath, "/@writer/note/c-12345")
        XCTAssertEqual(dispatched.lastUIMacroParams["viewer"], .string("reader"))
        XCTAssertEqual(dispatched.uiMacroCalls, 1)
        XCTAssertEqual(dispatched.acquiredTabs, dispatched.releasedTabs)
    }
}
