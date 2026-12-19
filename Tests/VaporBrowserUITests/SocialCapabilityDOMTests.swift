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
        <script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">{"__DEFAULT_SCOPE__":{\(scope)}}</script>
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
}
