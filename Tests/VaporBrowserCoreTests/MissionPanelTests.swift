// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

final class MissionPanelTests: XCTestCase {
    private let endpoint = URL(string: "http://127.0.0.1:7846/rpc")!
    private let session = "mission-run-a"
    private let context = ["panel", "context"]
    private let read = ["panel", "read", "--json-stdin"]
    private let write = ["panel", "set", "--json-stdin"]
    private let subject: JSONValue = .object(["kind": .string("mission"), "host_id": .string("local"),
                                              "id": .string("sample")])
    private let forum: JSONValue = .object(["id": .string("forum"), "app": .string("forum"),
                                            "title": .string("Forum"), "pinned": .bool(true)])

    private func client(task: String? = "mission-run-a", _ call: @escaping SessionPanel.Call) throws -> SessionPanel {
        var env = ["VAPOR_SESSION_ID": session, "VAPOR_SESSION_TOKEN": "fixture"]
        env["VAPOR_TASK_ID"] = task
        return try XCTUnwrap(SessionPanel(endpoint: endpoint, environment: env, call: call))
    }

    private func reply(_ mission: JSONValue?, wrapper: String = "mission-run-a",
                       task: String = "mission-run-a", host: String = "local") -> JSONValue {
        let pass: JSONValue = .object(["kind": .string("session"), "id": .string(task), "host_id": .string(host),
                                       "revision": .int(5), "tabs": .array([forum])])
        var fields: [String: JSONValue] = ["panel": pass, "session_id": .string(wrapper), "title": .string("Pass")]
        fields["mission_panel"] = mission
        return .object(fields)
    }

    private func panel(_ revision: Int64, tabs: [JSONValue] = []) -> JSONValue {
        .object(["kind": .string("mission"), "host_id": .string("local"), "id": .string("sample"),
                 "revision": .int(revision), "tabs": .array(tabs)])
    }

    private func replace(_ fields: JSONValue, _ key: String, _ value: JSONValue) -> JSONValue {
        var data = fields.objectValue ?? [:]
        data[key] = value
        return .object(data)
    }

    // spec[verify view.browser.pin] spec[verify field.agent.own-session-only]
    func testOpeningATabPinsOnlyTheActiveMissionAndPreservesConcurrentEdits() throws {
        for task in [session, nil] {
            var calls: [[String]] = []
            var sets = 0
            let api = try client(task: task) { [self] args, input in
                calls.append(args)
                if args == context {
                    XCTAssertNil(input)
                    return reply(subject)
                }
                if args == read {
                    XCTAssertEqual(input, subject)
                    return sets == 0 ? panel(0) : panel(1, tabs: [forum])
                }
                XCTAssertEqual(args, write)
                let body = try XCTUnwrap(input)
                let tab: JSONValue = .object(["id": .string("browser-tab_17"), "app": .string("browser"),
                                              "target": .string("tab_17"), "title": .string("Browser"),
                                              "pinned": .bool(true)])
                let expected = panel(Int64(sets), tabs: sets == 0 ? [tab] : [forum, tab])
                XCTAssertEqual(body, replace(expected, "focus", .string("browser-tab_17")))
                sets += 1
                if sets == 1 { throw WorkflowProblem("conflict") }
                return replace(body, "revision", .int(2))
            }
            XCTAssertTrue(api.pinBrowser(tabId: "tab_17"))
            XCTAssertEqual(calls, [context, read, write, context, read, write])
        }
    }

    // spec[verify field.agent.own-session-only]
    func testUntrustedSubjectsOrExpiredContextNeverDowngradeToSession() throws {
        let invalid = [JSONValue.null, .string("sample"), replace(subject, "kind", .string("session")),
                       replace(subject, "host_id", .string("another")), replace(subject, "extra", .bool(true))]
            + ["", ".", "..", session, "a/b", "x\n", "https://example.org", String(repeating: "s", count: 257)]
                .map { replace(subject, "id", .string($0)) }
        let stale = [reply(subject, wrapper: "previous"), reply(subject, task: "previous"),
                     reply(subject, host: "other"), JSONValue.null]
        for response in stale + invalid.map({ reply($0) }) {
            let api = try client { [self] args, _ in
                XCTAssertEqual(args, context)
                return response
            }
            XCTAssertFalse(api.pinBrowser(tabId: "tab_17"))
        }
        let wrongTask = try client(task: "previous") { [self] args, _ in
            XCTAssertEqual(args, context)
            return reply(subject, task: "previous")
        }
        XCTAssertFalse(wrongTask.pinBrowser(tabId: "tab_17"))
        let revoked = try client { [self] args, _ in
            XCTAssertEqual(args, context)
            throw WorkflowProblem("Pass ended")
        }
        XCTAssertFalse(revoked.pinBrowser(tabId: "tab_17"))
    }

    // spec[verify view.browser.pin] spec[verify field.agent.own-session-only]
    func testNoRetryAcrossPassMissionOrHostReplacement() throws {
        let other = replace(subject, "id", .string("other"))
        let moved = replace(subject, "host_id", .string("other"))
        let replacements: [JSONValue?] = [
            nil, reply(nil), reply(other), reply(moved, host: "other"), reply(subject, wrapper: "new", task: "new"),
        ]
        for replacement in replacements {
            var calls: [[String]] = []
            let api = try client { [self] args, _ in
                calls.append(args)
                if calls.count == 1 { return reply(subject) }
                if args == read { return panel(1) }
                if args == context, let replacement { return replacement }
                throw WorkflowProblem("Unavailable")
            }
            XCTAssertFalse(api.pinBrowser(tabId: "tab_17"))
            XCTAssertEqual(calls, [context, read, write, context])
        }
    }

    func testReadAndAcknowledgmentCannotSubstituteAnotherPanel() throws {
        for invalid in [("host_id", JSONValue.string("other")), ("id", .string("other")),
                        ("kind", .string("session")), ("revision", .int(-1)), ("tabs", .null)] {
            for refuseRead in [true, false] {
                var calls: [[String]] = []
                let api = try client { [self] args, input in
                    calls.append(args)
                    if args == context { return reply(subject) }
                    if args == read && !refuseRead { return panel(0) }
                    let target = args == read ? panel(0) : try replace(XCTUnwrap(input), "revision", .int(1))
                    return replace(target, invalid.0, invalid.1)
                }
                XCTAssertFalse(api.pinBrowser(tabId: "tab_17"))
                XCTAssertEqual(calls, refuseRead ? [context, read] : [context, read, write])
            }
        }
    }

    func testRefusedReadAndOlderRevisionStopThePin() throws {
        for denied in [true, false] {
            var calls: [[String]] = []
            let api = try client { [self] args, _ in
                calls.append(args)
                if args == context { return reply(subject) }
                if args == read && !denied { return panel(calls.count == 2 ? 7 : 6) }
                throw WorkflowProblem("Permission expired")
            }
            XCTAssertFalse(api.pinBrowser(tabId: "tab_17"))
            XCTAssertEqual(calls, denied ? [context, read] : [context, read, write, context, read])
        }
    }

    func testExistingPinAndManualUnpinDoNotRearrangeTheMission() throws {
        for pinned in [true, false] {
            let api = try client { [self] args, _ in
                if args == context { return reply(subject) }
                XCTAssertEqual(args, read)
                return panel(7, tabs: [forum, .object(["id": .string("custom"), "title": .string("Map"),
                    "app": .string("browser"), "target": .string("tab_17"), "pinned": .bool(pinned)])])
            }
            XCTAssertEqual(api.pinBrowser(tabId: "tab_17"), pinned)
        }
    }

    // spec[verify view.browser.pin]
    func testAnOpenChecksForPanelsWithoutTryingACommandThatLeftVapor() throws {
        let session = ["VAPOR_SESSION_ID": "demo", "VAPOR_SESSION_CREDENTIAL": "fixture"]
        let read = "  vapor panel read [--json-stdin] | set --json-stdin   Read or arrange conversation tabs\n"
        let links = "  vapor links save|read|list|search|choices|edit|keep|forget --json-stdin\n"
        let rex = "  vapor [--here]                          Open Vapor's screen\n"
        var calls: [[String]] = []
        func check(_ help: String, save: Bool = false, outside: Bool = false) -> SessionPanel? {
            calls = []
            return SessionPanel.installed(endpoint: endpoint, environment: outside ? [:] : session, saving: save) { args, body in
                calls.append(args)
                XCTAssertNil(body)
                return Data(help.utf8)
            }
        }
        XCTAssertNil(check(read, outside: true))
        XCTAssertEqual(calls, [])
        for help in ["", rex, "No panel here", links, "  vapor panel read"] {
            XCTAssertNil(check(help))
            XCTAssertEqual(calls, [["--help"]])
        }
        XCTAssertNil(check(read, save: true))
        XCTAssertNotNil(check(read + links, save: true))
        XCTAssertNotNil(check(read + "  vapor panel context   Read this session\n"))
        XCTAssertNil(SessionPanel.installed(endpoint: endpoint, environment: session, saving: false) { _, _ in
            throw CancellationError()
        })
    }

    func testOnlyTheLegacyPanelCommandEnablesCompatibility() {
        let usage = "  vapor panel read [--json-stdin] | set --json-stdin   Read or arrange conversation tabs\n"
        XCTAssertTrue(SessionPanel.lacksContextCommand(Data(usage.utf8)))
        for help in ["", "permission denied", "vapor panel read", usage + "  vapor panel context   Read this session"] {
            XCTAssertFalse(SessionPanel.lacksContextCommand(Data(help.utf8)))
        }
    }
}
