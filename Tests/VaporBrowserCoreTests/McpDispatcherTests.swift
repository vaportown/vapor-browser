// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
@testable import VaporBrowserCore
import XCTest

/// In-memory `BrowserEngine` backed by `BrowserSessionLedger` for headless MCP testing.
actor MockBrowserEngine: BrowserEngine {
    private var ledger = BrowserSessionLedger()
    private(set) var tabAttempts = 0
    private(set) var clickAttempts = 0
    private(set) var pointerClicks: [ClickTarget] = []
    private(set) var submissions: [Bool] = []
    private var windowVisible = false
    private var diagnosticsByTab: [String: TabDiagnosticBuffer] = [:]
    private(set) var lastSnapshotSelector: String?
    private(set) var lastSnapshotMaxElements: Int?
    private(set) var lastScreenshotAnnotated: Bool = false
    private(set) var lastWaitTimeout: Double?
    private(set) var lastShowMessage: String?
    private(set) var lastShowWaited: Bool = false
    var nextHandoffStatus: String = "done"
    var waitShouldMatch: Bool = true

    private var screenshotData = "iVBORw0KGgr///8="

    func seedScreenshot(_ data: String) {
        screenshotData = data
    }

    func seedDiagnostic(tabId: String, entry: DiagnosticEntry) {
        var buf = diagnosticsByTab[tabId] ?? TabDiagnosticBuffer()
        buf.append(entry)
        diagnosticsByTab[tabId] = buf
    }

    func listTabs(profile: String?) async throws -> [BrowserTabInfo] {
        tabAttempts += 1
        return ledger.listTabs(profile: profile).map(BrowserTabInfo.init(record:))
    }

    func openTab(url: String, profile: String?) async throws -> BrowserTabInfo {
        try await openTab(url: url, profile: profile, ephemeral: false)
    }

    func openTab(url: String, profile: String?, ephemeral: Bool) async throws -> BrowserTabInfo {
        tabAttempts += 1
        let record = try ledger.openTab(
            profile: profile,
            url: url,
            title: "Loaded: \(url)",
            ephemeral: ephemeral
        )
        return BrowserTabInfo(tabId: record.tabId, profile: record.profile, url: record.url,
                              title: record.title, epoch: record.epoch,
                              sessionId: ephemeral ? nil : UUID().uuidString)
    }

    func navigate(tabId: String, url: String) async throws -> BrowserTabInfo {
        let record = try ledger.navigate(tabId: tabId, url: url)
        return BrowserTabInfo(record: record)
    }

    func snapshot(tabId: String) async throws -> PageSnapshot {
        try await snapshot(tabId: tabId, selector: nil, maxElements: nil)
    }

    func snapshot(tabId: String, selector: String?, maxElements: Int?) async throws -> PageSnapshot {
        guard let existing = ledger.tab(for: tabId) else {
            if ledger.closedTabs.contains(tabId) {
                throw SessionError.tabClosed(tabId: tabId)
            }
            throw SessionError.tabNotFound(tabId: tabId)
        }
        lastSnapshotSelector = selector
        lastSnapshotMaxElements = maxElements
        let allElements = [
            SnapshotElement(ref: "@e1", role: "button", name: "Sign in", selector: "#signin", tag: "button"),
            SnapshotElement(ref: "@e2", role: "textbox", name: "Email", selector: "input[name=\"email\"]", tag: "input", value: ""),
        ]
        let capped: [SnapshotElement]
        if let maxElements, maxElements < allElements.count {
            capped = Array(allElements.prefix(maxElements))
        } else {
            capped = allElements
        }
        let updated = try ledger.recordSnapshot(
            tabId: tabId,
            url: existing.url,
            title: "Page for \(existing.url)",
            refs: capped.map(\.ref)
        )
        return PageSnapshot(
            tabId: updated.tabId,
            profile: updated.profile,
            url: updated.url,
            title: updated.title,
            epoch: updated.epoch,
            elements: capped,
            textPreview: "Mock body for \(updated.url)",
            totalElementCount: allElements.count,
            diagnosticSummary: diagnosticsByTab[tabId]?.summaryLine()
        )
    }

    func pointerClick(tabId: String, target: ClickTarget) async throws -> String {
        clickAttempts += 1
        if case let .element(ref, epoch) = target {
            _ = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        }
        pointerClicks.append(target)
        return "Sent pointer events"
    }

    func clickXY(tabId: String, x: Double, y: Double) async throws -> String {
        clickAttempts += 1
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return "Clicked (\(x), \(y)) on \(tabId)"
    }

    func click(tabId: String, ref: String, epoch: UInt64) async throws -> BrowserActionResult {
        clickAttempts += 1
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        return BrowserActionResult(
            tabId: record.tabId,
            ref: ref,
            epoch: record.epoch,
            message: "Clicked \(ref) on \(record.tabId) at epoch \(record.epoch)"
        )
    }

    func type(tabId: String, ref: String, text: String, epoch: UInt64, submit: Bool) async throws -> BrowserActionResult {
        submissions.append(submit)
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        return BrowserActionResult(
            tabId: record.tabId,
            ref: ref,
            epoch: record.epoch,
            message: "Typed \(text.count) chars into \(ref) on \(record.tabId) (submit=\(submit))"
        )
    }

    func eval(tabId: String, expression: String) async throws -> BrowserEvalResult {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return BrowserEvalResult(tabId: tabId, value: .object(["evaluated": .string(expression)]))
    }

    func screenshot(tabId: String, path: String?) async throws -> BrowserScreenshotResult {
        try await screenshot(tabId: tabId, path: path, annotate: false)
    }

    func screenshot(tabId: String, path: String?, annotate: Bool) async throws -> BrowserScreenshotResult {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        lastScreenshotAnnotated = annotate
        return BrowserScreenshotResult(
            tabId: tabId,
            mimeType: "image/png",
            base64Data: screenshotData,
            savedPath: path
        )
    }

    func press(tabId: String, key: String) async throws -> String {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return "Pressed \(key) on \(tabId)"
    }

    func wait(tabId: String, selector: String?, text: String?, timeoutSecs: Double) async throws -> Bool {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        lastWaitTimeout = timeoutSecs
        return waitShouldMatch
    }

    func back(tabId: String) async throws -> String {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return "Navigated back on \(tabId)"
    }

    func reload(tabId: String) async throws -> String {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return "Reloaded \(tabId)"
    }

    func logs(tabId: String, clear: Bool) async throws -> [DiagnosticEntry] {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        let entries = diagnosticsByTab[tabId]?.entries() ?? []
        if clear {
            diagnosticsByTab[tabId]?.clear()
        }
        return entries
    }

    func closeTab(tabId: String) async throws -> BrowserTabInfo {
        let record = try ledger.closeTab(tabId: tabId)
        return BrowserTabInfo(record: record)
    }

    func showWindow(tabId: String?, visible: Bool) async throws -> String {
        windowVisible = visible
        return visible ? "Window shown" : "Window hidden"
    }

    func showWindow(tabId: String?, visible: Bool, message: String?) async throws -> String {
        lastShowMessage = message
        lastShowWaited = false
        return try await showWindow(tabId: tabId, visible: visible)
    }

    func awaitHandoff(tabId: String, token: String?, timeoutSecs: Double) async throws -> HandoffPoll {
        lastShowWaited = true
        windowVisible = false
        let tab = ledger.listTabs(profile: nil).first { $0.tabId == tabId }
        return HandoffPoll(status: nextHandoffStatus, tabId: tabId, url: tab?.url ?? "", title: tab?.title ?? "")
    }

    func showWindowAndWait(tabId: String?, message: String?) async throws -> HandoffResult {
        lastShowMessage = message
        lastShowWaited = true
        windowVisible = false
        let tabs = ledger.listTabs(profile: nil)
        let tab = tabId.flatMap { id in tabs.first(where: { $0.tabId == id }) } ?? tabs.last
        return HandoffResult(
            status: nextHandoffStatus,
            tabId: tab?.tabId ?? tabId ?? "",
            url: tab?.url ?? "",
            title: tab?.title ?? ""
        )
    }

    var workflowCalls: [DaemonCommand] = []

    func teachWorkflow(tabId: String, name: String) async throws -> JSONValue {
        workflowCalls.append(.teachWorkflow(tabId: tabId, name: name))
        return .object(["status": .string("saved")])
    }

    func listWorkflows(tabId: String) async throws -> JSONValue {
        workflowCalls.append(.listWorkflows(tabId: tabId))
        return .array([.string("demo")])
    }

    func runWorkflow(tabId: String, name: String, inputs: [String: String]) async throws -> JSONValue {
        workflowCalls.append(.runWorkflow(tabId: tabId, name: name, inputs: inputs))
        return .object(["status": .string("done")])
    }

    func setNextHandoffStatus(_ status: String) {
        nextHandoffStatus = status
    }

    func invariants() -> [String] {
        ledger.checkInvariants()
    }
}

final class McpDispatcherTests: XCTestCase {
    func testMcpResultsKeepAllContentAndOptionalFields() throws {
        for result: McpCallToolResult in [
            .text(""),
            .text("line 1\nline 2", isError: true),
            .init(content: [.text("File"), .image(base64Data: "dGVzdA==")], isError: false,
                  structuredContent: ["panelTabId": .string("tab_3")]),
        ] {
            XCTAssertEqual(result.json, try JSONValue.fromEncodable(result))
        }
    }

    func testScreenshotEncoderChecksEachLaneAndTheTail() {
        var input = [UInt8](repeating: UInt8(ascii: "x"), count: 47)
        for position in input.indices {
            for byte in UInt8.min...UInt8.max {
                input[position] = byte
                let safe = (0x23...0x7e).contains(byte) && byte != 0x5c
                XCTAssertEqual(input.withUnsafeBufferPointer(ScreenshotJSON.needsNoEscapes), safe,
                               "byte \(byte) at \(position)")
            }
            input[position] = UInt8(ascii: "x")
        }
    }

    func testScreenshotEncoderRequiresOneEmptyFieldAndALargeImage() {
        let body = String(repeating: "a+/0", count: 16_384)
        let frame = Data(#"{"data":""}"#.utf8)
        XCTAssertNil(ScreenshotJSON.encode(String(body.dropLast()), field: "data") { frame })
        XCTAssertEqual(ScreenshotJSON.encode(body, field: "data") { frame }, Data("{\"data\":\"\(body)\"}".utf8))
        for text in [#"{"mimeType":"image/png"}"#, #"{"data":"","extra":{"data":""}}"#] {
            XCTAssertNil(ScreenshotJSON.encode(body, field: "data") { Data(text.utf8) })
        }
    }

    func testLargeScreenshotsKeepBothWireFormatsAndEscapeNonImageData() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)
        let tab = await dispatcher.dispatchDaemonCommand(.openTab(url: "https://example.org", profile: nil))
        let id = try XCTUnwrap(tab.data?["tabId"]?.stringValue)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let request = McpRequest(id: .string("say \"data\":\"\" / 雪"), method: "tools/call", params: .object([
            "name": .string("browser_screenshot"),
            "arguments": .object(["tabId": .string(id), "path": .string("skip/\"file\"\n雪")])
        ]))
        let data = try encoder.encode(request)
        let block = String(repeating: "a+/0", count: 16_384)
        let command = DaemonCommand.screenshot(tabId: id, path: nil)
        for image in [String(block.dropLast()), block, block + "Zg==", block + "YWI=",
                      "\"\\" + block, block + "\n", block + "雪", block + "\u{0}"] {
            await engine.seedScreenshot(image)
            let rpc = try await dispatcher.encodedReply(to: command)
            let expected = await dispatcher.dispatchDaemonCommand(command)
            XCTAssertTrue(expected.ok)
            XCTAssertEqual(rpc, try encoder.encode(expected))

            let reply = await dispatcher.handle(request)
            let reference = try XCTUnwrap(reply)
            XCTAssertNil(reference.error)
            XCTAssertEqual(reference.result?["content"]?.arrayValue?.first?["data"]?.stringValue, image)
            let mcp = await dispatcher.handleJSON(data)
            XCTAssertEqual(mcp, try encoder.encode(reference))
        }
    }

    func testHTTPRepliesMatchInProcessValuesAndUseOneSnapshot() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let url = "https://example.org/items"
        let bytes = try await dispatcher.encodedReply(to: .openTab(url: url, profile: "work"))
        let opened = try JSONDecoder().decode(DaemonResult.self, from: bytes)
        let tab = try XCTUnwrap(opened.data?["tabId"]?.stringValue)
        await engine.seedDiagnostic(tabId: tab, entry: .init(timestampMs: 42, kind: .consoleError,
                                                             message: "Quoted \"雪\"", url: url, status: nil))
        for command: DaemonCommand in [
            .health, .listTabs(profile: nil), .logs(tabId: tab), .eval(tabId: tab, expression: "🚀"),
            .screenshot(tabId: tab, path: nil), .snapshot(tabId: "missing"),
        ] {
            let value = await dispatcher.dispatchDaemonCommand(command)
            let wire = try await dispatcher.encodedReply(to: command)
            if case .screenshot = command {
                let screenshot = JSONEncoder()
                screenshot.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                XCTAssertEqual(wire, try screenshot.encode(value))
                XCTAssertTrue(String(decoding: wire, as: UTF8.self).contains("iVBORw0KGgr///8="))
            } else {
                XCTAssertEqual(wire, try encoder.encode(value))
            }
        }
        let first = try await engine.snapshot(tabId: tab, selector: "main", maxElements: 1)
        let snapshot = try await dispatcher.encodedReply(to: .snapshot(tabId: tab, selector: "main", maxElements: 1))
        let expected = PageSnapshot(tabId: tab, profile: first.profile, url: first.url, title: first.title,
                                    epoch: first.epoch + 1, elements: first.elements, textPreview: first.textPreview,
                                    totalElementCount: first.totalElementCount, diagnosticSummary: first.diagnosticSummary)
        XCTAssertEqual(snapshot, try encoder.encode(DaemonResult.success(.fromEncodable(expected))))
        let stale = try await dispatcher.encodedReply(to: .click(tabId: tab, ref: "@e1", epoch: first.epoch))
        XCTAssertFalse(try JSONDecoder().decode(DaemonResult.self, from: stale).ok)
        let current = try await dispatcher.encodedReply(to: .click(tabId: tab, ref: "@e1", epoch: expected.epoch))
        XCTAssertTrue(try JSONDecoder().decode(DaemonResult.self, from: current).ok)
    }

    func testScreenCaptureReturnsBase64WithoutEscapesThroughMcpAndFileSave() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)
        let tab = await dispatcher.dispatchDaemonCommand(.openTab(url: "https://example.org", profile: "work"))
        let id = try XCTUnwrap(tab.data?["tabId"]?.stringValue)
        let request = Data(#"{"id":3,"jsonrpc":"2.0","method":"tools/call","params":{"name":"browser_screenshot","arguments":{"tabId":"\#(id)"}}}"#.utf8)
        let response = await dispatcher.handleJSON(request)
        let wire = try XCTUnwrap(response)
        var written: Data?
        let saved = McpClientScreenshot.saveImage(response: wire, to: "/tmp/screen.png") { data, _ in written = data }
        let expected = "iVBORw0KGgr///8="
        XCTAssertEqual(written, Data(base64Encoded: expected))
        for bytes in [wire, saved] {
            XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains(expected))
            let result = try JSONDecoder().decode(McpResponse.self, from: bytes)
            XCTAssertEqual(result.result?["content"]?.arrayValue?.first?["data"]?.stringValue, expected)
        }
    }

    func testLinkedOpenReportsOnlyMatchingPersistentTabs() async throws {
        let env = ["VAPOR_SESSION_ID": "wrapper", "VAPOR_TASK_ID": "task"]
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:7846/rpc"))
        let header = try XCTUnwrap(SessionBrowserClient.headerValue(for: url, environment: env))
        let client = try XCTUnwrap(SessionBrowserClient(loopback: true, headers: ["x-vapor-session": header]))
        let dispatcher = McpDispatcher(engine: MockBrowserEngine())
        let linked = dispatcher.forClient(client)
        let command = DaemonCommand.openTab(url: "https://example.org", profile: "work")
        let unrelated = await dispatcher.dispatchDaemonCommand(command)
        XCTAssertNil(unrelated.panelTabId)
        let opened = await linked.dispatchDaemonCommand(command)
        XCTAssertEqual(opened.panelTabId, "tab_2")
        XCTAssertEqual(opened.data?["tabId"], .string("tab_2"))
        let tool = await callTool(linked, id: 1, name: "browser_open",
                                  arguments: ["agentSessionID": .string("wrapper"), "profile": .string(" work ")])
        XCTAssertEqual(tool.structuredContent, ["panelTabId": .string("tab_3")])
        let visit = await callTool(linked, id: 4, name: "browser_open",
                                   arguments: ["url": .string("https://example.org/guide")])
        let fields = try XCTUnwrap(visit.structuredContent)
        XCTAssertEqual(Set(fields.keys), ["panelTabId", "historySessionId"])
        XCTAssertNotNil(fields["historySessionId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let privatePage = await callTool(linked, id: 5, name: "browser_open",
                                         arguments: ["url": .string("https://example.org/inbox")])
        XCTAssertNil(privatePage.structuredContent?["historySessionId"])
        for args: [String: JSONValue] in [
            ["ephemeral": .bool(true)], ["agentSessionID": .string("other")],
        ] {
            let ignored = await callTool(linked, id: 2, name: "browser_open", arguments: args)
            XCTAssertNil(ignored.structuredContent)
        }
        let invalid = await linked.dispatchDaemonCommand(.article(documentId: "tab_1"))
        XCTAssertFalse(invalid.ok)
        let unlinked = await dispatcher.dispatchDaemonCommand(.article(documentId: UUID().uuidString))
        XCTAssertFalse(unlinked.ok)
        let wire = try await linked.encodedReply(to: command)
        let result = try JSONDecoder().decode(DaemonResult.self, from: wire)
        XCTAssertNotNil(result.panelTabId)
        XCTAssertEqual(result.panelTabId, result.data?["tabId"]?.stringValue)
    }

    func testUnprotectedRemoteListenerRejectsHistoryOnBothTransports() async throws {
        let dispatcher = McpDispatcher(engine: MockBrowserEngine(), permitsLocalHistory: false)
        let command = DaemonCommand.searchHistory(query: "garden", profile: nil, desktop: true, limit: 5, offset: 0)
        let rpc = await dispatcher.dispatchDaemonCommand(command)
        XCTAssertFalse(rpc.ok)
        XCTAssertTrue(rpc.error?.contains("authenticated listener") == true)
        let mcp = await callTool(dispatcher, id: 1, name: "browser_history_search",
                                 arguments: ["query": .string("garden"), "desktop": .bool(true)])
        XCTAssertEqual(mcp.isError, true)
        XCTAssertTrue(mcp.content.first?.text?.contains("authenticated listener") == true)

        let capId = try CapabilityId(validating: "x.timeline.read@1")
        let key = String(repeating: "a", count: 64)
        for cmd in [
            DaemonCommand.profiles,
            .profileIcon(profile: "work", icon: "lab"),
            .sessions(profile: "work", session: nil, limit: 20, offset: 0),
            .opList(domain: nil),
            .opHealth(profile: "work"),
            .opRepair(package: BuiltInCapabilities.instagramFeedReadV1, base: key),
            .opRestore(id: capId, base: key),
            .opInspect(id: capId),
            .opTest(id: capId),
            .opRun(CapabilityRunRequest(key: key, capability: capId, profile: "work")),
            .opPrepare(CapabilityPrepareRequest(key: key, capability: capId, profile: "work")),
            .opConfirm(CapabilityConfirmRequest(planId: UUID().uuidString)),
        ] {
            let capRpc = await dispatcher.dispatchDaemonCommand(cmd)
            XCTAssertFalse(capRpc.ok, "Expected remote unauthenticated listener to refuse \(cmd)")
            XCTAssertTrue(capRpc.error?.contains("authenticated listener") == true)
        }
        for (toolName, toolArgs) in [
            ("browser_profiles", [String: JSONValue]()),
            ("browser_profile_icon", ["profile": .string("work"), "icon": .string("lab")]),
            ("browser_sessions", ["profile": .string("work")]),
            ("browser_op_list", [String: JSONValue]()),
            ("browser_op_health", ["profile": .string("work")]),
            ("browser_op_test", ["capability": .string("x.timeline.read@1")]),
            ("browser_op_run", ["capability": .string("x.timeline.read@1"), "profile": .string("work")]),
            ("browser_op_prepare", ["capability": .string("x.post.create@1"), "profile": .string("work")]),
        ] {
            let capMcp = await callTool(dispatcher, id: 2, name: toolName, arguments: toolArgs)
            XCTAssertEqual(capMcp.isError, true, "Expected remote unauthenticated listener to refuse \(toolName)")
            XCTAssertTrue(capMcp.content.first?.text?.contains("authenticated listener") == true)
        }
    }

    func testOperationHealthRequiresOneProfileAndExposesNoRepairTools() throws {
        let health = SiteCapabilityCommand.opHealth
        XCTAssertEqual(try health.command(["profile": .string("  work  ")]), .opHealth(profile: "work"))
        for invalid in [[String: JSONValue](), ["profile": .string(" ")], ["profile": .string("../work")],
                        ["profile": .string("work"), "domain": .string("x")], ["profile": .int(1)]] {
            XCTAssertThrowsError(try health.command(invalid))
        }
        let names = Set(SiteCapabilityCommand.allCases.map(\.toolName))
        XCTAssertTrue(names.isDisjoint(with: ["browser_op_repair", "browser_op_restore", "browser_op_install"]))
    }

    func testMalformedOperationArgumentsCannotDropRecoveryOrViewerChecks() throws {
        let key = String(repeating: "a", count: 64)
        let args: [String: JSONValue] = [
            "capability": .string("sample.posts.read@1"), "profile": .string("work"),
            "key": .string(key), "expectedSubject": .string("@reader"), "tabId": .string("tab_1"),
        ]
        for operation in [SiteCapabilityCommand.opRun, .opPrepare] {
            for field in ["key", "expectedSubject", "tabId", "attachments", "params"] {
                for invalid in [JSONValue.null, .string(" "), .int(1)] {
                    var input = args
                    input[field] = invalid
                    XCTAssertThrowsError(try operation.command(input), "\(operation) accepted \(field) = \(invalid)")
                }
            }
        }
        for (field, value) in [
            ("recover", JSONValue.string("true")), ("recover", .int(1)), ("recover", .null),
            ("maxRung", .bool(false)), ("maxRung", .string("")), ("maxRung", .null),
        ] {
            var input = args
            input[field] = value
            XCTAssertThrowsError(try SiteCapabilityCommand.opRun.command(input), "Accepted \(field) = \(value)")
        }
        var recovery = args
        recovery["recover"] = .bool(true)
        recovery["maxRung"] = .string("warm_fetch")
        let expected = try CapabilityRunRequest(
            key: key, capability: CapabilityId(validating: "sample.posts.read@1"), profile: "work",
            tabId: "tab_1", expectedSubject: "@reader", maxRung: .warmFetch, recover: true
        )
        XCTAssertEqual(try SiteCapabilityCommand.opRun.command(recovery), .opRun(expected))
        recovery.removeValue(forKey: "key")
        XCTAssertThrowsError(try SiteCapabilityCommand.opRun.command(recovery))
    }

    func testOperationAttachmentRejectsInvalidEncodingAndMissingDigestValue() throws {
        let encoded = Data([0xff, 0xd8, 0xff]).base64EncodedString()
        let media: [String: JSONValue] = [
            "filename": .string("sample.jpg"), "mimeType": .string("image/jpeg"), "dataBase64": .string(encoded),
        ]
        func prepare(_ fields: [String: JSONValue]) throws -> DaemonCommand {
            try SiteCapabilityCommand.opPrepare.command([
                "capability": .string("sample.post.create@1"), "profile": .string("work"),
                "attachments": .array([.object(fields)]),
            ])
        }
        guard case .opPrepare(let request) = try prepare(media) else { return XCTFail("Expected preparation") }
        XCTAssertEqual(request.attachments.map(\.dataBase64), [encoded])
        var corrupt = media
        corrupt["dataBase64"] = .string(encoded + "#")
        XCTAssertThrowsError(try prepare(corrupt))
        var incomplete = media
        incomplete["sha256"] = .null
        XCTAssertThrowsError(try prepare(incomplete))
    }

    func testPasskeyCommandsNeedALocalListenerAndAValidCredentialID() async throws {
        let remote = McpDispatcher(engine: MockBrowserEngine(), permitsLocalHistory: false)
        for command in [DaemonCommand.listPasskeys(profile: "work"), .deletePasskey(profile: "work", credentialId: "AQID")] {
            let result = await remote.dispatchDaemonCommand(command)
            XCTAssertFalse(result.ok)
            XCTAssertTrue(result.error?.contains("authenticated listener") == true)
        }
        let local = McpDispatcher(engine: MockBrowserEngine())
        let invalid = await local.dispatchDaemonCommand(.deletePasskey(profile: "work", credentialId: "a+b/"))
        XCTAssertFalse(invalid.ok)
        XCTAssertTrue(invalid.error?.contains("credential ID") == true)
        let unsupported = await local.dispatchDaemonCommand(.listPasskeys(profile: "work"))
        XCTAssertFalse(unsupported.ok)
        // The commands are CLI-only: no MCP tool names them.
        XCTAssertFalse(mcpToolDefinitions().contains { $0.name.contains("passkey") })
        let encoded = try JSONEncoder().encode(DaemonCommand.deletePasskey(profile: "work", credentialId: "AQID"))
        XCTAssertEqual(try JSONDecoder().decode(DaemonCommand.self, from: encoded), .deletePasskey(profile: "work", credentialId: "AQID"))
    }

    func testWorkflowCommandsUseSameTabAndInputsAcrossCLIAndMCP() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)
        let tab: JSONValue = .string("tab-7")
        let name: JSONValue = .string("demo")
        let inputs: JSONValue = .object(["input1": .string("two words")])
        let routes: [(WorkflowCommand, [String], [String: JSONValue], JSONValue)] = [
            (.teach, ["tab-7", "--as=demo"], ["tabId": tab, "name": name], .object(["status": .string("saved")])),
            (.capabilities, ["--url", "http://localhost:7000", "tab-7"], ["tabId": tab], .array([name])),
            (.run, ["tab-7", "demo", "--json", #"{"input1":"two words"}"#],
             ["tabId": tab, "name": name, "inputs": inputs], .object(["status": .string("done")])),
        ]
        let expected: [DaemonCommand] = [
            .teachWorkflow(tabId: "tab-7", name: "demo"),
            .listWorkflows(tabId: "tab-7"),
            .runWorkflow(tabId: "tab-7", name: "demo", inputs: ["input1": "two words"]),
        ]
        for ((command, argv, args, result), expectedCall) in zip(routes, expected) {
            let cli = try command.parseCLI(argv)
            XCTAssertEqual(cli, expectedCall)
            let wire = try JSONDecoder().decode(DaemonCommand.self, from: JSONEncoder().encode(cli))
            let daemon = await dispatcher.dispatchDaemonCommand(wire)
            XCTAssertEqual(daemon, .success(result))
            let tool = await callTool(dispatcher, id: 5, name: "browser_\(command.rawValue)", arguments: args)
            XCTAssertNil(tool.isError)
            let payload = try XCTUnwrap(tool.content.first?.text)
            XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)), result)
        }
        let calls = await engine.workflowCalls
        XCTAssertEqual(calls, expected.flatMap { [$0, $0] })
    }

    func testMalformedWorkflowArgumentsNeverReachEngine() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)
        let cases: [(WorkflowCommand, [String], [String: JSONValue])] = [
            (.teach, ["--as", "demo"], ["name": .string("demo")]),
            (.teach, ["t", "--as", "x", "--as", "y"], ["tabId": .string("t"), "name": .string("  ")]),
            (.capabilities, ["t", "--profile=other"], ["tabId": .string("t"), "profile": .string("other")]),
            (.run, ["t", "demo", "--json"], ["tabId": .string("t"), "name": .string("demo"), "inputs": .null]),
            (.run, ["t", "demo", "--json", #"{"n":1}"#],
             ["tabId": .string("t"), "name": .string("demo"), "inputs": .object(["n": .int(1)])]),
        ]
        for (command, argv, args) in cases {
            XCTAssertThrowsError(try command.parseCLI(argv))
            let response = await dispatcher.handle(McpRequest(id: .int(3), method: "tools/call", params: .object([
                "name": .string("browser_\(command.rawValue)"), "arguments": .object(args),
            ])))
            XCTAssertEqual(response?.error?.code, McpError.invalidParams)
        }
        let calls = await engine.workflowCalls
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(try WorkflowCommand.run.parseCLI(["t", "demo"]), .runWorkflow(tabId: "t", name: "demo", inputs: [:]))
    }

    func testClickRequiresOneCompleteTargetBeforeDispatch() async throws {
        let engine = MockBrowserEngine()
        let tab = try await engine.openTab(url: "https://example.invalid", profile: nil)
        let snapshot = try await engine.snapshot(tabId: tab.tabId)
        let dispatcher = McpDispatcher(engine: engine)
        let ref: [String: JSONValue] = ["ref": .string("@e1"), "epoch": .int(Int64(snapshot.epoch))]
        let stale: [String: JSONValue] = ["ref": .string("@e1"), "epoch": .int(0)]
        let point: [String: JSONValue] = ["x": .double(2.5), "y": .int(3)]
        let invalid: [[String: JSONValue]] = [
            [:], ["ref": .string("@e1")], ["epoch": .int(1)], ["x": .int(2)], ["y": .int(3)],
            ref.merging(point) { a, _ in a }, stale.merging(point) { a, _ in a },
            point.merging(["ref": .null]) { a, _ in a }, point.merging(["epoch": .int(1)]) { a, _ in a },
            ref.merging(["x": .int(2)]) { a, _ in a }, ["x": .double(.infinity), "y": .int(1)],
            ref.merging(["pointer": .string("true")]) { a, _ in a },
            point.merging(["pointer": .null]) { a, _ in a },
            ["x": .int(2), "pointer": .bool(true)], ["pointer": .bool(true), "epoch": .int(1)],
            ["ref": .string("@e1"), "epoch": .int(1), "x": .int(3), "y": .int(4), "pointer": .bool(true)],
        ]
        for target in invalid {
            let arguments = target.merging(["tabId": .string(tab.tabId)]) { a, _ in a }
            let response = await dispatcher.handle(McpRequest(id: .int(1), method: "tools/call", params: .object([
                "name": .string("browser_click"), "arguments": .object(arguments),
            ])))
            XCTAssertEqual(response?.error?.code, McpError.invalidParams, "\(target)")
        }
        let schema = try XCTUnwrap(mcpToolDefinitions().first { $0.name == "browser_click" }?.inputSchema)
        XCTAssertEqual(schema["minProperties"], .int(3))
        XCTAssertEqual(schema["maxProperties"], .int(4))
        XCTAssertEqual(schema["properties"]?["pointer"]?["type"], .string("boolean"))
        XCTAssertEqual(schema["dependentRequired"], .object([
            "ref": .array([.string("epoch")]), "epoch": .array([.string("ref")]),
            "x": .array([.string("y")]), "y": .array([.string("x")]),
        ]))
        let before = await engine.clickAttempts
        XCTAssertEqual(before, 0)
        for (index, target) in [ref, point, stale].enumerated() {
            let arguments = target.merging(["tabId": .string(tab.tabId)]) { a, _ in a }
            let result = await callTool(dispatcher, id: Int64(index), name: "browser_click", arguments: arguments)
            XCTAssertEqual(result.isError == true, target == stale)
            let attempts = await engine.clickAttempts
            XCTAssertEqual(attempts, index + 1)
        }
    }

    func testPointerClickIsExplicitAndNeverFallsBackToAFastClick() async throws {
        let engine = MockBrowserEngine()
        let tab = try await engine.openTab(url: "https://example.invalid", profile: nil)
        let snapshot = try await engine.snapshot(tabId: tab.tabId)
        let dispatcher = McpDispatcher(engine: engine)
        var args: [String: JSONValue] = [
            "tabId": .string(tab.tabId), "ref": .string("@e1"), "epoch": .int(Int64(snapshot.epoch)),
            "pointer": .bool(false),
        ]
        _ = await callTool(dispatcher, id: 1, name: "browser_click", arguments: args)
        args["pointer"] = .bool(true)
        _ = await callTool(dispatcher, id: 2, name: "browser_click", arguments: args)
        args["epoch"] = .int(0)
        let stale = await callTool(dispatcher, id: 3, name: "browser_click", arguments: args)
        XCTAssertEqual(stale.isError, true)
        let point = ClickTarget.point(x: 3, y: 4)
        _ = await callTool(dispatcher, id: 4, name: "browser_click", arguments: [
            "tabId": .string(tab.tabId), "x": .int(3), "y": .int(4), "pointer": .bool(true),
        ])
        _ = await dispatcher.dispatchDaemonCommand(.pointerClick(tabId: tab.tabId, target: point))
        let attempts = await engine.clickAttempts
        let pointers = await engine.pointerClicks
        XCTAssertEqual(attempts, 5)
        XCTAssertEqual(pointers, [.element(ref: "@e1", epoch: snapshot.epoch), point, point])
    }

    func testTypingRequiresAnUnambiguousSubmitOptionBeforeDispatch() async throws {
        let engine = MockBrowserEngine()
        let tab = try await engine.openTab(url: "https://example.invalid", profile: nil)
        let snapshot = try await engine.snapshot(tabId: tab.tabId)
        let dispatcher = McpDispatcher(engine: engine)
        let base: [String: JSONValue] = [
            "tabId": .string(tab.tabId), "ref": .string("@e1"),
            "text": .string("--submit"), "epoch": .int(Int64(snapshot.epoch)),
        ]
        let invalid: [[String: JSONValue]] = [
            ["submit": .string("false")], ["submit": .int(0)], ["submit": .null], ["submt": .bool(true)],
        ]
        for extra in invalid {
            let response = await dispatcher.handle(McpRequest(id: .int(1), method: "tools/call", params: .object([
                "name": .string("browser_type"), "arguments": .object(base.merging(extra) { a, _ in a }),
            ])))
            XCTAssertEqual(response?.error?.code, McpError.invalidParams)
        }
        let before = await engine.submissions
        XCTAssertTrue(before.isEmpty)
        for flag: JSONValue? in [nil, .bool(false), .bool(true)] {
            var args = base
            args["submit"] = flag
            let result = await callTool(dispatcher, id: 2, name: "browser_type", arguments: args)
            XCTAssertFalse(result.isError == true)
        }
        let after = await engine.submissions
        XCTAssertEqual(after, [false, false, true])
    }

    func testTypingDistinguishesAnExplicitClearFromMissingOrInvalidText() async throws {
        let engine = MockBrowserEngine()
        let tab = try await engine.openTab(url: "https://example.invalid", profile: nil)
        let snapshot = try await engine.snapshot(tabId: tab.tabId)
        let dispatcher = McpDispatcher(engine: engine)
        var args: [String: JSONValue] = [
            "tabId": .string(tab.tabId), "ref": .string("@e1"),
            "epoch": .int(Int64(snapshot.epoch)), "submit": .bool(true),
        ]
        for text: JSONValue? in [nil, .null, .int(0), .bool(false)] {
            args["text"] = text
            let response = await dispatcher.handle(McpRequest(id: .int(1), method: "tools/call", params: .object([
                "name": .string("browser_type"), "arguments": .object(args),
            ])))
            XCTAssertEqual(response?.error?.code, McpError.invalidParams)
        }
        let before = await engine.submissions
        XCTAssertTrue(before.isEmpty)
        args["text"] = .string("")
        for flag: JSONValue? in [nil, .bool(true)] {
            args["submit"] = flag
            let result = await callTool(dispatcher, id: 2, name: "browser_type", arguments: args)
            XCTAssertFalse(result.isError == true)
        }
        let after = await engine.submissions
        XCTAssertEqual(after, [false, true])
    }

    func testReadmeNamesEachMcpToolExactlyOnce() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let markdown = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        var names: [String] = []
        for row in markdown.split(separator: "\n") where row.hasPrefix("|") {
            let cells = row.split(separator: "|", omittingEmptySubsequences: false)
            guard cells.count > 3, cells[2].contains("`browser_") else { continue }
            // Some CLI rows group several tools. Preserve duplicates in the comparison.
            for match in cells[2].matches(of: /`(browser_[a-z0-9_]+)`/) {
                names.append(String(match.1))
            }
        }
        XCTAssertEqual(names.sorted(), mcpToolDefinitions().map(\.name).sorted())
    }

    func testFullMcpJsonRpcRoundTrip() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)

        // 1. initialize
        let initReq = McpRequest(id: .int(1), method: "initialize")
        let initResp = await dispatcher.handle(initReq)
        XCTAssertNotNil(initResp)
        XCTAssertNil(initResp?.error)
        XCTAssertEqual(initResp?.result?["serverInfo"]?["name"]?.stringValue, "vapor-browser")
        XCTAssertEqual(initResp?.result?["serverInfo"]?["version"]?.stringValue, VaporBrowserVersion.current)

        // 2. notifications/initialized (no response)
        let notifResp = await dispatcher.handle(McpRequest(id: nil, method: "notifications/initialized"))
        XCTAssertNil(notifResp)

        // 3. ping
        let pingResp = await dispatcher.handle(McpRequest(id: .string("p1"), method: "ping"))
        XCTAssertEqual(pingResp?.id, .string("p1"))
        XCTAssertNil(pingResp?.error)

        // 4. tools/list verifies the canonical tools
        let listResp = await dispatcher.handle(McpRequest(id: .int(2), method: "tools/list"))
        XCTAssertEqual(listResp?.result?["tools"], try JSONValue.fromEncodable(mcpToolDefinitions()))
        let repeated = await dispatcher.handle(McpRequest(id: .string("next"), method: "tools/list"))
        XCTAssertEqual(repeated?.id, .string("next"))
        XCTAssertEqual(repeated?.result, listResp?.result)
        let tools = listResp?.result?["tools"]?.arrayValue ?? []
        XCTAssertEqual(tools.count, 36)
        let toolNames = Set(tools.compactMap { $0["name"]?.stringValue })
        XCTAssertEqual(toolNames, [
            "browser_profiles",
            "browser_profile_icon",
            "browser_sessions",
            "browser_tabs",
            "browser_open",
            "browser_navigate",
            "browser_snapshot",
            "browser_click",
            "browser_type",
            "browser_eval",
            "browser_screenshot",
            "browser_press",
            "browser_wait",
            "browser_back",
            "browser_reload",
            "browser_logs",
            "browser_close",
            "browser_show_window",
            "browser_teach",
            "browser_capabilities",
            "browser_run",
            "browser_read",
            "browser_history_search",
            "browser_request_handoff",
            "browser_handoff_status",
            "browser_pick",
            "browser_context",
            "browser_scroll",
            "browser_op_list",
            "browser_op_health",
            "browser_op_run",
            "browser_op_prepare",
            "browser_op_test",
            "browser_presence",
            "browser_windows",
            "browser_await_handoff",
        ])

        // 5. browser_open
        let openResp = await callTool(
            dispatcher,
            id: 3,
            name: "browser_open",
            arguments: ["url": .string("https://example.com/login"), "profile": .string("work")]
        )
        XCTAssertNil(openResp.isError)
        XCTAssertTrue(openResp.content.first?.text?.contains("tab_1") == true)
        XCTAssertTrue(openResp.content.first?.text?.contains("profile: work") == true)

        // 6. browser_snapshot -> epoch 1
        let snapResp = await callTool(
            dispatcher,
            id: 4,
            name: "browser_snapshot",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(snapResp.isError)
        let snapText = snapResp.content.first?.text ?? ""
        XCTAssertTrue(snapText.contains("[tab_1 | profile: work | epoch: 1]"))
        XCTAssertTrue(snapText.contains("@e1 [button] \"Sign in\""))

        // 7. browser_type + browser_click at current epoch (1) succeed
        let typeResp = await callTool(
            dispatcher,
            id: 5,
            name: "browser_type",
            arguments: [
                "tabId": .string("tab_1"),
                "ref": .string("@e2"),
                "text": .string("alice@example.com"),
                "epoch": .int(1),
                "submit": .bool(false),
            ]
        )
        XCTAssertNil(typeResp.isError)

        let clickResp = await callTool(
            dispatcher,
            id: 6,
            name: "browser_click",
            arguments: [
                "tabId": .string("tab_1"),
                "ref": .string("@e1"),
                "epoch": .int(1),
            ]
        )
        XCTAssertNil(clickResp.isError)
        XCTAssertTrue(clickResp.content.first?.text?.contains("Clicked @e1") == true)

        // 8. browser_navigate increments epoch to 2 -> stale click at epoch 1 MUST fail closed
        let navResp = await callTool(
            dispatcher,
            id: 7,
            name: "browser_navigate",
            arguments: [
                "tabId": .string("tab_1"),
                "url": .string("https://example.com/dashboard"),
            ]
        )
        XCTAssertNil(navResp.isError)
        XCTAssertTrue(navResp.content.first?.text?.contains("epoch: 2") == true)

        let staleClickResp = await callTool(
            dispatcher,
            id: 8,
            name: "browser_click",
            arguments: [
                "tabId": .string("tab_1"),
                "ref": .string("@e1"),
                "epoch": .int(1),
            ]
        )
        XCTAssertEqual(staleClickResp.isError, true)
        XCTAssertTrue(staleClickResp.content.first?.text?.contains("Stale snapshot epoch") == true)
        XCTAssertTrue(staleClickResp.content.first?.text?.contains("browser_snapshot") == true)

        // 9. browser_eval, browser_screenshot, browser_show_window
        let evalResp = await callTool(
            dispatcher,
            id: 9,
            name: "browser_eval",
            arguments: ["tabId": .string("tab_1"), "expression": .string("document.title")]
        )
        XCTAssertNil(evalResp.isError)
        XCTAssertTrue(evalResp.content.first?.text?.contains("document.title") == true)

        let shotResp = await callTool(
            dispatcher,
            id: 10,
            name: "browser_screenshot",
            arguments: ["tabId": .string("tab_1"), "path": .string("/tmp/test.png")]
        )
        XCTAssertNil(shotResp.isError)
        XCTAssertEqual(shotResp.content.first?.type, "image")
        XCTAssertEqual(shotResp.content.first?.mimeType, "image/png")

        let winResp = await callTool(
            dispatcher,
            id: 11,
            name: "browser_show_window",
            arguments: ["tabId": .string("tab_1"), "visible": .bool(true)]
        )
        XCTAssertNil(winResp.isError)
        XCTAssertEqual(winResp.content.first?.text?.hasPrefix("Window shown Wait with browser_await_handoff and waitToken "), true)
        // MCP agents get the token as data, to pass to browser_await_handoff.
        let token = winResp.structuredContent?["waitToken"]?.stringValue
        XCTAssertNotNil(token.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(winResp.structuredContent?["tabId"], .string("tab_1"))
        XCTAssertEqual(winResp.structuredContent?["presentation"]?["mode"], .string("shown"))

        // Showing needs a tab; hiding without one hides every agent window.
        let noTab = await dispatcher.handle(McpRequest(id: .int(30), method: "tools/call", params: .object([
            "name": .string("browser_show_window"), "arguments": .object(["visible": .bool(true)]),
        ])))
        XCTAssertNil(noTab?.result)
        XCTAssertTrue(noTab?.error?.message.contains("tabId") == true)
        let hideAll = await callTool(dispatcher, id: 31, name: "browser_show_window", arguments: ["visible": .bool(false)])
        XCTAssertNil(hideAll.isError)
        XCTAssertEqual(hideAll.content.first?.text, "Window hidden")
        let presence = await callTool(dispatcher, id: 32, name: "browser_presence", arguments: [:])
        XCTAssertEqual(presence.isError, true, "An engine without presence says so")

        // 10. browser_close -> subsequent snapshot fails closed
        let closeResp = await callTool(
            dispatcher,
            id: 12,
            name: "browser_close",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(closeResp.isError)

        let afterCloseResp = await callTool(
            dispatcher,
            id: 13,
            name: "browser_snapshot",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertEqual(afterCloseResp.isError, true)
        XCTAssertTrue(afterCloseResp.content.first?.text?.contains("closed") == true)

        // Raw JSON round-trip & daemon command check
        let rawPayload = Data(#"{"jsonrpc":"2.0","id":99,"method":"ping"}"#.utf8)
        let rawReply = await dispatcher.handleJSON(rawPayload)
        XCTAssertNotNil(rawReply)
        let decodedReply = try JSONDecoder().decode(McpResponse.self, from: rawReply!)
        XCTAssertEqual(decodedReply.id, .int(99))
        XCTAssertNil(decodedReply.error)

        let health = await dispatcher.dispatchDaemonCommand(.health)
        XCTAssertTrue(health.ok)
        XCTAssertEqual(health.data?["status"]?.stringValue, "ok")

        let violations = await engine.invariants()
        XCTAssertTrue(violations.isEmpty, "Unexpected invariant violations: \(violations)")
    }

    func testV11ToolsAndDaemonCommands() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)

        _ = await callTool(
            dispatcher,
            id: 1,
            name: "browser_open",
            arguments: ["url": .string("https://example.com/app")]
        )
        await engine.seedDiagnostic(
            tabId: "tab_1",
            entry: DiagnosticEntry(
                timestampMs: 1000,
                kind: .consoleError,
                message: "TypeError: undefined",
                url: "https://example.com/app.js",
                status: nil
            )
        )

        // browser_snapshot with selector & max_elements
        let snapResp = await callTool(
            dispatcher,
            id: 2,
            name: "browser_snapshot",
            arguments: [
                "tabId": .string("tab_1"),
                "selector": .string("main"),
                "max_elements": .int(1),
            ]
        )
        XCTAssertNil(snapResp.isError)
        let snapText = snapResp.content.first?.text ?? ""
        XCTAssertTrue(snapText.contains("... 1 more elements (use --selector or --max-elements)"))
        XCTAssertTrue(snapText.contains("! 1 console error"))
        let capturedSelector = await engine.lastSnapshotSelector
        let capturedMax = await engine.lastSnapshotMaxElements
        XCTAssertEqual(capturedSelector, "main")
        XCTAssertEqual(capturedMax, 1)

        // browser_click with x/y coordinates
        let xyResp = await callTool(
            dispatcher,
            id: 3,
            name: "browser_click",
            arguments: [
                "tabId": .string("tab_1"),
                "x": .double(120.5),
                "y": .int(240),
            ]
        )
        XCTAssertNil(xyResp.isError)
        XCTAssertEqual(xyResp.content.first?.text, "Clicked (120.5, 240.0) on tab_1")

        // browser_press
        let pressResp = await callTool(
            dispatcher,
            id: 4,
            name: "browser_press",
            arguments: ["tabId": .string("tab_1"), "key": .string("Escape")]
        )
        XCTAssertNil(pressResp.isError)
        XCTAssertEqual(pressResp.content.first?.text, "Pressed Escape on tab_1")

        // browser_wait (matched)
        let waitResp = await callTool(
            dispatcher,
            id: 5,
            name: "browser_wait",
            arguments: [
                "tabId": .string("tab_1"),
                "selector": .string(".ready"),
                "text": .string("Loaded"),
                "timeout": .double(5.5),
            ]
        )
        XCTAssertNil(waitResp.isError)
        XCTAssertTrue(waitResp.content.first?.text?.contains("matched") == true)
        let waitTimeout = await engine.lastWaitTimeout
        XCTAssertEqual(waitTimeout, 5.5)

        // browser_back & browser_reload
        let backResp = await callTool(
            dispatcher,
            id: 6,
            name: "browser_back",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(backResp.isError)
        XCTAssertEqual(backResp.content.first?.text, "Navigated back on tab_1")

        let reloadResp = await callTool(
            dispatcher,
            id: 7,
            name: "browser_reload",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(reloadResp.isError)
        XCTAssertEqual(reloadResp.content.first?.text, "Reloaded tab_1")

        // browser_screenshot with annotate: true
        let shotResp = await callTool(
            dispatcher,
            id: 8,
            name: "browser_screenshot",
            arguments: ["tabId": .string("tab_1"), "annotate": .bool(true)]
        )
        XCTAssertNil(shotResp.isError)
        let wasAnnotated = await engine.lastScreenshotAnnotated
        XCTAssertTrue(wasAnnotated)

        // browser_logs (read without clearing, then clear)
        let logsResp1 = await callTool(
            dispatcher,
            id: 9,
            name: "browser_logs",
            arguments: ["tabId": .string("tab_1"), "clear": .bool(false)]
        )
        XCTAssertNil(logsResp1.isError)
        XCTAssertTrue(logsResp1.content.first?.text?.contains("TypeError: undefined") == true)

        let logsResp2 = await callTool(
            dispatcher,
            id: 10,
            name: "browser_logs",
            arguments: ["tabId": .string("tab_1"), "clear": .bool(true)]
        )
        XCTAssertNil(logsResp2.isError)
        XCTAssertTrue(logsResp2.content.first?.text?.contains("TypeError: undefined") == true)

        let logsResp3 = await callTool(
            dispatcher,
            id: 11,
            name: "browser_logs",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(logsResp3.isError)
        XCTAssertEqual(logsResp3.content.first?.text, "No diagnostic logs.")

        // DaemonCommand dispatch for new commands
        let cmdXY = await dispatcher.dispatchDaemonCommand(.clickXY(tabId: "tab_1", x: 10, y: 20))
        XCTAssertTrue(cmdXY.ok)
        let cmdPress = await dispatcher.dispatchDaemonCommand(.press(tabId: "tab_1", key: "Enter"))
        XCTAssertTrue(cmdPress.ok)
        let cmdWait = await dispatcher.dispatchDaemonCommand(.wait(tabId: "tab_1", selector: ".ok", text: nil, timeoutSecs: 2.0))
        XCTAssertTrue(cmdWait.ok)
        XCTAssertEqual(cmdWait.data?["matched"]?.boolValue, true)
        let cmdBack = await dispatcher.dispatchDaemonCommand(.back(tabId: "tab_1"))
        XCTAssertTrue(cmdBack.ok)
        let cmdReload = await dispatcher.dispatchDaemonCommand(.reload(tabId: "tab_1"))
        XCTAssertTrue(cmdReload.ok)
        let cmdLogs = await dispatcher.dispatchDaemonCommand(.logs(tabId: "tab_1", clear: false))
        XCTAssertTrue(cmdLogs.ok)
        XCTAssertEqual(cmdLogs.data?.arrayValue?.count, 0)
    }

    func testInvalidTabArgumentsFailBeforeReachingTheEngine() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)
        for name in ["browser_tabs", "browser_open"] {
            let invalid: [JSONValue] = [
                .array([]), .null, .object(["profile": .array([.string("work")])]),
                .object(["profile": .string("bad/name")]), .object(["proflie": .string("work")]),
            ]
            let extra: [JSONValue] = name == "browser_tabs" ? [.object(["ephemeral": .bool(true)])] : [
                .object(["ephemereal": .bool(true)]), .object(["ephemeral": .string("true")]),
                .object(["url": .bool(true)]), .object(["reason": .null]), .object(["agentSessionID": .int(1)]),
                .object(["profile": .string("ephemeral:tab_1")]),
            ]
            for args in invalid + extra {
                let request = McpRequest(id: .int(1), method: "tools/call",
                                         params: .object(["name": .string(name), "arguments": args]))
                let response = await dispatcher.handle(request)
                XCTAssertEqual(response?.error?.code, McpError.invalidParams, "\(name) \(args)")
            }
        }
        let listed = await dispatcher.dispatchDaemonCommand(.listTabs(profile: "bad/name"))
        XCTAssertFalse(listed.ok)
        let attempts = await engine.tabAttempts
        XCTAssertEqual(attempts, 0)
    }

    func testEphemeralOpenAndBackwardCompatibleDaemonCommandDecoding() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)

        // browser_open with ephemeral: true creates an isolated ephemeral:<tabId> tab.
        let openEph = await callTool(
            dispatcher,
            id: 1,
            name: "browser_open",
            arguments: [
                "url": .string("https://ephemeral.example"),
                "ephemeral": .bool(true),
            ]
        )
        XCTAssertNil(openEph.isError)
        XCTAssertTrue(openEph.content.first?.text?.contains("profile: ephemeral:tab_1") == true)

        // browser_open with both profile and ephemeral: true returns invalidParams JSON-RPC error.
        let conflictReq = McpRequest(
            id: .int(2),
            method: "tools/call",
            params: .object([
                "name": .string("browser_open"),
                "arguments": .object([
                    "url": .string("https://example.com"),
                    "profile": .string("work"),
                    "ephemeral": .bool(true),
                ]),
            ])
        )
        let conflictResp = await dispatcher.handle(conflictReq)
        XCTAssertEqual(conflictResp?.error?.code, McpError.invalidParams)

        // Backward-compatible decoding: older clients omit the "ephemeral" key.
        let legacyJSON = Data(#"{"openTab":{"url":"https://legacy.example","profile":"work"}}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(DaemonCommand.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy, .openTab(url: "https://legacy.example", profile: "work", ephemeral: nil))

        let legacyDispatch = await dispatcher.dispatchDaemonCommand(decodedLegacy)
        XCTAssertTrue(legacyDispatch.ok)
        XCTAssertEqual(legacyDispatch.data?["profile"]?.stringValue, "work")

        // New clients can pass "ephemeral": true.
        let ephJSON = Data(#"{"openTab":{"url":"https://new.example","ephemeral":true}}"#.utf8)
        let decodedEph = try JSONDecoder().decode(DaemonCommand.self, from: ephJSON)
        XCTAssertEqual(decodedEph, .openTab(url: "https://new.example", profile: nil, ephemeral: true))

        let ephDispatch = await dispatcher.dispatchDaemonCommand(decodedEph)
        XCTAssertTrue(ephDispatch.ok)
        XCTAssertTrue(ephDispatch.data?["profile"]?.stringValue?.hasPrefix("ephemeral:") == true)
    }

    func testShowWindowHandoffMessageWaitAndCodable() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)

        _ = await callTool(
            dispatcher,
            id: 1,
            name: "browser_open",
            arguments: ["url": .string("https://dash.cloudflare.com"), "profile": .string("work")]
        )

        // 1. Round-trip encode/decode DaemonCommand.showWindow with message & wait.
        let showCmd = DaemonCommand.showWindow(
            tabId: "tab_1",
            visible: true,
            message: "Sign in as benzguo, then click Done",
            wait: true
        )
        let encoded = try JSONEncoder().encode(showCmd)
        let decoded = try JSONDecoder().decode(DaemonCommand.self, from: encoded)
        XCTAssertEqual(decoded, showCmd)

        // 2. Backward-compatible decoding when older clients omit message & wait.
        let legacyJSON = Data(#"{"showWindow":{"tabId":"tab_1","visible":true}}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(DaemonCommand.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy, .showWindow(tabId: "tab_1", visible: true, message: nil, wait: nil))

        // 3. DaemonCommand dispatch with wait: true returns structured HandoffResult JSON.
        let waitRes = await dispatcher.dispatchDaemonCommand(showCmd)
        XCTAssertTrue(waitRes.ok)
        XCTAssertEqual(waitRes.data?["status"]?.stringValue, "done")
        XCTAssertEqual(waitRes.data?["tabId"]?.stringValue, "tab_1")
        XCTAssertEqual(waitRes.data?["url"]?.stringValue, "https://dash.cloudflare.com")
        XCTAssertEqual(waitRes.data?["title"]?.stringValue, "Loaded: https://dash.cloudflare.com")
        let capturedMessage = await engine.lastShowMessage
        let capturedWaited = await engine.lastShowWaited
        XCTAssertEqual(capturedMessage, "Sign in as benzguo, then click Done")
        XCTAssertTrue(capturedWaited)

        // 4. MCP browser_show_window with message + wait returns structured JSON (cancelled path).
        await engine.setNextHandoffStatus("cancelled")
        let mcpWaitResp = await callTool(
            dispatcher,
            id: 2,
            name: "browser_show_window",
            arguments: [
                "tabId": .string("tab_1"),
                "message": .string("Complete 2FA for benzguo, then click Done"),
                "wait": .bool(true),
            ]
        )
        XCTAssertNil(mcpWaitResp.isError)
        let jsonText = mcpWaitResp.content.first?.text ?? ""
        let handoff = try JSONDecoder().decode(HandoffResult.self, from: Data(jsonText.utf8))
        XCTAssertEqual(handoff.status, "cancelled")
        XCTAssertEqual(handoff.tabId, "tab_1")
        XCTAssertEqual(handoff.url, "https://dash.cloudflare.com")

        // 5. Verify tools/list schema exposes message & wait on browser_show_window.
        let listResp = await dispatcher.handle(McpRequest(id: .int(3), method: "tools/list"))
        let tools = listResp?.result?["tools"]?.arrayValue ?? []
        let showTool = tools.first { $0["name"]?.stringValue == "browser_show_window" }
        let props = showTool?["inputSchema"]?["properties"]?.objectValue
        XCTAssertNotNil(props?["message"])
        XCTAssertNotNil(props?["wait"])
    }

    private func callTool(
        _ dispatcher: McpDispatcher,
        id: Int64,
        name: String,
        arguments: [String: JSONValue]
    ) async -> McpCallToolResult {
        let req = McpRequest(
            id: .int(id),
            method: "tools/call",
            params: .object([
                "name": .string(name),
                "arguments": .object(arguments),
            ])
        )
        guard let resp = await dispatcher.handle(req),
              let resultValue = resp.result,
              let data = try? JSONEncoder().encode(resultValue),
              let decoded = try? JSONDecoder().decode(McpCallToolResult.self, from: data)
        else {
            XCTFail("Failed to decode McpCallToolResult for tool \(name)")
            return .text("decode failure", isError: true)
        }
        return decoded
    }
}
