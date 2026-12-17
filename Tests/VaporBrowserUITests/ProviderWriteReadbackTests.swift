// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import AppKit
import WebKit
import XCTest
@testable import VaporBrowserCore

/// Exercise both halves of write verification without dispatching a write.
@MainActor
final class ProviderWriteReadbackTests: XCTestCase {
    private final class PageLoad: NSObject, WKNavigationDelegate {
        let loaded: XCTestExpectation
        init(_ loaded: XCTestExpectation) { self.loaded = loaded }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded.fulfill() }
    }

    func testWriteReadbackRejectsAmbiguousSignals() async throws {
        NativeTestApplication.start()
        let origins = ["https://www.linkedin.com", "https://x.com", "https://bsky.app"]
        let loaded = expectation(description: "Load simulated provider pages")
        loaded.expectedFulfillmentCount = origins.count
        let navigation = PageLoad(loaded)
        var pages: [String: WKWebView] = [:]
        defer {
            withExtendedLifetime(navigation) {
                for view in pages.values {
                    view.navigationDelegate = nil
                    view.stopLoading()
                }
            }
        }
        for origin in origins {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = NativeTestApplication.statelessPages
            let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 620), configuration: config)
            pages[origin] = page
            page.navigationDelegate = navigation
            page.loadSimulatedRequest(URLRequest(url: try XCTUnwrap(URL(string: origin))), responseHTML: """
                <!doctype html><meta charset="utf-8">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
                <body></body>
                """)
        }
        await fulfillment(of: [loaded], timeout: 5)

        func check(
            _ package: CapabilityPackage, _ html: String, _ expected: String,
            profileIds: String? = nil, invited: Int64? = nil
        ) async throws {
            let manifest = package.manifest
            let id = manifest.id.rawValue
            let page = try XCTUnwrap(pages[XCTUnwrap(manifest.allowedOrigins.first)])
            let sample = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["status"] == .string("applied") })
            var values = sample.params
            if let profileIds { values["profileIds"] = .string(profileIds) }
            let params = try JSONSerialization.jsonObject(with: JSONEncoder().encode(values))
            let script = try XCTUnwrap(manifest.writeReadbackDomJS)
            // The page is static. Advance the collector's bounded polling loop
            // on microtasks so negative cases never depend on elapsed time.
            let raw = try await page.callAsyncJavaScript("""
                const fixture = new DOMParser().parseFromString(html, 'text/html');
                document.body.replaceChildren(...fixture.body.childNodes);
                const setTimeout = (resolve) => Promise.resolve().then(resolve);
                \(script)
                """, arguments: ["html": html, "params": params], in: nil, contentWorld: .world(name: "WriteReadback"))
            let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(raw))
            let dom = try JSONDecoder().decode(JSONValue.self, from: data)
            let input = JSONValue.object([
                "mode": .string("verify_readback"), "capability": .string(id), "params": .object(values),
                "payload": .object(["domReadback": dom]),
            ])
            let result = try await Task.detached {
                try EngramSandbox.transform(module: package.moduleSource, input: input)
            }.value
            XCTAssertEqual(result["status"], .string(expected), "\(id) with \(html)")
            if let invited { XCTAssertEqual(result["output"]?["invitedCount"], .int(invited)) }
        }

        let linkedIn: [(CapabilityPackage, String, String)] = [
            (BuiltInCapabilities.linkedInPostCreateV1, "Your post could not be posted.", "Post successful."),
            (BuiltInCapabilities.linkedInPostRepostV1, "This post was not reposted.", "Repost successful."),
            (BuiltInCapabilities.linkedInCompanyPostCreateV1, "Your post was not posted.", "Your post was posted."),
            (BuiltInCapabilities.linkedInCompanyInviteFollowersV1, "Invitations were not sent.", "Invitations sent."),
        ]
        func toast(_ message: String) -> String {
            "<div role=\"alert\" class=\"artdeco-toast-item\">\(message)</div>"
        }
        for (package, failure, success) in linkedIn {
            try await check(package, toast(failure), "unknown")
            try await check(package, toast(success), "applied")
            try await check(package, toast(success) + toast(failure), "unknown")
            try await check(package, toast("Pending approval. " + success), "unknown")
            try await check(package, toast(success) + toast("Waiting for approval"), "unknown")
            try await check(package, toast(success) + #"<div role="status">Delivery failed.</div>"#, "unknown")
        }

        let invite = BuiltInCapabilities.linkedInCompanyInviteFollowersV1
        let two = "ACoAA0000000002,ACoAA0000000003"
        let partial = toast("1 invitation sent.")
        let complete = toast("2 invitations were sent.")
        try await check(invite, partial, "unknown", profileIds: two)
        try await check(invite, partial + complete, "unknown", profileIds: two)
        try await check(invite, complete + partial, "unknown", profileIds: two)
        try await check(invite, toast("Invitations sent."), "unknown", profileIds: two)
        try await check(invite, toast("Invitation sent.") + complete, "unknown", profileIds: two)
        try await check(invite, toast("1 of 2 invitations sent.") + complete, "unknown", profileIds: two)
        try await check(invite, toast("0 invitations sent.") + complete, "unknown", profileIds: two)
        try await check(invite, complete, "unknown")
        try await check(invite, complete, "applied", profileIds: two, invited: 2)
        try await check(invite, complete + complete, "applied", profileIds: two + ",ACoAA0000000002", invited: 2)
        try await check(invite, partial, "applied", profileIds: "ACoAA0000000002, ACoAA0000000002", invited: 1)
        let picker = #"<div class="org-invite-to-follow-picker__modal">Invite</div>"#
        try await check(invite, picker + toast("Network error"), "unknown", profileIds: two)
        try await check(invite, picker + complete, "unknown", profileIds: two)

        let x = BuiltInCapabilities.xThreadCreateV1
        let oldThread = """
            <a data-testid="AppTabBar_Profile_Link" href="https://x.com/ada">Profile</a>
            <article data-testid="tweet"><span data-testid="tweetText">First post in thread</span>
              <a href="/ada/status/123456789">Earlier post</a></article>
            """
        let xModal = #"<div aria-modal="true"><div data-testid="tweetTextarea_0">Draft</div></div>"#
        try await check(x, oldThread, "unknown")
        try await check(x, xModal, "unknown")
        try await check(x, xModal + toast("Your posts were sent."), "unknown")
        try await check(x, toast("Your posts were sent."), "applied")
        try await check(x, toast("Your posts were sent. Something went wrong."), "unknown")
        try await check(x, toast("Your posts were sent.") + toast("Your posts were not sent."), "unknown")
        try await check(x, oldThread + toast(#"Your posts were sent. <a href="/other/status/999">View</a>"#), "unknown")
        try await check(x, xModal + toast("Network error"), "unknown")
        try await check(x, xModal + toast("Whoops! You already said that."), "absent")

        let bskyModal = #"<div data-testid="composePostView">Draft</div>"#
        for (package, text, confirmation) in [
            (BuiltInCapabilities.blueskyPostCreateV1, "Hello Bluesky from Vapor Browser.", "Your post was sent"),
            (BuiltInCapabilities.blueskyThreadCreateV1, "First post in thread", "Your posts were sent"),
        ] {
            let oldPost = """
                <a aria-label="Profile" href="/profile/ada.bsky.social">Profile</a>
                <div data-testid="feedItem-by-ada.bsky.social"><span data-testid="postText">\(text)</span>
                  <a href="/profile/ada.bsky.social/post/3koldpost0001">Earlier post</a></div>
                """
            try await check(package, oldPost, "unknown")
            try await check(package, bskyModal, "unknown")
            try await check(package, bskyModal + toast(confirmation), "unknown")
            try await check(package, toast(confirmation), "applied")
            try await check(package, toast(confirmation) + toast("Failed to send"), "unknown")
            try await check(package, toast(confirmation) + toast("Your post was not sent."), "unknown")
            try await check(package, bskyModal + toast("Network error"), "unknown")
            let foreignLink = #"<a href="/profile/other.bsky.social/post/3kother00001">View</a>"#
            try await check(package, oldPost + toast(confirmation + ". " + foreignLink), "unknown")
            try await check(package, #"<button data-testid="signInButton">Sign in</button>"# + toast(confirmation), "unknown")
        }
        let delete = BuiltInCapabilities.blueskyPostDeleteV1
        let deleteModal = #"<div data-testid="confirmModal">Confirm deletion</div>"#
        try await check(delete, deleteModal, "unknown")
        try await check(delete, deleteModal + toast("Post deleted"), "unknown")
        try await check(delete, toast("Post deleted"), "applied")
        try await check(delete, toast("Post deleted") + toast("Could not delete post"), "unknown")
        try await check(delete, toast("Post deleted") + toast("Post was not deleted"), "unknown")
        try await check(delete, deleteModal + toast("Network error"), "unknown")
    }
}
