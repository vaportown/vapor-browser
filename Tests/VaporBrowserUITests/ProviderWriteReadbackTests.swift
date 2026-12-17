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

    private struct Example {
        let package: CapabilityPackage
        let params: [String: JSONValue]
        let html: String
        let path: String
        let expected: String
        let invited: Int64?
    }

    // Cross into WebKit once per operation. Each example replaces the entire
    // body and starts the collector with new parameters and local variables.
    private func collect(_ examples: [Example], in page: WKWebView) async throws -> [JSONValue] {
        let package = try XCTUnwrap(examples.first?.package)
        let script = try XCTUnwrap(package.manifest.writeReadbackDomJS)
        let rows: [[String: JSONValue]] = examples.map {
            ["html": .string($0.html), "path": .string($0.path), "params": .object($0.params)]
        }
        let fixtures = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rows))
        let raw = try await page.callAsyncJavaScript("""
            const collect = async (params) => {
                // Static pages advance bounded polling loops on microtasks.
                const setTimeout = (resolve) => Promise.resolve().then(resolve);
                \(script)
            };
            const results = [];
            for (const {html, path, params} of fixtures) {
                if (location.pathname !== path) history.replaceState(null, "", path);
                const fixture = new DOMParser().parseFromString(html, 'text/html');
                document.body.replaceChildren(...fixture.body.childNodes);
                results.push(await collect(params));
            }
            return results;
            """, arguments: ["fixtures": fixtures], in: nil, contentWorld: .world(name: "WriteReadback"))
        let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(raw))
        let values = try JSONDecoder().decode([JSONValue].self, from: data)
        XCTAssertEqual(values.count, examples.count, package.manifest.id.rawValue)
        return values
    }

    private func verify(_ examples: [Example], pages: [String: WKWebView]) async throws {
        // Each projection uses a fresh QuickJS process. Start the next collector
        // while the previous operation's results are being projected.
        let groups = Dictionary(grouping: examples) { $0.package.manifest.id.rawValue }
        try await withThrowingTaskGroup(of: (String, [JSONValue]).self) { group in
            for id in groups.keys.sorted() {
                let batch = try XCTUnwrap(groups[id])
                let package = try XCTUnwrap(batch.first?.package)
                let origin = try XCTUnwrap(package.manifest.allowedOrigins.first)
                let values = try await collect(batch, in: XCTUnwrap(pages[origin]))
                let inputs = zip(batch, values).map { example, dom in
                    JSONValue.object([
                        "mode": .string("verify_readback"), "capability": .string(id),
                        "params": .object(example.params), "payload": .object(["domReadback": dom]),
                    ])
                }
                let module = package.moduleSource
                group.addTask {
                    (id, try inputs.map { try EngramSandbox.transform(module: module, input: $0) })
                }
            }
            var verified = 0
            for try await (id, results) in group {
                let batch = try XCTUnwrap(groups[id])
                XCTAssertEqual(results.count, batch.count, id)
                for (example, result) in zip(batch, results) {
                    XCTAssertEqual(result["status"], .string(example.expected), "\(id) with \(example.html)")
                    if let invited = example.invited { XCTAssertEqual(result["output"]?["invitedCount"], .int(invited)) }
                    verified += 1
                }
            }
            XCTAssertEqual(verified, examples.count)
        }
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

        var examples: [Example] = []
        func add(
            _ package: CapabilityPackage, _ html: String, _ expected: String,
            profileIds: String? = nil, invited: Int64? = nil,
            path: String = "/", action: String? = nil, userId: String? = nil
        ) throws {
            let sample = try XCTUnwrap(package.fixtures.first { $0.expectedOutput["status"] == .string("applied") })
            var values = sample.params
            if let profileIds { values["profileIds"] = .string(profileIds) }
            if let action { values["action"] = .string(action) }
            if let userId { values["userId"] = .string(userId) }
            examples.append(Example(package: package, params: values, html: html, path: path,
                                    expected: expected, invited: invited))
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
            try add(package, toast(failure), "unknown")
            try add(package, toast(success), "applied")
            try add(package, toast(success) + toast(failure), "unknown")
            try add(package, toast("Pending approval. " + success), "unknown")
            try add(package, toast(success) + toast("Waiting for approval"), "unknown")
            try add(package, toast(success) + #"<div role="status">Delivery failed.</div>"#, "unknown")
        }

        let connect = BuiltInCapabilities.linkedInNetworkConnectV1
        let member = "/in/grace-hopper/"
        let sent = toast("Invitation sent.")
        let unsent = toast("No invitation sent.")
        try add(connect, sent, "applied", path: member)
        try add(connect, sent, "unknown", path: "/in/elsewhere/")
        try add(connect, unsent, "unknown", path: member)
        try add(connect, sent + unsent, "unknown", path: member)
        try add(connect, unsent + sent, "unknown", path: member)
        try add(connect, toast("You are not following Ada."), "unknown", path: member, action: "follow")
        try add(connect, toast("You have not unfollowed Ada."), "unknown", path: member, action: "unfollow")
        try add(connect, toast("You're no longer following Grace Hopper."), "applied", path: member, action: "unfollow")

        let moderate = BuiltInCapabilities.xUserModerateV1
        let profile = "/grace_hopper"
        func notice(_ text: String) -> String { #"<div data-testid="toast">"# + text + "</div>" }
        let block = notice("Blocked @grace_hopper")
        let reverse = notice("Unblocked @grace_hopper")
        try add(moderate, block, "applied", path: profile)
        try add(moderate, block, "unknown", path: "/other")
        try add(moderate, block + reverse, "unknown", path: profile)
        try add(moderate, reverse + block, "unknown", path: profile)
        try add(moderate, notice("Blocked @elsewhere"), "unknown", path: profile)
        try add(moderate, notice("You were blocked by @grace_hopper"), "unknown", path: profile)
        try add(moderate, notice("Blocked @grace_hopper, then undone"), "unknown", path: profile)
        let follow = BuiltInCapabilities.xUserFollowV1
        let button = """
            <div data-testid="primaryColumn"><div data-testid="placementTracking">
              <button data-testid="1234-follow">Follow</button></div></div>
            """
        let unfollowed = notice("Unfollowed @grace_hopper")
        let followed = notice("You followed @grace_hopper")
        try add(follow, button + unfollowed, "applied", path: profile, action: "unfollow", userId: "1234")
        try add(follow, button + followed, "unknown", path: profile, action: "unfollow", userId: "1234")
        try add(follow, button + unfollowed + followed, "unknown", path: profile, action: "unfollow", userId: "1234")
        try add(follow, button + followed + unfollowed, "unknown", path: profile, action: "unfollow", userId: "1234")

        let unblock = button.replacingOccurrences(of: "1234-follow", with: "1234-unblock")
        let hidden = button.replacingOccurrences(of: "<button ", with: "<button hidden ")
        try add(moderate, unblock, "unknown", path: profile)
        try add(moderate, unblock, "unknown", path: profile, userId: "4567")
        try add(moderate, unblock, "applied", path: profile, userId: "1234")
        try add(moderate, hidden, "unknown", path: profile, action: "unblock", userId: "1234")
        try add(moderate, #"<div data-testid="primaryColumn"><div data-testid="UserDescription">You have muted posts from this account</div></div>"#,
                        "unknown", path: profile, action: "mute")
        try add(follow, hidden, "unknown", path: profile, action: "unfollow", userId: "1234")
        let conflict = button.replacingOccurrences(of: "</button>", with: #"</button><button data-testid="1234-unfollow">Unfollow</button>"#)
        try add(follow, conflict, "unknown", path: profile, action: "follow", userId: "1234")

        let invite = BuiltInCapabilities.linkedInCompanyInviteFollowersV1
        let two = "ACoAA0000000002,ACoAA0000000003"
        let partial = toast("1 invitation sent.")
        let complete = toast("2 invitations were sent.")
        try add(invite, partial, "unknown", profileIds: two)
        try add(invite, partial + complete, "unknown", profileIds: two)
        try add(invite, complete + partial, "unknown", profileIds: two)
        try add(invite, toast("Invitations sent."), "unknown", profileIds: two)
        try add(invite, toast("Invitation sent.") + complete, "unknown", profileIds: two)
        try add(invite, toast("1 of 2 invitations sent.") + complete, "unknown", profileIds: two)
        try add(invite, toast("0 invitations sent.") + complete, "unknown", profileIds: two)
        try add(invite, complete, "unknown")
        try add(invite, complete, "applied", profileIds: two, invited: 2)
        try add(invite, complete + complete, "applied", profileIds: two + ",ACoAA0000000002", invited: 2)
        try add(invite, partial, "applied", profileIds: "ACoAA0000000002, ACoAA0000000002", invited: 1)
        let picker = #"<div class="org-invite-to-follow-picker__modal">Invite</div>"#
        try add(invite, picker + toast("Network error"), "unknown", profileIds: two)
        try add(invite, picker + complete, "unknown", profileIds: two)

        let x = BuiltInCapabilities.xThreadCreateV1
        let oldThread = """
            <a data-testid="AppTabBar_Profile_Link" href="https://x.com/ada">Profile</a>
            <article data-testid="tweet"><span data-testid="tweetText">First post in thread</span>
              <a href="/ada/status/123456789">Earlier post</a></article>
            """
        let xModal = #"<div aria-modal="true"><div data-testid="tweetTextarea_0">Draft</div></div>"#
        try add(x, oldThread, "unknown")
        try add(x, xModal, "unknown")
        try add(x, xModal + toast("Your posts were sent."), "unknown")
        try add(x, toast("Your posts were sent."), "applied")
        try add(x, toast("Your posts were sent. Something went wrong."), "unknown")
        try add(x, toast("Your posts were sent.") + toast("Your posts were not sent."), "unknown")
        try add(x, oldThread + toast(#"Your posts were sent. <a href="/other/status/999">View</a>"#), "unknown")
        try add(x, xModal + toast("Network error"), "unknown")
        try add(x, xModal + toast("Whoops! You already said that."), "absent")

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
            try add(package, oldPost, "unknown")
            try add(package, bskyModal, "unknown")
            try add(package, bskyModal + toast(confirmation), "unknown")
            try add(package, toast(confirmation), "applied")
            try add(package, toast(confirmation) + toast("Failed to send"), "unknown")
            try add(package, toast(confirmation) + toast("Your post was not sent."), "unknown")
            try add(package, bskyModal + toast("Network error"), "unknown")
            let foreignLink = #"<a href="/profile/other.bsky.social/post/3kother00001">View</a>"#
            try add(package, oldPost + toast(confirmation + ". " + foreignLink), "unknown")
            try add(package, #"<button data-testid="signInButton">Sign in</button>"# + toast(confirmation), "unknown")
        }
        let delete = BuiltInCapabilities.blueskyPostDeleteV1
        let deleteModal = #"<div data-testid="confirmModal">Confirm deletion</div>"#
        try add(delete, deleteModal, "unknown")
        try add(delete, deleteModal + toast("Post deleted"), "unknown")
        try add(delete, toast("Post deleted"), "applied")
        try add(delete, toast("Post deleted") + toast("Could not delete post"), "unknown")
        try add(delete, toast("Post deleted") + toast("Post was not deleted"), "unknown")
        try add(delete, deleteModal + toast("Network error"), "unknown")

        try await verify(examples, pages: pages)
    }
}
