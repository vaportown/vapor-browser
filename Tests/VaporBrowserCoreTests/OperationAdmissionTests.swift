// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import os
import SQLite3
import XCTest
@testable import VaporBrowserCore

final class OperationAdmissionTests: XCTestCase {
    private let origin = "https://example.org"

    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func readPackage(
        id: String = "example.posts.read@1", site: String? = nil, module: String = "export function transform(v) { return v; }",
        tool: String? = nil, query: String? = nil
    ) throws -> CapabilityPackage {
        try CapabilityPackage(
            manifest: CapabilityManifest(
                id: CapabilityId(validating: id), summary: "List posts.", allowedOrigins: [site ?? origin],
                entryPathTemplate: "/list", safety: .read, parameters: [], rung0ToolName: tool,
                rung1: Rung1Spec(tapUrlSubstrings: ["/data"], graphqlOperationName: query,
                                 fallbackQueryId: query.map { _ in "fallback" }, warmFetchEnabled: true),
                rung2DomExtractorJS: "return {};"
            ),
            moduleSource: module,
            fixtures: [CapabilityFixture(name: "sample", mode: "project_dom", rawPayload: .null, expectedOutput: .null)],
            source: .builtIn
        )
    }

    private static let evaluator: @Sendable (String, JSONValue) throws -> JSONValue = { _, input in
        if input["mode"] == .string("build_fetch") {
            return .object(["path": .string("/data"), "method": .string("GET")])
        }
        return .object(["ok": .bool(true), "inspectedCount": .int(0), "output": .object(["posts": .array([])])])
    }

    private func driver(site: String? = nil, viewer: String = "viewer") -> SimulatedCapabilityHostDriver {
        SimulatedCapabilityHostDriver(
            snapshot: ViewerSubjectSnapshot(origin: site ?? origin, url: (site ?? origin) + "/list",
                                           signedOut: false, subject: viewer, handle: "@" + viewer)
        )
    }

    private func request(_ package: CapabilityPackage, key: String, profile: String = "work",
                         expectedSubject: String? = nil, recover: Bool = false) -> CapabilityRunRequest {
        CapabilityRunRequest(key: String(repeating: key, count: 64), capability: package.manifest.id,
                             profile: profile, expectedSubject: expectedSubject, recover: recover)
    }

    private func interruptHealthWrite(at url: URL) throws -> HistorySQLite {
        let database = try HistorySQLite(at: url)
        try database.run("CREATE TABLE observed(state TEXT, deadline INTEGER)")
        for event in ["INSERT", "UPDATE"] {
            try database.run("""
                CREATE TRIGGER observe_\(event) AFTER \(event) ON site_capability_receipts
                WHEN NEW.state != 'running' BEGIN
                    INSERT INTO observed SELECT NEW.state, MIN(deadline) FROM site_operation_limits;
                END
                """)
        }
        try database.run("""
            CREATE TRIGGER interrupt_sample BEFORE INSERT ON site_operation_samples
            BEGIN SELECT RAISE(ABORT, 'stop before health commit'); END
            """)
        return database
    }

    private func checkStop(
        _ database: HistorySQLite, state: CapabilityReceiptState?, deadline: Int64,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        if let state {
            let saved = try database.rows("SELECT deadline FROM observed WHERE state=?", [.text(state.rawValue)]) {
                $0.number(0)
            }
            XCTAssertEqual(saved, [deadline], file: file, line: line)
        }
        let limits = try database.rows("SELECT deadline, cooldown, failures FROM site_operation_limits") {
            [$0.number(0), $0.number(1), $0.number(2)]
        }
        XCTAssertEqual(Set(limits), [[deadline, 1, 0]], file: file, line: line)
    }

    func testReturnedReadStopsSurviveHealthRollbackAndPrecedeTheReceipt() async throws {
        for state in [CapabilityReceiptState.handoffRequired, .ok, .failed] {
            let root = try workspace()
            let url = root.appendingPathComponent("history.sqlite")
            let database = try interruptHealthWrite(at: url)
            let package = try readPackage(tool: "list")
            let store = SiteCapabilityStore(
                capabilitiesRootURL: root.appendingPathComponent("caps"),
                historyStore: BrowserHistoryStore(databaseURL: url), builtInPackages: [package],
                pacing: .standard, transformEvaluator: { _, _ in .null }, clock: { 10_000 }
            )
            let browser = driver()
            if state == .handoffRequired {
                await browser.setSnapshot(ViewerSubjectSnapshot(origin: origin, url: origin, signedOut: true))
            } else if state == .ok {
                await browser.configureReadFaults(
                    webMcpOutcome: .value(.object(["availability": .string("needs_sign_in")])),
                    networkTapExchanges: [], warmFetchResponse: WarmFetchResponse(status: 200, mimeType: "", body: ""),
                    uiMacroSlice: .null
                )
            }
            let read = request(package, key: "a")
            do {
                _ = try await store.run(request: read, driver: browser)
                XCTFail("The health transaction should fail")
            } catch BrowserHistoryError.storage(SQLITE_CONSTRAINT) {}
            let replay = try await store.run(request: read, driver: browser)
            XCTAssertEqual(replay.state, state)
            if state == .failed { XCTAssertEqual(replay.reason, "all_eligible_rungs_failed") }
            try checkStop(database, state: state, deadline: 70_000)
        }
    }

    func testSuccessfulReadOnlyUpdatesEachAdmissionDeadlineOnce() async throws {
        let root = try workspace()
        let url = root.appendingPathComponent("history.sqlite")
        let database = try HistorySQLite(at: url)
        try database.run("CREATE TABLE changes_to_limits(scope TEXT)")
        try database.run("""
            CREATE TRIGGER count_updates AFTER UPDATE ON site_operation_limits
            BEGIN INSERT INTO changes_to_limits VALUES(NEW.scope); END
            """)
        let package = try readPackage()
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"),
            historyStore: BrowserHistoryStore(databaseURL: url), builtInPackages: [package],
            pacing: .standard, transformEvaluator: Self.evaluator, clock: { 10_000 }
        )
        let read = request(package, key: "a")
        let browser = driver()
        let receipt = try await store.run(request: read, driver: browser)
        XCTAssertEqual(receipt.state, .ok)
        let replay = try await store.run(request: read, driver: browser)
        XCTAssertEqual(replay, receipt)
        let writes = try database.rows("SELECT COUNT(*) FROM changes_to_limits GROUP BY scope") { $0.number(0) }
        XCTAssertEqual(writes, [1, 1])
        let report = try await store.health(profile: "work")
        XCTAssertEqual(report.map(\.observations), [1])
        XCTAssertNil(report.first?.cooldownUntilMs)
    }

    func testCaptureStopSurvivesHealthRollback() async throws {
        let root = try workspace()
        let url = root.appendingPathComponent("history.sqlite")
        let database = try interruptHealthWrite(at: url)
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"),
            historyStore: BrowserHistoryStore(databaseURL: url), builtInPackages: [],
            pacing: .standard, clock: { 10_000 }
        )
        let stop = try XCTUnwrap(CapabilityHTTPStop(status: 429, retryAfterMs: 95_000))
        do {
            try await store.withCaptureScroll(profile: "work", origin: origin, capability: readPackage().manifest.id) {
                throw stop
            }
            XCTFail("The health transaction should fail")
        } catch BrowserHistoryError.storage(SQLITE_CONSTRAINT) {}
        try checkStop(database, state: nil, deadline: 105_000)
    }

    func testThrottledNetworkResponseStopsBeforeProjectionOrFallback() async throws {
        for passive in [true, false] {
            let root = try workspace()
            let package = try readPackage()
            let history = BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
            let store = SiteCapabilityStore(capabilitiesRootURL: root.appendingPathComponent("caps"),
                                            historyStore: history, builtInPackages: [package],
                                            pacing: .standard, transformEvaluator: Self.evaluator)
            let browser = driver()
            let exchange = NetworkTapExchange(sequence: 1, timestampMs: 100, url: origin + "/data",
                                              method: "GET", status: 429, mimeType: "application/json",
                                              responseBody: #"{"posts":[]}"#)
            await browser.configureReadFaults(
                webMcpOutcome: .nilOutput, networkTapExchanges: passive ? [exchange] : [],
                warmFetchResponse: WarmFetchResponse(status: 429, mimeType: "text/plain", body: ""),
                uiMacroSlice: .object([:])
            )
            let result = try await store.run(request: request(package, key: "a"), driver: browser)
            XCTAssertEqual(result.state, .failed)
            XCTAssertEqual(result.reason, "rate_limited")
            XCTAssertNil(result.output)
            let counters = await browser.counters()
            XCTAssertEqual(counters.warmFetchCalls, passive ? 0 : 1)
            XCTAssertEqual(counters.uiMacroCalls, 0)
            XCTAssertEqual(counters.releasedTabs, 1)
        }
    }

    func testReplayCannotReuseAReceiptForADifferentViewer() async throws {
        let root = try workspace()
        let package = try readPackage()
        let history = BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let store = SiteCapabilityStore(capabilitiesRootURL: root.appendingPathComponent("caps"),
                                        historyStore: history, builtInPackages: [package],
                                        pacing: .standard, transformEvaluator: Self.evaluator)
        let browser = driver()
        let first = try await store.run(request: request(package, key: "a", expectedSubject: "@viewer"), driver: browser)
        XCTAssertEqual(first.state, .ok)
        do {
            _ = try await store.run(request: request(package, key: "a", expectedSubject: "@other"), driver: browser)
            XCTFail("A different viewer reused the first viewer's receipt.")
        } catch is SiteCapabilityProblem {}
        let counters = await browser.counters()
        XCTAssertEqual(counters.acquiredTabs, 1)
    }

    func testSharedProfileDefersBeforeOpeningThreadsAndCannotFenceAnActiveRead() async throws {
        let root = try workspace()
        let db = root.appendingPathComponent("history.sqlite")
        let caps = root.appendingPathComponent("caps")
        let instagram = try readPackage(id: "instagram.posts.read@1", site: "https://www.instagram.com")
        let threads = try readPackage(id: "threads.posts.read@1", site: "https://www.threads.com")
        func store() -> SiteCapabilityStore {
            SiteCapabilityStore(capabilitiesRootURL: caps, historyStore: BrowserHistoryStore(databaseURL: db),
                                builtInPackages: [instagram, threads], pacing: .standard, transformEvaluator: Self.evaluator)
        }
        let first = store()
        let second = store()
        let browser = driver(site: "https://www.instagram.com")
        let other = driver(site: "https://www.threads.com")
        let read = request(instagram, key: "a")
        let recovery = request(instagram, key: "a", recover: true)
        let competing = request(threads, key: "b")
        let unknown = request(instagram, key: "c", profile: "other")
        await browser.setWarmFetchHook {
            await browser.setWarmFetchHook(nil)
            for attempt in [recovery, competing, unknown] {
                do {
                    _ = try await second.run(request: attempt, driver: attempt.key == competing.key ? other : browser)
                    XCTFail("Competing operation ignored the first reader.")
                } catch let busy as CapabilityDeferral {
                    XCTAssertNil(busy.retryAfterMs)
                }
            }
        }
        let receipt = try await first.run(request: read, driver: browser)
        XCTAssertEqual(receipt.state, .ok)
        let recovered = try await second.run(request: recovery, driver: other)
        XCTAssertEqual(receipt, recovered)
        let pending = try await second.run(request: request(instagram, key: "c", profile: "other", recover: true), driver: browser)
        XCTAssertEqual(pending.state, .missing)
        let counters = await other.counters()
        XCTAssertEqual(counters.acquiredTabs, 0)
        let report = try await first.health(profile: "work")
        XCTAssertEqual(report.count, 1)
        XCTAssertEqual(report.first?.attempts, 1)
        XCTAssertEqual(report.first?.successRate, 1)
        let deferred = try await first.health(profile: "other")
        XCTAssertTrue(deferred.isEmpty)
    }

    func testHTTPRefusalsAndServerDeadlinesEndTheReadWithoutFallback() async throws {
        let root = try workspace()
        let package = try readPackage()
        let history = BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let store = SiteCapabilityStore(capabilitiesRootURL: root.appendingPathComponent("caps"),
                                        historyStore: history, builtInPackages: [package],
                                        pacing: .standard, transformEvaluator: Self.evaluator, clock: { 10_000 })
        let scenarios: [(Int, String, CapabilityOutcome)] = [
            (401, "signed_out", .signIn), (403, "access_denied", .failed), (408, "service_error", .serviceError),
            (429, "rate_limited", .rateLimited), (503, "service_error", .serviceError),
        ]
        for (i, (status, reason, outcome)) in scenarios.enumerated() {
            let profile = "viewer-\(status)"
            let browser = driver(viewer: profile)
            await browser.configureReadFaults(
                webMcpOutcome: .nilOutput, networkTapExchanges: [],
                warmFetchResponse: WarmFetchResponse(status: status, mimeType: "text/html", body: "hidden", retryAfterMs: 92_000),
                uiMacroSlice: .object([:])
            )
            let read = request(package, key: String(i), profile: profile)
            let receipt = try await store.run(request: read, driver: browser)
            XCTAssertEqual(receipt.reason, reason)
            XCTAssertNil(receipt.output)
            let replay = try await store.run(request: read, driver: browser)
            XCTAssertEqual(replay, receipt)
            do {
                _ = try await store.run(request: request(package, key: "b", profile: profile), driver: browser)
                XCTFail("Cooldown allowed another tab.")
            } catch let paused as CapabilityDeferral {
                XCTAssertEqual(paused.retryAfterMs, 92_000)
                XCTAssertFalse(paused.spacingOnly)
            }
            let report = try await store.health(profile: profile)
            let item = try XCTUnwrap(report.first)
            XCTAssertEqual(item.observations, 1)
            XCTAssertEqual(item.lastOutcome, outcome)
            XCTAssertEqual(item.retryAfterMs, 92_000)
            XCTAssertEqual(item.cooldownUntilMs, 102_000)
            XCTAssertEqual(item.successRate, status == 401 ? nil : 0)
            let counters = await browser.counters()
            XCTAssertEqual(counters.acquiredTabs, 1)
            XCTAssertEqual(counters.uiMacroCalls, 0)
        }
    }

    func testRetryAfterDelayParsesSecondsAndHTTPDatesOnly() {
        let now = Date(timeIntervalSince1970: 784_111_767)
        XCTAssertEqual(CapabilityHTTPStop.delay(" 123\t", at: now), 123_000)
        XCTAssertEqual(CapabilityHTTPStop.delay("Sun, 06 Nov 1994 08:49:37 GMT", at: now), 10_000)
        XCTAssertEqual(CapabilityHTTPStop.delay("Sun, 06 Nov 1994 08:49:15 GMT", at: now), 0)
        for value in ["", "-1", "+1", "1.5", "5s", "90\n", String(repeating: "9", count: 50)] {
            XCTAssertNil(CapabilityHTTPStop.delay(value, at: now))
        }
    }

    func testCoDispatchedFailuresKeepTheThrottleAndLongestWait() {
        let responses = [503, 429, 403, 200].enumerated().map { index, status in
            NetworkTapExchange(sequence: UInt64(index), timestampMs: 100, url: origin + "/data",
                               method: "GET", status: status, mimeType: "", responseBody: "",
                               retryAfterMs: status == 503 ? 123_000 : status == 200 ? 900_000 : nil)
        }
        let expected = CapabilityHTTPStop(status: 429, retryAfterMs: 123_000)
        XCTAssertEqual(CapabilityHTTPStop.strongest(responses), expected)
        XCTAssertEqual(CapabilityHTTPStop.strongest(responses.reversed()), expected)
    }

    func testChangedResponsesAreVisibleEvenWhenTheDOMFallbackSucceeds() async throws {
        let root = try workspace()
        let package = try readPackage()
        let history = BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"), historyStore: history, builtInPackages: [package],
            pacing: .testing, transformEvaluator: { source, input in
                if input["mode"] == .string("project_network"),
                   input["payload"]?.arrayValue?.first?["body"]?["entries"] == nil {
                    return .object(["ok": .bool(false)])
                }
                return try Self.evaluator(source, input)
            }
        )
        let browser = driver()
        for (key, body) in [("a", #"{"entries":[{"title":"first"}]}"#),
                            ("b", #"{"entries":[{"title":"second"},{"title":"third"}]}"#),
                            ("c", #"{"posts":[{"title":"private"}]}"#)] {
            await browser.configureReadFaults(
                webMcpOutcome: .nilOutput, networkTapExchanges: [],
                warmFetchResponse: WarmFetchResponse(status: 200, mimeType: "application/json", body: body),
                uiMacroSlice: .object([:])
            )
            let receipt = try await store.run(request: request(package, key: key), driver: browser)
            XCTAssertEqual(receipt.rungUsed, key == "c" ? .uiMacro : .warmFetch)
        }
        let health = try await store.health(profile: "work")
        let item = try XCTUnwrap(health.first)
        XCTAssertEqual(item.successes, 3)
        XCTAssertEqual(item.changedInputs, ["warm_fetch": 1])
        XCTAssertEqual(item.rejectedProjections, ["warm_fetch": 1])
        XCTAssertNotNil(item.lastSuccessAtMs)
        XCTAssertNil(item.lastFailureAtMs)
        let summary = String(decoding: try JSONEncoder().encode(health), as: UTF8.self)
        for word in ["entries", "title", "private", "viewer", "second"] {
            XCTAssertFalse(summary.contains(word))
        }
    }

    func testStructureIgnoresContentAndDoesNotConfuseRungs() {
        func sample(_ value: JSONValue, accepted: Bool = true, rung: CapabilityRung = .uiMacro) -> CapabilityProjection {
            CapabilityProjection(rung: rung, payload: value, accepted: accepted)
        }
        let first = sample(.object(["rows": .array([.string("a")]), "total": .int(1)]))
        let changedValues = sample(.object(["total": .double(2.0), "rows": .array([.string("b"), .string("c")])]))
        XCTAssertEqual(first.shape, changedValues.shape)
        XCTAssertEqual(sample(.object(["user-1234": .null])).shape, sample(.object(["user-999": .null])).shape)
        var history = ProjectionHistory()
        history.observe(first)
        history.observe(sample(.array([]), accepted: false, rung: .warmFetch))
        history.observe(sample(.object(["rows": .array([.string("c")]), "total": .int(3)]), accepted: false))
        XCTAssertTrue(history.changed.isEmpty)
        history.observe(sample(.object(["items": .array([])]), accepted: false))
        XCTAssertEqual(history.changed, ["ui_macro": 1])
    }

    func testApplicationThrottleInA200ResponseStopsBeforeFallback() async throws {
        let examples: [(String, String?)] = [
            (#"{"errors":[{"extensions":{"code":"RATE_LIMITED"}}]}"#, "rate_limited"),
            (#"{"error":{"code":429}}"#, "rate_limited"),
            (#"{"status":"fail","message":"login_required"}"#, "signed_out"),
            (#"{"data":{"posts":[{"text":"RATE_LIMITED","error":429}]}}"#, nil),
            (#"{"status":"ok","items":[],"message":"login_required"}"#, nil),
        ]
        let root = try workspace()
        let package = try readPackage()
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"),
            historyStore: BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite")),
            builtInPackages: [package], pacing: .standard, transformEvaluator: Self.evaluator
        )
        for (i, (body, reason)) in examples.enumerated() {
            let profile = "viewer-\(i)"
            let browser = driver(viewer: profile)
            let response = NetworkTapExchange(sequence: 1, timestampMs: 100, url: origin + "/data",
                                              method: "GET", status: 200, mimeType: "application/json", responseBody: body)
            await browser.configureReadFaults(
                webMcpOutcome: .nilOutput, networkTapExchanges: [response],
                warmFetchResponse: WarmFetchResponse(status: 200, mimeType: "application/json", body: "{}"),
                uiMacroSlice: .object([:])
            )
            let receipt = try await store.run(request: request(package, key: String(i), profile: profile), driver: browser)
            XCTAssertEqual(receipt.reason, reason)
            XCTAssertEqual(receipt.state, reason == nil ? .ok : .failed)
            let counters = await browser.counters()
            XCTAssertEqual(counters.warmFetchCalls, 0)
            XCTAssertEqual(counters.uiMacroCalls, 0)
        }
    }

    func testAReadCannotSendAMutatingWarmRequest() async throws {
        let package = try readPackage()
        let root = try workspace()
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"),
            historyStore: BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite")),
            builtInPackages: [package], pacing: .standard, transformEvaluator: { _, _ in
                .object(["path": .string("/change"), "method": .string("POST")])
            }
        )
        let browser = driver()
        let receipt = try await store.run(request: request(package, key: "a"), driver: browser)
        XCTAssertEqual(receipt.state, .failed)
        let counters = await browser.counters()
        XCTAssertEqual(counters.postWarmFetchCalls, 0)
    }

    func testRefusalDuringQueryDiscoveryStopsStaticFallback() async throws {
        let root = try workspace()
        let package = try readPackage(query: "ListPosts")
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"),
            historyStore: BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite")),
            builtInPackages: [package], pacing: .standard, transformEvaluator: Self.evaluator
        )
        let browser = driver()
        await browser.setDiscoveryStop(try XCTUnwrap(CapabilityHTTPStop(status: 429, retryAfterMs: 100_000)))
        let result = try await store.run(request: request(package, key: "a"), driver: browser)
        XCTAssertEqual(result.reason, "rate_limited")
        XCTAssertEqual(result.retryAfterMs, 100_000)
        let counters = await browser.counters()
        XCTAssertEqual(counters.warmFetchCalls, 0)
        XCTAssertEqual(counters.uiMacroCalls, 0)
    }

    func testWebMCPErrorEnvelopeIsNotAHealthyResult() async throws {
        let root = try workspace()
        let package = try readPackage(tool: "list")
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"),
            historyStore: BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite")),
            builtInPackages: [package], pacing: .standard, transformEvaluator: Self.evaluator
        )
        let browser = driver()
        await browser.configureReadFaults(
            webMcpOutcome: .value(.object(["error": .object(["code": .int(429)])])), networkTapExchanges: [],
            warmFetchResponse: WarmFetchResponse(status: 200, mimeType: "application/json", body: "{}"),
            uiMacroSlice: .object([:])
        )
        let result = try await store.run(request: request(package, key: "a"), driver: browser)
        XCTAssertEqual(result.reason, "rate_limited")
        let counters = await browser.counters()
        XCTAssertEqual(counters.warmFetchCalls, 0)
    }

    private func writeSetup(
        pacing: CapabilityPacing = .testing,
        databaseURL: URL? = nil, readback: String = "applied",
        clock: @escaping @Sendable () -> UInt64 = { SiteCapabilityStore.currentTimeMs() }
    ) throws -> (CapabilityPackage, SiteCapabilityStore) {
        let package = try CapabilityPackage(
            manifest: CapabilityManifest(
                id: CapabilityId(validating: "example.post.create@1"), summary: "Create one post.",
                allowedOrigins: [origin], safety: .writeConfirmed, rung1: Rung1Spec(warmFetchEnabled: true),
                rung2Steps: [CapabilityUIStep(kind: .click, locator: SemanticLocator(testId: "publish"))],
                writeReadbackDomJS: "return { sent: true };"
            ),
            moduleSource: "export function transform(v) { return v; }",
            fixtures: [CapabilityFixture(name: "sample", mode: "verify_readback", rawPayload: .null, expectedOutput: .null)],
            source: .builtIn
        )
        let root = try workspace()
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"),
            historyStore: BrowserHistoryStore(databaseURL: databaseURL ?? root.appendingPathComponent("history.sqlite")),
            builtInPackages: [package], pacing: pacing, transformEvaluator: { _, payload in
                if payload["mode"] == .string("build_fetch") {
                    return .object(["path": .string("/submit"), "method": .string("POST")])
                }
                return .object(["status": .string(readback)])
            }, clock: clock
        )
        return (package, store)
    }

    func testWriteStopsSurviveHealthRollbackAndPrecedeTheReceipt() async throws {
        for handoff in [true, false] {
            let url = try workspace().appendingPathComponent("history.sqlite")
            let time = OSAllocatedUnfairLock(initialState: UInt64(10_000))
            let (package, store) = try writeSetup(
                pacing: .standard, databaseURL: url, readback: "absent", clock: { time.withLock { $0 } }
            )
            let browser = driver()
            let prepare = CapabilityPrepareRequest(
                key: String(repeating: "a", count: 64), capability: package.manifest.id, profile: "work"
            )
            var confirmation: CapabilityConfirmRequest?
            if handoff {
                await browser.setSnapshot(ViewerSubjectSnapshot(origin: origin, url: origin, signedOut: true))
            } else {
                let plan = try await store.prepare(request: prepare, driver: browser)
                confirmation = CapabilityConfirmRequest(
                    planId: try XCTUnwrap(plan.planId), approve: true, promptInWindow: false
                )
                time.withLock { $0 += 2_000 }
            }
            let database = try interruptHealthWrite(at: url)
            do {
                if let confirmation {
                    _ = try await store.confirm(request: confirmation, driver: browser)
                } else {
                    _ = try await store.prepare(request: prepare, driver: browser)
                }
                XCTFail("The health transaction should fail")
            } catch BrowserHistoryError.storage(SQLITE_CONSTRAINT) {}
            let replay = try await store.prepare(request: prepare, driver: browser)
            XCTAssertEqual(replay.reason, handoff ? "signed_out" : "readback_absent")
            try checkStop(database, state: replay.state, deadline: handoff ? 70_000 : 42_000)
        }
    }

    func testReplacementDuringReviewCannotDispatchThePreviousWrite() async throws {
        let root = try workspace()
        let (package, _) = try writeSetup()
        let store = SiteCapabilityStore(
            capabilitiesRootURL: root.appendingPathComponent("caps"),
            historyStore: BrowserHistoryStore(databaseURL: root.appendingPathComponent("history.sqlite")),
            builtInPackages: [], pacing: .testing, transformEvaluator: { _, input in
                if input["mode"] == .string("build_fetch") {
                    return .object(["path": .string("/submit"), "method": .string("POST")])
                }
                return .null
            }
        )
        _ = try await store.install(package: package)
        let browser = driver()
        let plan = try await store.prepare(
            request: CapabilityPrepareRequest(key: String(repeating: "c", count: 64), capability: package.manifest.id, profile: "work"),
            driver: browser
        )
        let replacement = try CapabilityPackage(
            manifest: package.manifest, moduleSource: package.moduleSource + "\n// another version",
            fixtures: package.fixtures
        )
        await browser.setPromptHook { _ = try? await store.install(package: replacement) }
        do {
            _ = try await store.confirm(
                request: CapabilityConfirmRequest(planId: try XCTUnwrap(plan.planId), approve: true, promptInWindow: true),
                driver: browser
            )
            XCTFail("The approval survived a package change.")
        } catch let error as SiteCapabilityProblem {
            XCTAssertTrue(error.message.contains("changed"))
        }
        let active = try await store.inspect(id: package.manifest.id)
        XCTAssertEqual(active.revisionDigest, replacement.revisionDigest)
        let counters = await browser.counters()
        XCTAssertEqual(counters.promptApprovalCalls, 1)
        XCTAssertEqual(counters.postWarmFetchCalls, 0)
    }

    func testViewerErrorsAndInterruptedDispatchAreCountedSeparately() async throws {
        let (package, store) = try writeSetup()
        let browser = driver()
        let prepare = CapabilityPrepareRequest(
            key: String(repeating: "a", count: 64), capability: package.manifest.id, profile: "work"
        )
        let plan = try await store.prepare(request: prepare, driver: browser)
        let confirm = CapabilityConfirmRequest(planId: try XCTUnwrap(plan.planId), approve: true, promptInWindow: false)
        for signedOut in [true, false] {
            let different = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
                origin: origin, url: origin + "/", signedOut: signedOut, subject: "other", handle: "@other"
            ))
            do {
                _ = try await store.confirm(request: confirm, driver: different)
                XCTFail("A different viewer confirmed the write.")
            } catch is SiteCapabilityProblem {}
            let health = try await store.health(profile: "work")
            let row = try XCTUnwrap(health.first { $0.phase == .confirm })
            XCTAssertEqual(row.lastOutcome, signedOut ? .signIn : .wrongViewer)
            XCTAssertNil(row.successRate)
            XCTAssertEqual(row.attempts, 0)
        }
        await browser.setWarmFetchHook { throw CancellationError() }
        do {
            _ = try await store.confirm(request: confirm, driver: browser)
            XCTFail("Expected interruption after dispatch.")
        } catch is CancellationError {}
        let replay = try await store.prepare(request: prepare, driver: browser)
        XCTAssertEqual(replay.state, .unknown)
        let health = try await store.health(profile: "work")
        let row = try XCTUnwrap(health.first { $0.phase == .confirm })
        XCTAssertEqual(row.lastOutcome, .unknown)
        XCTAssertEqual(row.attempts, 1)
        XCTAssertEqual(row.successRate, 0)
        XCTAssertEqual(row.observations, 3)
    }

    func testUnknownWriteKeepsItsMinimumWaitAcrossServiceErrors() async throws {
        for (status, delay, wait) in [(503, nil, 60_000), (408, nil, 60_000), (403, nil, 60_000),
                                     (503, UInt64(105_000), 105_000)] {
            let time = OSAllocatedUnfairLock(initialState: UInt64(1_000))
            let (package, store) = try writeSetup(pacing: .standard, clock: { time.withLock { $0 } })
            let browser = driver()
            let plan = try await store.prepare(
                request: CapabilityPrepareRequest(key: String(repeating: "a", count: 64),
                                                  capability: package.manifest.id, profile: "work"),
                driver: browser
            )
            time.withLock { $0 += 2_000 }
            let stop = try XCTUnwrap(CapabilityHTTPStop(status: status, retryAfterMs: delay))
            await browser.setWarmFetchHook { throw stop }
            let confirmation = CapabilityConfirmRequest(planId: try XCTUnwrap(plan.planId), approve: true, promptInWindow: false)
            let result = try await store.confirm(request: confirmation, driver: browser)
            XCTAssertEqual(result.state, .unknown)
            XCTAssertEqual(result.reason, stop.reason)
            let rows = try await store.health(profile: "work")
            let row = try XCTUnwrap(rows.first { $0.phase == .confirm })
            XCTAssertEqual(row.retryAfterMs, UInt64(wait), "HTTP \(status)")
            XCTAssertEqual(row.attempts, 1)
            XCTAssertEqual(row.successRate, 0)
        }
    }

    func testWrite429KeepsTheFenceAndSkipsReadbackAndFallback() async throws {
        let (package, store) = try writeSetup()
        let browser = driver()
        await browser.configureWriteFaults(throwOnWarmFetch: false, warmFetchStatus: 429, readbackDomValue: .object([:]))
        let plan = try await store.prepare(
            request: CapabilityPrepareRequest(key: String(repeating: "a", count: 64), capability: package.manifest.id, profile: "work"),
            driver: browser
        )
        let confirmation = CapabilityConfirmRequest(planId: try XCTUnwrap(plan.planId), approve: true, promptInWindow: false)
        let result = try await store.confirm(request: confirmation, driver: browser)
        XCTAssertEqual(result.state, .unknown)
        XCTAssertEqual(result.reason, "rate_limited")
        do {
            _ = try await store.confirm(request: confirmation, driver: browser)
            XCTFail("Repeated a write after an ambiguous response.")
        } catch is SiteCapabilityProblem {}
        let counters = await browser.counters()
        XCTAssertEqual(counters.postWarmFetchCalls, 1)
        XCTAssertEqual(counters.readbackDomCalls, 0)
        XCTAssertEqual(counters.uiMacroCalls, 0)
        let health = try await store.health(profile: "work")
        XCTAssertEqual(health.first { $0.phase == .confirm }?.lastOutcome, .rateLimited)

        // The same visible viewer can have a different cookie in another profile.
        // That match can block a duplicate, never authorize it or release the original.
        let second = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin + "/", signedOut: false, subject: "different_session", handle: "@VIEWER"
        ))
        let next = try await store.prepare(
            request: CapabilityPrepareRequest(key: String(repeating: "b", count: 64), capability: package.manifest.id, profile: "other"),
            driver: second
        )
        do {
            _ = try await store.confirm(request: CapabilityConfirmRequest(
                planId: try XCTUnwrap(next.planId), approve: true, promptInWindow: false
            ), driver: second)
            XCTFail("The same viewer repeated the pending change through a different session.")
        } catch let refusal as SiteCapabilityProblem {
            XCTAssertTrue(refusal.message.contains(confirmation.planId))
        }
        let secondCounters = await second.counters()
        XCTAssertEqual(secondCounters.acquiredTabs, 1)
        XCTAssertEqual(secondCounters.postWarmFetchCalls, 0)
    }

    func testRecoveryUsesTheOriginalSiteWhenAnUpdatedPackageTargetsAnotherSite() async throws {
        let root = try workspace()
        let db = root.appendingPathComponent("history.sqlite")
        let package = try readPackage()
        let replacement = try readPackage(site: "https://elsewhere.test")
        func store(_ revision: CapabilityPackage) -> SiteCapabilityStore {
            SiteCapabilityStore(
                capabilitiesRootURL: root.appendingPathComponent("caps"),
                historyStore: BrowserHistoryStore(databaseURL: db), builtInPackages: [revision],
                pacing: .standard, transformEvaluator: Self.evaluator
            )
        }
        let upgraded = store(replacement)
        let browser = driver()
        let recovery = request(replacement, key: "a", recover: true)
        await browser.setWarmFetchHook {
            do {
                _ = try await upgraded.run(request: recovery, driver: browser)
                XCTFail("A new package fenced an active read on the previous site.")
            } catch is CapabilityDeferral {}
        }
        let completed = try await store(package).run(request: request(package, key: "a"), driver: browser)
        XCTAssertEqual(completed.state, .ok)
        let recovered = try await upgraded.run(request: recovery, driver: browser)
        XCTAssertEqual(recovered, completed)
        XCTAssertEqual(recovered.revisionDigest, package.revisionDigest)
    }

    func testUpgradeAcceptsEvidenceForTheExactPendingWriteButNeverDispatchesAnOldPlan() async throws {
        let root = try workspace()
        let db = root.appendingPathComponent("history.sqlite")
        let id = try CapabilityId(validating: "example.post.create@1")
        func catalog(_ version: Int, site: String) throws -> SiteCapabilityStore {
            let package = try CapabilityPackage(
                manifest: CapabilityManifest(
                    id: id, summary: "Submit a post.", allowedOrigins: [site],
                    safety: .writeConfirmed, rung1: Rung1Spec(warmFetchEnabled: true),
                    writeReadbackDomJS: "return {};"
                ),
                moduleSource: "export function transform(v) { return \(version); }",
                fixtures: [CapabilityFixture(name: "sample", mode: "verify_readback", rawPayload: .null, expectedOutput: .null)],
                source: .builtIn
            )
            return SiteCapabilityStore(
                capabilitiesRootURL: root.appendingPathComponent("caps"),
                historyStore: BrowserHistoryStore(databaseURL: db), builtInPackages: [package],
                pacing: .testing, transformEvaluator: { _, payload in
                    if payload["mode"] == .string("build_fetch") {
                        return .object(["path": .string("/submit"), "method": .string("POST")])
                    }
                    return .object(["status": .string("applied")])
                }
            )
        }
        let browser = driver()
        let before = try catalog(1, site: origin)
        func prepare(_ key: String, in catalog: SiteCapabilityStore) async throws -> String {
            let receipt = try await catalog.prepare(
                request: CapabilityPrepareRequest(key: String(repeating: key, count: 64), capability: id, profile: "work"),
                driver: browser
            )
            return try XCTUnwrap(receipt.planId)
        }
        func confirm(_ id: String) -> CapabilityConfirmRequest {
            CapabilityConfirmRequest(planId: id, approve: true, promptInWindow: false)
        }
        let pending = try await prepare("a", in: before)
        let untouched = try await prepare("b", in: before)
        await browser.configureWriteFaults(throwOnWarmFetch: true, warmFetchStatus: 200, readbackDomValue: .null)
        let unknown = try await before.confirm(request: confirm(pending), driver: browser)
        let evidence = CapabilityConfirmRequest(planId: pending, approve: false, promptInWindow: false, reconcileReadback: "applied")
        let moved = try catalog(2, site: "https://elsewhere.test")
        do {
            _ = try await moved.confirm(request: evidence, driver: browser)
            XCTFail("Cross-site evidence released a write.")
        } catch is SiteCapabilityProblem {}
        let after = try catalog(2, site: origin)
        let wrongViewer = SimulatedCapabilityHostDriver(snapshot: ViewerSubjectSnapshot(
            origin: origin, url: origin + "/", signedOut: false, subject: "other", handle: "@other"
        ))
        do {
            _ = try await after.confirm(request: evidence, driver: wrongViewer)
            XCTFail("A different viewer released the write.")
        } catch is SiteCapabilityProblem {}
        let report = try await after.health(profile: "work")
        XCTAssertEqual(report.first { $0.phase == .reconcile }?.lastOutcome, .wrongViewer)
        let settled = try await after.confirm(request: evidence, driver: browser)
        XCTAssertEqual(settled.state, .ok)
        XCTAssertEqual(settled.revisionDigest, unknown.revisionDigest)
        let beforeRejectedCall = await browser.counters()
        do {
            _ = try await after.confirm(request: confirm(untouched), driver: browser)
            XCTFail("The app dispatched an old approval.")
        } catch is SiteCapabilityProblem {}
        let afterRejectedCall = await browser.counters()
        XCTAssertEqual(beforeRejectedCall.acquiredTabs, afterRejectedCall.acquiredTabs)
        XCTAssertEqual(afterRejectedCall.postWarmFetchCalls, 1)
        let available = try await prepare("c", in: after)
        await browser.configureWriteFaults(throwOnWarmFetch: false, warmFetchStatus: 200, readbackDomValue: .null)
        let result = try await after.confirm(request: confirm(available), driver: browser)
        XCTAssertEqual(result.state, .ok)
    }

    func testOutOfRangeNumbersInProviderResponsesAndRequestsAreRejected() {
        for number in [Double(Int64.max), Double.greatestFiniteMagnitude, -1e40, .infinity, .nan, 1.5] {
            XCTAssertNil(JSONValue.double(number).intValue)
            XCTAssertNil(CapabilityHTTPStop.applicationError(in: .object(["error": .double(number)])))
        }
        XCTAssertEqual(JSONValue.double(Double(Int64.min)).intValue, Int64.min)
        XCTAssertEqual(JSONValue.double(429).intValue, 429)
    }
}
