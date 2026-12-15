// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

extension BuiltInCapabilities {
    // MARK: - 7. x.search.read@1

    public static let xSearchReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.search.read@1"),
            summary: "Search X posts or people across Top, Latest, People, or Media tabs with expanded links, media, and metrics.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/search?q={{query}}&src=typed_query",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "latest",
                    pathTemplate: "/search?q={{query}}&src=typed_query&f=live"
                ),
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "people",
                    pathTemplate: "/search?q={{query}}&src=typed_query&f=user"
                ),
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "media",
                    pathTemplate: "/search?q={{query}}&src=typed_query&f=media"
                ),
            ],
            safety: .read,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "query",
                    type: .string,
                    required: true,
                    summary: "Search query string for X."
                ),
                CapabilityParamSpec(
                    name: "tab",
                    type: .string,
                    required: false,
                    summary: "Search result tab: top, latest, people, or media.",
                    defaultValue: .string("top")
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of search results to return.",
                    defaultValue: .int(25)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations to run when collecting search results.",
                    defaultValue: .int(2)
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: ["/SearchTimeline"],
                allowedApiOrigins: ["https://api.x.com"],
                graphqlOperationName: "SearchTimeline",
                graphqlBundleGlobals: ["webpackChunk_twitter_responsive_web"],
                warmFetchEnabled: false,
                tapScrollPages: 2,
                tapScrollPagesParam: "scrollPages",
                tapWaitMs: 6000,
                tapPreSteps: [
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(
                            cssSelector: "article[data-testid='tweet'], [data-testid='UserCell'], li[role='listitem'] a[href*='/status/'], [data-testid='emptyState']"
                        ),
                        timeoutMs: 8000
                    ),
                ]
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet'], [data-testid='UserCell'], li[role='listitem'] a[href*='/status/'], [data-testid='emptyState']"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .scroll,
                    paramName: "scrollPages",
                    value: "down",
                    count: 2,
                    pages: 1.4,
                    settleMs: 350
                ),
            ],
            rung2DomExtractorJS: xSearchDomExtractorJS
        ),
        moduleSource: xSearchModuleJS,
        fixtures: xSearchFixtures
    )

    // MARK: - 8. x.profile.read@1

    public static let xProfileReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.profile.read@1"),
            summary: "Read an X user profile's bio, counts, and posts, replies, media, or likes timeline.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/{{handle}}",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "replies",
                    pathTemplate: "/{{handle}}/with_replies"
                ),
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "media",
                    pathTemplate: "/{{handle}}/media"
                ),
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "likes",
                    pathTemplate: "/{{handle}}/likes"
                ),
            ],
            safety: .read,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "handle",
                    type: .string,
                    required: true,
                    summary: "X handle without a leading @ (for example vaportownco)."
                ),
                CapabilityParamSpec(
                    name: "tab",
                    type: .string,
                    required: false,
                    summary: "Profile timeline tab: posts, replies, media, or likes.",
                    defaultValue: .string("posts")
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of profile posts to return.",
                    defaultValue: .int(25)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations to run when collecting profile posts.",
                    defaultValue: .int(2)
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: [
                    "/UserByScreenName",
                    "/UserOriginalsTimeline",
                    "/UserTweets",
                    "/UserRepliesTimeline",
                    "/UserTweetsAndReplies",
                    "/UserVideoTimeline",
                    "/UserMedia",
                    "/Likes",
                ],
                allowedApiOrigins: ["https://api.x.com"],
                graphqlOperationName: "UserOriginalsTimeline",
                graphqlBundleGlobals: ["webpackChunk_twitter_responsive_web"],
                warmFetchEnabled: false,
                tapScrollPages: 2,
                tapScrollPagesParam: "scrollPages",
                tapWaitMs: 6000,
                tapPreSteps: [
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(
                            cssSelector: "[data-testid='UserName'], article[data-testid='tweet'], li[role='listitem'] a[href*='/status/'], [data-testid='emptyState']"
                        ),
                        settleMs: 1200,
                        timeoutMs: 8000
                    ),
                ]
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "[data-testid='UserName'], article[data-testid='tweet'], li[role='listitem'] a[href*='/status/'], [data-testid='emptyState']"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .scroll,
                    paramName: "scrollPages",
                    value: "down",
                    count: 2,
                    pages: 1.4,
                    settleMs: 350
                ),
            ],
            rung2DomExtractorJS: xProfileDomExtractorJS
        ),
        moduleSource: xProfileModuleJS,
        fixtures: xProfileFixtures
    )

    // MARK: - 9. x.notifications.read@1

    public static let xNotificationsReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.notifications.read@1"),
            summary: "Read X notifications across All, Verified, or Mentions filters with actor handles, messages, and linked posts.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/notifications",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "filter",
                    whenParamEquals: "verified",
                    pathTemplate: "/notifications/verified"
                ),
                CapabilityEntryPathRule(
                    whenParamPresent: "filter",
                    whenParamEquals: "mentions",
                    pathTemplate: "/notifications/mentions"
                ),
            ],
            safety: .read,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "filter",
                    type: .string,
                    required: false,
                    summary: "Notification filter tab: all, verified, or mentions.",
                    defaultValue: .string("all")
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of notification entries to return.",
                    defaultValue: .int(25)
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: [
                    "/NotificationsTimeline",
                ],
                allowedApiOrigins: ["https://api.x.com"],
                graphqlOperationName: "NotificationsTimeline",
                graphqlBundleGlobals: ["webpackChunk_twitter_responsive_web"],
                warmFetchEnabled: false,
                tapScrollPages: 0,
                tapWaitMs: 6000,
                tapPreSteps: [
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(
                            cssSelector: "[data-testid='notification'], article[data-testid='tweet'], [data-testid='emptyState']"
                        ),
                        timeoutMs: 8000
                    ),
                ]
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "[data-testid='notification'], article[data-testid='tweet'], [data-testid='emptyState']"
                    ),
                    timeoutMs: 8000
                ),
            ],
            rung2DomExtractorJS: xNotificationsDomExtractorJS
        ),
        moduleSource: xNotificationsModuleJS,
        fixtures: xNotificationsFixtures
    )

    // MARK: - 10. x.reply.create@1

    public static let xReplyCreateV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.reply.create@1"),
            summary: "Reply to an X post with text and optional local media attachments after human confirmation, then verify via readback.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/status/{{tweetId}}",
            safety: .writeConfirmed,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "tweetId",
                    type: .string,
                    required: true,
                    summary: "Numeric status identifier of the target X post."
                ),
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Reply text (may be empty only when attaching local media)."
                ),
            ],
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time)"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        testId: "tweetTextarea_0",
                        role: "textbox",
                        cssSelector: "[data-testid='tweetTextarea_0']"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        testId: "tweetTextarea_0",
                        role: "textbox",
                        cssSelector: "[data-testid='tweetTextarea_0']"
                    ),
                    settleMs: 650
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        testId: "tweetTextarea_0",
                        role: "textbox",
                        cssSelector: "[data-testid='tweetTextarea_0']"
                    ),
                    paramName: "text",
                    settleMs: 300,
                    whenParam: "text"
                ),
                CapabilityUIStep(
                    kind: .attachFiles,
                    locator: SemanticLocator(
                        testId: "fileInput",
                        cssSelector: "input[type='file'][data-testid='fileInput'], input[type='file']"
                    ),
                    value: "[data-testid='attachments']",
                    settleMs: 1000,
                    timeoutMs: 25000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        testId: "tweetButtonInline",
                        cssSelector: "[data-testid='tweetButtonInline'], [data-testid='tweetButton']"
                    ),
                    settleMs: 1500
                ),
            ],
            writePreflightDomJS: xReplyPreflightDomJS,
            writeReadbackDomJS: xReplyWriteReadbackDomJS,
            allowsAttachments: true
        ),
        moduleSource: xReplyCreateModuleJS,
        fixtures: xReplyCreateFixtures
    )

    // MARK: - 11. x.post.quote@1

    public static let xPostQuoteV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.post.quote@1"),
            summary: "Quote-post an X status with commentary and optional local media attachments after human confirmation, then verify via readback.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/status/{{tweetId}}",
            safety: .writeConfirmed,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "tweetId",
                    type: .string,
                    required: true,
                    summary: "Numeric status identifier of the X post to quote."
                ),
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Quote-post commentary text (may be empty only when attaching local media)."
                ),
            ],
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time)"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='retweet'], article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='unretweet']"
                    ),
                    settleMs: 500
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        role: "menuitem",
                        name: "Quote",
                        cssSelector: "[role='menuitem'][href='/compose/post']"
                    ),
                    timeoutMs: 5000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        role: "menuitem",
                        name: "Quote",
                        cssSelector: "[role='menuitem'][href='/compose/post']"
                    ),
                    settleMs: 700
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "[role='dialog'] [data-testid='tweetTextarea_0']"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        cssSelector: "[role='dialog'] [data-testid='tweetTextarea_0']"
                    ),
                    paramName: "text",
                    settleMs: 300,
                    whenParam: "text"
                ),
                CapabilityUIStep(
                    kind: .attachFiles,
                    locator: SemanticLocator(
                        cssSelector: "[role='dialog'] input[type='file'][data-testid='fileInput'], [role='dialog'] input[type='file']"
                    ),
                    value: "[role='dialog'] [data-testid='attachments']",
                    settleMs: 1000,
                    timeoutMs: 25000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "[role='dialog'] [data-testid='tweetButton']"
                    ),
                    settleMs: 1500
                ),
            ],
            writePreflightDomJS: xQuotePreflightDomJS,
            writeReadbackDomJS: xQuoteWriteReadbackDomJS,
            allowsAttachments: true
        ),
        moduleSource: xPostQuoteModuleJS,
        fixtures: xPostQuoteFixtures
    )

    // MARK: - 12. x.post.engage@1

    public static let xPostEngageV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.post.engage@1"),
            summary: "Like, unlike, repost, unrepost, bookmark, or unbookmark an X post after human confirmation, then verify state via readback.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/status/{{tweetId}}",
            safety: .writeConfirmed,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "tweetId",
                    type: .string,
                    required: true,
                    summary: "Numeric status identifier of the target X post."
                ),
                CapabilityParamSpec(
                    name: "action",
                    type: .string,
                    required: true,
                    summary: "Engagement action: like, unlike, repost, unrepost, bookmark, or unbookmark."
                ),
            ],
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time)"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='like']"
                    ),
                    settleMs: 800,
                    whenParam: "action",
                    whenEquals: "like"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='unlike']"
                    ),
                    settleMs: 800,
                    whenParam: "action",
                    whenEquals: "unlike"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='retweet']"
                    ),
                    settleMs: 450,
                    whenParam: "action",
                    whenEquals: "repost"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(testId: "retweetConfirm"),
                    timeoutMs: 5000,
                    whenParam: "action",
                    whenEquals: "repost"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(testId: "retweetConfirm"),
                    settleMs: 800,
                    whenParam: "action",
                    whenEquals: "repost"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='unretweet']"
                    ),
                    settleMs: 450,
                    whenParam: "action",
                    whenEquals: "unrepost"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(testId: "unretweetConfirm"),
                    timeoutMs: 5000,
                    whenParam: "action",
                    whenEquals: "unrepost"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(testId: "unretweetConfirm"),
                    settleMs: 800,
                    whenParam: "action",
                    whenEquals: "unrepost"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='bookmark']"
                    ),
                    settleMs: 800,
                    whenParam: "action",
                    whenEquals: "bookmark"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='removeBookmark']"
                    ),
                    settleMs: 800,
                    whenParam: "action",
                    whenEquals: "unbookmark"
                ),
            ],
            writePreflightDomJS: xEngageDomStateJS,
            writeReadbackDomJS: xEngageReadbackDomJS
        ),
        moduleSource: xPostEngageModuleJS,
        fixtures: xPostEngageFixtures
    )

    // MARK: - 13. x.post.delete@1

    public static let xPostDeleteV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.post.delete@1"),
            summary: "Delete one of the signed-in viewer's own X posts after ownership verification and human confirmation.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/status/{{tweetId}}",
            safety: .writeConfirmed,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "tweetId",
                    type: .string,
                    required: true,
                    summary: "Numeric status identifier of the signed-in viewer's own X post."
                ),
            ],
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='caret']"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet']:has(a[href^='/'][href$='/status/{{tweetId}}'] time) [data-testid='caret']"
                    ),
                    settleMs: 500
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "menuitem", name: "Delete"),
                    timeoutMs: 5000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "menuitem", name: "Delete"),
                    settleMs: 500
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(testId: "confirmationSheetConfirm"),
                    timeoutMs: 5000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(testId: "confirmationSheetConfirm"),
                    settleMs: 1500
                ),
            ],
            writePreflightDomJS: xDeletePreflightDomJS,
            writeReadbackDomJS: xDeleteReadbackDomJS
        ),
        moduleSource: xPostDeleteModuleJS,
        fixtures: xPostDeleteFixtures
    )

    // MARK: - Isolated-World DOM Extractors & Write Preflight/Readback Scripts

    private static let xSearchDomExtractorJS: String = #"""
    const tweetSlice = (() => {
    """# + xTweetArticlesDomExtractorJS + #"""
    })();
    const userCells = Array.from(document.querySelectorAll('[data-testid="UserCell"]')).slice(0, 100);
    const users = [];
    for (const cell of userCells) {
      const link = cell.querySelector('a[href^="/"]');
      const href = link ? (link.getAttribute("href") || "") : "";
      const handleMatch = href.match(/^\/([A-Za-z0-9_]{1,30})(?:[\/?#]|$)/);
      const handle = handleMatch ? handleMatch[1] : "";
      if (!handle) continue;
      const textLines = (cell.innerText || "").split("\n").map((s) => s.trim()).filter(Boolean);
      const name = textLines.find((l) => !l.startsWith("@") && l !== "Follow" && l !== "Following") || handle;
      const handleIdx = textLines.findIndex((l) => l.toLowerCase() === ("@" + handle).toLowerCase());
      const bio = handleIdx >= 0 ? textLines.slice(handleIdx + 1).filter((l) => l !== "Follow" && l !== "Following" && l !== "Follows you").join(" ") : "";
      users.push({
        id: null,
        handle,
        name,
        bio,
        location: null,
        website: null,
        createdAt: "",
        followersCount: 0,
        followingCount: 0,
        postCount: 0,
        mediaPostCount: 0,
        verified: false,
        blueVerified: Boolean(cell.querySelector('[data-testid="icon-verified"]')),
        pinnedTweetId: null,
        avatarUrl: (cell.querySelector("img") && cell.querySelector("img").src) || null,
        bannerUrl: null,
        permalink: "https://x.com/" + handle
      });
    }
    const hasEmpty = Boolean(document.querySelector('[data-testid="emptyState"]'));
    return {
      containerFound: Boolean(tweetSlice.containerFound || userCells.length > 0 || hasEmpty),
      articles: tweetSlice.articles,
      users
    };
    """#

    private static let xProfileDomExtractorJS: String = #"""
    const tweetSlice = (() => {
    """# + xTweetArticlesDomExtractorJS + #"""
    })();
    const nameBox = document.querySelector('[data-testid="UserName"]');
    let profile = null;
    if (nameBox) {
      const lines = (nameBox.innerText || "").split("\n").map((s) => s.trim()).filter(Boolean);
      const atLine = lines.find((l) => /^@[A-Za-z0-9_]{1,30}$/.test(l)) || "";
      const handle = atLine.replace(/^@/, "");
      const name = lines.find((l) => !l.startsWith("@")) || handle;
      const bioEl = document.querySelector('[data-testid="UserDescription"]');
      const locEl = document.querySelector('[data-testid="UserLocation"]');
      const urlEl = document.querySelector('[data-testid="UserUrl"]');
      const joinEl = document.querySelector('[data-testid="UserJoinDate"]');
      const followingLink = document.querySelector('a[href$="/following"]');
      const followersLink = document.querySelector('a[href$="/verified_followers"], a[href$="/followers"]');
      const extractCount = (el) => {
        if (!el) return "0";
        const m = (el.innerText || "").match(/(\d[\d,.]*\s*[KkMmBb]?)/);
        return m ? m[1].trim() : "0";
      };
      if (handle) {
        profile = {
          id: null,
          handle,
          name,
          bio: bioEl ? (bioEl.innerText || "").trim() : "",
          location: locEl ? (locEl.innerText || "").trim() : null,
          website: urlEl ? ((urlEl.getAttribute("href") || urlEl.innerText || "").trim() || null) : null,
          createdAt: joinEl ? (joinEl.innerText || "").trim() : "",
          followersCount: extractCount(followersLink),
          followingCount: extractCount(followingLink),
          postCount: 0,
          mediaPostCount: 0,
          verified: false,
          blueVerified: Boolean(nameBox.querySelector('[data-testid="icon-verified"]')),
          pinnedTweetId: null,
          avatarUrl: null,
          bannerUrl: null,
          permalink: "https://x.com/" + handle
        };
      }
    }
    const hasEmpty = Boolean(document.querySelector('[data-testid="emptyState"]'));
    return {
      containerFound: Boolean(tweetSlice.containerFound || profile || hasEmpty),
      profile,
      articles: tweetSlice.articles
    };
    """#

    private static let xNotificationsDomExtractorJS: String = #"""
    const tweetSlice = (() => {
    """# + xTweetArticlesDomExtractorJS + #"""
    })();
    const notifCells = Array.from(document.querySelectorAll('[data-testid="notification"]')).slice(0, 100);
    const notifications = [];
    for (let i = 0; i < notifCells.length; i += 1) {
      const cell = notifCells[i];
      const text = (cell.innerText || "").trim().replace(/\s+/g, " ");
      if (!text) continue;
      const statusLink = cell.querySelector('a[href*="/status/"]');
      const statusHref = statusLink ? (statusLink.getAttribute("href") || "") : "";
      const stMatch = statusHref.match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
      const actorLinks = Array.from(cell.querySelectorAll('a[href^="/"]'));
      const actors = [];
      const seenActors = new Set();
      for (const a of actorLinks) {
        const href = a.getAttribute("href") || "";
        const hm = href.match(/^\/([A-Za-z0-9_]{1,30})$/);
        if (hm && !seenActors.has(hm[1].toLowerCase())) {
          seenActors.add(hm[1].toLowerCase());
          actors.push({ handle: hm[1], name: (a.innerText || hm[1]).trim() || hm[1] });
        }
      }
      notifications.push({
        id: "dom-notif-" + i,
        message: text,
        actors,
        targetTweetId: stMatch ? stMatch[2] : null,
        url: stMatch ? ("https://x.com/" + stMatch[1] + "/status/" + stMatch[2]) : null
      });
    }
    const hasEmpty = Boolean(document.querySelector('[data-testid="emptyState"]'));
    return {
      containerFound: Boolean(tweetSlice.containerFound || notifications.length > 0 || hasEmpty),
      notifications,
      articles: tweetSlice.articles
    };
    """#

    private static let xFocalArticleFinderJS = #"""
    const inputParams = (typeof params === "object" && params !== null) ? params : {};
    const wantedId = typeof inputParams.tweetId === "string" ? inputParams.tweetId.trim() : "";
    function canonicalStatusLinkForArticle(art) {
      if (!art) return null;
      const links = Array.from(art.querySelectorAll('a[href^="/"][href*="/status/"]'));
      for (const a of links) {
        if (a.closest('[data-testid="tweetText"], div[role="link"]')) continue;
        const href = a.getAttribute("href") || "";
        const m = href.match(/^\/([A-Za-z0-9_]{1,30})\/status\/(\d+)$/);
        if (m && a.querySelector("time")) {
          return { handle: m[1], id: m[2], anchor: a };
        }
      }
      return null;
    }
    function findFocalArticle(targetId) {
      if (!targetId) return null;
      const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"]'));
      for (const art of articles) {
        const canonical = canonicalStatusLinkForArticle(art);
        if (canonical && canonical.id === targetId) {
          return art;
        }
      }
      return null;
    }
    async function waitForFocalArticle(targetId, maxWaitMs) {
      const deadline = Date.now() + maxWaitMs;
      while (Date.now() < deadline) {
        const found = findFocalArticle(targetId);
        if (found) return found;
        await new Promise((r) => setTimeout(r, 100));
      }
      return findFocalArticle(targetId);
    }
    """#

    private static let xReplyPreflightDomJS: String = xFocalArticleFinderJS + #"""
    const deadline = Date.now() + 5000;
    let focal = null;
    let replyBox = null;
    while (Date.now() < deadline) {
      focal = findFocalArticle(wantedId);
      replyBox = document.querySelector('[data-testid="tweetTextarea_0"]');
      if (focal && replyBox) break;
      await new Promise((r) => setTimeout(r, 100));
    }
    return {
      tweetFound: Boolean(focal),
      replyComposerPresent: Boolean(replyBox)
    };
    """#

    private static let xReplyWriteReadbackDomJS = #"""
    await new Promise((resolve) => setTimeout(resolve, 350));
    const inputParams = (typeof params === "object" && params !== null) ? params : {};
    const targetTweetId = typeof inputParams.tweetId === "string" ? inputParams.tweetId.trim() : "";
    const wantedText = typeof inputParams.text === "string" ? inputParams.text.trim() : "";
    const snippet = wantedText.slice(0, 64);
    const alerts = Array.from(document.querySelectorAll('[data-testid="toast"], [role="alert"], [role="status"]'));
    let toastText = "";
    let toastStatusUrl = "";
    let composerError = "";
    for (const box of alerts) {
      const msg = (box.textContent || "").trim();
      if (!msg) continue;
      if (!toastText) toastText = msg;
      const statusAnchor = box.querySelector('a[href*="/status/"]');
      if (statusAnchor && !toastStatusUrl) {
        const rawHref = statusAnchor.getAttribute("href") || "";
        toastStatusUrl = rawHref.startsWith("http") ? rawHref : ("https://x.com" + rawHref);
      }
      if (/failed|error|duplicate|whoops|try again|exceeds|limit|cannot reply/i.test(msg)) {
        composerError = msg;
      }
    }
    let matchingArticleId = "";
    let matchingPermalink = "";
    let matchingSnippet = "";
    if (snippet.length > 0) {
      const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"]')).slice(0, 30);
      for (const article of articles) {
        const anchor = article.querySelector('a[href*="/status/"]');
        const href = anchor ? (anchor.getAttribute("href") || "") : "";
        const m = href.match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
        if (m && m[2] === targetTweetId) continue;
        const textEl = article.querySelector('[data-testid="tweetText"]');
        const body = textEl ? (textEl.innerText || textEl.textContent || "").trim() : "";
        if (body && body.includes(snippet)) {
          matchingSnippet = body;
          if (m) {
            matchingArticleId = m[2];
            matchingPermalink = "https://x.com/" + m[1] + "/status/" + m[2];
          }
          break;
        }
      }
    }
    const composerField = document.querySelector('[data-testid="tweetTextarea_0"]');
    const composerStillFilled = Boolean(
      composerField && snippet.length > 0 && ((composerField.innerText || composerField.textContent || "").includes(snippet))
    );
    return {
      toastText,
      toastStatusUrl,
      matchingArticleId,
      matchingPermalink,
      matchingSnippet,
      composerOpen: composerStillFilled,
      composerError
    };
    """#

    private static let xQuotePreflightDomJS: String = xFocalArticleFinderJS + #"""
    const deadline = Date.now() + 5000;
    let focal = null;
    let rtBtn = null;
    while (Date.now() < deadline) {
      focal = findFocalArticle(wantedId);
      rtBtn = focal ? focal.querySelector('[data-testid="retweet"], [data-testid="unretweet"]') : null;
      if (focal && rtBtn) break;
      await new Promise((r) => setTimeout(r, 100));
    }
    const disabled = Boolean(rtBtn && (rtBtn.disabled || rtBtn.getAttribute("aria-disabled") === "true"));
    return {
      tweetFound: Boolean(focal),
      repostControlPresent: Boolean(rtBtn),
      repostControlEnabled: Boolean(rtBtn && !disabled)
    };
    """#

    private static let xQuoteWriteReadbackDomJS = #"""
    await new Promise((resolve) => setTimeout(resolve, 350));
    const alerts = Array.from(document.querySelectorAll('[data-testid="toast"], [role="alert"], [role="status"]'));
    let toastText = "";
    let toastStatusUrl = "";
    let composerError = "";
    for (const box of alerts) {
      const msg = (box.textContent || "").trim();
      if (!msg) continue;
      if (!toastText) toastText = msg;
      const statusAnchor = box.querySelector('a[href*="/status/"]');
      if (statusAnchor && !toastStatusUrl) {
        const rawHref = statusAnchor.getAttribute("href") || "";
        toastStatusUrl = rawHref.startsWith("http") ? rawHref : ("https://x.com" + rawHref);
      }
      if (/failed|error|duplicate|whoops|try again|exceeds|limit/i.test(msg)) {
        composerError = msg;
      }
    }
    const dialogComposer = document.querySelector('[role="dialog"] [data-testid="tweetTextarea_0"]');
    return {
      toastText,
      toastStatusUrl,
      dialogOpen: Boolean(dialogComposer),
      composerError
    };
    """#

    private static let xEngageDomStateJS: String = xFocalArticleFinderJS + #"""
    const deadline = Date.now() + 5000;
    let focal = null;
    while (Date.now() < deadline) {
      focal = findFocalArticle(wantedId);
      if (focal && focal.querySelector('[data-testid="like"], [data-testid="unlike"], [data-testid="bookmark"], [data-testid="removeBookmark"]')) {
        break;
      }
      await new Promise((r) => setTimeout(r, 100));
    }
    if (!focal) {
      return {
        tweetFound: false,
        liked: false,
        reposted: false,
        bookmarked: false,
        hasLikeControl: false,
        hasRepostControl: false,
        hasBookmarkControl: false,
        errorText: ""
      };
    }
    const isEnabled = (el) => Boolean(el && !el.disabled && el.getAttribute("aria-disabled") !== "true");
    const likeBtn = focal.querySelector('[data-testid="like"]');
    const unlikeBtn = focal.querySelector('[data-testid="unlike"]');
    const rtBtn = focal.querySelector('[data-testid="retweet"]');
    const unrtBtn = focal.querySelector('[data-testid="unretweet"]');
    const bmkBtn = focal.querySelector('[data-testid="bookmark"]');
    const unbmkBtn = focal.querySelector('[data-testid="removeBookmark"]');
    return {
      tweetFound: true,
      liked: Boolean(unlikeBtn),
      reposted: Boolean(unrtBtn),
      bookmarked: Boolean(unbmkBtn),
      hasLikeControl: isEnabled(likeBtn) || isEnabled(unlikeBtn),
      hasRepostControl: isEnabled(rtBtn) || isEnabled(unrtBtn),
      hasBookmarkControl: isEnabled(bmkBtn) || isEnabled(unbmkBtn),
      errorText: ""
    };
    """#

    private static let xEngageReadbackDomJS: String = #"""
    await new Promise((resolve) => setTimeout(resolve, 350));
    """# + xFocalArticleFinderJS + #"""
    const focal = await waitForFocalArticle(wantedId, 2500);
    const alerts = Array.from(document.querySelectorAll('[data-testid="toast"], [role="alert"], [role="status"]'));
    let errorText = "";
    for (const box of alerts) {
      const msg = (box.textContent || "").trim();
      if (/failed|error|whoops|try again|limit|something went wrong/i.test(msg)) {
        errorText = msg;
        break;
      }
    }
    if (!focal) {
      return {
        tweetFound: false,
        liked: false,
        reposted: false,
        bookmarked: false,
        errorText
      };
    }
    return {
      tweetFound: true,
      liked: Boolean(focal.querySelector('[data-testid="unlike"]')),
      reposted: Boolean(focal.querySelector('[data-testid="unretweet"]')),
      bookmarked: Boolean(focal.querySelector('[data-testid="removeBookmark"]')),
      errorText
    };
    """#

    private static let xDeletePreflightDomJS: String = xFocalArticleFinderJS + #"""
    const deadline = Date.now() + 5000;
    let focal = null;
    while (Date.now() < deadline) {
      focal = findFocalArticle(wantedId);
      if (focal && focal.querySelector('[data-testid="caret"]')) break;
      await new Promise((r) => setTimeout(r, 100));
    }
    if (!focal) {
      return { tweetFound: false, canonicalTweetId: "", authorHandle: "", userNameHandle: "", hasCaret: false };
    }
    const canonical = canonicalStatusLinkForArticle(focal);
    let userNameHandle = "";
    const userBoxes = Array.from(focal.querySelectorAll('[data-testid="User-Name"]'))
      .filter((el) => !el.closest('div[role="link"]'));
    if (userBoxes[0]) {
      const atSpan = Array.from(userBoxes[0].querySelectorAll("span"))
        .map((s) => (s.textContent || "").trim())
        .find((t) => /^@[A-Za-z0-9_]{1,30}$/.test(t));
      if (atSpan) userNameHandle = atSpan.slice(1);
    }
    return {
      tweetFound: true,
      canonicalTweetId: canonical ? canonical.id : "",
      authorHandle: canonical ? canonical.handle : "",
      userNameHandle,
      hasCaret: Boolean(focal.querySelector('[data-testid="caret"]'))
    };
    """#

    private static let xDeleteReadbackDomJS: String = #"""
    await new Promise((resolve) => setTimeout(resolve, 450));
    """# + xFocalArticleFinderJS + #"""
    const focal = findFocalArticle(wantedId);
    const alerts = Array.from(document.querySelectorAll('[data-testid="toast"], [role="alert"], [role="status"]'));
    let toastText = "";
    let errorText = "";
    for (const box of alerts) {
      const msg = (box.textContent || "").trim();
      if (!msg) continue;
      if (!toastText) toastText = msg;
      if (/failed|error|whoops|try again|something went wrong/i.test(msg)) {
        errorText = msg;
      }
    }
    const bodyText = document.body ? (document.body.innerText || "") : "";
    const deletedNotice = /this post was deleted|hmm\.\.\.this page doesn|page doesn't exist|post is unavailable/i.test(bodyText);
    return {
      tweetStillPresent: Boolean(focal),
      toastText,
      currentPath: window.location ? String(window.location.pathname || "") : "",
      deletedNotice,
      errorText
    };
    """#

    // MARK: - QuickJS Module Sources (`project.js`)

    private static let xSearchModuleJS: String = xSharedHelpersJS + #"""

    function findSearchInstructions(body) {
      const tl = body && body.data && body.data.search_by_raw_query &&
        body.data.search_by_raw_query.search_timeline &&
        body.data.search_by_raw_query.search_timeline.timeline;
      if (tl && Array.isArray(tl.instructions)) return tl.instructions;
      return null;
    }

    function walkUserInstructionEntries(instructions, state) {
      function inspectUserItem(ic) {
        if (!ic || typeof ic !== "object") return;
        if (!(ic.user_results || ic.itemType === "TimelineUser" || ic.__typename === "TimelineUser")) return;
        state.inspectedCount += 1;
        const user = normalizeGraphQLUserNode(ic.user_results && ic.user_results.result);
        if (!user) return;
        const key = user.handle.toLowerCase();
        if (state.seenHandles.has(key)) return;
        state.seenHandles.add(key);
        state.users.push(user);
      }
      for (const inst of instructions) {
        if (!inst || typeof inst !== "object") continue;
        const entries = [];
        if (inst.entry && typeof inst.entry === "object") entries.push(inst.entry);
        if (Array.isArray(inst.entries)) {
          for (const e of inst.entries) entries.push(e);
        }
        if (Array.isArray(inst.moduleItems)) {
          for (const m of inst.moduleItems) {
            entries.push({ content: m && m.item ? m.item : null });
          }
        }
        for (const entry of entries) {
          if (!entry || typeof entry !== "object") continue;
          const entryId = typeof entry.entryId === "string" ? entry.entryId : "";
          if (entryId.startsWith("cursor-")) continue;
          const content = entry.content;
          if (!content || typeof content !== "object") continue;
          if (content.itemContent && typeof content.itemContent === "object") {
            inspectUserItem(content.itemContent);
          }
          if (Array.isArray(content.items)) {
            for (const modItem of content.items) {
              const ic = modItem && modItem.item && modItem.item.itemContent;
              if (ic && typeof ic === "object") {
                inspectUserItem(ic);
              }
            }
          }
        }
      }
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const query = String(params.query || "").trim();
      const rawTab = String(params.tab || "top").trim().toLowerCase();
      const tab = ["top", "latest", "people", "media"].includes(rawTab) ? rawTab : "top";
      const maxItems = clampInt(params.maxItems, 25, 1, 200);

      if (envelope.mode === "project_network") {
        const bodies = unwrapNetworkBodies(envelope.payload);
        let foundContainer = false;
        if (tab === "people") {
          const state = { inspectedCount: 0, seenHandles: new Set(), users: [] };
          for (const body of bodies) {
            const instructions = findSearchInstructions(body);
            if (instructions) {
              foundContainer = true;
              walkUserInstructionEntries(instructions, state);
            }
          }
          if (!foundContainer) {
            return { ok: false, reason: "Missing X SearchTimeline container in network payload." };
          }
          return {
            ok: true,
            inspectedCount: state.inspectedCount,
            output: {
              query,
              tab,
              items: state.users.slice(0, maxItems)
            }
          };
        }

        const state = { inspectedCount: 0, seenIds: new Set(), records: [] };
        for (const body of bodies) {
          const instructions = findSearchInstructions(body);
          if (instructions) {
            foundContainer = true;
            walkInstructionEntries(instructions, state);
          }
        }
        if (!foundContainer) {
          return { ok: false, reason: "Missing X SearchTimeline container in network payload." };
        }
        return {
          ok: true,
          inspectedCount: state.inspectedCount,
          output: {
            query,
            tab,
            items: state.records.slice(0, maxItems).map((r) => r.post)
          }
        };
      }

      if (envelope.mode === "project_dom") {
        const dom = envelope.payload;
        if (!dom || typeof dom !== "object" || dom.containerFound === false) {
          return { ok: false, reason: "Missing X search results container in DOM payload." };
        }
        if (tab === "people") {
          const rawUsers = Array.isArray(dom.users) ? dom.users : [];
          const seen = new Set();
          const users = [];
          for (const u of rawUsers) {
            if (!u || typeof u !== "object") continue;
            const handle = normalizeHandle(u.handle || "");
            if (!handle || seen.has(handle.toLowerCase())) continue;
            seen.add(handle.toLowerCase());
            users.push({
              id: u.id || null,
              handle,
              name: String(u.name || handle).trim() || handle,
              bio: String(u.bio || "").trim(),
              location: u.location || null,
              website: u.website || null,
              createdAt: String(u.createdAt || ""),
              followersCount: parseCompactInt(u.followersCount),
              followingCount: parseCompactInt(u.followingCount),
              postCount: parseCompactInt(u.postCount),
              mediaPostCount: parseCompactInt(u.mediaPostCount),
              verified: Boolean(u.verified),
              blueVerified: Boolean(u.blueVerified),
              pinnedTweetId: u.pinnedTweetId || null,
              avatarUrl: u.avatarUrl || null,
              bannerUrl: u.bannerUrl || null,
              permalink: "https://x.com/" + handle
            });
          }
          return {
            ok: true,
            inspectedCount: rawUsers.length,
            output: {
              query,
              tab,
              items: users.slice(0, maxItems)
            }
          };
        }
        const normalized = normalizeDomTweetSlice(dom);
        if (!normalized.ok) return normalized;
        return {
          ok: true,
          inspectedCount: normalized.inspectedCount,
          output: {
            query,
            tab,
            items: normalized.records.slice(0, maxItems).map((r) => r.post)
          }
        };
      }

      return { ok: false, reason: "Unsupported transform mode for x.search.read@1." };
    }
    """#

    private static let xProfileModuleJS: String = xSharedHelpersJS + #"""

    function findProfileTimelineInstructions(body) {
      const userRes = body && body.data && body.data.user && body.data.user.result;
      if (!userRes || typeof userRes !== "object") return null;
      const t1 = userRes.timeline && userRes.timeline.timeline;
      if (t1 && Array.isArray(t1.instructions)) return t1.instructions;
      const t2 = userRes.timeline_v2 && userRes.timeline_v2.timeline;
      if (t2 && Array.isArray(t2.instructions)) return t2.instructions;
      return null;
    }

    function extractProfileUser(body, wantedHandleLower) {
      const userRes = body && body.data && body.data.user && body.data.user.result;
      if (!userRes || typeof userRes !== "object") return null;
      if (userRes.timeline || userRes.timeline_v2) return null;
      const user = normalizeGraphQLUserNode(userRes);
      if (!user) return null;
      if (wantedHandleLower && user.handle.toLowerCase() !== wantedHandleLower) {
        return null;
      }
      return user;
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const wantedHandle = normalizeHandle(params.handle || "");
      const wantedHandleLower = wantedHandle.toLowerCase();
      const rawTab = String(params.tab || "posts").trim().toLowerCase();
      const tab = ["posts", "replies", "media", "likes"].includes(rawTab) ? rawTab : "posts";
      const maxItems = clampInt(params.maxItems, 25, 1, 200);

      if (envelope.mode === "project_network") {
        const bodies = unwrapNetworkBodies(envelope.payload);
        let profile = null;
        let foundTimeline = false;
        const state = { inspectedCount: 0, seenIds: new Set(), records: [] };

        for (const body of bodies) {
          const maybeProfile = extractProfileUser(body, wantedHandleLower);
          if (maybeProfile) {
            profile = maybeProfile;
          }
          const instructions = findProfileTimelineInstructions(body);
          if (instructions) {
            foundTimeline = true;
            walkInstructionEntries(instructions, state);
          }
        }
        if (!profile && !foundTimeline) {
          return { ok: false, reason: "Missing X UserByScreenName or profile timeline container in network payload." };
        }
        return {
          ok: true,
          inspectedCount: state.inspectedCount + (profile ? 1 : 0),
          output: {
            tab,
            profile,
            items: state.records.slice(0, maxItems).map((r) => r.post)
          }
        };
      }

      if (envelope.mode === "project_dom") {
        const dom = envelope.payload;
        if (!dom || typeof dom !== "object" || dom.containerFound === false) {
          return { ok: false, reason: "Missing X profile container in DOM payload." };
        }
        let profile = null;
        if (dom.profile && typeof dom.profile === "object") {
          const handle = normalizeHandle(dom.profile.handle || wantedHandle);
          if (handle) {
            profile = {
              id: dom.profile.id || null,
              handle,
              name: String(dom.profile.name || handle).trim() || handle,
              bio: String(dom.profile.bio || "").trim(),
              location: dom.profile.location || null,
              website: dom.profile.website || null,
              createdAt: String(dom.profile.createdAt || ""),
              followersCount: parseCompactInt(dom.profile.followersCount),
              followingCount: parseCompactInt(dom.profile.followingCount),
              postCount: parseCompactInt(dom.profile.postCount),
              mediaPostCount: parseCompactInt(dom.profile.mediaPostCount),
              verified: Boolean(dom.profile.verified),
              blueVerified: Boolean(dom.profile.blueVerified),
              pinnedTweetId: dom.profile.pinnedTweetId || null,
              avatarUrl: dom.profile.avatarUrl || null,
              bannerUrl: dom.profile.bannerUrl || null,
              permalink: "https://x.com/" + handle
            };
          }
        }
        const normalized = normalizeDomTweetSlice({
          containerFound: true,
          articles: Array.isArray(dom.articles) ? dom.articles : []
        });
        const items = normalized.ok ? normalized.records.slice(0, maxItems).map((r) => r.post) : [];
        return {
          ok: true,
          inspectedCount: (Array.isArray(dom.articles) ? dom.articles.length : 0) + (profile ? 1 : 0),
          output: {
            tab,
            profile,
            items
          }
        };
      }

      return { ok: false, reason: "Unsupported transform mode for x.profile.read@1." };
    }
    """#

    private static let xNotificationsModuleJS: String = xSharedHelpersJS + #"""

    function findNotificationInstructions(body) {
      const v2 = body && body.data && body.data.viewer_v2 &&
        body.data.viewer_v2.user_results && body.data.viewer_v2.user_results.result &&
        body.data.viewer_v2.user_results.result.notification_timeline &&
        body.data.viewer_v2.user_results.result.notification_timeline.timeline;
      if (v2 && Array.isArray(v2.instructions)) return v2.instructions;
      const v1 = body && body.data && body.data.viewer &&
        body.data.viewer.user_results && body.data.viewer.user_results.result &&
        body.data.viewer.user_results.result.notification_timeline &&
        body.data.viewer.user_results.result.notification_timeline.timeline;
      if (v1 && Array.isArray(v1.instructions)) return v1.instructions;
      return null;
    }

    function classifyNotificationKind(iconName, message) {
      const icon = String(iconName || "").toLowerCase();
      const msg = String(message || "").toLowerCase();
      if (icon.includes("heart") || icon.includes("like") || msg.includes("liked")) return "like";
      if (icon.includes("retweet") || icon.includes("repost") || msg.includes("reposted")) return "repost";
      if (icon.includes("person") || icon.includes("follow") || msg.includes("followed")) return "follow";
      if (icon.includes("quote") || msg.includes("quoted")) return "quote";
      if (icon.includes("reply") || msg.includes("replied")) return "reply";
      if (msg.includes("mentioned")) return "mention";
      return "notification";
    }

    function resolveNotificationUrl(rawUrl) {
      if (typeof rawUrl !== "string") return null;
      const trimmed = rawUrl.trim();
      if (!trimmed) return null;
      if (/^https?:\/\//i.test(trimmed)) return trimmed;
      if (trimmed.startsWith("/")) return "https://x.com" + trimmed;
      return "https://x.com/" + trimmed;
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const rawFilter = String(params.filter || "all").trim().toLowerCase();
      const filter = ["all", "verified", "mentions"].includes(rawFilter) ? rawFilter : "all";
      const maxItems = clampInt(params.maxItems, 25, 1, 200);

      if (envelope.mode === "project_network") {
        const bodies = unwrapNetworkBodies(envelope.payload);
        let foundContainer = false;
        let inspectedCount = 0;
        const seenIds = new Set();
        const items = [];

        for (const body of bodies) {
          const instructions = findNotificationInstructions(body);
          if (!instructions) continue;
          foundContainer = true;
          for (const inst of instructions) {
            if (!inst || typeof inst !== "object" || !Array.isArray(inst.entries)) continue;
            for (const entry of inst.entries) {
              if (!entry || typeof entry !== "object") continue;
              const entryId = typeof entry.entryId === "string" ? entry.entryId : "";
              if (entryId.startsWith("cursor-")) continue;
              const content = entry.content;
              if (!content || typeof content !== "object" || !content.itemContent || typeof content.itemContent !== "object") {
                continue;
              }
              const ic = content.itemContent;
              if (ic.itemType === "TimelineNotification" || ic.__typename === "TimelineNotification") {
                inspectedCount += 1;
                const id = String(ic.id || entryId || "").trim();
                if (!id || seenIds.has(id)) continue;
                seenIds.add(id);
                const message = String(ic.rich_message && ic.rich_message.text ? ic.rich_message.text : "").trim();
                const tpl = ic.template && typeof ic.template === "object" ? ic.template : {};
                const fromUsers = Array.isArray(tpl.from_users) ? tpl.from_users : [];
                const actors = [];
                const seenActors = new Set();
                for (const fu of fromUsers) {
                  const u = normalizeGraphQLUserNode(fu && fu.user_results && fu.user_results.result);
                  if (!u || seenActors.has(u.handle.toLowerCase())) continue;
                  seenActors.add(u.handle.toLowerCase());
                  actors.push({ handle: u.handle, name: u.name });
                }
                const targetObjs = Array.isArray(tpl.target_objects) ? tpl.target_objects : [];
                let targetTweetId = null;
                for (const to of targetObjs) {
                  const tr = to && to.tweet_results && to.tweet_results.result;
                  const tid = tr && (tr.rest_id || (tr.tweet && tr.tweet.rest_id));
                  if (tid && /^\d+$/.test(String(tid))) {
                    targetTweetId = String(tid);
                    break;
                  }
                }
                const notifUrl = resolveNotificationUrl(ic.notification_url && ic.notification_url.url);
                items.push({
                  id,
                  kind: classifyNotificationKind(ic.notification_icon, message),
                  message,
                  timestampMs: ic.timestamp_ms !== undefined && ic.timestamp_ms !== null ? String(ic.timestamp_ms) : null,
                  actors,
                  targetTweetId,
                  url: notifUrl,
                  post: null
                });
                continue;
              }
              if (ic.tweet_results || ic.itemType === "TimelineTweet" || ic.__typename === "TimelineTweet") {
                inspectedCount += 1;
                const unwrapped = unwrapGraphQLTweetNode(ic.tweet_results && ic.tweet_results.result);
                if (!unwrapped) continue;
                const id = "tweet-" + unwrapped.post.id;
                if (seenIds.has(id)) continue;
                seenIds.add(id);
                const kind = filter === "mentions"
                  ? "mention"
                  : (unwrapped.inReplyToId ? "reply" : "mention");
                items.push({
                  id,
                  kind,
                  message: unwrapped.post.text,
                  timestampMs: null,
                  actors: [{ handle: unwrapped.post.authorHandle, name: unwrapped.post.authorName }],
                  targetTweetId: unwrapped.inReplyToId || unwrapped.post.id,
                  url: unwrapped.post.permalink,
                  post: unwrapped.post
                });
              }
            }
          }
        }

        if (!foundContainer) {
          return { ok: false, reason: "Missing X NotificationsTimeline container in network payload." };
        }
        return {
          ok: true,
          inspectedCount,
          output: {
            filter,
            items: items.slice(0, maxItems)
          }
        };
      }

      if (envelope.mode === "project_dom") {
        const dom = envelope.payload;
        if (!dom || typeof dom !== "object" || dom.containerFound === false) {
          return { ok: false, reason: "Missing X notifications container in DOM payload." };
        }
        const items = [];
        const rawNotifs = Array.isArray(dom.notifications) ? dom.notifications : [];
        for (const n of rawNotifs) {
          if (!n || typeof n !== "object" || !n.message) continue;
          const message = String(n.message).trim();
          items.push({
            id: String(n.id || ("dom-" + items.length)),
            kind: classifyNotificationKind("", message),
            message,
            timestampMs: null,
            actors: Array.isArray(n.actors) ? n.actors : [],
            targetTweetId: n.targetTweetId || null,
            url: n.url || null,
            post: null
          });
        }
        const normalizedTweets = normalizeDomTweetSlice({
          containerFound: true,
          articles: Array.isArray(dom.articles) ? dom.articles : []
        });
        if (normalizedTweets.ok) {
          for (const rec of normalizedTweets.records) {
            items.push({
              id: "tweet-" + rec.post.id,
              kind: filter === "mentions" ? "mention" : "reply",
              message: rec.post.text,
              timestampMs: null,
              actors: [{ handle: rec.post.authorHandle, name: rec.post.authorName }],
              targetTweetId: rec.post.id,
              url: rec.post.permalink,
              post: rec.post
            });
          }
        }
        return {
          ok: true,
          inspectedCount: rawNotifs.length + (Array.isArray(dom.articles) ? dom.articles.length : 0),
          output: {
            filter,
            items: items.slice(0, maxItems)
          }
        };
      }

      return { ok: false, reason: "Unsupported transform mode for x.notifications.read@1." };
    }
    """#

    private static let xReplyCreateModuleJS = #"""
    function extractStatusFromUrl(raw) {
      if (typeof raw !== "string") return null;
      const m = raw.trim().match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
      if (!m) return null;
      return { permalink: "https://x.com/" + m[1] + "/status/" + m[2], tweetId: m[2] };
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const targetTweetId = String(params.tweetId || "").trim();
      const text = typeof params.text === "string" ? params.text : "";

      if (envelope.mode === "verify_preflight") {
        if (!/^\d+$/.test(targetTweetId)) {
          return { ok: false, reason: "tweetId must be a numeric X status identifier." };
        }
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
        const attachmentCount = typeof raw.attachmentCount === "number" ? raw.attachmentCount : 0;
        if (text.trim().length === 0 && attachmentCount === 0) {
          return { ok: false, reason: "Provide non-empty reply text or at least one local media attachment." };
        }
        if (text.trim().length > 25000) {
          return { ok: false, reason: "Reply text exceeds the 25,000-character limit." };
        }
        if (dom.tweetFound !== true) {
          return { ok: false, reason: "Target post " + targetTweetId + " was not found on the page." };
        }
        if (dom.replyComposerPresent !== true) {
          return { ok: false, reason: "Reply composer is not available on post " + targetTweetId + "." };
        }
        return { ok: true };
      }

      if (envelope.mode === "verify_readback") {
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = (raw.domReadback && typeof raw.domReadback === "object" ? raw.domReadback : null) ||
          (raw.readbackDom && typeof raw.readbackDom === "object" ? raw.readbackDom : null) ||
          (raw.dom && typeof raw.dom === "object" ? raw.dom : null) ||
          raw;
        const fromToastUrl = extractStatusFromUrl(dom.toastStatusUrl || "");
        const fromArticleUrl = extractStatusFromUrl(dom.matchingPermalink || "");
        const directArticleId = typeof dom.matchingArticleId === "string" && /^\d+$/.test(dom.matchingArticleId.trim())
          ? dom.matchingArticleId.trim()
          : "";
        const createdId = (fromToastUrl && fromToastUrl.tweetId) ||
          (fromArticleUrl && fromArticleUrl.tweetId) ||
          directArticleId || "";
        const permalink = (fromToastUrl && fromToastUrl.permalink) ||
          (fromArticleUrl && fromArticleUrl.permalink) || null;
        const wantedSnippet = text.trim().slice(0, 64);
        const snippetMatched = wantedSnippet.length > 0 &&
          typeof dom.matchingSnippet === "string" &&
          dom.matchingSnippet.includes(wantedSnippet);
        const sentToastMatched = typeof dom.toastText === "string" &&
          /your post was sent|your reply was sent|reply was sent|post was sent/i.test(dom.toastText);

        if ((createdId.length > 0 && createdId !== targetTweetId) || snippetMatched || sentToastMatched) {
          return {
            status: "applied",
            output: {
              tweetId: createdId && createdId !== targetTweetId ? createdId : null,
              inReplyToId: targetTweetId,
              permalink,
              text
            }
          };
        }
        const composerError = typeof dom.composerError === "string" ? dom.composerError.trim() : "";
        if (composerError.length > 0 && dom.composerOpen === true) {
          return { status: "absent", output: null, reason: composerError };
        }
        return {
          status: "unknown",
          output: null,
          reason: "Readback did not observe a created reply or validation error."
        };
      }

      return { ok: false, reason: "Unsupported transform mode for x.reply.create@1." };
    }
    """#

    private static let xPostQuoteModuleJS = #"""
    function extractStatusFromUrl(raw) {
      if (typeof raw !== "string") return null;
      const m = raw.trim().match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
      if (!m) return null;
      return { permalink: "https://x.com/" + m[1] + "/status/" + m[2], tweetId: m[2] };
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const quotedTweetId = String(params.tweetId || "").trim();
      const text = typeof params.text === "string" ? params.text : "";

      if (envelope.mode === "verify_preflight") {
        if (!/^\d+$/.test(quotedTweetId)) {
          return { ok: false, reason: "tweetId must be a numeric X status identifier." };
        }
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
        const attachmentCount = typeof raw.attachmentCount === "number" ? raw.attachmentCount : 0;
        if (text.trim().length === 0 && attachmentCount === 0) {
          return { ok: false, reason: "Provide non-empty quote commentary or at least one local media attachment." };
        }
        if (text.trim().length > 25000) {
          return { ok: false, reason: "Quote text exceeds the 25,000-character limit." };
        }
        if (dom.tweetFound !== true) {
          return { ok: false, reason: "Target post " + quotedTweetId + " was not found on the page." };
        }
        if (dom.repostControlEnabled !== true) {
          return { ok: false, reason: "Quote-posting is disabled on post " + quotedTweetId + "." };
        }
        return { ok: true };
      }

      if (envelope.mode === "verify_readback") {
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = (raw.domReadback && typeof raw.domReadback === "object" ? raw.domReadback : null) ||
          (raw.readbackDom && typeof raw.readbackDom === "object" ? raw.readbackDom : null) ||
          (raw.dom && typeof raw.dom === "object" ? raw.dom : null) ||
          raw;
        const fromToastUrl = extractStatusFromUrl(dom.toastStatusUrl || "");
        const createdId = (fromToastUrl && fromToastUrl.tweetId) || "";
        const permalink = (fromToastUrl && fromToastUrl.permalink) || null;
        const sentToastMatched = typeof dom.toastText === "string" &&
          /your post was sent|post was sent/i.test(dom.toastText) &&
          dom.dialogOpen === false;

        if ((createdId.length > 0 && createdId !== quotedTweetId) || sentToastMatched) {
          return {
            status: "applied",
            output: {
              tweetId: createdId && createdId !== quotedTweetId ? createdId : null,
              quotedTweetId,
              permalink,
              text
            }
          };
        }
        const composerError = typeof dom.composerError === "string" ? dom.composerError.trim() : "";
        if (composerError.length > 0 && dom.dialogOpen === true) {
          return { status: "absent", output: null, reason: composerError };
        }
        return {
          status: "unknown",
          output: null,
          reason: "Readback did not observe a created quote post or validation error."
        };
      }

      return { ok: false, reason: "Unsupported transform mode for x.post.quote@1." };
    }
    """#

    private static let xPostEngageModuleJS = #"""
    const ALLOWED_ACTIONS = new Set(["like", "unlike", "repost", "unrepost", "bookmark", "unbookmark"]);

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const tweetId = String(params.tweetId || "").trim();
      const action = String(params.action || "").trim().toLowerCase();

      if (envelope.mode === "verify_preflight") {
        if (!/^\d+$/.test(tweetId)) {
          return { ok: false, reason: "tweetId must be a numeric X status identifier." };
        }
        if (!ALLOWED_ACTIONS.has(action)) {
          return { ok: false, reason: "action must be one of: like, unlike, repost, unrepost, bookmark, unbookmark." };
        }
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
        if (dom.tweetFound !== true) {
          return { ok: false, reason: "Target post " + tweetId + " was not found on the page." };
        }
        if (action === "like") {
          if (dom.liked === true) return { ok: false, reason: "Post " + tweetId + " is already liked." };
          if (dom.hasLikeControl === false) return { ok: false, reason: "Like control is unavailable on post " + tweetId + "." };
        } else if (action === "unlike") {
          if (dom.liked === false) return { ok: false, reason: "Post " + tweetId + " is not currently liked." };
        } else if (action === "repost") {
          if (dom.reposted === true) return { ok: false, reason: "Post " + tweetId + " is already reposted." };
          if (dom.hasRepostControl === false) return { ok: false, reason: "Repost control is unavailable on post " + tweetId + "." };
        } else if (action === "unrepost") {
          if (dom.reposted === false) return { ok: false, reason: "Post " + tweetId + " is not currently reposted." };
        } else if (action === "bookmark") {
          if (dom.bookmarked === true) return { ok: false, reason: "Post " + tweetId + " is already bookmarked." };
          if (dom.hasBookmarkControl === false) return { ok: false, reason: "Bookmark control is unavailable on post " + tweetId + "." };
        } else if (action === "unbookmark") {
          if (dom.bookmarked === false) return { ok: false, reason: "Post " + tweetId + " is not currently bookmarked." };
        }
        return { ok: true };
      }

      if (envelope.mode === "verify_readback") {
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = (raw.domReadback && typeof raw.domReadback === "object" ? raw.domReadback : null) ||
          (raw.readbackDom && typeof raw.readbackDom === "object" ? raw.readbackDom : null) ||
          (raw.dom && typeof raw.dom === "object" ? raw.dom : null) ||
          raw;
        if (dom.tweetFound !== true) {
          return { status: "unknown", output: null, reason: "Target post was not observable during readback." };
        }
        const applied =
          (action === "like" && dom.liked === true) ||
          (action === "unlike" && dom.liked === false) ||
          (action === "repost" && dom.reposted === true) ||
          (action === "unrepost" && dom.reposted === false) ||
          (action === "bookmark" && dom.bookmarked === true) ||
          (action === "unbookmark" && dom.bookmarked === false);
        if (applied) {
          return {
            status: "applied",
            output: {
              tweetId,
              action,
              liked: Boolean(dom.liked),
              reposted: Boolean(dom.reposted),
              bookmarked: Boolean(dom.bookmarked)
            }
          };
        }
        const errText = typeof dom.errorText === "string" ? dom.errorText.trim() : "";
        if (errText.length > 0) {
          return { status: "absent", output: null, reason: errText };
        }
        return {
          status: "unknown",
          output: null,
          reason: "Engagement state transition for '" + action + "' was not observed."
        };
      }

      return { ok: false, reason: "Unsupported transform mode for x.post.engage@1." };
    }
    """#

    private static let xPostDeleteModuleJS: String = xSharedHelpersJS + #"""

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const tweetId = String(params.tweetId || "").trim();

      if (envelope.mode === "verify_preflight") {
        if (!/^\d+$/.test(tweetId)) {
          return { ok: false, reason: "tweetId must be a numeric X status identifier." };
        }
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
        if (dom.tweetFound !== true) {
          return { ok: false, reason: "Target post " + tweetId + " was not found on the page." };
        }
        const canonicalTweetId = typeof dom.canonicalTweetId === "string" ? dom.canonicalTweetId.trim() : "";
        if (canonicalTweetId !== tweetId) {
          return { ok: false, reason: "Canonical status link did not match target post " + tweetId + "." };
        }
        const viewerHandle = normalizeHandle(raw.viewerHandle || "");
        const authorHandle = normalizeHandle(dom.authorHandle || "");
        const userNameHandle = normalizeHandle(dom.userNameHandle || "");
        if (!viewerHandle) {
          return { ok: false, reason: "Cannot verify post ownership because the signed-in viewer handle could not be determined." };
        }
        if (!authorHandle) {
          return { ok: false, reason: "Cannot verify post ownership because the author handle for post " + tweetId + " could not be determined." };
        }
        if (authorHandle.toLowerCase() !== viewerHandle.toLowerCase()) {
          return {
            ok: false,
            reason: "Refusing to delete post " + tweetId + " authored by @" + authorHandle + "; signed-in viewer is @" + viewerHandle + "."
          };
        }
        if (userNameHandle && userNameHandle.toLowerCase() !== viewerHandle.toLowerCase()) {
          return {
            ok: false,
            reason: "Refusing to delete post " + tweetId + " because header author @" + userNameHandle + " does not match signed-in viewer @" + viewerHandle + "."
          };
        }
        if (dom.hasCaret !== true) {
          return { ok: false, reason: "Post options menu control is unavailable on post " + tweetId + "." };
        }
        return { ok: true };
      }

      if (envelope.mode === "verify_readback") {
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = (raw.domReadback && typeof raw.domReadback === "object" ? raw.domReadback : null) ||
          (raw.readbackDom && typeof raw.readbackDom === "object" ? raw.readbackDom : null) ||
          (raw.dom && typeof raw.dom === "object" ? raw.dom : null) ||
          raw;
        const errorText = typeof dom.errorText === "string" ? dom.errorText.trim() : "";
        if (dom.tweetStillPresent === true) {
          if (errorText.length > 0) {
            return { status: "absent", output: null, reason: errorText };
          }
          return {
            status: "unknown",
            output: null,
            reason: "Target post " + tweetId + " is still present after deletion attempt."
          };
        }
        const toastText = typeof dom.toastText === "string" ? dom.toastText : "";
        const currentPath = typeof dom.currentPath === "string" ? dom.currentPath : "";
        const navigatedAway = dom.tweetStillPresent === false && currentPath.length > 0 && !currentPath.includes("/status/" + tweetId);
        const deletedToast = /your post was deleted|post was deleted/i.test(toastText);
        if (deletedToast || dom.deletedNotice === true || dom.tweetStillPresent === false || navigatedAway) {
          return {
            status: "applied",
            output: {
              tweetId,
              deleted: true
            }
          };
        }
        return {
          status: "unknown",
          output: null,
          reason: "Readback could not confirm deletion of post " + tweetId + "."
        };
      }

      return { ok: false, reason: "Unsupported transform mode for x.post.delete@1." };
    }
    """#

    // MARK: - Offline Replay Fixtures

    private static let xSearchFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "network_search_posts",
            mode: "project_network",
            params: ["query": .string("vapor browser"), "tab": .string("latest"), "maxItems": .int(10)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/srch1/SearchTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "search_by_raw_query": .object([
                                "search_timeline": .object([
                                    "timeline": .object([
                                        "instructions": .array([
                                            .object([
                                                "type": .string("TimelineAddEntries"),
                                                "entries": .array([
                                                    .object([
                                                        "entryId": .string("tweet-1900500000000000001"),
                                                        "content": .object([
                                                            "itemContent": .object([
                                                                "itemType": .string("TimelineTweet"),
                                                                "tweet_results": .object([
                                                                    "result": .object([
                                                                        "rest_id": .string("1900500000000000001"),
                                                                        "core": .object([
                                                                            "user_results": .object([
                                                                                "result": .object([
                                                                                    "core": .object([
                                                                                        "screen_name": .string("builder_x"),
                                                                                        "name": .string("Builder X"),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                        "legacy": .object([
                                                                            "created_at": .string("2026-12-15T12:00:00.000Z"),
                                                                            "full_text": .string("Testing vapor browser search readback."),
                                                                            "reply_count": .int(2),
                                                                            "retweet_count": .int(5),
                                                                            "favorite_count": .int(19),
                                                                            "bookmark_count": .int(3),
                                                                        ]),
                                                                    ]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                            ]),
                                        ]),
                                    ]),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 1,
            expectedOutput: .object([
                "query": .string("vapor browser"),
                "tab": .string("latest"),
                "items": .array([
                    .object([
                        "id": .string("1900500000000000001"),
                        "authorHandle": .string("builder_x"),
                        "authorName": .string("Builder X"),
                        "createdAt": .string("2026-12-15T12:00:00.000Z"),
                        "text": .string("Testing vapor browser search readback."),
                        "permalink": .string("https://x.com/builder_x/status/1900500000000000001"),
                        "externalUrls": .array([]),
                        "mediaKind": .string("text"),
                        "media": .array([]),
                        "quotedPost": .null,
                        "article": .null,
                        "conversationId": .null,
                        "inReplyToId": .null,
                        "inReplyToHandle": .null,
                        "metrics": .object([
                            "replies": .int(2),
                            "reposts": .int(5),
                            "likes": .int(19),
                            "bookmarks": .int(3),
                            "views": .int(0),
                        ]),
                    ]),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "network_search_people",
            mode: "project_network",
            params: ["query": .string("vaportown"), "tab": .string("people"), "maxItems": .int(10)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/srch2/SearchTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "search_by_raw_query": .object([
                                "search_timeline": .object([
                                    "timeline": .object([
                                        "instructions": .array([
                                            .object([
                                                "type": .string("TimelineAddEntries"),
                                                "entries": .array([
                                                    .object([
                                                        "entryId": .string("user-42"),
                                                        "content": .object([
                                                            "itemContent": .object([
                                                                "itemType": .string("TimelineUser"),
                                                                "user_results": .object([
                                                                    "result": .object([
                                                                        "rest_id": .string("42"),
                                                                        "core": .object([
                                                                            "screen_name": .string("vaportownco"),
                                                                            "name": .string("Vapor Town"),
                                                                            "created_at": .string("2025-01-01T00:00:00.000Z"),
                                                                        ]),
                                                                        "profile_bio": .object([
                                                                            "description": .string("Tools for builders."),
                                                                            "entities": .object([
                                                                                "url": .object([
                                                                                    "urls": .array([
                                                                                        .object(["expanded_url": .string("https://vapor.town")]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                        "location": .object(["location": .string("San Juan")]),
                                                                        "relationship_counts": .object(["followers": .int(2500), "following": .int(120)]),
                                                                        "tweet_counts": .object(["tweets": .int(340), "media_tweets": .int(45)]),
                                                                        "is_blue_verified": .bool(true),
                                                                    ]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                            ]),
                                        ]),
                                    ]),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 1,
            expectedOutput: .object([
                "query": .string("vaportown"),
                "tab": .string("people"),
                "items": .array([
                    .object([
                        "id": .string("42"),
                        "handle": .string("vaportownco"),
                        "name": .string("Vapor Town"),
                        "bio": .string("Tools for builders."),
                        "location": .string("San Juan"),
                        "website": .string("https://vapor.town"),
                        "createdAt": .string("2025-01-01T00:00:00.000Z"),
                        "followersCount": .int(2500),
                        "followingCount": .int(120),
                        "postCount": .int(340),
                        "mediaPostCount": .int(45),
                        "verified": .bool(false),
                        "blueVerified": .bool(true),
                        "pinnedTweetId": .null,
                        "avatarUrl": .null,
                        "bannerUrl": .null,
                        "permalink": .string("https://x.com/vaportownco"),
                    ]),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "dom_search_empty",
            mode: "project_dom",
            params: ["query": .string("no_matches_xyz"), "tab": .string("top")],
            rawPayload: .object([
                "containerFound": .bool(true),
                "articles": .array([]),
                "users": .array([]),
            ]),
            expectedInspectedCount: 0,
            expectedOutput: .object([
                "query": .string("no_matches_xyz"),
                "tab": .string("top"),
                "items": .array([]),
            ])
        ),
    ]

    private static let xProfileFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "network_profile_2026_schema_and_posts",
            mode: "project_network",
            params: ["handle": .string("builder_a"), "tab": .string("posts"), "maxItems": .int(10)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/u1/UserByScreenName"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "user": .object([
                                "result": .object([
                                    "rest_id": .string("9001"),
                                    "core": .object([
                                        "screen_name": .string("builder_a"),
                                        "name": .string("Builder A"),
                                        "created_at": .string("2020-05-01T00:00:00.000Z"),
                                    ]),
                                    "profile_bio": .object([
                                        "description": .string("Shipping WebKit tools."),
                                        "entities": .object([
                                            "url": .object([
                                                "urls": .array([
                                                    .object(["expanded_url": .string("https://example.com")]),
                                                ]),
                                            ]),
                                        ]),
                                    ]),
                                    "location": .object(["location": .string("Remote")]),
                                    "relationship_counts": .object(["followers": .int(1200), "following": .int(300)]),
                                    "tweet_counts": .object(["tweets": .int(450), "media_tweets": .int(80)]),
                                    "pinned_items": .object(["tweet_ids_str": .array([.string("1900600000000000001")])]),
                                    "is_blue_verified": .bool(true),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
                .object([
                    "url": .string("https://x.com/i/api/graphql/u2/UserOriginalsTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "user": .object([
                                "result": .object([
                                    "timeline": .object([
                                        "timeline": .object([
                                            "instructions": .array([
                                                .object([
                                                    "type": .string("TimelineAddEntries"),
                                                    "entries": .array([
                                                        .object([
                                                            "entryId": .string("tweet-1900600000000000001"),
                                                            "content": .object([
                                                                "itemContent": .object([
                                                                    "itemType": .string("TimelineTweet"),
                                                                    "tweet_results": .object([
                                                                        "result": .object([
                                                                            "rest_id": .string("1900600000000000001"),
                                                                            "core": .object([
                                                                                "user_results": .object([
                                                                                    "result": .object([
                                                                                        "core": .object([
                                                                                            "screen_name": .string("builder_a"),
                                                                                            "name": .string("Builder A"),
                                                                                        ]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                            "legacy": .object([
                                                                                "created_at": .string("2026-12-15T10:00:00.000Z"),
                                                                                "full_text": .string("Pinned release post."),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                            ]),
                                        ]),
                                    ]),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 2,
            expectedOutput: .object([
                "tab": .string("posts"),
                "profile": .object([
                    "id": .string("9001"),
                    "handle": .string("builder_a"),
                    "name": .string("Builder A"),
                    "bio": .string("Shipping WebKit tools."),
                    "location": .string("Remote"),
                    "website": .string("https://example.com"),
                    "createdAt": .string("2020-05-01T00:00:00.000Z"),
                    "followersCount": .int(1200),
                    "followingCount": .int(300),
                    "postCount": .int(450),
                    "mediaPostCount": .int(80),
                    "verified": .bool(false),
                    "blueVerified": .bool(true),
                    "pinnedTweetId": .string("1900600000000000001"),
                    "avatarUrl": .null,
                    "bannerUrl": .null,
                    "permalink": .string("https://x.com/builder_a"),
                ]),
                "items": .array([
                    .object([
                        "id": .string("1900600000000000001"),
                        "authorHandle": .string("builder_a"),
                        "authorName": .string("Builder A"),
                        "createdAt": .string("2026-12-15T10:00:00.000Z"),
                        "text": .string("Pinned release post."),
                        "permalink": .string("https://x.com/builder_a/status/1900600000000000001"),
                        "externalUrls": .array([]),
                        "mediaKind": .string("text"),
                        "media": .array([]),
                        "quotedPost": .null,
                        "article": .null,
                        "conversationId": .null,
                        "inReplyToId": .null,
                        "inReplyToHandle": .null,
                        "metrics": .object([
                            "replies": .int(0),
                            "reposts": .int(0),
                            "likes": .int(0),
                            "bookmarks": .int(0),
                            "views": .int(0),
                        ]),
                    ]),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "network_profile_null_bio_falls_back_to_legacy",
            mode: "project_network",
            params: ["handle": .string("legacy_dev"), "tab": .string("posts")],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/u3/UserByScreenName"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "user": .object([
                                "result": .object([
                                    "rest_id": .string("77"),
                                    "core": .object([
                                        "screen_name": .string("legacy_dev"),
                                        "name": .string("Legacy Dev"),
                                    ]),
                                    "profile_bio": .object([
                                        "description": .null,
                                    ]),
                                    "relationship_counts": .object([
                                        "followers": .null,
                                        "following": .null,
                                    ]),
                                    "legacy": .object([
                                        "description": .string("Fallback bio text."),
                                        "followers_count": .int(42),
                                        "friends_count": .int(11),
                                    ]),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 1,
            expectedOutput: .object([
                "tab": .string("posts"),
                "profile": .object([
                    "id": .string("77"),
                    "handle": .string("legacy_dev"),
                    "name": .string("Legacy Dev"),
                    "bio": .string("Fallback bio text."),
                    "location": .null,
                    "website": .null,
                    "createdAt": .string(""),
                    "followersCount": .int(42),
                    "followingCount": .int(11),
                    "postCount": .int(0),
                    "mediaPostCount": .int(0),
                    "verified": .bool(false),
                    "blueVerified": .bool(false),
                    "pinnedTweetId": .null,
                    "avatarUrl": .null,
                    "bannerUrl": .null,
                    "permalink": .string("https://x.com/legacy_dev"),
                ]),
                "items": .array([]),
            ])
        ),
        CapabilityFixture(
            name: "network_profile_missing_container",
            mode: "project_network",
            params: ["handle": .string("builder_a")],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/1.1/hashflags.json"),
                    "status": .int(200),
                    "body": .object(["data": .object([:])]),
                ]),
            ]),
            expectedOutput: .object([
                "ok": .bool(false),
                "reason": .string("Missing X UserByScreenName or profile timeline container in network payload."),
            ])
        ),
    ]

    private static let xNotificationsFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "network_notifications_timeline",
            mode: "project_network",
            params: ["filter": .string("all"), "maxItems": .int(10)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/n1/NotificationsTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "viewer_v2": .object([
                                "user_results": .object([
                                    "result": .object([
                                        "notification_timeline": .object([
                                            "timeline": .object([
                                                "instructions": .array([
                                                    .object([
                                                        "type": .string("TimelineAddEntries"),
                                                        "entries": .array([
                                                            .object([
                                                                "entryId": .string("notification-1"),
                                                                "content": .object([
                                                                    "itemContent": .object([
                                                                        "itemType": .string("TimelineNotification"),
                                                                        "id": .string("notif-101"),
                                                                        "notification_icon": .string("heart_icon"),
                                                                        "timestamp_ms": .string("1797360599000"),
                                                                        "notification_url": .object(["url": .string("/builder_a/status/1900100200300400001")]),
                                                                        "rich_message": .object(["text": .string("Alice liked your post")]),
                                                                        "template": .object([
                                                                            "from_users": .array([
                                                                                .object([
                                                                                    "user_results": .object([
                                                                                        "result": .object([
                                                                                            "core": .object([
                                                                                                "screen_name": .string("alice"),
                                                                                                "name": .string("Alice"),
                                                                                            ]),
                                                                                        ]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                            "target_objects": .array([
                                                                                .object([
                                                                                    "tweet_results": .object([
                                                                                        "result": .object(["rest_id": .string("1900100200300400001")]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                            ]),
                                        ]),
                                    ]),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 1,
            expectedOutput: .object([
                "filter": .string("all"),
                "items": .array([
                    .object([
                        "id": .string("notif-101"),
                        "kind": .string("like"),
                        "message": .string("Alice liked your post"),
                        "timestampMs": .string("1797360599000"),
                        "actors": .array([
                            .object(["handle": .string("alice"), "name": .string("Alice")]),
                        ]),
                        "targetTweetId": .string("1900100200300400001"),
                        "url": .string("https://x.com/builder_a/status/1900100200300400001"),
                        "post": .null,
                    ]),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "dom_notifications_empty",
            mode: "project_dom",
            params: ["filter": .string("mentions")],
            rawPayload: .object([
                "containerFound": .bool(true),
                "notifications": .array([]),
                "articles": .array([]),
            ]),
            expectedInspectedCount: 0,
            expectedOutput: .object([
                "filter": .string("mentions"),
                "items": .array([]),
            ])
        ),
    ]

    private static let xReplyCreateFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "preflight_ok",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001"), "text": .string("Great writeup.")],
            rawPayload: .object([
                "dom": .object(["tweetFound": .bool(true), "replyComposerPresent": .bool(true)]),
                "attachmentCount": .int(0),
            ]),
            expectedOutput: .object(["ok": .bool(true)])
        ),
        CapabilityFixture(
            name: "preflight_invalid_tweet_id",
            mode: "verify_preflight",
            params: ["tweetId": .string("not-a-number"), "text": .string("Great writeup.")],
            rawPayload: .object([
                "dom": .object(["tweetFound": .bool(true), "replyComposerPresent": .bool(true)]),
                "attachmentCount": .int(0),
            ]),
            expectedOutput: .object([
                "ok": .bool(false),
                "reason": .string("tweetId must be a numeric X status identifier."),
            ])
        ),
        CapabilityFixture(
            name: "readback_applied",
            mode: "verify_readback",
            params: ["tweetId": .string("1900100200300400001"), "text": .string("Great writeup.")],
            rawPayload: .object([
                "domReadback": .object([
                    "toastText": .string("Your post was sent."),
                    "toastStatusUrl": .string("https://x.com/builder_a/status/1900100200300400999"),
                    "matchingArticleId": .string("1900100200300400999"),
                    "matchingPermalink": .string("https://x.com/builder_a/status/1900100200300400999"),
                    "matchingSnippet": .string("Great writeup."),
                    "composerOpen": .bool(false),
                    "composerError": .string(""),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("applied"),
                "output": .object([
                    "tweetId": .string("1900100200300400999"),
                    "inReplyToId": .string("1900100200300400001"),
                    "permalink": .string("https://x.com/builder_a/status/1900100200300400999"),
                    "text": .string("Great writeup."),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "readback_unknown",
            mode: "verify_readback",
            params: ["tweetId": .string("1900100200300400001"), "text": .string("Great writeup.")],
            rawPayload: .object([
                "domReadback": .object([
                    "toastText": .string(""),
                    "toastStatusUrl": .string(""),
                    "matchingArticleId": .string(""),
                    "matchingPermalink": .string(""),
                    "matchingSnippet": .string(""),
                    "composerOpen": .bool(false),
                    "composerError": .string(""),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("unknown"),
                "output": .null,
                "reason": .string("Readback did not observe a created reply or validation error."),
            ])
        ),
    ]

    private static let xPostQuoteFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "preflight_ok",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001"), "text": .string("Worth reading.")],
            rawPayload: .object([
                "dom": .object(["tweetFound": .bool(true), "repostControlEnabled": .bool(true)]),
                "attachmentCount": .int(0),
            ]),
            expectedOutput: .object(["ok": .bool(true)])
        ),
        CapabilityFixture(
            name: "preflight_protected_disabled",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001"), "text": .string("Worth reading.")],
            rawPayload: .object([
                "dom": .object(["tweetFound": .bool(true), "repostControlEnabled": .bool(false)]),
                "attachmentCount": .int(0),
            ]),
            expectedOutput: .object([
                "ok": .bool(false),
                "reason": .string("Quote-posting is disabled on post 1900100200300400001."),
            ])
        ),
        CapabilityFixture(
            name: "readback_applied",
            mode: "verify_readback",
            params: ["tweetId": .string("1900100200300400001"), "text": .string("Worth reading.")],
            rawPayload: .object([
                "domReadback": .object([
                    "toastText": .string("Your post was sent."),
                    "toastStatusUrl": .string("https://x.com/builder_a/status/1900100200300400888"),
                    "dialogOpen": .bool(false),
                    "composerError": .string(""),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("applied"),
                "output": .object([
                    "tweetId": .string("1900100200300400888"),
                    "quotedTweetId": .string("1900100200300400001"),
                    "permalink": .string("https://x.com/builder_a/status/1900100200300400888"),
                    "text": .string("Worth reading."),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "readback_dialog_still_open_absent",
            mode: "verify_readback",
            params: ["tweetId": .string("1900100200300400001"), "text": .string("Worth reading.")],
            rawPayload: .object([
                "domReadback": .object([
                    "toastText": .string("Whoops! You already said that."),
                    "toastStatusUrl": .string(""),
                    "dialogOpen": .bool(true),
                    "composerError": .string("Whoops! You already said that."),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("absent"),
                "output": .null,
                "reason": .string("Whoops! You already said that."),
            ])
        ),
    ]

    private static let xPostEngageFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "preflight_like_ok",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001"), "action": .string("like")],
            rawPayload: .object([
                "dom": .object([
                    "tweetFound": .bool(true),
                    "liked": .bool(false),
                    "hasLikeControl": .bool(true),
                ]),
            ]),
            expectedOutput: .object(["ok": .bool(true)])
        ),
        CapabilityFixture(
            name: "preflight_already_liked_rejected",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001"), "action": .string("like")],
            rawPayload: .object([
                "dom": .object([
                    "tweetFound": .bool(true),
                    "liked": .bool(true),
                    "hasLikeControl": .bool(true),
                ]),
            ]),
            expectedOutput: .object([
                "ok": .bool(false),
                "reason": .string("Post 1900100200300400001 is already liked."),
            ])
        ),
        CapabilityFixture(
            name: "preflight_invalid_action_rejected",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001"), "action": .string("mute")],
            rawPayload: .object([
                "dom": .object(["tweetFound": .bool(true)]),
            ]),
            expectedOutput: .object([
                "ok": .bool(false),
                "reason": .string("action must be one of: like, unlike, repost, unrepost, bookmark, unbookmark."),
            ])
        ),
        CapabilityFixture(
            name: "readback_like_applied",
            mode: "verify_readback",
            params: ["tweetId": .string("1900100200300400001"), "action": .string("like")],
            rawPayload: .object([
                "domReadback": .object([
                    "tweetFound": .bool(true),
                    "liked": .bool(true),
                    "reposted": .bool(false),
                    "bookmarked": .bool(false),
                    "errorText": .string(""),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("applied"),
                "output": .object([
                    "tweetId": .string("1900100200300400001"),
                    "action": .string("like"),
                    "liked": .bool(true),
                    "reposted": .bool(false),
                    "bookmarked": .bool(false),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "readback_repost_absent",
            mode: "verify_readback",
            params: ["tweetId": .string("1900100200300400001"), "action": .string("repost")],
            rawPayload: .object([
                "domReadback": .object([
                    "tweetFound": .bool(true),
                    "liked": .bool(false),
                    "reposted": .bool(false),
                    "bookmarked": .bool(false),
                    "errorText": .string("Something went wrong."),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("absent"),
                "output": .null,
                "reason": .string("Something went wrong."),
            ])
        ),
    ]

    private static let xPostDeleteFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "preflight_own_post_allowed",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001")],
            rawPayload: .object([
                "viewerHandle": .string("@builder_a"),
                "dom": .object([
                    "tweetFound": .bool(true),
                    "canonicalTweetId": .string("1900100200300400001"),
                    "authorHandle": .string("builder_a"),
                    "userNameHandle": .string("builder_a"),
                    "hasCaret": .bool(true),
                ]),
            ]),
            expectedOutput: .object(["ok": .bool(true)])
        ),
        CapabilityFixture(
            name: "preflight_other_author_rejected",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001")],
            rawPayload: .object([
                "viewerHandle": .string("@builder_a"),
                "dom": .object([
                    "tweetFound": .bool(true),
                    "canonicalTweetId": .string("1900100200300400001"),
                    "authorHandle": .string("someone_else"),
                    "userNameHandle": .string("someone_else"),
                    "hasCaret": .bool(true),
                ]),
            ]),
            expectedOutput: .object([
                "ok": .bool(false),
                "reason": .string("Refusing to delete post 1900100200300400001 authored by @someone_else; signed-in viewer is @builder_a."),
            ])
        ),
        CapabilityFixture(
            name: "preflight_mismatched_canonical_id_rejected",
            mode: "verify_preflight",
            params: ["tweetId": .string("1900100200300400001")],
            rawPayload: .object([
                "viewerHandle": .string("@builder_a"),
                "dom": .object([
                    "tweetFound": .bool(true),
                    "canonicalTweetId": .string("1900100200300400999"),
                    "authorHandle": .string("builder_a"),
                    "userNameHandle": .string("builder_a"),
                    "hasCaret": .bool(true),
                ]),
            ]),
            expectedOutput: .object([
                "ok": .bool(false),
                "reason": .string("Canonical status link did not match target post 1900100200300400001."),
            ])
        ),
        CapabilityFixture(
            name: "readback_deleted_applied",
            mode: "verify_readback",
            params: ["tweetId": .string("1900100200300400001")],
            rawPayload: .object([
                "domReadback": .object([
                    "tweetStillPresent": .bool(false),
                    "toastText": .string("Your post was deleted"),
                    "currentPath": .string("/home"),
                    "deletedNotice": .bool(false),
                    "errorText": .string(""),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("applied"),
                "output": .object([
                    "tweetId": .string("1900100200300400001"),
                    "deleted": .bool(true),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "readback_still_present_on_non_status_path_absent",
            mode: "verify_readback",
            params: ["tweetId": .string("1900100200300400001")],
            rawPayload: .object([
                "domReadback": .object([
                    "tweetStillPresent": .bool(true),
                    "toastText": .string(""),
                    "currentPath": .string("/home"),
                    "deletedNotice": .bool(false),
                    "errorText": .string("Something went wrong."),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("absent"),
                "output": .null,
                "reason": .string("Something went wrong."),
            ])
        ),
    ]
}
