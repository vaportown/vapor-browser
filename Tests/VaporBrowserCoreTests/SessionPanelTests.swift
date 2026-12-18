// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest

@testable import VaporBrowserCore

final class SessionPanelTests: XCTestCase {
    func testNoMailboxOrAccessAddressesAndNoEmptyOrOversizedPage() throws {
        for raw in [
            "https://example.org/mail", "https://example.org/story?token=omit",
            "https://example.org/story#omit", "file:///private/story", "https://a:b@example.org/story",
        ] {
            XCTAssertNil(SessionArticle.source(try XCTUnwrap(URL(string: raw))))
        }
        let address = try XCTUnwrap(URL(string: "https://example.org/guide"))
        for text in [#"{"title":"No content","markdown":" "}"#, String(repeating: "a", count: 1024 * 1024 + 1)] {
            XCTAssertNil(SessionArticle(documentId: UUID().uuidString, address: address, extraction: text))
        }
    }

    func testWrapperLinkWorksOnlyWithItsSessionAndNeverGoesToBrowser() throws {
        var environment = ["VAPOR_SESSION_LINK_CREDENTIAL": "opaque-link"]
        XCTAssertNil(SessionPanel(endpoint: endpoint, environment: environment) { _, _ in .null })
        environment["VAPOR_SESSION_ID"] = "wrapper"
        XCTAssertNotNil(SessionPanel(endpoint: endpoint, environment: environment) { _, _ in .null })
        let header = try XCTUnwrap(SessionBrowserClient.headerValue(for: endpoint, environment: environment))
        let data = try XCTUnwrap(Data(base64Encoded: header))
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: data), ["sessionId": "wrapper"])
        environment["VAPOR_SESSION_LINK_CREDENTIAL"] = " "
        XCTAssertNil(SessionPanel(endpoint: endpoint, environment: environment) { _, _ in .null })
    }

    func testTitleByteLimitAfterURLNormalization() throws {
        let address = try XCTUnwrap(URL(string: "https://example.org/article"))
        let title = "https://example.org/" + String(repeating: "海", count: 100)
        let text = #"{"title":"\#(title)","markdown":"Some text."}"#
        XCTAssertNil(SessionArticle(documentId: UUID().uuidString, address: address, extraction: text))
    }

    func testPanelTabIDsDoNotChangeProfileStoreIdentity() throws {
        var ledger = BrowserSessionLedger()
        let a = try ledger.openTab(profile: "work")
        let b = try ledger.openTab(profile: " work ")
        let c = try ledger.openTab(profile: "staging")
        let temporary = try ledger.openTab(profile: nil, ephemeral: true)
        XCTAssertNotEqual(a.tabId, b.tabId)
        XCTAssertEqual(StoreId.uuid(for: a.profile), StoreId.uuid(for: b.profile))
        XCTAssertEqual(StoreId.uuid(for: a.profile).uuidString.lowercased(), "de2a5a12-2783-5375-a7f5-34c4851edb56")
        XCTAssertEqual(StoreId.uuid(for: c.profile).uuidString.lowercased(), "9dca83de-eb37-5460-8387-b4b4a6bfdc5e")
        XCTAssertTrue(StoreId.isEphemeralProfile(temporary.profile))
    }

    private let endpoint = URL(string: "http://127.0.0.1:7846/rpc")!
    private let agent = ["VAPOR_SESSION_ID": "session", "VAPOR_SESSION_CREDENTIAL": "fixture", "VAPOR_TASK_ID": "task"]
    private let forum = JSONValue.object([
        "id": .string("one"), "title": .string("Road map"),
        "app": .string("forum"), "pinned": .bool(true),
    ])
    private func panel(_ revision: Int64, tabs: [JSONValue] = []) -> JSONValue {
        .object([
            "kind": .string("session"), "host_id": .string("home"), "id": .string("task"),
            "revision": .int(revision), "tabs": .array(tabs),
        ])
    }

    // spec[verify field.agent.own-session-only]
    func testNoPersonFallbackAndNoCrossTaskPin() throws {
        for environment in [
            [:], ["VAPOR_SESSION_TOKEN": "fixture"], ["VAPOR_SESSION_ID": "session"],
            ["VAPOR_SESSION_ID": "session", "VAPOR_AUTH_TOKEN": "person"],
            ["VAPOR_SESSION_ID": "session", "VAPOR_SESSION_TOKEN": " "],
        ] {
            XCTAssertNil(SessionPanel(endpoint: endpoint, environment: environment) { _, _ in .null })
        }
        let remote = URL(string: "http://example.org:7846/rpc")!
        XCTAssertNil(SessionPanel(endpoint: remote, environment: agent) { _, _ in .null })
        var calls = 0
        let client = try XCTUnwrap(
            SessionPanel(endpoint: endpoint, environment: agent) { args, _ in
                calls += 1
                XCTAssertEqual(args, ["panel", "context"])
                let other = JSONValue.object([
                    "kind": .string("session"), "id": .string("other"), "host_id": .string("home"),
                    "revision": .int(1), "tabs": .array([]),
                ])
                return .object(["session_id": .string("session"), "panel": other])
            })
        XCTAssertFalse(client.pinBrowser(tabId: "https://example.org"))
        XCTAssertFalse(client.pinBrowser(tabId: "tab_1"))
        XCTAssertEqual(calls, 1)
    }

    // spec[verify field.agent.tabs+2]
    func testPinMergesConcurrentEditsAndNeverUsesWebContentAsTitle() throws {
        var attempts = 0
        let client = try XCTUnwrap(
            SessionPanel(endpoint: endpoint, environment: agent) { args, body in
                if args == ["panel", "context"] {
                    let panel = attempts == 0 ? self.panel(3) : self.panel(4, tabs: [self.forum])
                    return .object(["session_id": .string("session"), "panel": panel])
                }
                XCTAssertEqual(args, ["panel", "set", "--json-stdin"])
                attempts += 1
                if attempts == 1 { throw WorkflowProblem("conflict") }
                XCTAssertEqual(body?["revision"], .int(4))
                let tabs = try XCTUnwrap(body?["tabs"]?.arrayValue)
                XCTAssertEqual(tabs.first, self.forum)
                XCTAssertEqual(tabs.last?["title"], .string("Browser"))
                XCTAssertEqual(tabs.last?["target"], .string("tab_12"))
                XCTAssertEqual(tabs.last?["pinned"], .bool(true))
                XCTAssertEqual(tabs.last?["id"], body?["focus"])
                return body ?? .null
            })
        XCTAssertTrue(client.pinBrowser(tabId: "tab_12"))
        XCTAssertEqual(attempts, 2)
    }

    func testBrowserOpenRequiresSuccessfulCorrelatedStructuredReply() {
        let args = Data(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"browser_open"}}"#.utf8)
        let reply = #"{"jsonrpc":"2.0","id":4,"result":{"structuredContent":{"panelTabId":"tab_1"},"isError":false}}"#
        XCTAssertEqual(SessionPanel.openedTab(request: args, reply: Data(reply.utf8)), "tab_1")
        for invalid in [
            reply.replacingOccurrences(of: "4", with: "5"), reply.replacingOccurrences(of: "false", with: "true"),
            #"{"jsonrpc":"2.0","id":4,"result":{"content":[{"text":"Opened tab_1"}]}}"#,
        ] {
            XCTAssertNil(SessionPanel.openedTab(request: args, reply: Data(invalid.utf8)))
        }
    }

    // spec[verify library.item.unkept-agent-save]
    func testSaveCreatesOnlyAnUnkeptItemAndReportsSeparatePinFailure() throws {
        let address = URL(string: "https://example.org/story")!
        let extraction = ###"{"title":"Story","markdown":"## Introduction\n\nA short story."}"###
        let article = try XCTUnwrap(
            SessionArticle(documentId: UUID().uuidString, address: address, extraction: extraction))
        let id = String(repeating: "b", count: 32)
        var saves = 0
        let client = try XCTUnwrap(
            SessionPanel(endpoint: endpoint, environment: agent) { args, body in
                if args == ["panel", "read"] { return self.panel(1, tabs: [self.forum]) }
                if args == ["links", "save", "--json-stdin"] {
                    saves += 1
                    XCTAssertEqual(body?["subject"]?["id"], .string("task"))
                    XCTAssertEqual(body?["url"], .string(address.absoluteString))
                    XCTAssertEqual(body?["title"], .string("Story"))
                    XCTAssertEqual(body?["format"], .string("article"))
                    XCTAssertEqual(body?["markdown"], .string(article.markdown))
                    return .object([
                        "id": .string(id), "url": .string(article.url), "format": .string("article"),
                        "kept": .bool(false), "markdown": .string(article.markdown),
                    ])
                }
                XCTAssertEqual(args, ["panel", "set", "--json-stdin"])
                XCTAssertEqual(body?["tabs"]?.arrayValue?.last?["app"], .string("links"))
                XCTAssertEqual(body?["tabs"]?.arrayValue?.last?["target"], .string(id))
                throw WorkflowProblem("unavailable")
            })
        let receipt = try client.save(article)
        XCTAssertEqual(receipt["id"], .string(id))
        XCTAssertEqual(receipt["pinned"], .bool(false))
        XCTAssertNil(receipt["markdown"])
        XCTAssertEqual(saves, 1)
    }
}
