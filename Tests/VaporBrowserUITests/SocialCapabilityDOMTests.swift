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

    // Reuse only the offscreen view for consecutive cases on the same site.
    // Each case loads a fresh document before installing fixtures. A case
    // running concurrently must allocate its own view.
    private static var idle: WKWebView?
    private var loaded = false

    override class func tearDown() {
        Task { @MainActor in idle = nil }
        super.tearDown()
    }

    private func page(_ host: String) -> WKWebView {
        NativeTestApplication.start()
        let view: WKWebView
        if let idle = Self.idle, idle.url?.host == host {
            view = idle
        } else {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = NativeTestApplication.statelessPages
            view = WKWebView(frame: NSRect(x: 0, y: 0, width: 840, height: 640), configuration: configuration)
        }
        Self.idle = nil
        addTeardownBlock { @MainActor in
            view.stopLoading()
            Self.idle = view
        }
        return view
    }

    private func load(_ page: WKWebView, origin: String, path: String, html: String) async throws {
        let url = try XCTUnwrap(URL(string: origin + path))
        if !loaded || page.url?.host != url.host {
            let navigation = Load(expectation(description: "Load synthetic page"))
            page.navigationDelegate = navigation
            defer { withExtendedLifetime(navigation) { page.navigationDelegate = nil } }
            page.loadSimulatedRequest(URLRequest(url: url), responseHTML: """
                <meta charset="utf-8">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
                <body></body>
                """)
            await fulfillment(of: [navigation.done], timeout: 5)
            XCTAssertEqual(page.url, url)
            let fresh = try await page.evaluateJavaScript("document.body.childElementCount === 0")
            XCTAssertEqual(fresh as? Bool, true, "A new test needs an empty document")
            loaded = true
        }
        // Exercise updated tab contents in the same document, including hidden
        // lists and menus left behind by an earlier selection.
        _ = try await page.callAsyncJavaScript("""
            history.replaceState(null, '', path);
            const fixture = new DOMParser().parseFromString(html, 'text/html');
            document.body.replaceChildren(...fixture.body.childNodes);
            """, arguments: ["path": path, "html": html], in: nil, contentWorld: .page)
    }

    private func extract(
        _ package: CapabilityPackage, on page: WKWebView, path: String, params: [String: String], html: String
    ) async throws -> [String: Any] {
        try await load(page, origin: XCTUnwrap(package.manifest.allowedOrigins.first), path: path, html: html)
        let result = try await page.callAsyncJavaScript(
            XCTUnwrap(package.manifest.rung2DomExtractorJS),
            arguments: ["params": params], in: nil, contentWorld: .world(name: "SocialFixture")
        )
        return try XCTUnwrap(result as? [String: Any])
    }

    func testBlueskySearchFindsRowsWithoutTestIdentifiers() async throws {
        let page = page("bsky.app")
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
              <div data-testid="feedItem-by-ada.example"><a href="/profile/ada.example/post/two">2h</a>
                <div role="link"><a href="/profile/grace.example/post/three">Quote</a>
                  <div data-testid="postText">Quoted words</div><span data-testid="likeCount">41</span>
                </div>
              </div>
              <div aria-hidden="true"><div role="link"><a href="/profile/ada.example/post/old">Old</a></div></div>
            </div>
            """)
        let posts = try XCTUnwrap(rows["posts"] as? [[String: Any]])
        XCTAssertEqual(posts.compactMap { $0["rkey"] as? String }, ["one", "two"])
        XCTAssertEqual(posts.first?["text"] as? String, "First")
        XCTAssertEqual(posts.last?["text"] as? String, "")
        XCTAssertEqual(posts.last?["likeCount"] as? String, "0")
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
        let page = page("bsky.app")
        let notifications = BuiltInCapabilities.blueskyNotificationsReadV1
        let html = """
            <div data-testid="notificationsScreen">
              <div role="tablist"><div role="tab">All</div><div role="tab">Replies</div></div>
              <div data-testid="notificationsList-all" hidden>
                <div role="link" data-testid="notification-like-1">Old like</div>
              </div>
              <div data-testid="notificationsList-conversations">
                <div aria-hidden="true"><div role="link" data-testid="notification-like-3">Stale like</div></div>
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

    private static func tiktokData(_ scope: String) -> String {
        """
        <div><script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">{"__DEFAULT_SCOPE__":{\(scope)}}</script></div>
        """
    }

    func testTikTokPostReadsPageDataAndTopLevelComments() async throws {
        let page = page("www.tiktok.com")
        let item = #""webapp.video-detail":{"statusCode":0,"itemInfo":{"itemStruct":{"id":"7300000000000000001","desc":"Crumb shot","createTime":1797000000,"author":{"id":"7000000000000000001","uniqueId":"ada.bakes","nickname":"Ada Baker","secUid":"MS4wSynthetic","verified":false},"stats":{"playCount":1200},"statsV2":{"playCount":"1200","diggCount":"85"},"music":{"id":"7100000000000000001","title":"original sound","authorName":"Ada Baker","original":true},"video":{"duration":42,"playAddr":"https://example.org/video"},"textExtra":[{"hashtagName":"sourdough"}]}}}"#
        let post = try await extract(BuiltInCapabilities.tiktokPostReadV1, on: page,
                                     path: "/@ada.bakes/video/7300000000000000001",
                                     params: ["videoId": "7300000000000000001"], html: Self.tiktokData(item) + """
            <div class="CommentListContainer">
              <div class="CommentObject">
                <div class="CommentItem">
                  <div data-e2e="comment-username-1"><a href="/@grace_cooks"><p>Grace Cook</p></a></div>
                  <span data-e2e="comment-level-1"><span>That crumb is perfect</span></span>
                  <div><span>2d ago</span><div><p data-e2e="comment-reply-1" role="button">Reply</p></div></div>
                  <div data-key-interaction="comment_like" role="button" aria-label="Like 1.2K likes"><span>1.2K</span></div>
                </div>
                <div class="ReplyContainer">View 4 replies
                  <div data-e2e="comment-username-2"><a href="/@ada.bakes">Ada Baker</a></div>
                  <span data-e2e="comment-level-2">Thanks</span>
                </div>
              </div>
              <div class="CommentObject">
                <div class="CommentItem">
                  <div data-e2e="comment-username-1"><a href="/@ada.bakes"><p>Ada Baker</p></a><span>Creator</span></div>
                  <span data-e2e="comment-level-1"><span>Recipe in bio</span></span>
                  <div><span>1d ago</span><div><p data-e2e="comment-reply-1" role="button">Reply</p></div></div>
                  <div data-key-interaction="comment_like" role="button"><span>8</span></div>
                </div>
              </div>
            </div>
            """)
        XCTAssertEqual(post["pathname"] as? String, "/@ada.bakes/video/7300000000000000001")
        XCTAssertEqual(post["statusCode"] as? Int, 0)
        let raw = try XCTUnwrap(post["item"] as? [String: Any])
        XCTAssertEqual(raw["id"] as? String, "7300000000000000001")
        XCTAssertNil(raw["video"].flatMap { ($0 as? [String: Any])?["playAddr"] }, "The extractor keeps only the fields the read needs")
        let comments = try XCTUnwrap(post["comments"] as? [[String: Any]])
        XCTAssertEqual(comments.compactMap { $0["authorPath"] as? String }, ["/@grace_cooks", "/@ada.bakes"])
        XCTAssertEqual(comments.compactMap { $0["text"] as? String }, ["That crumb is perfect", "Recipe in bio"])
        XCTAssertEqual(comments.first?["time"] as? String, "2d ago")
        XCTAssertEqual(comments.first?["likes"] as? String, "1.2K")
        XCTAssertEqual(comments.first?["replies"] as? String, "4")
        XCTAssertEqual(comments.last?["byCreator"] as? Bool, true)
        let click = try XCTUnwrap(BuiltInCapabilities.tiktokPostReadV1.manifest.rung2Steps.first { $0.kind == .click })
        XCTAssertEqual(click.locator?.cssSelector, "[data-e2e=\"comment-icon\"]")
        XCTAssertEqual(click.whenSelectorAbsent, "[data-e2e=\"comment-level-1\"]")
    }

    func testTikTokProfileAndSearchReadPageDataAndCards() async throws {
        let page = page("www.tiktok.com")
        let user = #""webapp.user-detail":{"statusCode":0,"userInfo":{"user":{"id":"7000000000000000001","uniqueId":"ada.bakes","nickname":"Ada Baker","signature":"Bakes bread","privateAccount":false},"statsV2":{"followerCount":"15300","videoCount":"2"}}}"#
        let profile = try await extract(BuiltInCapabilities.tiktokProfileReadV1, on: page, path: "/@ada.bakes",
                                        params: ["handle": "ada.bakes"], html: Self.tiktokData(user) + """
            <div data-e2e="user-page">
              <div data-e2e="user-post-item"><a href="https://www.tiktok.com/@ada.bakes/video/7300000000000000001">
                <img alt="Crumb shot"><strong data-e2e="video-views">1.2K</strong></a></div>
              <div data-e2e="user-post-item"><span>Loading</span></div>
            </div>
            """)
        XCTAssertEqual((profile["user"] as? [String: Any])?["uniqueId"] as? String, "ada.bakes")
        XCTAssertEqual((profile["stats"] as? [String: Any])?["followerCount"] as? String, "15300")
        let grid = try XCTUnwrap(profile["posts"] as? [[String: Any]])
        XCTAssertEqual(grid.compactMap { $0["path"] as? String }, ["/@ada.bakes/video/7300000000000000001"])
        XCTAssertEqual(grid.first?["views"] as? String, "1.2K")
        XCTAssertEqual(profile["gridEmpty"] as? Bool, false)

        let search = BuiltInCapabilities.tiktokSearchReadV1
        let videos = try await extract(search, on: page, path: "/search/video?q=sourdough",
                                       params: ["query": "sourdough", "tab": "videos"], html: """
            <div data-e2e="search_video-item-list">
              <div id="grid-item-container-0">
                <div data-e2e="search_video-item"><a href="https://www.tiktok.com/@ada.bakes/video/7300000000000000001">
                  <strong data-e2e="video-views">93.4K</strong></a></div>
                <div data-e2e="search-card-desc">
                  <div data-e2e="search-card-video-caption"><span>Crumb shot</span></div>
                  <a data-e2e="search-card-user-link" href="/@ada.bakes"><p data-e2e="search-card-user-unique-id">Ada Baker</p></a>
                </div>
              </div>
              <div id="grid-item-container-1"><div data-e2e="search_video-item"><span>Live</span></div></div>
            </div>
            """)
        XCTAssertEqual(videos["query"] as? String, "sourdough")
        let cards = try XCTUnwrap(videos["posts"] as? [[String: Any]])
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards.first?["text"] as? String, "Crumb shot")
        XCTAssertEqual(cards.first?["authorName"] as? String, "Ada Baker")
        let people = try await extract(search, on: page, path: "/search/user?q=grace",
                                       params: ["query": "grace", "tab": "users"], html: """
            <div data-e2e="search-user-results">
              <a href="/@grace_cooks"><div><p>Grace Cook</p><p>grace_cooks</p>
                <div><p>824.5K</p><p>Followers</p></div><p> · </p><div><p>12.5M</p><p>Likes</p></div></div></a>
            </div>
            """)
        let users = try XCTUnwrap(people["users"] as? [[String: Any]])
        XCTAssertEqual(users.first?["path"] as? String, "/@grace_cooks")
        XCTAssertEqual(users.first?["handle"] as? String, "grace_cooks")
        XCTAssertEqual(users.first?["followers"] as? String, "824.5K")
        XCTAssertEqual(users.first?["likes"] as? String, "12.5M")
    }

    func testTikTokFeedAndActivityReadTheDrawnLists() async throws {
        let page = page("www.tiktok.com")
        let feed = try await extract(BuiltInCapabilities.tiktokFeedReadV1, on: page, path: "/following",
                                     params: ["feed": "following"], html: """
            <a data-e2e="nav-profile" href="/@viewer.example">Profile</a>
            <article data-e2e="recommend-list-item-container">
              <a data-e2e="video-author-avatar" href="/@ada.bakes">Ada</a>
              <div id="xgwrapper-0-7300000000000000001"></div>
              <div data-e2e="video-desc">Crumb shot</div>
            </article>
            <article data-e2e="recommend-list-item-container"><div id="xgwrapper-1-7300000000000000002"></div></article>
            """)
        XCTAssertEqual(feed["signedIn"] as? Bool, true)
        let posts = try XCTUnwrap(feed["posts"] as? [[String: Any]])
        XCTAssertEqual(posts.compactMap { $0["path"] as? String }, ["/@ada.bakes/video/7300000000000000001"])
        XCTAssertEqual((feed["preloaded"] as? [Any])?.count, 0)

        let activity = try await extract(BuiltInCapabilities.tiktokNotificationsReadV1, on: page, path: "/explore",
                                         params: ["tab": "followers"], html: """
            <a data-e2e="nav-profile" href="/@viewer.example">Profile</a>
            <div data-e2e="inbox-bar">
              <button data-e2e="all" aria-selected="false">All activity</button>
              <button data-e2e="followers" aria-selected="true">Followers</button>
            </div>
            <div data-e2e="inbox-list"><p>Previous</p><ul>
              <li><div data-e2e="inbox-list-item"><a data-e2e="inbox-title" href="/@grace_cooks">Grace Cook</a>
                <p data-e2e="inbox-content"><span><span>started following you.</span><span> · 9-26</span></span></p>
                <button data-e2e="follow-back">Follow back</button></div></li>
            </ul></div>
            """)
        XCTAssertEqual(activity["selectedTab"] as? String, "followers")
        let rows = try XCTUnwrap(activity["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["actorPath"] as? String, "/@grace_cooks")
        XCTAssertEqual(rows.first?["content"] as? String, "started following you. · 9-26")
        XCTAssertEqual(activity["empty"] as? Bool, false)
        let opens = BuiltInCapabilities.tiktokNotificationsReadV1.manifest.rung2Steps.filter { $0.kind == .click }
        XCTAssertEqual(opens.first?.whenSelectorAbsent, "[data-e2e=\"inbox-list\"]", "Activity opens only when it is closed")
    }

    func testSubstackHomeRequiresOneSelectedFeed() async throws {
        let page = page("substack.com")
        let feed = BuiltInCapabilities.substackFeedReadV1
        let menu = #"<button aria-haspopup="menu" aria-expanded="false">For you<svg></svg></button>"#
        let following = menu.replacingOccurrences(of: "For you", with: "Following")
        let rows = """
            <div role="navigation"><div><a role="button" aria-label="Reader" href="/@reader">Profile</a></div></div>
            <aside><article><a href="/@other/note/c-222">1h</a><div class="ProseMirror FeedProseMirror">Outside</div></article></aside>
            <div role="dialog"><article><a href="/@other/note/c-333">2h</a><div class="ProseMirror FeedProseMirror">Dialog</div></article></div>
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
            XCTAssertEqual(result["observedViewerHandle"] as? String, "reader")
            XCTAssertEqual((result["items"] as? [Any])?.count, 1)
        }
        let ambiguous = try await extract(feed, on: page, path: "/", params: [:], html: menu + rows + """
            <div role="navigation"><div><a role="button" aria-label="Reader" href="/@other">Profile</a></div></div>
            """)
        XCTAssertTrue(ambiguous["observedViewerHandle"] is NSNull)
    }

    private func check(
        _ expected: Bool, _ package: CapabilityPackage, _ index: Int, on page: WKWebView,
        params: [String: String], before: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await check(
            expected, package.manifest.rung2Steps[index], origin: XCTUnwrap(package.manifest.allowedOrigins.first),
            on: page, params: params, before: before, file: file, line: line
        )
    }

    private func check(
        _ expected: Bool, _ step: CapabilityUIStep, origin: String, on page: WKWebView,
        params: [String: String], before: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let data = try JSONEncoder().encode(XCTUnwrap(step.locator))
        var locator = String(decoding: data, as: UTF8.self)
        for (key, value) in params {
            locator = locator.replacingOccurrences(of: "{{" + key + "}}", with: value)
        }
        let outcome = try await page.callAsyncJavaScript(
            before + CheckedUIAction.program(for: step),
            arguments: [
                "expectedOrigin": origin,
                "locatorJSON": locator, "params": params, "valueText": step.paramName.flatMap { params[$0] } ?? "",
            ], in: nil, contentWorld: .world(name: "SocialFixture")
        )
        XCTAssertEqual(outcome as? Bool, expected, file: file, line: line)
    }

    func testRedditStopsWhenTheViewerOrTargetChangesAfterConfirmation() async throws {
        let page = page("www.reddit.com")
        let origin = "https://www.reddit.com"
        var params = [
            "viewerId": "t2_abc", "viewerName": "ada", "handle": "bob", "action": "follow", "profileArea": "main",
            "subreddit": "rust", "postId": "ab1234", "postTitle": "Sample", "title": "Approved title", "text": "Approved reply",
        ]
        let viewer = """
            <shreddit-app logged-in-user-id="t2_abc"><a href="/user/ada/dashboard/">Ada</a></shreddit-app>
            """
        let post = """
            <shreddit-post id="t3_ab1234" subreddit-name="rust" user-id="t2_abc" post-title="Sample">
            """
        let path = "/r/rust/comments/ab1234/"
        func change(_ script: String) async throws {
            _ = try await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        let follow = BuiltInCapabilities.redditUserFollowV1
        try await load(page, origin: origin, path: "/user/bob/", html: viewer + """
            <main><a href="/user/bob/">Bob</a><h1>u/sam</h1><button>Follow</button></main>
            """)
        try await check(false, follow, 0, on: page, params: params)
        try await change("document.querySelector('h1').innerText='u/bob'; document.querySelector('button').innerText='Unfollow'")
        try await check(false, follow, 0, on: page, params: params)
        try await change("document.querySelector('button').innerText='Follow'")
        try await check(true, follow, 0, on: page, params: params)
        try await change("document.querySelector('shreddit-app').setAttribute('logged-in-user-id','t2_other')")
        try await check(false, follow, 0, on: page, params: params)

        for wrapper in ["div", "section"] {
            try await load(page, origin: origin, path: "/user/bob/", html: viewer + """
                <main><header><a href="/user/bob/posts/">Bob</a><h1>u/bob</h1><button>Follow</button></header></main>
                """)
            try await check(true, follow, 0, on: page, params: params)
            try await change("""
                document.querySelector('main button').remove();
                document.querySelector('main').insertAdjacentHTML('beforeend',
                  '<\(wrapper)><a href="/user/sam/">u/sam</a><button>Follow</button></\(wrapper)>');
                """)
            try await check(false, follow, 0, on: page, params: params)
        }
        try await load(page, origin: origin, path: "/user/bob/", html: viewer + """
            <main><a href="/user/bob/posts/">Bob</a><h1>u/bob</h1>
              <div><a href="/user/sam/">Sam</a><button>Follow</button></div>
            </main>
            """)
        try await check(false, follow, 0, on: page, params: params)

        let engage = BuiltInCapabilities.redditPostEngageV1
        params["action"] = "save"
        try await load(page, origin: origin, path: path, html: viewer + post + """
            <shreddit-post-overflow-menu><button>Menu</button></shreddit-post-overflow-menu></shreddit-post>
            """)
        try await change("""
            const menu = document.querySelector('shreddit-post-overflow-menu');
            const root = menu.attachShadow({mode:'open'});
            root.innerHTML = '<slot></slot><div id="post-overflow-save"><span role="menuitem">Save</span></div>';
            const item = root.querySelector('span');
            menu.querySelector('button').onclick = () => item.textContent = 'Unsave';
            item.onclick = () => document.body.dataset.saved = '1';
            """)
        try await check(true, engage, 1, on: page, params: params)
        try await check(false, engage, 3, on: page, params: params)
        try await change("""
            if (document.body.dataset.saved) throw Error('Unsave was clicked');
            document.querySelector('shreddit-post-overflow-menu').shadowRoot.querySelector('span').textContent = 'Save';
            """)
        try await check(true, engage, 3, on: page, params: params)
        try await change("""
            if (!document.body.dataset.saved) throw Error('Save was skipped');
            document.querySelector('shreddit-post').attachShadow({mode:'open'}).innerHTML =
              '<button upvote aria-pressed="false">Up</button><button downvote aria-pressed="true">Down</button>';
            """)
        params.merge(["action": "upvote", "voteButton": "upvote", "previousState": "none", "pressedBefore": "false"]) { _, new in new }
        try await check(false, engage, 0, on: page, params: params)
        params["previousState"] = "downvote"
        try await check(true, engage, 0, on: page, params: params)

        let comment = BuiltInCapabilities.redditCommentCreateV1
        try await load(page, origin: origin, path: path, html: viewer + "<main>" + post + """
            Sample</shreddit-post><shreddit-composer>
            <div role="textbox" contenteditable="true" name="body">Private draft</div>
            <button type="submit" slot="submit-button">Comment</button></shreddit-composer></main>
            """)
        try await check(false, comment, 2, on: page, params: params)
        try await change("""
            const editor = document.querySelector('[name=body]');
            if (editor.textContent !== 'Private draft') throw Error('Draft lost');
            editor.textContent = '';
            """)
        try await check(true, comment, 2, on: page, params: params)
        try await check(true, comment, 4, on: page, params: params)
        try await change("""
            const composer = document.querySelector('shreddit-composer');
            composer.insertAdjacentHTML('beforeend', '<input type="hidden" name="parent" value="t1_other">');
            """)
        try await check(false, comment, 4, on: page, params: params)
        try await change("document.querySelector('input').value = 't3_ab1234'")
        try await check(true, comment, 4, on: page, params: params)
        try await change("""
            const file = document.createElement('input');
            file.type = 'file';
            const data = new DataTransfer();
            data.items.add(new File(['sample'], 'sample.txt', {type: 'text/plain'}));
            file.files = data.files;
            document.querySelector('shreddit-composer').append(file);
            """)
        try await check(false, comment, 4, on: page, params: params)
        try await change("document.querySelector('input[type=file]').remove()")
        try await change("document.querySelector('[name=body]').textContent = 'Restored draft'")
        try await check(false, comment, 4, on: page, params: params)

        let create = BuiltInCapabilities.redditPostCreateV1
        try await load(page, origin: origin, path: "/r/rust/submit/", html: viewer + """
            <r-post-composer-form><input name="subredditName" value="rust"><post-composer-title></post-composer-title>
            <div slot="editor" contenteditable="true"></div>
            <r-post-form-submit-button id="submit-post-button"></r-post-form-submit-button></r-post-composer-form>
            """)
        try await change("""
            document.querySelector('post-composer-title').attachShadow({mode:'open'}).innerHTML = '<textarea name="title"></textarea>';
            document.querySelector('r-post-form-submit-button').attachShadow({mode:'open'}).innerHTML =
              '<button id="inner-post-submit-button">Post</button>';
            """)
        try await check(true, create, 0, on: page, params: params)
        try await check(true, create, 3, on: page, params: params)
        try await change("document.querySelector('div[slot]').textContent = 'Draft'")
        try await check(false, create, 3, on: page, params: params)
        try await change("document.querySelector('div[slot]').textContent = ''; document.querySelector('input').value = 'swift'")
        try await check(false, create, 3, on: page, params: params)
    }

    // A checked scope crosses open shadow roots with `>>>` and must still
    // resolve to one displayed scope.
    func testCheckedScopeCrossesOpenShadowRootsToOneScope() async throws {
        let page = page("www.example.com")
        let origin = "https://www.example.com"
        let scope = "main >>> x-room[room=\"{{room}}\"] >>> x-composer[room=\"{{room}}\"]"
        let fill = CapabilityUIStep(
            kind: .checkedFill, locator: SemanticLocator(cssSelector: "textarea[aria-label=\"Write message\"]", scopeSelector: scope),
            targetCheckJS: "return target.getRootNode().host?.getAttribute('room') === params.room;", paramName: "text"
        )
        let send = CapabilityUIStep(
            kind: .checkedClick, locator: SemanticLocator(cssSelector: "button[type=submit]", scopeSelector: scope),
            targetCheckJS: "return editorMatches(target.getRootNode().querySelector('textarea'), params.text);"
        )
        let params = ["room": "one", "text": "Approved text"]
        func change(_ script: String) async throws {
            _ = try await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        try await load(page, origin: origin, path: "/chat/", html: "<main></main>")
        // The send button enables one task after the textarea's input event.
        let build = """
            const host = (parent, tag, room, mode = 'open') => {
              const el = document.createElement(tag);
              el.setAttribute('room', room);
              parent.append(el);
              return el.attachShadow({mode});
            };
            const app = document.querySelector('main').attachShadow({mode: 'open'});
            window.addRoom = (room, mode) => {
              const outer = host(app, 'x-room', room, mode);
              const composer = host(outer, 'x-composer', room);
              composer.innerHTML = '<textarea aria-label="Write message"></textarea><button type="submit" disabled>Send</button>';
              const [box, button] = composer.children;
              box.addEventListener('input', () => setTimeout(() => { button.disabled = !box.value; }));
              button.onclick = () => { document.body.dataset.sent = (document.body.dataset.sent || '') + room; };
              return composer;
            };
            addRoom('one');
            """
        try await change(build)
        try await check(true, fill, origin: origin, on: page, params: params)
        try await change("await new Promise(resolve => setTimeout(resolve, 20))")
        try await check(true, send, origin: origin, on: page, params: params)
        let sent = try await page.evaluateJavaScript("document.body.dataset.sent")
        XCTAssertEqual(sent as? String, "one")

        // A second matching scope, a hidden host, and a closed root all stop the action.
        try await load(page, origin: origin, path: "/chat/", html: "<main></main>")
        try await change(build + "addRoom('one');")
        try await check(false, fill, origin: origin, on: page, params: params)
        try await load(page, origin: origin, path: "/chat/", html: "<main></main>")
        try await change(build + "app.querySelector('x-room').hidden = true;")
        try await check(false, fill, origin: origin, on: page, params: params)
        try await load(page, origin: origin, path: "/chat/", html: "<main></main>")
        // A closed room root is never searched as light DOM, even when a
        // matching composer sits in the host's light DOM.
        try await change(build.replacingOccurrences(of: "addRoom('one');", with: """
            addRoom('one', 'closed');
            const light = document.createElement('x-composer');
            light.setAttribute('room', 'one');
            light.attachShadow({mode: 'open'}).innerHTML = '<textarea aria-label="Write message"></textarea>';
            app.querySelector('x-room').append(light);
            """))
        try await check(false, fill, origin: origin, on: page, params: params)
        // A plain comma branch joins the piercing branch in one uniqueness check.
        try await load(page, origin: origin, path: "/chat/", html: "<main></main>")
        try await change(build)
        let mixed = CapabilityUIStep(
            kind: .checkedFill,
            locator: SemanticLocator(cssSelector: "textarea", scopeSelector: scope + ", aside"),
            targetCheckJS: "return true;", paramName: "text"
        )
        try await check(true, mixed, origin: origin, on: page, params: params)
        try await load(page, origin: origin, path: "/chat/", html: "<main></main><aside><textarea></textarea></aside>")
        try await change(build)
        try await check(false, mixed, origin: origin, on: page, params: params)
        // Another room's composer never satisfies this room's scope.
        try await load(page, origin: origin, path: "/chat/", html: "<main></main>")
        try await change(build.replacingOccurrences(of: "addRoom('one');", with: "addRoom('two');"))
        try await check(false, fill, origin: origin, on: page, params: params)
    }

    func testRedditChatSendFillsAndSendsOnlyInTheConfirmedRoom() async throws {
        let page = page("www.reddit.com")
        let send = BuiltInCapabilities.redditDmSendV1
        let params = ["viewerId": "t2_abc", "roomLocal": "room1", "text": "Approved text"]
        func change(_ script: String) async throws {
            _ = try await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        let build = """
            const open = (parent, tag, room) => {
              const el = document.createElement(tag);
              if (room) el.setAttribute('room', room);
              parent.append(el);
              return el.attachShadow({mode: 'open'});
            };
            const shell = open(document.querySelector('shreddit-app'), 'rs-app');
            window.addRoom = room => {
              const composer = open(open(shell, 'rs-room', room), 'rs-message-composer', room);
              composer.innerHTML = '<form><textarea aria-label="Write message"></textarea>' +
                '<button type="submit" aria-label="Send message" disabled>Send</button></form>';
              const [box, button] = composer.querySelectorAll('textarea, button');
              box.addEventListener('input', () => setTimeout(() => { button.disabled = !box.value; }));
              button.addEventListener('click', event => {
                event.preventDefault();
                document.body.dataset.sent = room + ':' + box.value;
              });
            };
            """
        let app = #"<shreddit-app logged-in-user-id="t2_abc" user-logged-in="true"></shreddit-app>"#
        try await load(page, origin: "https://www.reddit.com", path: "/chat/room/!room1:reddit.com", html: app)
        try await change(build + "addRoom('!room1:reddit.com');")
        try await check(true, send, 2, on: page, params: params)
        try await change("await new Promise(resolve => setTimeout(resolve, 20))")
        try await check(true, send, 4, on: page, params: params)
        let sent = try await page.evaluateJavaScript("document.body.dataset.sent")
        XCTAssertEqual(sent as? String, "!room1:reddit.com:Approved text")

        // Another room on screen, another viewer, or a draft stops the fill.
        try await load(page, origin: "https://www.reddit.com", path: "/chat/room/!room1:reddit.com", html: app)
        try await change(build + "addRoom('!room2:reddit.com');")
        try await check(false, send, 2, on: page, params: params)
        try await load(page, origin: "https://www.reddit.com", path: "/chat/room/!room1:reddit.com",
                       html: app.replacingOccurrences(of: "t2_abc", with: "t2_other"))
        try await change(build + "addRoom('!room1:reddit.com');")
        try await check(false, send, 2, on: page, params: params)
        try await load(page, origin: "https://www.reddit.com", path: "/chat/room/!room1:reddit.com", html: app)
        try await change(build + "addRoom('!room1:reddit.com'); shell.querySelector('rs-room').shadowRoot" +
                         ".querySelector('rs-message-composer').shadowRoot.querySelector('textarea').value = 'Draft';")
        try await check(false, send, 2, on: page, params: params)
    }

    // Compare the same note in the editor and in the feed after Post.
    private func substackTextVariants() -> [(String, Bool)] {
        [
            ("<p>One <span> two</span></p><p>Last</p>", true),
            ("<div>One  two<br>Last</div>", true),
            ("<p>One two</p><p>Last</p>", false),
            ("<p> One  two</p><p>Last</p>", false),
            ("<p>One  two</p><p>Last </p>", false),
            ("<p>One  two</p><p><br></p><p>Last</p>", false),
            ("<p>One  two</p><p>Last<span hidden>restored</span></p>", false),
            ("<p>One  two</p><p><span style='opacity:0'>Last</span></p>", false),
            ("<p>One  two</p><p>Last<img alt='photo'></p>", false),
        ]
    }

    func testSubstackComparesApprovedTextAcrossFillAndPost() async throws {
        let page = page("substack.com")
        let create = BuiltInCapabilities.substackNoteCreateV1
        let markup = """
            <div role="navigation"><div><a role="button" aria-label="Profile" href="/@ada">Ada</a></div></div>
            <div role="dialog"><button aria-label="Create poll">Poll</button><button aria-label="Schedule">Schedule</button>
            <div id="editor" role="textbox" aria-label="What's on your mind?" contenteditable="true"
                 spellcheck="false" autocorrect="off" class="ProseMirror"><p><br class="ProseMirror-trailingBreak"></p></div>
            <button>Post</button></div>
            """
        for text in ["Approved note", "First line\nSecond line", "One  two", "One\n\nTwo", "\nFirst\n", "Hello, 世界 🎵"] {
            let params = ["viewer": "ada", "text": text]
            try await load(page, origin: "https://substack.com", path: "/", html: markup)
            let spelling = try await page.evaluateJavaScript("document.querySelector('#editor').spellcheck")
            XCTAssertEqual(spelling as? Bool, false)
            try await check(true, create, 4, on: page, params: params)
            try await check(true, create, 5, on: page, params: params)
            try await check(false, create, 5, on: page, params: params, before: """
                document.querySelector('#editor').textContent = 'Changed';
                """)
        }
        let params = ["viewer": "ada", "text": "One  two\nLast"]
        for (html, matches) in substackTextVariants() {
            _ = try await page.callAsyncJavaScript(
                "document.querySelector('#editor').innerHTML = html;",
                arguments: ["html": html], in: nil, contentWorld: .page
            )
            try await check(matches, create, 5, on: page, params: params)
        }
        // Lexical cancels beforeinput and renders its own update after the
        // editing command returns. The checked fill waits for that render.
        for (render, matches) in [("queueMicrotask(apply)", true), ("setTimeout(apply, 60)", true), ("", false)] {
            try await load(page, origin: "https://substack.com", path: "/", html: markup)
            _ = try await page.callAsyncJavaScript("""
                const box = document.querySelector('#editor');
                box.addEventListener('beforeinput', event => {
                  event.preventDefault();
                  const apply = () => { box.querySelector('p').textContent = event.data; };
                  \(render);
                });
                """, arguments: [:], in: nil, contentWorld: .page)
            try await check(matches, create, 4, on: page, params: ["viewer": "ada", "text": "Deferred note"])
        }
        for selection in ["selection.removeAllRanges()", "selection.selectAllChildren(box)"] {
            try await load(page, origin: "https://substack.com", path: "/", html: markup)
            try await check(false, create, 4, on: page, params: params, before: """
                const box = document.querySelector('#editor');
                box.focus = () => {
                  HTMLElement.prototype.focus.call(box);
                  const selection = window.getSelection();
                  \(selection);
                  box.dataset.probed = 'true';
                };
                """)
            _ = try await page.callAsyncJavaScript("""
                const box = document.querySelector('#editor');
                if (!box.dataset.probed || box.textContent !== '') throw Error('Unexpected editor state');
                """, arguments: [:], in: nil, contentWorld: .world(name: "SocialFixture"))
        }
    }

    func testInstagramReadbackCountsANestedBubbleOnce() async throws {
        let page = page("www.instagram.com")
        let send = BuiltInCapabilities.instagramDmSendV1
        let readback = try XCTUnwrap(send.manifest.writeReadbackDomJS)
        let params = ["threadId": "110000000000001", "text": "Hello  there"]
        // Instagram renders a sent bubble as span[dir=auto] around div[dir=auto], both holding the text.
        func bubble(_ text: String) -> String {
            #"<div role="row"><span dir="auto"><div dir="auto">\#(text)</div></span></div>"#
        }
        for (bubbles, found, count) in [
            ([bubble("Hello there")], true, 1),
            ([bubble("Hello there"), bubble("Hello there")], true, 2),
            ([bubble("Hello there again")], false, 0),
        ] {
            try await load(page, origin: "https://www.instagram.com", path: "/direct/t/110000000000001/", html: """
                <main>
                  <div><div role="button"><svg aria-label="Conversation information"></svg></div>
                    <h2>Ada</h2><a href="/ada_l/">ada_l</a></div>
                  \(bubbles.joined())
                  <div role="textbox" contenteditable="true"></div>
                </main>
                """)
            let result = try await page.callAsyncJavaScript(
                "const setTimeout = callback => callback();\n" + readback, arguments: ["params": params],
                in: nil, contentWorld: .world(name: "SocialFixture")
            )
            let state = try XCTUnwrap(result as? [String: Any])
            XCTAssertEqual(state["messageFound"] as? Bool, found, "\(bubbles)")
            XCTAssertEqual(state["matchCount"] as? Int, count, "\(bubbles)")
            XCTAssertEqual(state["composerCleared"] as? Bool, true)
        }
    }

    private func run(_ script: String, on page: WKWebView, params: [String: String]) async throws -> [String: Any] {
        let result = try await page.callAsyncJavaScript(
            "const setTimeout = callback => callback();\n" + script, arguments: ["params": params],
            in: nil, contentWorld: .world(name: "SocialFixture")
        )
        return try XCTUnwrap(result as? [String: Any])
    }

    func testTelegramSendActsOnlyInTheConfirmedChat() async throws {
        let page = page("web.telegram.org")
        let send = BuiltInCapabilities.telegramDmSendV1
        let origin = "https://web.telegram.org"
        let params = ["threadId": "777000001", "viewerId": "555000111", "threadTitle": "Ada Lovelace", "text": "Hello  there"]
        func change(_ script: String) async throws {
            _ = try await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        func row(_ id: String, _ title: String, _ last: String = "Hi") -> String {
            ##"<div class="ListItem Chat private"><a class="ListItem-button" href="#\##(id)"><div class="info">"## +
                #"<div class="title"><h3 class="fullName">\#(title)</h3></div><p class="last-message">\#(last)</p></div></a></div>"#
        }
        func own(_ text: String, _ status: String) -> String {
            #"<div class="message-list-item own" data-message-id="4245"><div class="text-content">\#(text)"# +
                #"<span class="MessageMeta"><span class="message-time">9:41</span><div class="MessageOutgoingStatus" data-status="\#(status)">"# +
                #"<i class="icon icon-check"></i></div></span></div></div>"#
        }
        func chat(peer: String = "777000001", title: String = "Ada Lovelace", messages: String = "", box: String = "<p><br></p>") -> String {
            """
            <div id="LeftColumn"><div id="LeftColumn-main"><div class="ChatFolders"><div class="chat-list">
              \(row("777000001", "Ada Lovelace"))\(row("777000002", "Grace Hopper"))
            </div></div></div></div>
            <div id="MiddleColumn">
              <div class="MiddleHeader"><div class="ChatInfo"><div class="Avatar" data-peer-id="\(peer)">A</div>
                <div class="info"><h3 class="fullName">\(title)</h3></div></div></div>
              <div class="MessageList" data-list-key="\(peer)_-1_thread" style="min-height: 40px">\(messages)</div>
              <div class="middle-column-footer"><div id="editable-message-text" contenteditable="true" role="textbox">\(box)</div>
                <button class="Button send main-button">Send</button></div>
            </div>
            """
        }
        let signIn = "localStorage.setItem('user_auth', JSON.stringify({dcID: 2, id: '555000111'}));"
        // The chat list row opens on the press. Another title, a draft, or another account stops it.
        try await load(page, origin: origin, path: "/a/", html: chat())
        try await change(signIn + """
            document.addEventListener('mousedown', event => {
              document.body.dataset.pressed = event.target.closest('a')?.getAttribute('href') ?? '';
            }, true);
            """)
        try await check(true, send, 0, on: page, params: params)
        let pressed = try await page.evaluateJavaScript("document.body.dataset.pressed")
        XCTAssertEqual(pressed as? String, "#777000001")
        try await check(false, send, 0, on: page, params: params.merging(["threadTitle": "Grace Hopper"]) { $1 })
        try await check(false, send, 0, on: page, params: params.merging(["viewerId": "555000222"]) { $1 })
        try await load(page, origin: origin, path: "/a/", html: chat().replacingOccurrences(
            of: #"<p class="last-message">Hi</p>"#, with: #"<p class="last-message"><span class="draft">Draft:</span> later</p>"#))
        try await check(false, send, 0, on: page, params: params)

        // The fill and the send act only in the confirmed chat, with no earlier copy of the text.
        try await load(page, origin: origin, path: "/a/#777000001", html: chat(messages: own("Earlier", "read")))
        try await check(true, send, 2, on: page, params: params)
        try await check(true, send, 3, on: page, params: params)
        try await check(false, send, 3, on: page, params: params, before: """
            document.querySelector('#editable-message-text').textContent = 'Changed';
            """)
        for html in [chat(peer: "777000002"), chat(title: "Grace Hopper"), chat(messages: own("Hello there", "read")),
                     chat(box: "<p>Draft</p>")] {
            try await load(page, origin: origin, path: "/a/#777000001", html: html)
            try await check(false, send, 2, on: page, params: params)
        }
        try await load(page, origin: origin, path: "/a/#777000002", html: chat())
        try await check(false, send, 2, on: page, params: params)

        // The read-back finds the newest own message once, reads its mark, and closes the chat.
        let readback = try XCTUnwrap(send.manifest.writeReadbackDomJS)
        for (messages, count, status) in [
            (own("Earlier", "read") + own("Hello there", "succeeded"), 1, "succeeded"),
            (own("Hello there", "pending"), 1, "pending"),
            (own("Hello there", "succeeded") + own("Hello there", "succeeded"), 2, "succeeded"),
            (own("Hello there", "succeeded") + own("Later", "succeeded"), 1, nil),
        ] as [(String, Int, String?)] {
            try await load(page, origin: origin, path: "/a/#777000001", html: chat(messages: messages))
            try await change("""
                document.addEventListener('keydown', event => {
                  if (event.key === 'Escape') document.querySelector('#MiddleColumn .MiddleHeader')?.remove();
                });
                """)
            let state = try await run(readback, on: page, params: params)
            XCTAssertEqual(state["matchCount"] as? Int, count, messages)
            XCTAssertEqual(state["newestStatus"] as? String, status, messages)
            XCTAssertEqual(state["composerCleared"] as? Bool, true)
            XCTAssertEqual(state["chatClosed"] as? Bool, true)
            XCTAssertEqual(state["viewerId"] as? String, params["viewerId"])
            XCTAssertEqual(state["confirmedViewerId"] as? String, params["viewerId"])
        }
    }

    func testWhatsAppSendActsOnlyInTheOneChatWithTheTitle() async throws {
        let page = page("web.whatsapp.com")
        let send = BuiltInCapabilities.whatsappDmSendV1
        let origin = "https://web.whatsapp.com"
        let params = ["threadId": "Ada Lovelace", "viewerId": "15550100123", "rowIndex": "1", "text": "Hello  there"]
        func change(_ script: String) async throws {
            _ = try await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        func row(_ index: Int, _ title: String, selected: Bool = false, preview: String = "Hi") -> String {
            #"<div role="row"><div role="gridcell"><div aria-selected="\#(selected)" data-chatlist-index="\#(index)">"# +
                #"<div data-testid="cell-frame-container"><div data-testid="cell-frame-title"><span title="\#(title)">\#(title)</span></div>"# +
                #"<div data-testid="cell-frame-secondary"><span>\#(preview)</span></div></div></div></div></div>"#
        }
        // WhatsApp nests the text span inside the bubble. A quoted copy in a reply never counts.
        func message(_ id: String, _ text: String, own: Bool, mark: String = "msg-check", quote: String = "") -> String {
            let tail = own ? #"<span data-testid="tail-out"></span>"# : #"<span data-testid="tail-in"></span>"#
            let status = own ? "<svg><title>\(mark)</title></svg>" : ""
            let quoted = quote.isEmpty ? "" : #"<div data-testid="quoted-message"><span data-testid="selectable-text">\#(quote)</span></div>"#
            return #"<div role="row"><div data-id="\#(id)"><div data-testid="msg-container">\#(tail)\#(quoted)"# +
                #"<span data-testid="selectable-text"><span>\#(text)</span></span>"# +
                #"<div data-testid="msg-meta"><span>9:41</span>\#(status)</div></div></div></div>"#
        }
        func app(rows: String? = nil, header: String = "Ada Lovelace", messages: String = "", box: String = "<p><br></p>") -> String {
            """
            <div id="pane-side"><div role="grid">\(rows ?? row(0, "Grace Hopper") + row(1, "Ada Lovelace", selected: true))</div></div>
            <div id="main">
              <header><span data-testid="conversation-info-header-chat-title">\(header)</span></header>
              <div data-testid="conversation-panel-messages" style="min-height: 40px">\(messages)</div>
              <footer><div contenteditable="true" role="textbox">\(box)</div><button aria-label="Send">Send</button></footer>
            </div>
            """
        }
        let signIn = "localStorage.setItem('last-wid-md', JSON.stringify('15550100123:12@c.us'));"
        // The row opens on the press, only while one drawn chat has the confirmed title at the confirmed index.
        try await load(page, origin: origin, path: "/", html: app(rows: row(0, "Grace Hopper") + row(1, "Ada Lovelace")))
        try await change(signIn + """
            document.addEventListener('mousedown', event => {
              document.body.dataset.pressed = event.target.closest('[data-chatlist-index]')?.dataset.chatlistIndex ?? '';
            }, true);
            """)
        try await check(true, send, 0, on: page, params: params)
        let pressed = try await page.evaluateJavaScript("document.body.dataset.pressed")
        XCTAssertEqual(pressed as? String, "1")
        try await check(false, send, 0, on: page, params: params.merging(["viewerId": "15550100999"]) { $1 })
        for rows in [row(0, "Ada Lovelace") + row(1, "Ada Lovelace"), row(0, "Ada Lovelace") + row(1, "Grace Hopper"),
                     row(0, "Grace Hopper") + row(1, "Ada Lovelace", preview: "Draft: later")] {
            try await load(page, origin: origin, path: "/", html: app(rows: rows))
            try await check(false, send, 0, on: page, params: params)
        }

        // The fill and the send act only in the selected chat, with no earlier copy of the text.
        try await load(page, origin: origin, path: "/", html: app(messages: message("A1", "Earlier", own: true)))
        try await check(true, send, 2, on: page, params: params)
        try await check(true, send, 3, on: page, params: params)
        try await check(false, send, 3, on: page, params: params, before: """
            document.querySelector('#main footer [contenteditable]').textContent = 'Changed';
            """)
        for html in [app(header: "Grace Hopper"), app(rows: row(0, "Grace Hopper", selected: true) + row(1, "Ada Lovelace")),
                     app(rows: row(0, "Ada Lovelace") + row(1, "Ada Lovelace", selected: true)),
                     app(messages: message("A1", "Hello there", own: false)), app(box: "<p>Draft</p>")] {
            try await load(page, origin: origin, path: "/", html: html)
            try await check(false, send, 2, on: page, params: params)
        }

        // The read-back counts one bubble once, reads the newest own message's mark, and closes the chat.
        let readback = try XCTUnwrap(send.manifest.writeReadbackDomJS)
        for (messages, count, newest, marks) in [
            (message("A1", "Earlier", own: true) + message("A2", "Hello there", own: true), 1, true, ["msg-check"]),
            (message("A2", "Hello there", own: true, mark: "msg-time"), 1, true, ["msg-time"]),
            (message("A2", "Hello there", own: true) + message("B1", "Reply", own: false, quote: "Hello there"), 1, true, ["msg-check"]),
            (message("A2", "Hello there", own: true) + message("A3", "Later", own: true), 1, false, []),
            (message("A2", "Hello there", own: true) + message("A3", "Hello there", own: true), 2, false, []),
        ] as [(String, Int, Bool, [String])] {
            try await load(page, origin: origin, path: "/", html: app(messages: messages))
            try await change("""
                document.addEventListener('keydown', event => {
                  if (event.key === 'Escape') document.querySelector('#main')?.remove();
                });
                """)
            let state = try await run(readback, on: page, params: params)
            XCTAssertEqual(state["matchCount"] as? Int, count, messages)
            XCTAssertEqual(state["newestMatches"] as? Bool, newest, messages)
            XCTAssertEqual(state["newestMarks"] as? [String], marks, messages)
            XCTAssertEqual(state["chatClosed"] as? Bool, true)
            XCTAssertEqual(state["viewerId"] as? String, params["viewerId"])
            XCTAssertEqual(state["confirmedViewerId"] as? String, params["viewerId"])
        }
    }

    func testSubstackRequiresFreshNotesWithTheApprovedText() async throws {
        let page = page("substack.com")
        let create = BuiltInCapabilities.substackNoteCreateV1
        let params = ["viewer": "ada", "text": "One  two\nLast"]
        let preflight = try XCTUnwrap(create.manifest.writePreflightDomJS)
        let readback = try XCTUnwrap(create.manifest.writeReadbackDomJS)
        try await load(page, origin: "https://substack.com", path: "/", html: """
            <div role="navigation"><div><a role="button" aria-label="Profile" href="/@ada">Ada</a></div></div>
            <button aria-label="Create">Create</button>
            <main><article>
              <a href="/@ada/note/c-123"><time>Recently</time></a>
              <div class="ProseMirror FeedProseMirror"></div>
            </article></main>
            """)
        let approved = "<p>One  two</p><p>Last</p>"
        let dated = [(approved, "2025-03-01T12:00:00Z", false), (approved, "", false)]
        let recent = substackTextVariants().map { ($0.0, "recent", $0.1) }
        for (body, stamp, matches) in recent + dated {
            _ = try await page.callAsyncJavaScript("""
                document.querySelector('.FeedProseMirror').innerHTML = body;
                document.querySelector('time').dateTime = stamp === 'recent' ? new Date().toISOString() : stamp;
                """, arguments: ["body": body, "stamp": stamp], in: nil, contentWorld: .page)
            // This document is static between samples. Skip the retry delay for missing notes.
            let result = try await page.callAsyncJavaScript(
                "const setTimeout = callback => callback();\n" + readback, arguments: ["params": params],
                in: nil, contentWorld: .world(name: "SocialFixture")
            )
            let note = try XCTUnwrap(result as? [String: Any])
            XCTAssertEqual(note["fresh"] as? Bool, matches, body)
            if matches {
                XCTAssertEqual(note["noteId"] as? String, "123")
                let before = try await page.callAsyncJavaScript(
                    preflight, arguments: ["params": params], in: nil, contentWorld: .world(name: "SocialFixture")
                )
                XCTAssertEqual((before as? [String: Any])?["duplicate"] as? Bool, true)
            }
        }
    }

    func testSubstackPreservesDraftsAndRejectsAmbiguousQuotes() async throws {
        let page = page("substack.com")
        let origin = "https://substack.com"
        let params = ["viewer": "ada", "text": "Approved note", "handle": "bob", "noteId": "123", "action": "like"]
        let viewer = """
            <div role="navigation"><div><a role="button" aria-label="Profile" href="/@ada">Ada</a></div></div>
            """
        func change(_ script: String) async throws {
            _ = try await page.callAsyncJavaScript(
                "const box = document.querySelector('#editor');" + script, arguments: [:], in: nil,
                contentWorld: .world(name: "SocialFixture")
            )
        }
        let create = BuiltInCapabilities.substackNoteCreateV1
        try await load(page, origin: origin, path: "/", html: viewer + """
            <div role="dialog"><button aria-label="Create poll">Poll</button><button aria-label="Schedule">Schedule</button>
            <div id="editor" role="textbox" aria-label="What's on your mind?" contenteditable="true" class="ProseMirror"><p>Draft<br class="ProseMirror-trailingBreak"></p></div>
            <button>Post</button></div>
            """)
        try await check(false, create, 4, on: page, params: params)
        try await change("""
            if (box.textContent !== 'Draft') throw Error('Draft lost');
            box.querySelector('p').firstChild.remove();
            """)
        // Simulate a synchronous draft restore in the same call. An
        // offscreen WebKit view can skip focus events.
        try await check(false, create, 4, on: page, params: params, before: """
            const box = document.querySelector('#editor');
            box.focus = () => { HTMLElement.prototype.focus.call(box); box.textContent = 'Restored'; };
            """)
        try await change("""
            if (box.textContent !== 'Restored') throw Error('Focus restoration lost');
            """)
        try await check(false, create, 5, on: page, params: params)

        let engage = BuiltInCapabilities.substackNoteEngageV1
        try await load(page, origin: origin, path: "/@bob/note/c-123", html: viewer + """
            <article><a href="/@bob/note/c-123">Note</a><button aria-label="Like">Like</button></article>
            """)
        try await check(true, engage, 0, on: page, params: params)
        try await change("""
            document.body.insertAdjacentHTML('beforeend',
              '<article><a href="/@eve/note/c-456">Quote</a><a href="/@bob/note/c-123">Source</a><button aria-label="Like">Like</button></article>');
            """)
        try await check(false, engage, 0, on: page, params: params)
    }

    // MARK: Instagram engagement, follows, and comments

    private func instagramHead(_ page: WKWebView, _ html: String) async throws {
        _ = try await page.callAsyncJavaScript("""
            document.head.querySelectorAll('link[rel="canonical"], meta[property]').forEach(el => el.remove());
            document.head.insertAdjacentHTML('beforeend', html);
            """, arguments: ["html": html], in: nil, contentWorld: .page)
    }

    private func instagramProbe(_ script: String?, on page: WKWebView, params: [String: String]) async throws -> [String: Any] {
        let result = try await page.callAsyncJavaScript(
            "const setTimeout = callback => callback();\n" + XCTUnwrap(script), arguments: ["params": params],
            in: nil, contentWorld: .world(name: "SocialFixture")
        )
        return try XCTUnwrap(result as? [String: Any])
    }

    private let instagramViewer = """
        <nav><a href="/charles_babbage/"><img alt="charles_babbage's profile picture" width="24" height="24"></a></nav>
        """

    private func instagramPost(like: String = "Like", save: String = "Save") -> String {
        """
        <main><div><section>
          <div role="button"><div><svg aria-label="\(like)" width="24" height="24"></svg></div></div>
          <div role="button"><div><svg aria-label="Comment" width="24" height="24"></svg></div></div>
          <div role="button"><div><svg aria-label="\(save)" width="24" height="24"></svg></div></div>
        </section></div>
        <ul><li><a href="/grace.hopper/">grace.hopper</a> <span dir="auto">Nice engine</span>
          <div role="button"><svg aria-label="Like" width="12" height="12"></svg></div></li></ul>
        <form method="POST"><div role="button"><svg aria-label="Emoji" width="24" height="24"></svg></div>
          <textarea aria-label="Add a comment…" placeholder="Add a comment…"></textarea></form>
        </main>
        """
    }

    func testInstagramEngageActsOnlyOnTheConfirmedPostAndAccount() async throws {
        let page = page("www.instagram.com")
        let engage = BuiltInCapabilities.instagramPostEngageV1
        let path = "/p/Cx9AbC1dEfG/"
        let head = """
            <link rel="canonical" href="https://www.instagram.com/p/Cx9AbC1dEfG/">
            <meta property="og:url" content="https://www.instagram.com/ada_lovelace/p/Cx9AbC1dEfG/">
            <meta property="og:description" content="12 likes, 3 comments - ada_lovelace on May 1, 2026: &quot;Engine notes&quot;">
            """
        var params = ["shortcode": "Cx9AbC1dEfG", "action": "like", "author": "ada_lovelace", "viewerHandle": "charles_babbage"]
        try await load(page, origin: "https://www.instagram.com", path: path, html: instagramViewer + instagramPost())
        try await instagramHead(page, head)
        let state = try await instagramProbe(engage.manifest.writePreflightDomJS, on: page, params: params)
        XCTAssertEqual(state["bars"] as? Int, 1)
        XCTAssertEqual(state["liked"] as? Bool, false)
        XCTAssertEqual(state["saved"] as? Bool, false)
        XCTAssertEqual(state["describedAuthor"] as? String, "ada_lovelace")
        XCTAssertEqual(state["viewers"] as? [String], ["charles_babbage"])
        // Step 1 likes, step 3 saves. Each finds the one control in the post's own action row.
        try await check(true, engage, 1, on: page, params: params)
        try await check(true, engage, 3, on: page, params: params)
        try await check(false, engage, 2, on: page, params: params)

        // Another account, another post, another author, or an open dialog stops the click.
        params["viewerHandle"] = "grace.hopper"
        try await check(false, engage, 1, on: page, params: params)
        params["viewerHandle"] = "charles_babbage"
        try await load(page, origin: "https://www.instagram.com", path: "/p/Zz1/", html: instagramViewer + instagramPost())
        try await check(false, engage, 1, on: page, params: params)
        try await load(page, origin: "https://www.instagram.com", path: path, html: instagramViewer + instagramPost())
        try await instagramHead(page, head.replacingOccurrences(of: "/ada_lovelace/p/", with: "/grace.hopper/p/"))
        try await check(false, engage, 1, on: page, params: params)
        try await instagramHead(page, head)
        try await load(page, origin: "https://www.instagram.com", path: path,
                       html: instagramViewer + instagramPost() + #"<div role="dialog"><p>Try Again Later</p></div>"#)
        try await check(false, engage, 1, on: page, params: params)
        try await load(page, origin: "https://www.instagram.com", path: path, html: instagramViewer + instagramPost() + instagramPost())
        try await check(false, engage, 1, on: page, params: params)

        // Readback sees the new state of the one action row.
        try await load(page, origin: "https://www.instagram.com", path: path,
                       html: instagramViewer + instagramPost(like: "Unlike", save: "Remove"))
        let after = try await instagramProbe(engage.manifest.writeReadbackDomJS, on: page, params: params)
        XCTAssertEqual(after["liked"] as? Bool, true)
        XCTAssertEqual(after["saved"] as? Bool, true)
        XCTAssertEqual(after["errorText"] as? String, "")
    }

    func testInstagramFollowAndUnfollowStayOnTheConfirmedProfile() async throws {
        let page = page("www.instagram.com")
        let follow = BuiltInCapabilities.instagramUserFollowV1
        var params = ["handle": "grace.hopper", "action": "follow", "followLabel": "Follow", "viewerHandle": "charles_babbage"]
        func header(_ label: String) -> String {
            """
            <main><header><section><h2>grace.hopper</h2></section>
              <section><button type="button"><div><div dir="auto">\(label)</div></div></button>
              <div role="button">Message</div></section></header></main>
            """
        }
        try await load(page, origin: "https://www.instagram.com", path: "/grace.hopper/", html: instagramViewer + header("Follow"))
        try await instagramHead(page, #"<meta property="og:title" content="Grace Hopper (@grace.hopper) • Instagram photos and videos">"#)
        let state = try await instagramProbe(follow.manifest.writePreflightDomJS, on: page, params: params)
        XCTAssertEqual(state["profileHandle"] as? String, "grace.hopper")
        XCTAssertEqual(state["headerHandles"] as? [String], ["grace.hopper"])
        XCTAssertEqual(state["follow"] as? Int, 1)
        XCTAssertEqual(state["following"] as? Int, 0)
        try await check(true, follow, 1, on: page, params: params)
        try await check(false, follow, 2, on: page, params: params)
        params["viewerHandle"] = "ada_lovelace"
        try await check(false, follow, 1, on: page, params: params)
        params["viewerHandle"] = "charles_babbage"
        try await load(page, origin: "https://www.instagram.com", path: "/ada_lovelace/", html: instagramViewer + header("Follow"))
        try await check(false, follow, 1, on: page, params: params)

        // Unfollow opens the Following menu, then clicks Unfollow inside the menu for this profile.
        params["action"] = "unfollow"
        try await load(page, origin: "https://www.instagram.com", path: "/grace.hopper/", html: instagramViewer + header("Following"))
        try await check(true, follow, 3, on: page, params: params)
        let menu = """
            <div role="dialog" aria-modal="true"><span dir="auto">%@</span>
              <div role="button"><span dir="auto">Mute</span></div><div role="button">Unfollow</div></div>
            """
        try await load(page, origin: "https://www.instagram.com", path: "/grace.hopper/",
                       html: instagramViewer + header("Following") + menu.replacingOccurrences(of: "%@", with: "grace.hopper"))
        try await check(true, follow, 4, on: page, params: params)
        try await check(false, follow, 3, on: page, params: params)
        try await load(page, origin: "https://www.instagram.com", path: "/grace.hopper/",
                       html: instagramViewer + header("Following") + menu.replacingOccurrences(of: "%@", with: "ada_lovelace"))
        try await check(false, follow, 4, on: page, params: params)

        try await load(page, origin: "https://www.instagram.com", path: "/grace.hopper/", html: instagramViewer + header("Requested"))
        let after = try await instagramProbe(follow.manifest.writeReadbackDomJS, on: page, params: params)
        XCTAssertEqual(after["requested"] as? Int, 1)
        XCTAssertEqual(after["follow"] as? Int, 0)
    }

    func testInstagramCommentFillsAndPostsOnlyTheApprovedText() async throws {
        let page = page("www.instagram.com")
        let comment = BuiltInCapabilities.instagramCommentCreateV1
        let path = "/p/Cx9AbC1dEfG/"
        let params = ["shortcode": "Cx9AbC1dEfG", "text": "Lovely  engine", "author": "ada_lovelace", "viewerHandle": "charles_babbage"]
        try await load(page, origin: "https://www.instagram.com", path: path, html: instagramViewer + instagramPost())
        try await instagramHead(page, #"<link rel="canonical" href="https://www.instagram.com/p/Cx9AbC1dEfG/">"#)
        let state = try await instagramProbe(comment.manifest.writePreflightDomJS, on: page, params: params)
        XCTAssertEqual(state["composers"] as? Int, 1)
        XCTAssertEqual(state["composerEmpty"] as? Bool, true)
        XCTAssertEqual(state["duplicateVisible"] as? Bool, false)
        try await check(true, comment, 1, on: page, params: params)
        let filled = try await page.evaluateJavaScript("document.querySelector('textarea').value")
        XCTAssertEqual(filled as? String, "Lovely  engine")
        _ = try await page.callAsyncJavaScript(
            #"document.querySelector('form').insertAdjacentHTML('beforeend', '<div role="button">Post</div>')"#,
            arguments: [:], in: nil, contentWorld: .page)
        try await check(true, comment, 3, on: page, params: params)
        // A changed draft stops Post.
        _ = try await page.callAsyncJavaScript("document.querySelector('textarea').value = 'Edited'", arguments: [:], in: nil, contentWorld: .page)
        try await check(false, comment, 3, on: page, params: params)

        // The same text already on the post stops the fill.
        try await load(page, origin: "https://www.instagram.com", path: path,
                       html: instagramViewer + instagramPost().replacingOccurrences(of: "Nice engine", with: "Lovely engine"))
        try await check(false, comment, 1, on: page, params: params)

        // Readback counts one comment by the viewer and a cleared box.
        try await load(page, origin: "https://www.instagram.com", path: path, html: instagramViewer + instagramPost().replacingOccurrences(
            of: "<ul>", with: #"<ul><li><a href="/charles_babbage/">charles_babbage</a> <span dir="auto"><span dir="auto">Lovely engine</span></span></li>"#))
        let after = try await instagramProbe(comment.manifest.writeReadbackDomJS, on: page, params: params)
        XCTAssertEqual(after["matchCount"] as? Int, 1)
        XCTAssertEqual(after["byViewer"] as? Bool, true)
        XCTAssertEqual(after["composerCleared"] as? Bool, true)

        // A disabled box that keeps the text reads as locked, so readback cannot call the comment unsent.
        try await load(page, origin: "https://www.instagram.com", path: path, html: instagramViewer + instagramPost())
        _ = try await page.callAsyncJavaScript(
            "const box = document.querySelector('textarea'); box.value = 'Lovely engine'; box.disabled = true;",
            arguments: [:], in: nil, contentWorld: .page)
        let pending = try await instagramProbe(comment.manifest.writeReadbackDomJS, on: page, params: params)
        XCTAssertEqual(pending["composerHoldsText"] as? Bool, true)
        XCTAssertEqual(pending["composerLocked"] as? Bool, true)
        XCTAssertEqual(pending["matchCount"] as? Int, 0)
    }

    // A synthetic Hacker News item page: top bar, the item with its vote and favorite links, and its reply form.
    private func hackerNewsItem(viewer: String = "example_ada", parent: String = "9900000001", login: Bool = false) -> String {
        """
        <center><table id="hnmain"><tr><td><span class="pagetop">\(login ? #"<a href="login?goto=news">login</a>"# :
            #"<a id="me" href="user?id=\#(viewer)">\#(viewer)</a> | <a id="logout" href="logout?auth=a">logout</a>"#)</span></td></tr>
        <tr><td><table class="fatitem">
          <tr class="athing submission" id="9900000001"><td class="votelinks"><center>
            <a id="up_9900000001" class="clicky" href="vote?id=9900000001&amp;how=up&amp;auth=a&amp;goto=item%3Fid%3D9900000001">
            <div class="votearrow" style="width:10px;height:10px"></div></a></center></td>
            <td class="title"><span class="titleline"><a href="https://example.com/notes">Example notes</a></span></td></tr>
          <tr><td></td><td class="subtext"><span class="subline">by <a href="user?id=example_grace">example_grace</a>
            <span id="unv_9900000001"></span> | <a href="fave?id=9900000001&amp;auth=a">favorite</a></span></td></tr>
          <tr><td></td><td><form action="comment" method="post"><input type="hidden" name="parent" value="\(parent)">
            <input type="hidden" name="goto" value="item?id=\(parent)"><input type="hidden" name="hmac" value="h">
            <textarea name="text" rows="8" cols="80"></textarea><br><input type="submit" value="add comment"></form></td></tr>
        </table></td></tr></table></center>
        """
    }

    func testHackerNewsReplyFillsAndSubmitsOnlyTheConfirmedItemForm() async throws {
        let page = page("news.ycombinator.com")
        let origin = "https://news.ycombinator.com"
        let path = "/item?id=9900000001"
        let reply = BuiltInCapabilities.hnCommentCreateV1
        let params = ["id": "9900000001", "text": "Snapshot the *DOM* first.\n\nThen replay it.", "viewerName": "example_ada",
                      "itemKind": "story", "submitLabel": "add comment"]
        func change(_ script: String) async throws {
            _ = try await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        // Keep the form on this page: record what the submit button would post.
        let hold = """
            document.documentElement.setAttribute('op', 'item');
            document.addEventListener('submit', event => {
              event.preventDefault();
              document.body.dataset.sent = new FormData(event.target).get('parent') + ':' + new FormData(event.target).get('text');
            });
            """
        try await load(page, origin: origin, path: path, html: hackerNewsItem())
        try await change(hold)
        let preflight = try await page.callAsyncJavaScript(
            XCTUnwrap(reply.manifest.writePreflightDomJS), arguments: ["params": params], in: nil, contentWorld: .world(name: "SocialFixture"))
        let before = try XCTUnwrap(preflight as? [String: Any])
        XCTAssertEqual(before["form"] as? String, "ready")
        XCTAssertEqual(before["viewerName"] as? String, "example_ada")
        XCTAssertEqual(before["submitLabel"] as? String, "add comment")
        XCTAssertEqual((before["item"] as? [String: Any])?["kind"] as? String, "story")
        XCTAssertEqual(before["duplicate"] as? Bool, false)

        try await check(true, reply, 0, on: page, params: params)
        try await check(true, reply, 1, on: page, params: params)
        let sent = try await page.evaluateJavaScript("document.body.dataset.sent")
        XCTAssertEqual(sent as? String, "9900000001:" + params["text"]!)

        // Another viewer, a signed-out bar, a form for another item, or a draft stops the fill.
        for html in [hackerNewsItem(viewer: "example_bob"), hackerNewsItem(login: true), hackerNewsItem(parent: "9900000002")] {
            try await load(page, origin: origin, path: path, html: html)
            try await check(false, reply, 0, on: page, params: params)
        }
        try await load(page, origin: origin, path: path, html: hackerNewsItem())
        try await change("document.querySelector('textarea').value = 'Draft';")
        try await check(false, reply, 0, on: page, params: params)
        // Submit sends only the approved text.
        try await change("document.querySelector('textarea').value = 'Snapshot the DOM first.';")
        try await check(false, reply, 1, on: page, params: params)
    }

    func testHackerNewsReadbackFindsOnlyAFreshReplyToTheItem() async throws {
        let page = page("news.ycombinator.com")
        let origin = "https://news.ycombinator.com"
        let readback = try XCTUnwrap(BuiltInCapabilities.hnCommentCreateV1.manifest.writeReadbackDomJS)
        let params = ["id": "9900000001", "text": "Snapshot the *DOM* first.\n\nThen replay it.", "viewerName": "example_ada"]
        let now = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: "Z", with: "")
        // The comments page renders italics without asterisks and paragraphs as <p>.
        func threads(parent: String, age: String, viewer: String = "example_ada") -> String {
            """
            <html op="threads"><body><center><table id="hnmain"><tr><td><span class="pagetop">
            <a id="me" href="user?id=\(viewer)">\(viewer)</a></span></td></tr><tr><td><table>
            <tr class="athing comtr" id="9900000150"><td><table><tr><td class="ind" indent="0"></td><td>
              <span class="comhead"><a href="user?id=example_ada">example_ada</a> <span class="age" title="\(age) 1765864800">
              <a href="item?id=9900000150">just now</a></span><span class="navs"> | <a href="item?id=\(parent)">parent</a></span></span>
              <div class="comment"><div class="commtext c00">Snapshot the <i>DOM</i> first.<p>Then replay it.</p></div></div>
            </td></tr></table></td></tr></table></td></tr></table></center></body></html>
            """
        }
        func run(_ listed: String) async throws -> [String: Any] {
            let result = try await page.callAsyncJavaScript(
                "const setTimeout = callback => callback();\n" +
                    "const fetch = async () => ({ ok: true, status: 200, text: async () => served });\n" + readback,
                arguments: ["params": params, "served": listed], in: nil, contentWorld: .world(name: "SocialFixture"))
            return try XCTUnwrap(result as? [String: Any])
        }
        try await load(page, origin: origin, path: "/item?id=9900000001", html: hackerNewsItem())
        let found = try await run(threads(parent: "9900000001", age: now))
        XCTAssertEqual(found["pending"] as? Bool, false)
        XCTAssertEqual(found["viewerMatches"] as? Bool, true)
        XCTAssertEqual(found["op"] as? String, "threads")
        let matches = try XCTUnwrap(found["matches"] as? [[String: Any]])
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?["id"] as? String, "9900000150")
        XCTAssertEqual(matches.first?["fresh"] as? Bool, true)

        let elsewhere = try await run(threads(parent: "9900000002", age: now))
        XCTAssertEqual((elsewhere["matches"] as? [Any])?.count, 0)
        let old = try await run(threads(parent: "9900000001", age: "2025-03-01T12:00:00"))
        XCTAssertEqual((old["matches"] as? [[String: Any]])?.first?["fresh"] as? Bool, false)
        let other = try await run(threads(parent: "9900000001", age: now, viewer: "example_bob"))
        XCTAssertEqual(other["viewerMatches"] as? Bool, false)

        // The tab still shows the filled form, so the post has not finished.
        _ = try await page.callAsyncJavaScript("document.querySelector('textarea').value = text;",
                                               arguments: ["text": params["text"]!], in: nil, contentWorld: .page)
        let waiting = try await run(threads(parent: "9900000001", age: now))
        XCTAssertEqual(waiting["pending"] as? Bool, true)

        // HN answers a fast post with a plain page in place of the redirect.
        try await load(page, origin: origin, path: "/comment", html: "You're posting too fast. Please slow down. Thanks.")
        let refused = try await run(threads(parent: "9900000002", age: now))
        XCTAssertEqual(refused["notice"] as? String, "rate_limited")
        XCTAssertEqual((refused["matches"] as? [Any])?.count, 0)
    }

    func testHackerNewsUpvoteClicksOnlyTheItemArrowAndReadsTheVoteBack() async throws {
        let page = page("news.ycombinator.com")
        let origin = "https://news.ycombinator.com"
        let path = "/item?id=9900000001"
        let engage = BuiltInCapabilities.hnPostEngageV1
        let params = ["id": "9900000001", "action": "upvote", "viewerName": "example_ada", "itemKind": "story"]
        func change(_ script: String) async throws {
            _ = try await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        let hold = """
            document.documentElement.setAttribute('op', 'item');
            document.addEventListener('click', event => {
              const link = event.target.closest('a');
              if (link) { event.preventDefault(); document.body.dataset.clicked = link.id || link.getAttribute('href'); }
            });
            """
        try await load(page, origin: origin, path: path, html: hackerNewsItem())
        try await change(hold)
        try await check(true, engage, 0, on: page, params: params)
        let clicked = try await page.evaluateJavaScript("document.body.dataset.clicked")
        XCTAssertEqual(clicked as? String, "up_9900000001")
        // The favorite step refuses the vote branch's link, and a hidden arrow means the vote is already in.
        try await check(false, engage, 3, on: page, params: params.merging(["action": "unfavorite"]) { $1 })
        try await change("document.getElementById('up_9900000001').classList.add('nosee');")
        try await check(false, engage, 0, on: page, params: params)

        // Read back the server's item page: a hidden arrow and an unvote link.
        let voted = hackerNewsItem().replacingOccurrences(of: #"class="clicky""#, with: #"class="clicky nosee""#)
            .replacingOccurrences(of: #"<span id="unv_9900000001"></span>"#,
                                  with: #"<span id="unv_9900000001"> | <a id="un_9900000001" class="clicky" href="vote?id=9900000001&amp;how=un&amp;auth=a">unvote</a></span>"#)
        let readback = try XCTUnwrap(engage.manifest.writeReadbackDomJS)
        let result = try await page.callAsyncJavaScript(
            "const setTimeout = callback => callback();\n" +
                "const fetch = async () => ({ ok: true, status: 200, text: async () => served });\n" + readback,
            arguments: ["params": params, "served": "<html op=\"item\"><body>" + voted + "</body></html>"],
            in: nil, contentWorld: .world(name: "SocialFixture"))
        let state = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(state["vote"] as? String, "upvoted")
        XCTAssertEqual(state["saved"] as? String, "unsaved")
        XCTAssertEqual(state["viewerMatches"] as? Bool, true)
        XCTAssertEqual(state["itemId"] as? String, "9900000001")
    }

    func testHackerNewsSubmitFillsTheURLFieldAndPostsTheApprovedStory() async throws {
        let page = page("news.ycombinator.com")
        let origin = "https://news.ycombinator.com"
        let create = BuiltInCapabilities.hnPostCreateV1
        let params = ["title": "Example notes", "url": "https://example.com/notes", "viewerName": "example_ada"]
        let form = """
            <center><table id="hnmain"><tr><td><span class="pagetop"><b>Submit</b></span></td></tr><tr><td>
            <form action="/r" method="post"><input type="hidden" name="fnid" value="f"><input type="hidden" name="fnop" value="submit-page">
            <table><tr><td>title</td><td><input type="text" name="title" value="" size="50"></td></tr>
            <tr><td>url</td><td><input type="url" name="url" value="" size="50"></td></tr>
            <tr><td>text</td><td><textarea name="text" rows="4" cols="49"></textarea></td></tr>
            <tr><td></td><td><input type="submit" value="submit"></td></tr></table></form></td></tr></table></center>
            """
        try await load(page, origin: origin, path: "/submit", html: form)
        _ = try await page.callAsyncJavaScript("""
            document.documentElement.setAttribute('op', 'submit');
            document.addEventListener('submit', event => {
              event.preventDefault();
              const data = new FormData(event.target);
              document.body.dataset.sent = [data.get('title'), data.get('url'), data.get('text')].join('|');
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        // Steps 0 and 1 open the page. The text step is skipped without text.
        try await check(false, create, 3, on: page, params: params)
        try await check(true, create, 2, on: page, params: params)
        try await check(true, create, 3, on: page, params: params)
        try await check(true, create, 5, on: page, params: params)
        let sent = try await page.evaluateJavaScript("document.body.dataset.sent")
        XCTAssertEqual(sent as? String, "Example notes|https://example.com/notes|")

        // A login link on the page, or text the person did not approve, stops the story.
        try await load(page, origin: origin, path: "/submit", html: form + #"<a href="login?goto=submit">login</a>"#)
        try await check(false, create, 2, on: page, params: params)
        try await load(page, origin: origin, path: "/submit", html: form)
        try await check(true, create, 2, on: page, params: params)
        try await check(true, create, 3, on: page, params: params)
        _ = try await page.callAsyncJavaScript("document.querySelector('textarea').value = 'Extra';",
                                               arguments: [:], in: nil, contentWorld: .page)
        try await check(false, create, 5, on: page, params: params)
    }
}
