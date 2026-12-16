// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import VaporBrowserCore
import WebKit
import XCTest

/// Run the bundled extractors against WebKit, before their output reaches the projection fixtures.
@MainActor
final class SocialCapabilityDOMTests: XCTestCase {
    private final class Load: NSObject, WKNavigationDelegate {
        let done: XCTestExpectation
        init(_ done: XCTestExpectation) { self.done = done }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done.fulfill() }
    }

    private func page() -> WKWebView {
        NativeTestApplication.start()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 840, height: 640), configuration: configuration)
    }

    private func extract(
        _ package: CapabilityPackage, on page: WKWebView, path: String, params: [String: String], html: String
    ) async throws -> [String: Any] {
        let origin = try XCTUnwrap(package.manifest.allowedOrigins.first)
        let url = try XCTUnwrap(URL(string: origin + path))
        if page.url?.host != url.host {
            let navigation = Load(expectation(description: "Load synthetic page"))
            page.navigationDelegate = navigation
            defer { page.navigationDelegate = nil }
            page.loadSimulatedRequest(URLRequest(url: url), responseHTML: """
                <meta charset="utf-8">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
                <body></body>
                """)
            await fulfillment(of: [navigation.done], timeout: 5)
        }
        // Exercise updated tab contents in the same document, including hidden
        // lists and menus left behind by an earlier selection.
        _ = try await page.callAsyncJavaScript("""
            history.replaceState(null, '', path);
            const fixture = new DOMParser().parseFromString(html, 'text/html');
            document.body.replaceChildren(...fixture.body.childNodes);
            """, arguments: ["path": path, "html": html], in: nil, contentWorld: .page)
        let result = try await page.callAsyncJavaScript(
            XCTUnwrap(package.manifest.rung2DomExtractorJS),
            arguments: ["params": params], in: nil, contentWorld: .world(name: "SocialFixture")
        )
        return try XCTUnwrap(result as? [String: Any])
    }

    func testBlueskySearchFindsRowsWithoutTestIdentifiers() async throws {
        let page = page()
        let search = BuiltInCapabilities.blueskySearchReadV1
        let rows = try await extract(search, on: page, path: "/search?q=swift&tab=latest",
                                     params: ["query": "swift", "tab": "latest"], html: """
            <a href="/profile/unrelated.example/post/other">Outside</a>
            <div data-testid="searchScreen">
              <div role="link">
                <a href="/profile/ada.example/post/one">1h</a><div data-testid="postText">First</div>
                <div role="link"><a href="/profile/grace.example/post/quote">Quote</a></div>
              </div>
              <div role="link" hidden><a href="/profile/ada.example/post/stale">Hidden</a></div>
              <div data-testid="feedItem-by-ada.example"><a href="/profile/ada.example/post/two">2h</a></div>
            </div>
            """)
        let posts = try XCTUnwrap(rows["posts"] as? [[String: Any]])
        XCTAssertEqual(posts.compactMap { $0["rkey"] as? String }, ["one", "two"])
        XCTAssertEqual(posts.first?["text"] as? String, "First")
        let people = try await extract(search, on: page, path: "/search?q=ada&tab=user",
                                       params: ["query": "ada", "tab": "people"], html: """
            <div data-testid="searchScreen">
              <a role="link" href="/profile/ada.example"><div>Ada</div><div>@ada.example</div></a>
              <a role="link" href="/profile/ada.example">Avatar</a>
              <a role="link" href="/profile/unrelated.example/post/one">Other post</a>
              <a role="link" href="/profile/other.example">Unrelated mention</a>
            </div>
            """)
        let profiles = try XCTUnwrap(people["people"] as? [[String: Any]])
        XCTAssertEqual(profiles.compactMap { $0["handle"] as? String }, ["ada.example"])
        XCTAssertEqual(profiles.first?["displayName"] as? String, "Ada")
    }

    func testBlueskyNotificationsReadOnlyTheVisibleList() async throws {
        let page = page()
        let notifications = BuiltInCapabilities.blueskyNotificationsReadV1
        let html = """
            <div data-testid="notificationsScreen">
              <div role="tablist"><div role="tab">All</div><div role="tab">Replies</div></div>
              <div data-testid="notificationsList-all" hidden>
                <div role="link" data-testid="notification-like-1">Old like</div>
              </div>
              <div data-testid="notificationsList-conversations">
                <div role="link" data-testid="notification-reply-2">
                  <a href="/profile/ada.example/post/reply">Reply</a>
                </div>
              </div>
            </div>
            """
        let replies = try await extract(notifications, on: page, path: "/notifications",
                                        params: ["filter": "mentions"], html: html)
        XCTAssertEqual(replies["activeTab"] as? String, "mentions")
        let items = try XCTUnwrap(replies["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["reason"] as? String }, ["reply"])
        XCTAssertEqual(items.first?["permalink"] as? String, "https://bsky.app/profile/ada.example/post/reply")
        let all = try await extract(notifications, on: page, path: "/notifications", params: ["filter": "all"],
                                    html: html.replacingOccurrences(of: "all\" hidden", with: "all\"")
                                        .replacingOccurrences(of: "conversations\">", with: "conversations\" hidden>"))
        XCTAssertEqual(all["activeTab"] as? String, "all")
        XCTAssertEqual((all["items"] as? [[String: Any]])?.compactMap { $0["reason"] as? String }, ["like"])
        let click = try XCTUnwrap(notifications.manifest.rung2Steps.first { $0.kind == .click })
        XCTAssertEqual(click.locator?.role, "tab")
        XCTAssertEqual(click.locator?.name, "Replies")
    }

    func testSubstackHomeRequiresOneSelectedFeed() async throws {
        let page = page()
        let feed = BuiltInCapabilities.substackFeedReadV1
        let menu = #"<button aria-haspopup="menu" aria-expanded="false">For you<svg></svg></button>"#
        let following = menu.replacingOccurrences(of: "For you", with: "Following")
        let rows = """
            <div role="navigation"><div><a role="button" aria-label="Reader" href="/@reader">Profile</a></div></div>
            <div role="article">
              <a href="/@writer/note/c-12345">1h</a><div class="ProseMirror FeedProseMirror">A poem</div>
              \(following)
            </div>
            """
        let cases: [(String, String?)] = [
            (menu, "for-you"), (following, "following"), (menu + following, nil), ("", nil),
            ("<div hidden>\(following)</div>" + menu, "for-you"),
            (#"<button role="tab" aria-selected="true">Following</button>"#, "following"),
        ]
        for (html, expected) in cases {
            let result = try await extract(feed, on: page, path: "/", params: [:], html: html + rows)
            XCTAssertEqual(result["tab"] as? String, expected)
            XCTAssertEqual(result["viewer"] as? String, "reader")
            XCTAssertEqual((result["items"] as? [Any])?.count, 1)
        }
    }
}
