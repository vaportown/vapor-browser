// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit
import XCTest

/// Run the Threads write checks and readback probes against synthetic markup in an offscreen WebKit view.
@MainActor
final class ThreadsCapabilityDOMTests: XCTestCase {
    private final class Load: NSObject, WKNavigationDelegate {
        let done: XCTestExpectation
        init(_ done: XCTestExpectation) { self.done = done }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done.fulfill() }
    }

    private let origin = "https://www.threads.com"

    private func package(_ id: String) throws -> CapabilityPackage {
        try XCTUnwrap(BuiltInCapabilities.package(id: id), id)
    }

    private func page() async throws -> WKWebView {
        NativeTestApplication.start()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = NativeTestApplication.statelessPages
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 840, height: 640), configuration: configuration)
        addTeardownBlock { @MainActor in view.stopLoading() }
        let url = try XCTUnwrap(URL(string: origin + "/"))
        let navigation = Load(expectation(description: "Load synthetic page"))
        view.navigationDelegate = navigation
        defer { withExtendedLifetime(navigation) { view.navigationDelegate = nil } }
        view.loadSimulatedRequest(URLRequest(url: url), responseHTML: """
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
            <body></body>
            """)
        await fulfillment(of: [navigation.done], timeout: 5)
        return view
    }

    /// Replace the document's body and Open Graph title, then move to `path`.
    private func show(_ page: WKWebView, path: String, title: String = "", html: String) async throws {
        _ = try await page.callAsyncJavaScript("""
            history.replaceState(null, '', path);
            for (const meta of document.head.querySelectorAll('meta[property]')) meta.remove();
            if (title) {
              const meta = document.createElement('meta');
              meta.setAttribute('property', 'og:title');
              meta.content = title;
              document.head.append(meta);
            }
            const fixture = new DOMParser().parseFromString(html, 'text/html');
            document.body.replaceChildren(...fixture.body.childNodes);
            """, arguments: ["path": path, "title": title, "html": html], in: nil, contentWorld: .page)
    }

    private func check(
        _ expected: Bool, _ step: CapabilityUIStep, on page: WKWebView, params: [String: String],
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let data = try JSONEncoder().encode(XCTUnwrap(step.locator))
        var locator = String(decoding: data, as: UTF8.self)
        for (key, value) in params {
            locator = locator.replacingOccurrences(of: "{{" + key + "}}", with: value)
        }
        let outcome = try await page.callAsyncJavaScript(
            CheckedUIAction.program(for: step),
            arguments: [
                "expectedOrigin": origin, "locatorJSON": locator, "params": params,
                "valueText": step.paramName.flatMap { params[$0] } ?? "",
            ], in: nil, contentWorld: .world(name: "ThreadsFixture")
        )
        XCTAssertEqual(outcome as? Bool, expected, file: file, line: line)
    }

    private func probe(_ script: String?, on page: WKWebView, params: [String: String]) async throws -> [String: Any] {
        let result = try await page.callAsyncJavaScript(
            "const setTimeout = callback => callback();\n" + XCTUnwrap(script), arguments: ["params": params],
            in: nil, contentWorld: .world(name: "ThreadsFixture")
        )
        return try XCTUnwrap(result as? [String: Any])
    }

    private let nav = """
        <div role="navigation"><a href="/@grace.hopper"><svg width="20" height="20"><title>Profile</title></svg></a></div>
        """

    private func icon(_ name: String) -> String {
        #"<div><div role="button"><div><div><svg width="20" height="20"><title>\#(name)</title></svg><span>3</span></div></div></div></div>"#
    }

    /// A post card: the author, its permalink time, and the engagement bar.
    private func card(_ path: String, like: String = "Like", text: String = "Release notes are out.") -> String {
        let author = String(path.split(separator: "/")[0])
        return """
            <div data-pressable-container="true">
              <a href="/\(author)">\(author.dropFirst())</a>
              <a href="\(path)"><time datetime="2026-03-12T10:00:00.000Z">3h</time></a>
              <span dir="auto"><span>\(text)</span></span>
              <div><div>\(icon(like))\(icon("Reply"))\(icon("Repost"))\(icon("Share"))</div></div>
            </div>
            """
    }

    func testThreadsLikeClicksOnlyTheConfirmedPostsControl() async throws {
        let page = try await page()
        let engage = try package("threads.post.engage@1")
        let click = engage.manifest.rung2Steps[1]
        var params = ["handle": "ada.dev", "shortcode": "Bx9_", "action": "like", "viewerHandle": "grace.hopper"]
        let path = "/@ada.dev/post/Bx9_"
        let both = card("/@ada.dev/post/Bx9_") + card("/@ada.dev/post/Other")
        try await show(page, path: path, html: nav + "<div role=\"region\">\(both)</div>")
        try await check(true, click, on: page, params: params)

        // The wrong state, another viewer, another page, or an open dialog stops the click.
        params["action"] = "unlike"
        try await check(false, click, on: page, params: params)
        params["action"] = "like"
        try await check(false, click, on: page, params: params.merging(["viewerHandle": "alan.t"]) { $1 })
        try await show(page, path: "/@ada.dev/post/Other", html: nav + "<div role=\"region\">\(both)</div>")
        try await check(false, click, on: page, params: params)
        try await show(page, path: path, html: nav + "<div role=\"region\">\(both)</div><div role=\"dialog\">Log in to like</div>")
        try await check(false, click, on: page, params: params)

        // A liked post shows Unlike, which readback reports as liked.
        try await show(page, path: path, html: nav + "<div role=\"region\">\(card(path, like: "Unlike"))</div>")
        params["action"] = "unlike"
        try await check(true, click, on: page, params: params)
        let state = try await probe(engage.manifest.writeReadbackDomJS, on: page, params: params.merging(["action": "like"]) { $1 })
        XCTAssertEqual(state["liked"] as? Bool, true)
        XCTAssertEqual(state["cards"] as? Int, 1)
        let preflight = try await probe(engage.manifest.writePreflightDomJS, on: page, params: params)
        XCTAssertEqual(preflight["viewerHandle"] as? String, "grace.hopper")
        XCTAssertEqual(preflight["likeControls"] as? Int, 1)
    }

    func testThreadsFollowChecksTheProfileHeaderAndUnfollowDialog() async throws {
        let page = try await page()
        let follow = try package("threads.user.follow@1")
        let steps = follow.manifest.rung2Steps
        var params = ["handle": "ada.dev", "action": "follow", "followLabel": "Follow", "viewerHandle": "grace.hopper"]
        let title = "Ada (@ada.dev) • Threads, Say more"
        func header(_ label: String, extra: String = "") -> String {
            """
            \(nav)<div role="region"><h1>Ada</h1><div role="button"><div>\(label)</div></div>
            <a href="/@ada.dev/replies">Replies</a>\(extra)</div>
            """
        }
        try await show(page, path: "/@ada.dev", title: title, html: header("Follow"))
        try await check(true, steps[0], on: page, params: params)
        let state = try await probe(follow.manifest.writePreflightDomJS, on: page, params: params)
        XCTAssertEqual(state["headerButtons"] as? [String], ["Follow"])
        XCTAssertEqual(state["profileHandle"] as? String, "ada.dev")

        // Another profile's title, a second Follow button in the region, or another viewer stops the click.
        try await show(page, path: "/@ada.dev", title: "Grace (@grace.hopper) • Threads", html: header("Follow"))
        try await check(false, steps[0], on: page, params: params)
        let suggestion = #"<div data-pressable-container="true"><div role="button"><div>Follow</div></div></div>"#
        try await show(page, path: "/@ada.dev", title: title, html: header("Follow", extra: suggestion))
        try await check(false, steps[0], on: page, params: params)
        try await show(page, path: "/@ada.dev", title: title, html: header("Follow"))
        try await check(false, steps[0], on: page, params: params.merging(["viewerHandle": "alan.t"]) { $1 })

        // Unfollow clicks Following, then confirms only a dialog that names the same person.
        params["action"] = "unfollow"
        try await show(page, path: "/@ada.dev", title: title, html: header("Following"))
        try await check(true, steps[2], on: page, params: params)
        let confirm = #"<div role="dialog"><span>Unfollow @ada.dev?</span><div role="button">Unfollow</div></div>"#
        try await show(page, path: "/@ada.dev", title: title, html: header("Following") + confirm)
        try await check(true, steps[3], on: page, params: params)
        try await show(page, path: "/@ada.dev", title: title, html: header("Following") + confirm.replacingOccurrences(of: "ada.dev", with: "alan.t"))
        try await check(false, steps[3], on: page, params: params)
        let after = try await probe(follow.manifest.writeReadbackDomJS, on: page, params: params)
        XCTAssertEqual(after["headerButtons"] as? [String], ["Following"])
        XCTAssertEqual(after["dialog"] as? Bool, true)
    }

    private func composer(heading: String, author: String = "", time: String = "", toggle: String = "false", placeholder: String) -> String {
        let quoted = author.isEmpty ? "" : #"<a href="/@\#(author)">\#(author)</a><time datetime="\#(time)">05/08/26</time>"#
        return """
            <div role="dialog" aria-modal="true"><h1>\(heading)</h1>\(quoted)
              <div>grace.hopper</div>
              <div contenteditable="true" role="textbox" aria-placeholder="\(placeholder)"><p><br></p></div>
              <div role="button" aria-label="Threads Friends" aria-pressed="\(toggle)">Threads Friends</div>
              <div role="button"><div><span>Post</span></div></div>
              <div role="button" aria-label="Post options">⋯</div>
            </div>
            """
    }

    func testThreadsReplyFillsAndPostsOnlyInTheConfirmedComposer() async throws {
        let page = try await page()
        let reply = try package("threads.comment.create@1")
        let steps = reply.manifest.rung2Steps
        let path = "/@ada.dev/post/Bx9_"
        var params = [
            "handle": "ada.dev", "shortcode": "Bx9_", "text": "Nice work on the parser.", "viewerHandle": "grace.hopper",
            "targetCreatedAt": "2026-03-12T10:00:00.000Z",
        ]
        try await show(page, path: path, html: nav + "<div role=\"region\">\(card(path))</div>")
        try await check(true, steps[1], on: page, params: params)

        let dialog = composer(heading: "Reply", author: "ada.dev", time: params["targetCreatedAt"]!, placeholder: "Reply to ada.dev...")
        try await show(page, path: path, html: nav + "<div role=\"region\">\(card(path))</div>" + dialog)
        // Post stays closed until the composer holds the approved text.
        try await check(false, steps[4], on: page, params: params)
        try await check(true, steps[3], on: page, params: params)
        try await check(true, steps[4], on: page, params: params)

        // A composer quoting another post's time or author refuses the fill.
        let other = composer(heading: "Reply", author: "ada.dev", time: "2026-03-11T09:00:00.000Z", placeholder: "Reply to ada.dev...")
        try await show(page, path: path, html: nav + other)
        try await check(false, steps[3], on: page, params: params)
        let otherAuthor = composer(heading: "Reply", author: "alan.t", time: params["targetCreatedAt"]!, placeholder: "Reply to alan.t...")
        try await show(page, path: path, html: nav + otherAuthor)
        try await check(false, steps[3], on: page, params: params)

        // Readback finds one new reply by the viewer, apart from the post itself.
        params["text"] = "Nice work on the parser."
        let replyCard = card("/@grace.hopper/post/Cq-1", text: "Nice  work on the parser.")
        try await show(page, path: path, html: nav + "<div role=\"region\">\(card(path))\(replyCard)</div>")
        let state = try await probe(reply.manifest.writeReadbackDomJS, on: page, params: params)
        XCTAssertEqual(state["matchCount"] as? Int, 1)
        XCTAssertEqual(state["replyPath"] as? String, "/@grace.hopper/post/Cq-1")
        XCTAssertEqual(state["dialogOpen"] as? Bool, false)
        let preflight = try await probe(reply.manifest.writePreflightDomJS, on: page, params: params)
        XCTAssertEqual(preflight["duplicateVisible"] as? Bool, true)
        XCTAssertEqual(preflight["createdAt"] as? String, "2026-03-12T10:00:00.000Z")
    }

    func testThreadsPostUsesOnlyThePublicHomeComposer() async throws {
        let page = try await page()
        let post = try package("threads.post.create@1")
        let steps = post.manifest.rung2Steps
        let params = ["text": "Compiler notes are up.", "viewerHandle": "grace.hopper"]
        let opener = #"<div role="button" aria-label="Empty text field. Type to compose a new post."><span dir="auto">What’s new?</span></div>"#
        let topic = """
            <div role="region"><a aria-current="page" href="/search?q=aithreads&serp_type=tags">Top</a>
            <div role="button" aria-label="Empty text field. Type to compose a new post."><span dir="auto">Post about AI Threads...</span></div></div>
            """
        try await show(page, path: "/", html: nav + "<div role=\"region\">\(opener)</div>" + topic)
        try await check(true, steps[1], on: page, params: params)
        let state = try await probe(post.manifest.writePreflightDomJS, on: page, params: params)
        XCTAssertEqual(state["columns"] as? Int, 1)
        XCTAssertEqual(state["openers"] as? [String], ["What’s new?"])

        // A topic column alone offers no public composer.
        try await show(page, path: "/", html: nav + topic)
        try await check(false, steps[1], on: page, params: params)

        try await show(page, path: "/", html: nav + composer(heading: "New thread", placeholder: "What’s new?"))
        try await check(false, steps[4], on: page, params: params)
        try await check(true, steps[3], on: page, params: params)
        try await check(true, steps[4], on: page, params: params)

        // A Threads Friends audience refuses the fill.
        try await show(page, path: "/", html: nav + composer(heading: "New thread", toggle: "true", placeholder: "What’s new?"))
        try await check(false, steps[3], on: page, params: params)
        let held = try await probe(post.manifest.writeReadbackDomJS, on: page, params: params)
        XCTAssertEqual(held["dialogOpen"] as? Bool, true)
        XCTAssertEqual(held["matchCount"] as? Int, 0)
    }
}
