// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import WebKit
import XCTest
@testable import VaporBrowserCore

@MainActor
final class PublicSocialPageTests: XCTestCase {
    private final class PageLoad: NSObject, WKNavigationDelegate {
        let loaded: XCTestExpectation
        init(_ loaded: XCTestExpectation) { self.loaded = loaded }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded.fulfill() }
    }

    func testBundledScriptsProjectSimulatedPublicPagesAndStopAtDialogs() async throws {
        NativeTestApplication.start()
        // Start the two independent pages together. Keeping one view per origin
        // avoids a WebKit process swap part way through the fixture sequence.
        let origins = try [BuiltInCapabilities.instagramProfileReadV1, BuiltInCapabilities.threadsProfileReadV1]
            .map { try XCTUnwrap($0.manifest.allowedOrigins.first) }
        let loaded = expectation(description: "Both offscreen profiles loaded")
        loaded.expectedFulfillmentCount = origins.count
        let navigation = PageLoad(loaded)
        var views: [String: WKWebView] = [:]
        defer {
            withExtendedLifetime(navigation) {
                for view in views.values {
                    view.navigationDelegate = nil
                    view.stopLoading()
                }
            }
        }
        for origin in origins {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = NativeTestApplication.statelessPages
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 620), configuration: config)
            views[origin] = view
            view.navigationDelegate = navigation
            view.loadSimulatedRequest(URLRequest(url: try XCTUnwrap(URL(string: origin))), responseHTML: """
                <!doctype html><meta charset="utf-8">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
                <link rel="canonical" href="/"><body></body>
                """)
        }
        await fulfillment(of: [loaded], timeout: 5)
        let pages = views
        XCTAssertEqual(pages.count, 2)

        @MainActor @Sendable func check(_ package: CapabilityPackage, _ name: String, _ html: String, reject: Bool = false) async throws {
            let manifest = package.manifest
            let id = manifest.id.rawValue
            let sample = try XCTUnwrap(package.fixtures.first { $0.name == name }, id)
            let path = try XCTUnwrap(SiteCapabilityStore.resolveEntryPath(manifest: manifest, params: sample.params))
            let origin = try XCTUnwrap(manifest.allowedOrigins.first)
            let view = try XCTUnwrap(pages[origin])
            XCTAssertEqual(view.url?.host, URL(string: origin)?.host)
            let selector = try XCTUnwrap(manifest.rung2Steps.first?.locator?.cssSelector)
            let ready = try await view.callAsyncJavaScript("""
                history.replaceState(null, '', path);
                document.querySelector('link[rel="canonical"]').href = location.href;
                const sample = new DOMParser().parseFromString(html, 'text/html');
                document.head.querySelectorAll('meta[property]').forEach(el => el.remove());
                document.head.append(...sample.head.children);
                document.body.replaceChildren(...sample.body.children);
                return Boolean(document.querySelector(selector));
                """, arguments: ["path": path, "html": html, "selector": selector], in: nil, contentWorld: .page)
            XCTAssertEqual(ready as? Bool, true, id)
            let params = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sample.params))
            let script = try XCTUnwrap(manifest.rung2DomExtractorJS)
            let raw = try await view.callAsyncJavaScript(
                script, arguments: ["params": params], in: nil, contentWorld: .world(name: "PublicSocialPageTests")
            )
            let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(raw))
            let payload = try JSONDecoder().decode(JSONValue.self, from: data)
            if name == "needs_sign_in" || name == "unavailable" {
                XCTAssertEqual(Set(payload.objectValue?.keys.map { $0 } ?? []), ["origin", "pathname", "availability"], id)
            }
            let input = JSONValue.object([
                "mode": .string("project_dom"), "capability": .string(id),
                "params": .object(sample.params), "payload": payload,
            ])
            let result = try await Task.detached {
                try EngramSandbox.transform(module: package.moduleSource, input: input)
            }.value
            if reject {
                XCTAssertEqual(result["ok"], .bool(false), id)
                XCTAssertNil(result["output"], id)
                return
            }
            XCTAssertEqual(result["output"], sample.expectedOutput, "\(id) \(name)")
        }

        let about = """
            <meta property="og:type" content="profile">
            <meta property="og:title" content="Ada (@ada.dev)">
            <meta property="og:description" content="Compiler developer.">
            """
        let grid = about + """
            <main><header><h2>ada.dev</h2></header>
            <a href="/ada.dev/p/Bx9_/?ref=ignored"><img alt="A compiler diagram." width="48" height="48"></a>
            <a href="/ada.dev/reel/Z-8/"><img alt="" width="48" height="48"></a>
            <a aria-hidden="true" href="/ada.dev/p/hidden/"><img alt="Hidden" width="48" height="48"></a>
            <div style="opacity:0"><a href="/ada.dev/p/private/"><img alt="Not visible" width="48" height="48"></a></div>
            <aside><a href="/other/p/unrelated/"><img alt="Other"></a></aside>
            </main><a href="/accounts/login/">Log in</a>
            """
        let date = "2026-03-12T10:00:00.000Z"
        let caption = "We published the release notes."
        let login = #"<div role="dialog" aria-modal="true">Sign in to continue</div>"#
        let overlay = #"<div role="dialog" aria-modal="true" style="display:contents"><div>Sign in to continue</div></div>"#
        func card(_ handle: String, _ code: String) -> String {
            """
            <article><a href="/@\(handle)">\(handle)</a>
              <a href="/@\(handle)/post/\(code)"><time datetime="\(date)">March 12</time></a>
              <span dir="auto">\(caption)<span aria-hidden="true">Covered</span></span><button><span dir="auto">Reply</span></button>
            </article>
            """
        }
        let region = about + """
            <div role="region">
              <h1>Ada</h1>\(card("other", "Other"))\(card("ada.dev", "Bx9_"))
              <div hidden>\(card("hidden", "NotVisible"))</div>
              <div style="opacity:0">\(card("ada.dev", "StalePost"))</div>
            </div>
            """

        // Keep each site's navigation in order while the other WebKit process
        // extracts its own fixtures. Both tasks finish before the views close.
        @MainActor @Sendable func instagram() async throws {
            try await check(BuiltInCapabilities.instagramProfileReadV1, "profile", grid)
            try await check(BuiltInCapabilities.instagramFeedReadV1, "visible_grid", grid)
            try await check(BuiltInCapabilities.instagramPostReadV1, "short_post_id", """
                <main><article>
                  <header><a href="/ada.dev/">ada.dev</a></header><h1>\(caption)</h1>
                  <a href="/ada.dev/p/C/"><time datetime="\(date)">March 12</time></a>
                </article></main>
                """)

            let detail = """
                <meta property="og:description" content="10 likes, 2 comments - ada.dev on March 12, 2026: &quot;\(caption)&quot;.">
                <main>
                  <div><a href="/ada.dev/">ada.dev</a>
                    <span dir="auto">\(caption)</span></div>
                  <div><a href="/other/">other</a><span dir="auto">Unrelated reply.</span>
                    <a href="/p/C/c/123/"><time datetime="\(date)">March 12</time></a></div>
                  <a href="/ada.dev/p/C/"><time datetime="\(date)">March 12</time></a>
                </main>
                """
            let post = BuiltInCapabilities.instagramPostReadV1
            try await check(post, "short_post_id", detail)
            let authorLine = detail.replacingOccurrences(
                of: "ada.dev</a>", with: #"ada.dev</a><time datetime="2026-03-12T10:00:03.000Z">3 days</time>"#
            )
            try await check(post, "short_post_id", authorLine)
            let tagged = authorLine.replacingOccurrences(
                of: ">\(caption)</span>", with: #">We published the <a href="/release/">release</a> notes.</span>"#
            )
            let timeLabel = authorLine.replacingOccurrences(
                of: #"<time datetime="2026-03-12T10:00:03.000Z">"#,
                with: #"<time role="link" datetime="2026-03-12T10:00:03.000Z">"#
            )
            try await check(post, "short_post_id", tagged)
            let hidden = detail.replacingOccurrences(of: #"<span dir="auto">"#, with: "<span hidden>")
            let wrong = detail.replacingOccurrences(of: "ada.dev on", with: "other on")
            let reply = detail.replacingOccurrences(of: ">\(caption)</span>", with: ">Deleted</span>")
                .replacingOccurrences(of: "Unrelated reply.", with: caption)
            let wrappedReply = reply.replacingOccurrences(of: "<main>", with: "<main><div>")
                .replacingOccurrences(of: #"<a href="/ada.dev/p/C/">"#, with: #"</div><a href="/ada.dev/p/C/">"#)
            let unstampedReply = wrappedReply.replacingOccurrences(
                of: #"<a href="/p/C/c/123/"><time datetime="\#(date)">March 12</time></a>"#, with: ""
            )
            let separateStamp = detail.replacingOccurrences(
                of: "</span></div>", with: #"</span><time datetime="\#(date)">3 days</time></div>"#
            )
            let linkedReply = authorLine.replacingOccurrences(
                of: #"<time datetime="2026-03-12T10:00:03.000Z">3 days</time>"#,
                with: #"<a href="/p/C/c/123/"><time datetime="\#(date)">3 days</time></a>"#
            )
            for invalid in [hidden, wrong, reply, wrappedReply, unstampedReply, separateStamp, linkedReply, timeLabel] {
                try await check(post, "short_post_id", invalid, reject: true)
            }

            try await check(BuiltInCapabilities.instagramFeedReadV1, "needs_sign_in", grid + login)
            try await check(BuiltInCapabilities.instagramFeedReadV1, "needs_sign_in", grid + overlay)

            try await check(BuiltInCapabilities.instagramFeedReadV1, "unavailable", """
                <main><h2>This account is private</h2></main>
                """)
        }
        @MainActor @Sendable func threads() async throws {
            try await check(BuiltInCapabilities.threadsProfileReadV1, "profile", region)
            try await check(BuiltInCapabilities.threadsFeedReadV1, "profile_feed_excludes_another_author", region)
            try await check(BuiltInCapabilities.threadsPostReadV1, "anchor_among_replies", region)
            // A tappable heading can contain both the profile name and a separate action.
            let linked = region.replacingOccurrences(
                of: "<h1>Ada</h1>",
                with: #"<div role="button"><h1><span>Ada</span><button>Edit</button></h1></div>"#
            )
            try await check(BuiltInCapabilities.threadsProfileReadV1, "profile", linked)
            try await check(BuiltInCapabilities.threadsFeedReadV1, "profile_feed_excludes_another_author", linked)
            try await check(BuiltInCapabilities.threadsFeedReadV1, "home_feed", """
                <div role="region">\(card("ada.dev", "Bx9_"))</div>
                """)

            try await check(BuiltInCapabilities.threadsFeedReadV1, "needs_sign_in", region + login)
            try await check(BuiltInCapabilities.threadsFeedReadV1, "needs_sign_in", region + overlay)
            let notice = #"<div role="dialog" aria-modal="true">Please review your preferences</div>"#
            try await check(BuiltInCapabilities.threadsProfileReadV1, "unavailable", region + notice)
        }
        async let first: Void = instagram()
        async let second: Void = threads()
        _ = try await (first, second)
    }
}
