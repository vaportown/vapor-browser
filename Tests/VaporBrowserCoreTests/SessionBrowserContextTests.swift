// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

import XCTest
@testable import VaporBrowserCore

final class SessionBrowserContextTests: XCTestCase {
    // spec[verify view.browser.expand]
    func testFocusFollowsOnlyTheOriginalWindowRequest() {
        let request = SessionBrowserNeed.digest(of: "A77F562B-B260-4881-82BA-51A7A8B32909")
        XCTAssertEqual(request, "513f5b9cd380c2b2c5f3adc5f2fc5754d800b41cc56d09d73344086a7b991c4c")
        let replacement = SessionBrowserNeed.digest(of: "B77F562B-B260-4881-82BA-51A7A8B32909")
        let owner = BrowserSessionLink(sessionId: "wrapper", taskId: "run")
        let held = SessionBrowserNeed(link: owner, kind: "handoff", requestId: request, shared: true)
        let newer = SessionBrowserNeed(link: owner, kind: "handoff", requestId: replacement, shared: false)
        var live = ["tab_2": newer, "tab_1": held]
        func resolve(_ link: BrowserSessionLink, _ digest: String) -> String? {
            SessionBrowserNeed.focusTarget(in: ["tab_2", "tab_1"], link: link, requestId: digest) { live[$0] }
        }

        XCTAssertEqual(resolve(owner, request), "tab_1")
        XCTAssertEqual(resolve(owner, replacement), "tab_2")
        XCTAssertNil(resolve(.init(sessionId: "other", taskId: "run"), request))
        XCTAssertNil(resolve(.init(sessionId: "wrapper", taskId: "other"), request))
        XCTAssertNil(resolve(owner, request.uppercased()))
        live["tab_2"] = held
        XCTAssertNil(resolve(owner, request))
        live["tab_2"] = newer
        live["tab_1"] = nil
        XCTAssertNil(resolve(owner, request))
        live["tab_1"] = newer
        XCTAssertNil(resolve(owner, request))
        XCTAssertNil(resolve(owner, replacement))
    }

    func testWrapperSurvivesProviderSwitchButNotAnUnrelatedTask() throws {
        struct Fixture: Decodable {
            let launch, rotation, other: [String: String]
            let link, unrelated: BrowserSessionLink
        }
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/browser-session.json")
        let example = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: path))
        let link = example.link
        var env = example.launch
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:7846/rpc"))
        func read(_ env: [String: String]) throws -> BrowserSessionLink? {
            let header = try XCTUnwrap(SessionBrowserClient.headerValue(for: url, environment: env))
            return SessionBrowserClient(loopback: true, headers: ["x-vapor-session": header])?.link
        }
        XCTAssertEqual(try read(env), link)
        env.merge(example.rotation) { _, new in new }
        XCTAssertEqual(try read(env), link)
        XCTAssertTrue(BrowserSessionLink(sessionId: "wrap-7").belongs(to: link))
        XCTAssertTrue(BrowserSessionLink(taskId: "run-2").belongs(to: link))
        XCTAssertFalse(example.unrelated.belongs(to: link))
        env.merge(example.other) { _, new in new }
        let other = try XCTUnwrap(read(env))
        XCTAssertFalse(link.belongs(to: other))
        XCTAssertTrue(example.unrelated.belongs(to: other))
        XCTAssertFalse(link.belongs(to: BrowserSessionLink(sessionId: "wrap-9", taskId: "run-2")))
        for bad in ["", "space here", "bad\nid", String(repeating: "x", count: 257)] {
            XCTAssertNil(SessionBrowserClient.headerValue(for: url, environment: ["VAPOR_SESSION_ID": bad]))
        }
    }

    func testWebAndRemoteClientsHaveNoSessionAttribution() throws {
        for address in ["https://other.example/rpc", "http://localhost.example/mcp", "http://localhost:7846/health",
                        "http://name@localhost/rpc", "http://127.0.0.1/rpc?next=site"] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertNil(SessionBrowserClient.headerValue(for: url, environment: ["VAPOR_SESSION_ID": "sample"]))
        }
        XCTAssertNil(SessionBrowserClient(loopback: false, headers: [:]))
        XCTAssertNil(SessionBrowserClient(loopback: true, headers: ["origin": "https://example.org"]))
        XCTAssertNil(SessionBrowserClient(loopback: true, headers: ["sec-fetch-site": "same-site"]))
        XCTAssertNil(SessionBrowserClient(loopback: true, headers: ["x-vapor-session": "broken"]))
        let raw = "POST /rpc HTTP/1.1\r\nHost: localhost\r\nX-Vapor-Session: a\r\nx-vapor-session: b\r\n\r\n"
        guard case .invalid = HTTPRequestHead.parse(Data(raw.utf8)) else {
            return XCTFail("Repeated session metadata must fail before dispatch")
        }
    }

    func testPageReferenceDoesNotReleaseAnUnsentSelection() throws {
        var page = SessionBrowserDocument()
        let url = try XCTUnwrap(URL(string: "https://example.org/reports?ref=old#top"))
        XCTAssertEqual(SessionBrowserDocument.origin(url), "https://example.org")
        XCTAssertNil(SessionBrowserDocument.origin(URL(string: "https://example.org/oauth/callback")))
        XCTAssertNil(SessionBrowserDocument.origin(URL(string: "file:///sample")))
        XCTAssertTrue(page.observe(url))
        let context = try JSONDecoder().decode(BrowserReactContext.self, from: Data(#"{"components":["Report"]}"#.utf8))
        let element = try BrowserPickedElement(tag: "button", selector: "body>button", react: context)
        let first = page.startPick(forPrompt: true)
        XCTAssertEqual(page.finishPick(first, element)?.id, first)
        XCTAssertNil(page.context(for: page.id))
        XCTAssertNil(page.context(for: nil))
        XCTAssertEqual(page.context(for: first)?.element, element)
        XCTAssertFalse(page.observe(url))
        let id = page.id
        XCTAssertTrue(page.observe(URL(string: "https://example.org/reports?ref=new#top")))
        XCTAssertNotEqual(id, page.id)
        XCTAssertNil(page.context(for: first))
        let next = page.startPick(forPrompt: false)
        XCTAssertNil(page.finishPick(first, element))
        XCTAssertEqual(page.finishPick(next, element)?.element, element)
        page.withdraw(first)
        XCTAssertEqual(page.context(for: nil)?.id, next)
        page.withdraw(next)
        XCTAssertNil(page.context(for: nil))
        XCTAssertNil(page.context(for: next))
        let pending = page.startPick(forPrompt: true)
        page.leave()
        XCTAssertNil(page.finishPick(pending, element))
        XCTAssertNil(page.pending)
        XCTAssertNil(page.selection)
    }

    func testPointAndContextMatchBetweenCLIAndMCP() throws {
        let ref = UUID().uuidString
        XCTAssertEqual(try SessionCommand.parseCLI(group: "context", args: [ref]),
                       try SessionCommand.context.command(["id": .string(ref)]))
        XCTAssertEqual(try SessionCommand.parseCLI(group: "context", args: []), .sessionContext(id: nil))
        XCTAssertEqual(try SessionCommand.parseCLI(group: "pick", args: ["tab_7", "--message", "Which button?"]),
                       try SessionCommand.pick.command(["tabId": .string("tab_7"), "message": .string("Which button?")]))
        XCTAssertThrowsError(try SessionCommand.parseCLI(group: "pick", args: ["tab_1"]))
        XCTAssertThrowsError(try SessionCommand.parseCLI(group: "context", args: ["not-an-id"]))
        XCTAssertThrowsError(try SessionCommand.pick.command(["tabId": .string("tab_2"), "html": .string("no")]))
    }

    func testMacAndServiceWire() throws {
        let needs = Data(#"{"sessionNeeds":{}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DaemonCommand.self, from: needs), .sessionNeeds)
        let preview = Data(#"{"sessionTabAction":{"tabId":"tab_4","documentId":"C844F457-27A9-4858-B6D7-8A39E4DD1C6E","link":{"sessionId":"a"},"action":"preview"}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DaemonCommand.self, from: preview),
                       .sessionTabAction(tabId: "tab_4", documentId: "C844F457-27A9-4858-B6D7-8A39E4DD1C6E",
                                         link: BrowserSessionLink(sessionId: "a"), action: .preview))
    }
}
