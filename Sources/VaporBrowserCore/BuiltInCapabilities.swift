// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Starter site capability packages shipped with Vapor Browser for builder operations.
public enum BuiltInCapabilities {
    public static let all: [CapabilityPackage] = [
        xTimelineReadV1,
        xThreadReadV1,
        xBookmarksReadV1,
        xSearchReadV1,
        xProfileReadV1,
        xNotificationsReadV1,
        xPostCreateV1,
        xReplyCreateV1,
        xPostQuoteV1,
        xPostEngageV1,
        xPostDeleteV1,
        xDmInboxReadV1,
        xDmThreadReadV1,
        xDmSendV1,
        linkedInFeedReadV1,
        linkedInPostReadV1,
        linkedInProfileReadV1,
        linkedInSearchReadV1,
        linkedInNotificationsReadV1,
        linkedInPostCreateV1,
        linkedInCommentCreateV1,
        linkedInPostRepostV1,
        linkedInPostEngageV1,
        linkedInPostDeleteV1,
        linkedInDmInboxReadV1,
        linkedInDmThreadReadV1,
        linkedInDmSendV1,
        linkedInCompanyListV1,
        linkedInCompanyFollowersReadV1,
        linkedInCompanyInvitableReadV1,
        linkedInCompanyInviteFollowersV1,
        linkedInCompanyPostCreateV1,
        ahrefsKeywordsOverviewV1,
        gscPerformanceQueriesV1,
    ]

    // MARK: - 1. x.timeline.read@1

    public static let xTimelineReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.timeline.read@1"),
            summary: "Read home timeline posts from X with author metadata, expanded external links, and engagement counts.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/home",
            safety: .read,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of timeline posts to return.",
                    defaultValue: .int(30)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations to run when collecting timeline entries.",
                    defaultValue: .int(4)
                ),
                CapabilityParamSpec(
                    name: "feed",
                    type: .string,
                    required: false,
                    summary: "Timeline feed tab to read: active, for_you, following, or both.",
                    defaultValue: .string("active")
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: ["/HomeTimeline", "/HomeLatestTimeline"],
                allowedApiOrigins: ["https://api.x.com"],
                graphqlOperationName: "HomeTimeline",
                graphqlBundleGlobals: ["webpackChunk_twitter_responsive_web"],
                warmFetchEnabled: false,
                tapScrollPages: 3,
                tapScrollPagesParam: "scrollPages",
                tapWaitMs: 6000,
                tapPreSteps: [
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(cssSelector: "[role='tab'], article[data-testid='tweet']"),
                        timeoutMs: 8000
                    ),
                    CapabilityUIStep(
                        kind: .click,
                        locator: SemanticLocator(role: "tab", name: "For you"),
                        settleMs: 1200,
                        whenParam: "feed",
                        whenEquals: "for_you"
                    ),
                    CapabilityUIStep(
                        kind: .click,
                        locator: SemanticLocator(role: "tab", name: "Following"),
                        settleMs: 1200,
                        whenParam: "feed",
                        whenEquals: "following"
                    ),
                    CapabilityUIStep(
                        kind: .click,
                        locator: SemanticLocator(role: "tab", name: "For you"),
                        settleMs: 1400,
                        whenParam: "feed",
                        whenEquals: "both"
                    ),
                    CapabilityUIStep(
                        kind: .scroll,
                        paramName: "scrollPages",
                        value: "down",
                        count: 2,
                        pages: 1.4,
                        settleMs: 350,
                        whenParam: "feed",
                        whenEquals: "both"
                    ),
                    CapabilityUIStep(
                        kind: .click,
                        locator: SemanticLocator(role: "tab", name: "Following"),
                        settleMs: 1400,
                        whenParam: "feed",
                        whenEquals: "both"
                    ),
                ]
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(testId: "tweet", cssSelector: "article[data-testid='tweet']"),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "tab", name: "For you"),
                    settleMs: 1000,
                    whenParam: "feed",
                    whenEquals: "for_you"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "tab", name: "Following"),
                    settleMs: 1000,
                    whenParam: "feed",
                    whenEquals: "following"
                ),
                CapabilityUIStep(
                    kind: .scroll,
                    paramName: "scrollPages",
                    value: "down",
                    count: 3,
                    pages: 1.4,
                    settleMs: 350
                ),
            ],
            rung2DomExtractorJS: xTweetArticlesDomExtractorJS
        ),
        moduleSource: xTimelineModuleJS,
        fixtures: xTimelineFixtures
    )

    // MARK: - 2. x.thread.read@1

    public static let xThreadReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.thread.read@1"),
            summary: "Read an X thread with its root post, contiguous author replies, top discussion replies, and shared external links.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/status/{{tweetId}}",
            safety: .read,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "tweetId",
                    type: .string,
                    required: true,
                    summary: "Status identifier of the target X post."
                ),
                CapabilityParamSpec(
                    name: "maxReplies",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of non-author replies to include.",
                    defaultValue: .int(20)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations to run when loading thread replies.",
                    defaultValue: .int(2)
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: ["/TweetDetail", "/TweetResultByRestId"],
                allowedApiOrigins: ["https://api.x.com"],
                graphqlOperationName: "TweetDetail",
                graphqlBundleGlobals: ["webpackChunk_twitter_responsive_web"],
                warmFetchEnabled: false,
                tapScrollPages: 2,
                tapScrollPagesParam: "scrollPages",
                tapWaitMs: 5000
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .navigate,
                    pathTemplate: "/i/status/{{tweetId}}"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(testId: "tweet", cssSelector: "article[data-testid='tweet']"),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .scroll,
                    paramName: "scrollPages",
                    value: "down",
                    count: 2,
                    pages: 1.2,
                    settleMs: 300
                ),
            ],
            rung2DomExtractorJS: xTweetArticlesDomExtractorJS
        ),
        moduleSource: xThreadModuleJS,
        fixtures: xThreadFixtures
    )

    // MARK: - 3. x.bookmarks.read@1

    public static let xBookmarksReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.bookmarks.read@1"),
            summary: "General utility for reading saved X bookmarks on demand with author metadata, expanded external links, and engagement counts.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/bookmarks",
            safety: .read,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of bookmarked posts to return.",
                    defaultValue: .int(30)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations to run when collecting bookmarked entries.",
                    defaultValue: .int(3)
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: ["/Bookmarks"],
                allowedApiOrigins: ["https://api.x.com"],
                graphqlOperationName: "Bookmarks",
                graphqlBundleGlobals: ["webpackChunk_twitter_responsive_web"],
                warmFetchEnabled: false,
                tapScrollPages: 2,
                tapScrollPagesParam: "scrollPages",
                tapWaitMs: 5000
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "article[data-testid='tweet'], [data-testid='emptyState'], [data-testid='primaryColumn']"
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
            rung2DomExtractorJS: xTweetArticlesDomExtractorJS
        ),
        moduleSource: xBookmarksModuleJS,
        fixtures: xBookmarksFixtures
    )

    // MARK: - 4. x.post.create@1

    public static let xPostCreateV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.post.create@1"),
            summary: "Compose and publish a post on X with text and optional local media attachments after human confirmation, then verify publication via readback.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/home",
            safety: .writeConfirmed,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Post body text (may be empty only when attaching local media)."
                ),
            ],
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "[data-testid='primaryColumn'] [data-testid='tweetTextarea_0']"
                    ),
                    timeoutMs: 8000
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        cssSelector: "[data-testid='primaryColumn'] [data-testid='tweetTextarea_0']"
                    ),
                    paramName: "text",
                    settleMs: 250,
                    whenParam: "text"
                ),
                CapabilityUIStep(
                    kind: .attachFiles,
                    locator: SemanticLocator(
                        cssSelector: "[data-testid='primaryColumn'] input[type='file'][data-testid='fileInput'], [data-testid='primaryColumn'] input[type='file']"
                    ),
                    value: "[data-testid='primaryColumn'] [data-testid='attachments']",
                    settleMs: 1000,
                    timeoutMs: 25000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "[data-testid='primaryColumn'] [data-testid='tweetButtonInline'], [data-testid='tweetButton']"
                    ),
                    settleMs: 1500
                ),
            ],
            writePreflightDomJS: xComposePreflightDomJS,
            writeReadbackDomJS: xPostWriteReadbackDomJS,
            allowsAttachments: true
        ),
        moduleSource: xPostCreateModuleJS,
        fixtures: xPostCreateFixtures
    )

    // MARK: - 5. ahrefs.keywords.overview@1

    public static let ahrefsKeywordsOverviewV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("ahrefs.keywords.overview@1"),
            summary: "Read keyword search volume, difficulty, CPC, click volume, and parent topic metrics from Ahrefs Keywords Explorer.",
            allowedOrigins: ["https://app.ahrefs.com"],
            entryPathTemplate: "/keywords-explorer",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "keyword",
                    pathTemplate: "/keywords-explorer/google/{{country}}/overview?keyword={{keyword}}"
                ),
            ],
            safety: .read,
            subjectProbe: SubjectProbeSpec(
                signedOutSelector: "input[type='password'], a[href*='user/login']",
                signedOutOrigins: ["https://auth.ahrefs.com"]
            ),
            parameters: [
                CapabilityParamSpec(
                    name: "keyword",
                    type: .string,
                    required: false,
                    summary: "Seed keyword to open in Ahrefs Keywords Explorer overview."
                ),
                CapabilityParamSpec(
                    name: "country",
                    type: .string,
                    required: false,
                    summary: "Two-letter country code for search volume metrics.",
                    defaultValue: .string("us")
                ),
                CapabilityParamSpec(
                    name: "maxRows",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of keyword rows to return.",
                    defaultValue: .int(25)
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: [
                    "/v4/keGetSearchVolumeGoogle",
                    "/v4/keGetDifficulty",
                    "/v4/keGetClicksGoogle",
                    "/v4/keParentTopic",
                    "/v4/keGetGlobalVolume",
                    "/v4/keIdeasOverview",
                    "/v4/keKeywordOverview",
                    "keywords-explorer",
                    "matching-terms",
                    "overview",
                ],
                warmFetchEnabled: false,
                tapScrollPages: 0,
                tapWaitMs: 7000
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "h1, table, [role='table'], [role='grid']"),
                    timeoutMs: 8000
                ),
            ],
            rung2DomExtractorJS: ahrefsOverviewDomExtractorJS
        ),
        moduleSource: ahrefsKeywordsModuleJS,
        fixtures: ahrefsKeywordsFixtures
    )

    // MARK: - 6. gsc.performance.queries@1

    public static let gscPerformanceQueriesV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("gsc.performance.queries@1"),
            summary: "Read search query clicks, impressions, click-through rate, and average position from Google Search Console.",
            allowedOrigins: ["https://search.google.com"],
            entryPathTemplate: "/search-console/performance/search-analytics",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "site",
                    pathTemplate: "/search-console/performance/search-analytics?resource_id={{site}}"
                ),
            ],
            safety: .read,
            subjectProbe: SubjectProbeSpec(
                handleSelector: "a[aria-label*='Google Account'], button[aria-label*='Google Account']",
                handleAttribute: "aria-label",
                signedOutSelector: "input[type='email'], a[href*='ServiceLogin']",
                signedOutOrigins: ["https://accounts.google.com"]
            ),
            parameters: [
                CapabilityParamSpec(
                    name: "site",
                    type: .string,
                    required: false,
                    summary: "Verified Search Console property (for example sc-domain:example.com or https://example.com/)."
                ),
                CapabilityParamSpec(
                    name: "maxRows",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of query rows to return.",
                    defaultValue: .int(25)
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: ["search-analytics", "SearchAnalytics", "performance"],
                warmFetchEnabled: false,
                tapScrollPages: 0,
                tapWaitMs: 2500
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "table, [role='table'], [role='grid'], main"),
                    timeoutMs: 8000
                ),
            ],
            rung2DomExtractorJS: gscDomExtractorJS
        ),
        moduleSource: gscPerformanceQueriesModuleJS,
        fixtures: gscPerformanceQueriesFixtures
    )

    // MARK: - Shared Helpers & Probes

    static let xSubjectProbe = SubjectProbeSpec(
        cookieName: "twid",
        handleSelector: "a[data-testid='AppTabBar_Profile_Link']",
        handleAttribute: "href",
        signedOutSelector: "a[href='/login'], a[href='/i/flow/login'], input[autocomplete='username']",
        signedOutOrigins: ["https://accounts.google.com"]
    )

    static func makeId(_ raw: String) -> CapabilityId {
        do {
            return try CapabilityId(validating: raw)
        } catch {
            preconditionFailure("Invalid built-in capability id '\(raw)': \(error)")
        }
    }

    static func makeBuiltIn(
        manifest: CapabilityManifest,
        moduleSource: String,
        fixtures: [CapabilityFixture]
    ) -> CapabilityPackage {
        do {
            return try CapabilityPackage(
                manifest: manifest,
                moduleSource: moduleSource,
                fixtures: fixtures,
                source: .builtIn
            )
        } catch {
            preconditionFailure("Invalid built-in capability '\(manifest.id)': \(error)")
        }
    }

    // MARK: - Isolated-World DOM Extractors

    static let xTweetArticlesDomExtractorJS = #"""
    const container = document.querySelector('[data-testid="primaryColumn"], main[role="main"], article[data-testid="tweet"]');
    const nodes = Array.from(document.querySelectorAll('article[data-testid="tweet"]')).slice(0, 200);
    function metricFromControl(root, selector) {
      const el = root.querySelector(selector);
      if (!el) return "0";
      const aria = el.getAttribute("aria-label") || "";
      const ariaMatch = aria.match(/(\d[\d,.]*\s*[KkMmBb]?)/);
      if (ariaMatch) return ariaMatch[1].trim();
      return (el.textContent || "").trim() || "0";
    }
    const articles = [];
    for (const article of nodes) {
      const badgeSpans = Array.from(article.querySelectorAll("span"));
      const isPromoted = Boolean(article.closest('[data-testid="placementTracking"]')) ||
        badgeSpans.some((sp) => (sp.textContent || "").trim() === "Ad");
      const quoteCard = Array.from(article.querySelectorAll('div[role="link"]')).find(
        (box) => box.querySelector('[data-testid="User-Name"]') && box.querySelector('[data-testid="tweetText"]')
      ) || null;
      const inQuote = (el) => Boolean(quoteCard && quoteCard.contains(el));
      const anchors = Array.from(article.querySelectorAll('a[href*="/status/"]')).filter((a) => !inQuote(a));
      let chosenHref = "";
      for (const a of anchors) {
        const href = a.getAttribute("href") || "";
        if (/^\/[A-Za-z0-9_]{1,30}\/status\/\d+$/.test(href) && a.querySelector("time")) {
          chosenHref = href;
          break;
        }
      }
      if (!chosenHref) {
        for (const a of anchors) {
          const href = a.getAttribute("href") || "";
          if (/^\/[A-Za-z0-9_]{1,30}\/status\/\d+/.test(href)) {
            chosenHref = href;
            break;
          }
        }
      }
      const match = chosenHref.match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
      const authorHandle = match ? match[1] : "";
      const id = match ? match[2] : "";
      const userNameBox = Array.from(article.querySelectorAll('[data-testid="User-Name"]')).find((el) => !inQuote(el)) || null;
      let authorName = authorHandle;
      if (userNameBox) {
        const nameSpan = userNameBox.querySelector("span");
        const candidate = nameSpan ? (nameSpan.textContent || "").trim() : "";
        if (candidate && !candidate.startsWith("@")) authorName = candidate;
      }
      const timeEl = Array.from(article.querySelectorAll("time")).find((el) => !inQuote(el)) || null;
      const createdAt = timeEl ? (timeEl.getAttribute("datetime") || "") : "";
      const textEl = Array.from(article.querySelectorAll('[data-testid="tweetText"]')).find((el) => !inQuote(el)) || null;
      const text = textEl ? (textEl.innerText || textEl.textContent || "").trim() : "";
      const externalUrls = [];
      const linkScopes = Array.from(article.querySelectorAll('[data-testid="tweetText"] a[href], [data-testid="card.wrapper"] a[href]')).filter((el) => !inQuote(el));
      for (const link of linkScopes) {
        const titleUrl = link.getAttribute("title") || "";
        const hrefUrl = link.href || link.getAttribute("href") || "";
        const picked = /^https?:\/\//i.test(titleUrl) ? titleUrl : hrefUrl;
        if (/^https?:\/\//i.test(picked)) externalUrls.push(picked);
      }
      const media = [];
      const seenMedia = new Set();
      const videoNodes = Array.from(article.querySelectorAll('[data-testid="videoPlayer"] video, video')).filter((el) => !inQuote(el));
      for (const vid of videoNodes) {
        const src = (vid.currentSrc || vid.getAttribute("src") || vid.getAttribute("poster") || "").trim();
        const key = "video:" + src;
        if (seenMedia.has(key)) continue;
        seenMedia.add(key);
        media.push({
          type: vid.hasAttribute("loop") ? "animated_gif" : "video",
          url: src,
          altText: null,
          width: vid.videoWidth || null,
          height: vid.videoHeight || null
        });
      }
      const photoImgs = Array.from(article.querySelectorAll('[data-testid="tweetPhoto"] img')).filter((el) => !inQuote(el));
      for (const img of photoImgs) {
        const src = (img.currentSrc || img.src || img.getAttribute("src") || "").trim();
        if (!src || seenMedia.has("photo:" + src)) continue;
        seenMedia.add("photo:" + src);
        const alt = (img.getAttribute("alt") || "").trim();
        media.push({
          type: "photo",
          url: src,
          altText: alt && alt !== "Image" ? alt : null,
          width: img.naturalWidth || null,
          height: img.naturalHeight || null
        });
      }
      let quotedPost = null;
      if (quoteCard) {
        const qTextEl = quoteCard.querySelector('[data-testid="tweetText"]');
        const qText = qTextEl ? (qTextEl.innerText || qTextEl.textContent || "").trim() : "";
        const qUserBox = quoteCard.querySelector('[data-testid="User-Name"]');
        const qSpans = qUserBox ? Array.from(qUserBox.querySelectorAll("span")).map((s) => (s.textContent || "").trim()).filter(Boolean) : [];
        const qHandleSpan = qSpans.find((s) => /^@[A-Za-z0-9_]{1,30}$/.test(s)) || "";
        const qAuthorHandle = qHandleSpan.replace(/^@/, "");
        const qAuthorName = qSpans.find((s) => !s.startsWith("@") && s !== "·") || qAuthorHandle;
        const qAnchor = quoteCard.querySelector('a[href*="/status/"]');
        const qHref = qAnchor ? (qAnchor.getAttribute("href") || "") : "";
        const qMatch = qHref.match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
        const qId = qMatch ? qMatch[2] : "";
        const resolvedQHandle = qAuthorHandle || (qMatch ? qMatch[1] : "");
        if (resolvedQHandle || qText) {
          quotedPost = {
            id: qId || null,
            authorHandle: resolvedQHandle || null,
            authorName: qAuthorName || resolvedQHandle || null,
            text: qText,
            permalink: resolvedQHandle && qId ? ("https://x.com/" + resolvedQHandle + "/status/" + qId) : null
          };
        }
      }
      let articlePreview = null;
      const artNode = article.querySelector('[data-testid="twitterArticleReadView"], [data-testid="article-read-view"], a[href*="/i/articles/"]');
      if (artNode) {
        const artTitle = (artNode.innerText || artNode.textContent || "").trim().split("\n")[0] || "";
        if (artTitle) {
          articlePreview = { id: null, title: artTitle, previewText: null };
        }
      }
      const permalink = authorHandle && id ? ("https://x.com/" + authorHandle + "/status/" + id) : "";
      articles.push({
        id,
        authorHandle,
        authorName,
        createdAt,
        text,
        permalink,
        externalUrls,
        media,
        quotedPost,
        article: articlePreview,
        isPromoted,
        replyCount: metricFromControl(article, '[data-testid="reply"]'),
        repostCount: metricFromControl(article, '[data-testid="retweet"], [data-testid="unretweet"]'),
        likeCount: metricFromControl(article, '[data-testid="like"], [data-testid="unlike"]'),
        bookmarkCount: metricFromControl(article, '[data-testid="bookmark"], [data-testid="removeBookmark"]'),
        viewCount: metricFromControl(article, 'a[href$="/analytics"]')
      });
    }
    return {
      containerFound: Boolean(container),
      articles
    };
    """#

    static let xComposePreflightDomJS = #"""
    const deadline = Date.now() + 4000;
    while (Date.now() < deadline) {
      if (document.querySelector('[data-testid="primaryColumn"] [data-testid="tweetTextarea_0"], [data-testid="tweetTextarea_0"]')) break;
      await new Promise((r) => setTimeout(r, 100));
    }
    const composer = document.querySelector('[data-testid="primaryColumn"] [data-testid="tweetTextarea_0"], [data-testid="tweetTextarea_0"]');
    const fileInput = document.querySelector('[data-testid="primaryColumn"] input[type="file"][data-testid="fileInput"], input[type="file"][data-testid="fileInput"], input[type="file"]');
    return {
      composerPresent: Boolean(composer),
      fileInputPresent: Boolean(fileInput)
    };
    """#

    static let xPostWriteReadbackDomJS = #"""
    await new Promise((resolve) => setTimeout(resolve, 250));
    const inputParams = (typeof params === "object" && params !== null) ? params : {};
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
      if (/failed|error|duplicate|whoops|try again|exceeds|limit/i.test(msg)) {
        composerError = msg;
      }
    }
    let matchingArticleId = "";
    let matchingPermalink = "";
    let matchingSnippet = "";
    if (snippet.length > 0) {
      const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"]')).slice(0, 30);
      for (const article of articles) {
        const textEl = article.querySelector('[data-testid="tweetText"]');
        const body = textEl ? (textEl.innerText || textEl.textContent || "").trim() : "";
        if (body && body.includes(snippet)) {
          matchingSnippet = body;
          const anchor = article.querySelector('a[href*="/status/"]');
          const href = anchor ? (anchor.getAttribute("href") || "") : "";
          const m = href.match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
          if (m) {
            matchingArticleId = m[2];
            matchingPermalink = "https://x.com/" + m[1] + "/status/" + m[2];
          }
          break;
        }
      }
    }
    const primaryComposer = document.querySelector('[data-testid="primaryColumn"] [data-testid="tweetTextarea_0"], [data-testid="tweetTextarea_0"]');
    const composerStillFilled = Boolean(
      primaryComposer && snippet.length > 0 && ((primaryComposer.innerText || primaryComposer.textContent || "").includes(snippet))
    );
    const hasPendingAttachments = Boolean(document.querySelector('[data-testid="primaryColumn"] [data-testid="attachments"]'));
    return {
      toastText,
      toastStatusUrl,
      matchingArticleId,
      matchingPermalink,
      matchingSnippet,
      composerOpen: Boolean(composerStillFilled || hasPendingAttachments),
      composerError
    };
    """#

    private static let ahrefsOverviewDomExtractorJS = #"""
    const grid = document.querySelector('table, [role="table"], [role="grid"]');
    let headers = [];
    let rows = [];
    if (grid) {
      let headerCells = Array.from(grid.querySelectorAll('thead th, [role="columnheader"]'));
      if (headerCells.length === 0) {
        const firstRow = grid.querySelector("tr");
        if (firstRow) headerCells = Array.from(firstRow.querySelectorAll("th, td"));
      }
      headers = headerCells.slice(0, 32).map((cell) => (cell.innerText || cell.textContent || "").trim());
      const rowNodes = Array.from(grid.querySelectorAll('tbody tr, [role="row"]')).slice(0, 300);
      for (const row of rowNodes) {
        if (row.querySelector('th, [role="columnheader"]')) continue;
        const cells = Array.from(row.querySelectorAll('td, [role="gridcell"], [role="cell"]'))
          .slice(0, 32)
          .map((c) => (c.innerText || c.textContent || "").trim());
        if (cells.length > 0 && cells.some((c) => c.length > 0)) {
          rows.push(cells);
        }
      }
    }

    const lines = (document.body ? (document.body.innerText || "") : "")
      .split("\n")
      .map((s) => s.trim())
      .filter(Boolean)
      .slice(0, 200);
    let overviewKeyword = "";
    const h1 = document.querySelector("h1");
    const h1Text = h1 ? (h1.innerText || h1.textContent || "").trim() : "";
    const ovMatch = h1Text.match(/^Overview:\s*(.+)$/i);
    if (ovMatch) {
      overviewKeyword = ovMatch[1].trim();
    } else {
      const urlParams = new URLSearchParams(window.location.search || "");
      overviewKeyword = (urlParams.get("keyword") || "").trim();
    }
    const lineAfter = (label) => {
      const idx = lines.findIndex((l) => l.toLowerCase() === label.toLowerCase());
      return idx >= 0 && idx + 1 < lines.length ? lines[idx + 1] : null;
    };
    let cpcText = null;
    let clicksText = null;
    let parentTopicText = null;
    for (let i = 0; i < lines.length; i += 1) {
      const line = lines[i];
      if (!cpcText) {
        const m = line.match(/^CPC\s+(\$?[\d.,]+)/i);
        if (m) cpcText = m[1];
      }
      if (!clicksText) {
        const m = line.match(/^Clicks\s*([\d.,]+\s*[KkMmBb]?)/i);
        if (m) clicksText = m[1];
      }
      if (!parentTopicText && /Parent Topic$/i.test(line) && i + 1 < lines.length) {
        parentTopicText = lines[i + 1];
      }
    }
    const overview = overviewKeyword
      ? {
          keyword: overviewKeyword,
          difficulty: lineAfter("Keyword Difficulty"),
          volume: lineAfter("Search volume"),
          cpc: cpcText,
          clicks: clicksText,
          parentTopic: parentTopicText
        }
      : null;

    return {
      containerFound: Boolean(grid || overview),
      headers,
      rows,
      overview
    };
    """#

    private static let gscDomExtractorJS = #"""
    if (window.location && typeof window.location.pathname === "string" && window.location.pathname.includes("/not-verified")) {
      return {
        containerFound: false,
        unverifiedProperty: true,
        headers: [],
        rows: []
      };
    }
    const grid = document.querySelector('table, [role="table"], [role="grid"]');
    if (!grid) {
      return { containerFound: false, headers: [], rows: [] };
    }
    let headerCells = Array.from(grid.querySelectorAll('thead th, [role="columnheader"]'));
    if (headerCells.length === 0) {
      const firstRow = grid.querySelector("tr");
      if (firstRow) headerCells = Array.from(firstRow.querySelectorAll("th, td"));
    }
    const headers = headerCells.slice(0, 32).map((cell) => (cell.innerText || cell.textContent || "").trim());
    const rowNodes = Array.from(grid.querySelectorAll('tbody tr, [role="row"]')).slice(0, 300);
    const rows = [];
    for (const row of rowNodes) {
      if (row.querySelector('th, [role="columnheader"]')) continue;
      const cells = Array.from(row.querySelectorAll('td, [role="gridcell"], [role="cell"]'))
        .slice(0, 32)
        .map((c) => (c.innerText || c.textContent || "").trim());
      if (cells.length > 0 && cells.some((c) => c.length > 0)) {
        rows.push(cells);
      }
    }
    return {
      containerFound: true,
      headers,
      rows
    };
    """#

    // MARK: - QuickJS Shared X Projection Helpers

    static let xSharedHelpersJS = #"""
    function clampInt(value, fallback, minVal, maxVal) {
      if (typeof value === "number" && Number.isFinite(value)) {
        const n = Math.trunc(value);
        return Math.max(minVal, Math.min(maxVal, n));
      }
      if (typeof value === "string" && value.trim().length > 0) {
        const parsed = Number(value.trim());
        if (Number.isFinite(parsed)) {
          return Math.max(minVal, Math.min(maxVal, Math.trunc(parsed)));
        }
      }
      return fallback;
    }

    function unwrapNetworkBodies(payload) {
      if (payload === null || typeof payload !== "object") return [];
      function decodeEntry(entry) {
        if (entry === null || typeof entry !== "object") return null;
        if (typeof entry.responseBody === "string") {
          try {
            const parsed = JSON.parse(entry.responseBody);
            return parsed && typeof parsed === "object" ? parsed : null;
          } catch (_) {
            return null;
          }
        }
        if ("body" in entry && ("url" in entry || "status" in entry || "sequence" in entry)) {
          if (entry.body && typeof entry.body === "object") return entry.body;
          if (typeof entry.body === "string") {
            try {
              const parsed = JSON.parse(entry.body);
              return parsed && typeof parsed === "object" ? parsed : null;
            } catch (_) {
              return null;
            }
          }
          return null;
        }
        return entry;
      }
      if (Array.isArray(payload)) {
        const out = [];
        for (const item of payload) {
          const decoded = decodeEntry(item);
          if (decoded) out.push(decoded);
        }
        return out;
      }
      if (Array.isArray(payload.exchanges)) return unwrapNetworkBodies(payload.exchanges);
      const single = decodeEntry(payload);
      return single ? [single] : [];
    }

    function parseCompactInt(raw) {
      if (typeof raw === "number") {
        if (!Number.isFinite(raw) || raw <= 0) return 0;
        return Math.min(Number.MAX_SAFE_INTEGER, Math.round(raw));
      }
      if (typeof raw !== "string") return 0;
      const cleaned = raw.trim().replace(/,/g, "");
      if (!cleaned) return 0;
      const m = cleaned.match(/^(\d+(?:\.\d+)?)\s*([KkMmBb])?$/);
      if (!m) return 0;
      let val = Number(m[1]);
      if (!Number.isFinite(val) || val < 0) return 0;
      const suffix = (m[2] || "").toUpperCase();
      if (suffix === "K") val *= 1000;
      else if (suffix === "M") val *= 1000000;
      else if (suffix === "B") val *= 1000000000;
      return Math.min(Number.MAX_SAFE_INTEGER, Math.round(val));
    }

    function normalizeHandle(raw) {
      if (typeof raw !== "string") return "";
      let s = raw.trim();
      if (s.startsWith("https://x.com/") || s.startsWith("https://twitter.com/")) {
        s = s.replace(/^https:\/\/(?:x|twitter)\.com\//, "");
      }
      while (s.startsWith("@") || s.startsWith("/")) {
        s = s.slice(1);
      }
      const slash = s.indexOf("/");
      if (slash !== -1) s = s.slice(0, slash);
      return /^[A-Za-z0-9_]{1,30}$/.test(s) ? s : "";
    }

    function isExternalHttpUrl(raw) {
      if (typeof raw !== "string") return false;
      const trimmed = raw.trim();
      const m = trimmed.match(/^https?:\/\/([^\/?#]+)(?:[\/?#]|$)/i);
      if (!m) return false;
      let host = m[1].toLowerCase();
      const colon = host.indexOf(":");
      if (colon !== -1) host = host.slice(0, colon);
      if (host.startsWith("www.")) host = host.slice(4);
      if (host.startsWith("mobile.")) host = host.slice(7);
      if (
        host === "t.co" ||
        host === "x.com" ||
        host.endsWith(".x.com") ||
        host === "twitter.com" ||
        host.endsWith(".twitter.com")
      ) {
        return false;
      }
      return host.length > 0;
    }

    function dedupeExternalUrls(candidates) {
      const seen = new Set();
      const result = [];
      for (const item of candidates) {
        if (typeof item !== "string") continue;
        const trimmed = item.trim();
        if (!isExternalHttpUrl(trimmed) || seen.has(trimmed)) continue;
        seen.add(trimmed);
        result.push(trimmed);
      }
      return result;
    }

    function classifyMediaKind(media, text) {
      const list = Array.isArray(media) ? media : [];
      const hasVideo = list.some((m) => m && (m.type === "video" || m.type === "animated_gif"));
      if (hasVideo) {
        return /\b(demo|walkthrough|screencast)\b/i.test(String(text || "")) ? "demo" : "video";
      }
      const hasImage = list.some((m) => m && m.type === "photo");
      if (hasImage) return "image";
      return "text";
    }

    function normalizeMediaItems(rawList) {
      if (!Array.isArray(rawList)) return [];
      const out = [];
      for (const item of rawList) {
        if (!item || typeof item !== "object") continue;
        const rawType = String(item.type || "").trim().toLowerCase();
        const type = rawType === "video" || rawType === "animated_gif" || rawType === "photo" ? rawType : "photo";
        let url = "";
        if ((type === "video" || type === "animated_gif") && item.video_info && Array.isArray(item.video_info.variants)) {
          let bestBitrate = -1;
          for (const v of item.video_info.variants) {
            if (!v || typeof v !== "object" || typeof v.url !== "string") continue;
            if (v.content_type && String(v.content_type).toLowerCase().includes("mp4")) {
              const br = typeof v.bitrate === "number" ? v.bitrate : 0;
              if (br >= bestBitrate) {
                bestBitrate = br;
                url = v.url.trim();
              }
            }
          }
        }
        if (!url) {
          url = String(item.url || item.media_url_https || item.media_url || "").trim();
        }
        if (!url) continue;
        const rawAlt = item.altText != null ? item.altText : item.ext_alt_text;
        const altText = typeof rawAlt === "string" && rawAlt.trim().length > 0 ? rawAlt.trim() : null;
        const orig = item.original_info && typeof item.original_info === "object" ? item.original_info : null;
        const large = item.sizes && item.sizes.large && typeof item.sizes.large === "object" ? item.sizes.large : null;
        const rawW = item.width != null ? item.width : (orig && orig.width != null ? orig.width : (large ? large.w : null));
        const rawH = item.height != null ? item.height : (orig && orig.height != null ? orig.height : (large ? large.h : null));
        const width = typeof rawW === "number" && Number.isFinite(rawW) && rawW > 0 ? Math.round(rawW) : null;
        const height = typeof rawH === "number" && Number.isFinite(rawH) && rawH > 0 ? Math.round(rawH) : null;
        out.push({ type, url, altText, width, height });
      }
      return out;
    }

    function extractGraphQLArticle(node) {
      if (!node || typeof node !== "object" || !node.article || typeof node.article !== "object") return null;
      const art = (node.article.article_results && node.article.article_results.result && typeof node.article.article_results.result === "object")
        ? node.article.article_results.result
        : node.article;
      const title = typeof art.title === "string" ? art.title.trim() : "";
      if (!title) return null;
      const id = String(art.rest_id || art.id || "").trim() || null;
      const preview = String(art.preview_text || art.previewText || "").trim() || null;
      return { id, title, previewText: preview };
    }

    function normalizeGraphQLUserNode(rawUser) {
      let node = rawUser;
      if (node && node.result && typeof node.result === "object") node = node.result;
      if (!node || typeof node !== "object") return null;
      if (node.__typename === "UserUnavailable") return null;
      const core = node.core && typeof node.core === "object" ? node.core : {};
      const legacy = node.legacy && typeof node.legacy === "object" ? node.legacy : {};
      const handle = normalizeHandle(core.screen_name || legacy.screen_name || "");
      if (!handle) return null;
      const id = String(node.rest_id || legacy.id_str || "").trim() || null;
      const name = String(core.name || legacy.name || handle).trim() || handle;
      const createdAt = String(core.created_at || legacy.created_at || "");
      const profileBio = node.profile_bio && typeof node.profile_bio === "object" ? node.profile_bio : {};
      const bio = String(
        typeof profileBio.description === "string"
          ? profileBio.description
          : (typeof legacy.description === "string" ? legacy.description : "")
      ).trim();
      const locObj = node.location && typeof node.location === "object" ? node.location : null;
      const location = String(
        (locObj && typeof locObj.location === "string" ? locObj.location : "") ||
        (typeof node.location === "string" ? node.location : "") ||
        (typeof legacy.location === "string" ? legacy.location : "")
      ).trim() || null;

      let website = null;
      const bioUrlEntities = profileBio.entities && profileBio.entities.url && Array.isArray(profileBio.entities.url.urls)
        ? profileBio.entities.url.urls : [];
      const legacyUrlEntities = legacy.entities && legacy.entities.url && Array.isArray(legacy.entities.url.urls)
        ? legacy.entities.url.urls : [];
      for (const u of bioUrlEntities.concat(legacyUrlEntities)) {
        if (u && typeof u === "object") {
          const cand = String(u.expanded_url || u.url || "").trim();
          if (/^https?:\/\//i.test(cand)) {
            website = cand;
            break;
          }
        }
      }
      if (!website && node.website && typeof node.website === "object" && typeof node.website.url === "string") {
        const w = node.website.url.trim();
        if (/^https?:\/\//i.test(w)) website = w;
      }

      const relCounts = node.relationship_counts && typeof node.relationship_counts === "object" ? node.relationship_counts : {};
      const tweetCounts = node.tweet_counts && typeof node.tweet_counts === "object" ? node.tweet_counts : {};
      const followersCount = parseCompactInt(
        relCounts.followers != null ? relCounts.followers : legacy.followers_count
      );
      const followingCount = parseCompactInt(
        relCounts.following != null ? relCounts.following : legacy.friends_count
      );
      const postCount = parseCompactInt(
        tweetCounts.tweets != null ? tweetCounts.tweets : legacy.statuses_count
      );
      const mediaPostCount = parseCompactInt(
        tweetCounts.media_tweets != null ? tweetCounts.media_tweets : legacy.media_count
      );
      const verified = Boolean(
        (node.verification && node.verification.verified) || legacy.verified
      );
      const blueVerified = Boolean(node.is_blue_verified);
      const pinnedIds = (node.pinned_items && Array.isArray(node.pinned_items.tweet_ids_str))
        ? node.pinned_items.tweet_ids_str
        : (Array.isArray(legacy.pinned_tweet_ids_str) ? legacy.pinned_tweet_ids_str : []);
      const pinnedTweetId = pinnedIds.length > 0 && /^\d+$/.test(String(pinnedIds[0]))
        ? String(pinnedIds[0])
        : null;
      const avatarUrl = String(
        (node.avatar && node.avatar.image_url) || legacy.profile_image_url_https || ""
      ).trim() || null;
      const bannerUrl = String(
        (node.banner && node.banner.image_url) || legacy.profile_banner_url || ""
      ).trim() || null;

      return {
        id,
        handle,
        name,
        bio,
        location,
        website,
        createdAt,
        followersCount,
        followingCount,
        postCount,
        mediaPostCount,
        verified,
        blueVerified,
        pinnedTweetId,
        avatarUrl,
        bannerUrl,
        permalink: "https://x.com/" + handle
      };
    }

    function unwrapGraphQLTweetNode(rawResult, quoteDepth) {
      const qDepth = typeof quoteDepth === "number" ? quoteDepth : 0;
      let node = rawResult;
      for (let depth = 0; depth < 4; depth += 1) {
        if (!node || typeof node !== "object") return null;
        if (node.__typename === "TweetTombstone" || node.__typename === "TweetUnavailable") return null;
        if (node.__typename === "TweetWithVisibilityResults" && node.tweet && typeof node.tweet === "object") {
          node = node.tweet;
          continue;
        }
        if (!node.rest_id && !node.legacy && node.tweet && typeof node.tweet === "object") {
          node = node.tweet;
          continue;
        }
        break;
      }
      if (!node || typeof node !== "object") return null;
      const legacy = node.legacy && typeof node.legacy === "object" ? node.legacy : {};
      const id = String(node.rest_id || legacy.id_str || "").trim();
      if (!/^\d+$/.test(id)) return null;

      let userNode = node.core && node.core.user_results && node.core.user_results.result;
      if (userNode && userNode.result && typeof userNode.result === "object") {
        userNode = userNode.result;
      }
      const userLegacy = userNode && userNode.legacy && typeof userNode.legacy === "object" ? userNode.legacy : {};
      const userCore = userNode && userNode.core && typeof userNode.core === "object" ? userNode.core : {};
      const authorHandle = normalizeHandle(userLegacy.screen_name || userCore.screen_name || "");
      if (!authorHandle) return null;
      const authorName = String(userLegacy.name || userCore.name || authorHandle).trim() || authorHandle;

      const noteResult = node.note_tweet && node.note_tweet.note_tweet_results && node.note_tweet.note_tweet_results.result;
      const noteText = noteResult && typeof noteResult.text === "string" ? noteResult.text : "";
      const text = noteText.length > 0
        ? noteText
        : (typeof legacy.full_text === "string" ? legacy.full_text : (typeof legacy.text === "string" ? legacy.text : ""));
      const createdAt = String(legacy.created_at || "");

      const rawUrlCandidates = [];
      const noteUrls = noteResult && noteResult.entity_set && Array.isArray(noteResult.entity_set.urls)
        ? noteResult.entity_set.urls
        : [];
      for (const u of noteUrls) {
        if (u && typeof u === "object") rawUrlCandidates.push(u.expanded_url || u.url || "");
      }
      const legacyUrls = legacy.entities && Array.isArray(legacy.entities.urls) ? legacy.entities.urls : [];
      for (const u of legacyUrls) {
        if (u && typeof u === "object") rawUrlCandidates.push(u.expanded_url || u.url || "");
      }
      const externalUrls = dedupeExternalUrls(rawUrlCandidates);

      const rawMedia = (legacy.extended_entities && Array.isArray(legacy.extended_entities.media))
        ? legacy.extended_entities.media
        : (legacy.entities && Array.isArray(legacy.entities.media) ? legacy.entities.media : []);
      const media = normalizeMediaItems(rawMedia);
      const mediaKind = classifyMediaKind(media, text);

      let quotedPost = null;
      if (qDepth === 0 && node.quoted_status_result && node.quoted_status_result.result) {
        const qUnwrapped = unwrapGraphQLTweetNode(node.quoted_status_result.result, 1);
        if (qUnwrapped && qUnwrapped.post) {
          quotedPost = {
            id: qUnwrapped.post.id,
            authorHandle: qUnwrapped.post.authorHandle,
            authorName: qUnwrapped.post.authorName,
            text: qUnwrapped.post.text,
            permalink: qUnwrapped.post.permalink
          };
        }
      }

      const article = extractGraphQLArticle(node);
      const conversationId = String(legacy.conversation_id_str || "").trim() || null;
      const inReplyToIdStr = String(legacy.in_reply_to_status_id_str || "").trim();
      const inReplyToHandleStr = normalizeHandle(legacy.in_reply_to_screen_name || "");

      const metrics = {
        replies: parseCompactInt(legacy.reply_count),
        reposts: parseCompactInt(legacy.retweet_count),
        likes: parseCompactInt(legacy.favorite_count),
        bookmarks: parseCompactInt(legacy.bookmark_count),
        views: parseCompactInt(node.views && node.views.count)
      };

      return {
        post: {
          id,
          authorHandle,
          authorName,
          createdAt,
          text,
          permalink: "https://x.com/" + authorHandle + "/status/" + id,
          externalUrls,
          mediaKind,
          media,
          quotedPost,
          article,
          conversationId,
          inReplyToId: inReplyToIdStr || null,
          inReplyToHandle: inReplyToHandleStr || null,
          metrics
        },
        inReplyToId: inReplyToIdStr,
        inReplyToHandle: inReplyToHandleStr
      };
    }

    function walkInstructionEntries(instructions, state) {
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
          if (content.entryType === "TimelineTimelineCursor" || content.__typename === "TimelineTimelineCursor") {
            continue;
          }
          if (content.itemContent && typeof content.itemContent === "object") {
            inspectItemContent(content.itemContent, Boolean(entry.promotedMetadata || content.promotedMetadata), state);
          }
          if (Array.isArray(content.items)) {
            for (const modItem of content.items) {
              const itemWrapper = modItem && modItem.item;
              const ic = itemWrapper && itemWrapper.itemContent;
              if (ic && typeof ic === "object") {
                inspectItemContent(ic, Boolean(modItem.promotedMetadata || itemWrapper.promotedMetadata), state);
              }
            }
          }
        }
      }
    }

    function inspectItemContent(itemContent, parentPromoted, state) {
      const isTweetItem = Boolean(
        itemContent.tweet_results ||
        itemContent.itemType === "TimelineTweet" ||
        itemContent.__typename === "TimelineTweet"
      );
      if (!isTweetItem) return;
      state.inspectedCount += 1;
      if (parentPromoted || itemContent.promotedMetadata) return;
      const rawResult = itemContent.tweet_results && itemContent.tweet_results.result;
      const unwrapped = unwrapGraphQLTweetNode(rawResult);
      if (!unwrapped) return;
      if (state.seenIds.has(unwrapped.post.id)) return;
      state.seenIds.add(unwrapped.post.id);
      state.records.push(unwrapped);
    }

    function normalizeDomTweetSlice(payload) {
      if (!payload || typeof payload !== "object" || payload.containerFound === false || !Array.isArray(payload.articles)) {
        return { ok: false, reason: "Missing X post container in DOM payload." };
      }
      const seenIds = new Set();
      const records = [];
      for (const raw of payload.articles) {
        if (!raw || typeof raw !== "object") continue;
        if (raw.isPromoted === true) continue;
        let id = String(raw.id || "").trim();
        let authorHandle = normalizeHandle(raw.authorHandle || "");
        if ((!id || !authorHandle) && typeof raw.permalink === "string") {
          const m = raw.permalink.match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
          if (m) {
            if (!authorHandle) authorHandle = normalizeHandle(m[1]);
            if (!id) id = m[2];
          }
        }
        if (!/^\d+$/.test(id) || !authorHandle || seenIds.has(id)) continue;
        seenIds.add(id);
        const authorName = String(raw.authorName || authorHandle).trim() || authorHandle;
        const createdAt = String(raw.createdAt || "");
        const text = String(raw.text || "");
        const externalUrls = dedupeExternalUrls(Array.isArray(raw.externalUrls) ? raw.externalUrls : []);
        const media = normalizeMediaItems(raw.media);
        const mediaKind = classifyMediaKind(media, text);
        let quotedPost = null;
        if (raw.quotedPost && typeof raw.quotedPost === "object") {
          const qHandle = normalizeHandle(raw.quotedPost.authorHandle || "");
          const qId = String(raw.quotedPost.id || "").trim();
          const qText = String(raw.quotedPost.text || "");
          if (qHandle || qText) {
            quotedPost = {
              id: /^\d+$/.test(qId) ? qId : null,
              authorHandle: qHandle || null,
              authorName: String(raw.quotedPost.authorName || qHandle || "").trim() || null,
              text: qText,
              permalink: qHandle && /^\d+$/.test(qId) ? ("https://x.com/" + qHandle + "/status/" + qId) : null
            };
          }
        }
        let article = null;
        if (raw.article && typeof raw.article === "object" && typeof raw.article.title === "string" && raw.article.title.trim()) {
          article = {
            id: typeof raw.article.id === "string" && raw.article.id.trim() ? raw.article.id.trim() : null,
            title: raw.article.title.trim(),
            previewText: typeof raw.article.previewText === "string" && raw.article.previewText.trim() ? raw.article.previewText.trim() : null
          };
        }
        const conversationId = typeof raw.conversationId === "string" && /^\d+$/.test(raw.conversationId.trim()) ? raw.conversationId.trim() : null;
        const inReplyToIdStr = typeof raw.inReplyToId === "string" && /^\d+$/.test(raw.inReplyToId.trim()) ? raw.inReplyToId.trim() : "";
        const inReplyToHandleStr = normalizeHandle(raw.inReplyToHandle || "");
        const rawMetrics = raw.metrics && typeof raw.metrics === "object" ? raw.metrics : {};
        const metrics = {
          replies: parseCompactInt(raw.replyCount !== undefined ? raw.replyCount : rawMetrics.replies),
          reposts: parseCompactInt(raw.repostCount !== undefined ? raw.repostCount : rawMetrics.reposts),
          likes: parseCompactInt(raw.likeCount !== undefined ? raw.likeCount : rawMetrics.likes),
          bookmarks: parseCompactInt(raw.bookmarkCount !== undefined ? raw.bookmarkCount : rawMetrics.bookmarks),
          views: parseCompactInt(raw.viewCount !== undefined ? raw.viewCount : rawMetrics.views)
        };
        records.push({
          post: {
            id,
            authorHandle,
            authorName,
            createdAt,
            text,
            permalink: "https://x.com/" + authorHandle + "/status/" + id,
            externalUrls,
            mediaKind,
            media,
            quotedPost,
            article,
            conversationId,
            inReplyToId: inReplyToIdStr || null,
            inReplyToHandle: inReplyToHandleStr || null,
            metrics
          },
          inReplyToId: inReplyToIdStr,
          inReplyToHandle: inReplyToHandleStr
        });
      }
      return {
        ok: true,
        inspectedCount: payload.articles.length,
        records
      };
    }
    """#

    // MARK: - Module Sources (`project.js`)

    private static let xTimelineModuleJS: String = xSharedHelpersJS + #"""

    function findTimelineInstructions(body) {
      const homeUrt = body && body.data && body.data.home && body.data.home.home_timeline_urt;
      if (homeUrt && Array.isArray(homeUrt.instructions)) return homeUrt.instructions;
      const timelineResp = body && body.data && body.data.timeline_response && body.data.timeline_response.timeline;
      if (timelineResp && Array.isArray(timelineResp.instructions)) return timelineResp.instructions;
      return null;
    }

    function unwrapNetworkExchangesWithURL(payload) {
      const entries = [];
      const pushEntry = (url, body) => {
        if (!body || typeof body !== "object") return;
        entries.push({ url: typeof url === "string" ? url : "", body });
      };
      if (Array.isArray(payload)) {
        for (const item of payload) {
          if (item && typeof item === "object" && item.body && typeof item.body === "object") {
            pushEntry(item.url, item.body);
          } else if (item && typeof item === "object") {
            pushEntry("", item);
          }
        }
      } else if (payload && typeof payload === "object") {
        if (payload.body && typeof payload.body === "object") {
          pushEntry(payload.url, payload.body);
        } else {
          pushEntry("", payload);
        }
      }
      return entries;
    }

    function classifyTimelineFeed(url) {
      if (typeof url !== "string" || !url) return "untagged";
      if (url.indexOf("HomeLatestTimeline") !== -1) return "following";
      if (url.indexOf("HomeTimeline") !== -1) return "for_you";
      return "untagged";
    }

    function interleaveRecords(primary, secondary) {
      const out = [];
      const seen = new Set();
      const maxLen = Math.max(primary.length, secondary.length);
      for (let i = 0; i < maxLen; i += 1) {
        if (i < primary.length && !seen.has(primary[i].post.id)) {
          seen.add(primary[i].post.id);
          out.push(primary[i]);
        }
        if (i < secondary.length && !seen.has(secondary[i].post.id)) {
          seen.add(secondary[i].post.id);
          out.push(secondary[i]);
        }
      }
      return out;
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const maxItems = clampInt(params.maxItems, 30, 1, 200);
      const requestedFeed = String(params.feed || "active").trim().toLowerCase();

      if (envelope.mode === "project_network") {
        const exchanges = unwrapNetworkExchangesWithURL(envelope.payload);
        const containerExchanges = [];
        for (const ex of exchanges) {
          const instructions = findTimelineInstructions(ex.body);
          if (instructions) {
            containerExchanges.push({
              feed: classifyTimelineFeed(ex.url),
              instructions
            });
          }
        }
        if (containerExchanges.length === 0) {
          return { ok: false, reason: "Missing X home timeline instructions container in network payload." };
        }

        const hasTaggedFeeds = containerExchanges.some((e) => e.feed === "for_you" || e.feed === "following");
        if (requestedFeed === "following" || requestedFeed === "for_you") {
          const matching = hasTaggedFeeds
            ? containerExchanges.filter((e) => e.feed === requestedFeed)
            : containerExchanges;
          if (matching.length === 0) {
            return { ok: false, reason: "Missing X timeline exchange for requested feed '" + requestedFeed + "'." };
          }
          const state = { inspectedCount: 0, seenIds: new Set(), records: [] };
          for (const ex of matching) {
            walkInstructionEntries(ex.instructions, state);
          }
          return {
            ok: true,
            inspectedCount: state.inspectedCount,
            output: {
              items: state.records.slice(0, maxItems).map((r) => r.post)
            }
          };
        }

        if (requestedFeed === "both" && hasTaggedFeeds) {
          const forYouState = { inspectedCount: 0, seenIds: new Set(), records: [] };
          const followingState = { inspectedCount: 0, seenIds: new Set(), records: [] };
          const otherState = { inspectedCount: 0, seenIds: new Set(), records: [] };
          for (const ex of containerExchanges) {
            if (ex.feed === "following") {
              walkInstructionEntries(ex.instructions, followingState);
            } else if (ex.feed === "for_you") {
              walkInstructionEntries(ex.instructions, forYouState);
            } else {
              walkInstructionEntries(ex.instructions, otherState);
            }
          }
          const balanced = interleaveRecords(forYouState.records, followingState.records);
          const merged = interleaveRecords(balanced, otherState.records);
          const totalInspected = forYouState.inspectedCount + followingState.inspectedCount + otherState.inspectedCount;
          return {
            ok: true,
            inspectedCount: totalInspected,
            output: {
              items: merged.slice(0, maxItems).map((r) => r.post)
            }
          };
        }

        const state = { inspectedCount: 0, seenIds: new Set(), records: [] };
        for (const ex of containerExchanges) {
          walkInstructionEntries(ex.instructions, state);
        }
        return {
          ok: true,
          inspectedCount: state.inspectedCount,
          output: {
            items: state.records.slice(0, maxItems).map((r) => r.post)
          }
        };
      }

      if (envelope.mode === "project_dom") {
        const dom = normalizeDomTweetSlice(envelope.payload);
        if (!dom.ok) return dom;
        return {
          ok: true,
          inspectedCount: dom.inspectedCount,
          output: {
            items: dom.records.slice(0, maxItems).map((r) => r.post)
          }
        };
      }

      if (envelope.mode === "build_fetch") {
        return { ok: false, reason: "Warm fetch is disabled for x.timeline.read@1." };
      }

      return { ok: false, reason: "Unsupported transform mode." };
    }
    """#

    private static let xThreadModuleJS: String = xSharedHelpersJS + #"""

    function extractThreadRecordsFromNetwork(payload) {
      const bodies = unwrapNetworkBodies(payload);
      let foundContainer = false;
      const state = { inspectedCount: 0, seenIds: new Set(), records: [] };
      for (const body of bodies) {
        const threaded = body && body.data && body.data.threaded_conversation_with_injections_v2;
        if (threaded && Array.isArray(threaded.instructions)) {
          foundContainer = true;
          walkInstructionEntries(threaded.instructions, state);
          continue;
        }
        const singleResult = body && body.data && body.data.tweetResult && body.data.tweetResult.result;
        if (singleResult && typeof singleResult === "object") {
          foundContainer = true;
          state.inspectedCount += 1;
          const unwrapped = unwrapGraphQLTweetNode(singleResult);
          if (unwrapped && !state.seenIds.has(unwrapped.post.id)) {
            state.seenIds.add(unwrapped.post.id);
            state.records.push(unwrapped);
          }
        }
      }
      if (!foundContainer) {
        return { ok: false, reason: "Missing X TweetDetail instructions container in network payload." };
      }
      return {
        ok: true,
        inspectedCount: state.inspectedCount,
        records: state.records
      };
    }

    function assembleThreadOutput(records, inspectedCount, params) {
      if (records.length === 0) {
        return { ok: false, reason: "Thread container held zero readable posts." };
      }
      const wantedId = typeof params.tweetId === "string" ? params.tweetId.trim() : "";
      const maxReplies = clampInt(params.maxReplies, 20, 0, 200);
      let rootIndex = 0;
      if (wantedId.length > 0) {
        rootIndex = records.findIndex((r) => r.post.id === wantedId);
        if (rootIndex === -1) {
          return { ok: false, reason: "Requested tweetId was not present in captured thread payload." };
        }
      }
      const rootPost = records[rootIndex].post;
      const rootAuthorLower = rootPost.authorHandle.toLowerCase();
      const authorChainIds = new Set([rootPost.id]);
      const authorThread = [];
      const topReplies = [];
      let contiguousAuthor = true;

      for (let i = rootIndex + 1; i < records.length; i += 1) {
        const current = records[i];
        const sameAuthor = current.post.authorHandle.toLowerCase() === rootAuthorLower;
        const repliesToChain = current.inReplyToId.length > 0 && authorChainIds.has(current.inReplyToId);
        const repliesToOther = current.inReplyToHandle.length > 0 && current.inReplyToHandle.toLowerCase() !== rootAuthorLower;

        if (sameAuthor && !repliesToOther && (repliesToChain || contiguousAuthor)) {
          authorThread.push(current.post);
          authorChainIds.add(current.post.id);
        } else {
          contiguousAuthor = false;
          if (topReplies.length < maxReplies) {
            topReplies.push(current.post);
          }
        }
      }

      const urlCandidates = [];
      for (const u of rootPost.externalUrls) urlCandidates.push(u);
      for (const post of authorThread) {
        for (const u of post.externalUrls) urlCandidates.push(u);
      }

      return {
        ok: true,
        inspectedCount,
        output: {
          rootPost,
          authorThread,
          topReplies,
          externalUrls: dedupeExternalUrls(urlCandidates)
        }
      };
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};

      if (envelope.mode === "project_network") {
        const extracted = extractThreadRecordsFromNetwork(envelope.payload);
        if (!extracted.ok) return extracted;
        return assembleThreadOutput(extracted.records, extracted.inspectedCount, params);
      }

      if (envelope.mode === "project_dom") {
        const dom = normalizeDomTweetSlice(envelope.payload);
        if (!dom.ok) return dom;
        return assembleThreadOutput(dom.records, dom.inspectedCount, params);
      }

      if (envelope.mode === "build_fetch") {
        return { ok: false, reason: "Warm fetch is disabled for x.thread.read@1." };
      }

      return { ok: false, reason: "Unsupported transform mode." };
    }
    """#

    private static let xBookmarksModuleJS: String = xSharedHelpersJS + #"""

    function findBookmarkInstructions(body) {
      const v2 = body && body.data && body.data.bookmark_timeline_v2 && body.data.bookmark_timeline_v2.timeline;
      if (v2 && Array.isArray(v2.instructions)) return v2.instructions;
      const v1 = body && body.data && body.data.bookmark_timeline && body.data.bookmark_timeline.timeline;
      if (v1 && Array.isArray(v1.instructions)) return v1.instructions;
      return null;
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const maxItems = clampInt(params.maxItems, 30, 1, 200);

      if (envelope.mode === "project_network") {
        const bodies = unwrapNetworkBodies(envelope.payload);
        let foundContainer = false;
        const state = { inspectedCount: 0, seenIds: new Set(), records: [] };
        for (const body of bodies) {
          const instructions = findBookmarkInstructions(body);
          if (instructions) {
            foundContainer = true;
            walkInstructionEntries(instructions, state);
          }
        }
        if (!foundContainer) {
          return { ok: false, reason: "Missing X bookmarks instructions container in network payload." };
        }
        return {
          ok: true,
          inspectedCount: state.inspectedCount,
          output: {
            items: state.records.slice(0, maxItems).map((r) => r.post)
          }
        };
      }

      if (envelope.mode === "project_dom") {
        const dom = normalizeDomTweetSlice(envelope.payload);
        if (!dom.ok) return dom;
        return {
          ok: true,
          inspectedCount: dom.inspectedCount,
          output: {
            items: dom.records.slice(0, maxItems).map((r) => r.post)
          }
        };
      }

      if (envelope.mode === "build_fetch") {
        return { ok: false, reason: "Warm fetch is disabled for x.bookmarks.read@1." };
      }

      return { ok: false, reason: "Unsupported transform mode." };
    }
    """#

    private static let xPostCreateModuleJS = #"""
    function extractStatusFromUrl(raw) {
      if (typeof raw !== "string") return null;
      const m = raw.trim().match(/\/([A-Za-z0-9_]{1,30})\/status\/(\d+)/);
      if (!m) return null;
      return {
        permalink: "https://x.com/" + m[1] + "/status/" + m[2],
        tweetId: m[2]
      };
    }

    function extractCreatedIdFromDispatch(dispatchResponse) {
      if (!dispatchResponse || typeof dispatchResponse !== "object") return null;
      const gqlResult =
        dispatchResponse.data &&
        dispatchResponse.data.create_tweet &&
        dispatchResponse.data.create_tweet.tweet_results &&
        dispatchResponse.data.create_tweet.tweet_results.result;
      if (gqlResult && typeof gqlResult === "object") {
        const id = String(gqlResult.rest_id || "").trim();
        const userLegacy =
          gqlResult.core &&
          gqlResult.core.user_results &&
          gqlResult.core.user_results.result &&
          gqlResult.core.user_results.result.legacy;
        const handle = userLegacy && typeof userLegacy.screen_name === "string" ? userLegacy.screen_name.trim() : "";
        if (/^\d+$/.test(id)) {
          return {
            tweetId: id,
            permalink: handle ? ("https://x.com/" + handle + "/status/" + id) : null
          };
        }
      }
      const directId = String(dispatchResponse.tweetId || dispatchResponse.rest_id || dispatchResponse.id || "").trim();
      if (/^\d+$/.test(directId)) {
        const linkInfo = extractStatusFromUrl(dispatchResponse.permalink || "");
        return {
          tweetId: directId,
          permalink: linkInfo ? linkInfo.permalink : null
        };
      }
      return null;
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const composedText = typeof params.text === "string" ? params.text : "";

      if (envelope.mode === "verify_preflight") {
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dom = raw.dom && typeof raw.dom === "object" ? raw.dom : {};
        const attachmentCount = typeof raw.attachmentCount === "number" ? raw.attachmentCount : 0;
        const trimmed = composedText.trim();
        if (trimmed.length === 0 && attachmentCount === 0) {
          return { ok: false, reason: "Provide non-empty post text or at least one local media attachment." };
        }
        if (trimmed.length > 25000) {
          return { ok: false, reason: "Post text exceeds the 25,000-character limit." };
        }
        if (dom.composerPresent === false) {
          return { ok: false, reason: "X post composer is not mounted on the page." };
        }
        if (attachmentCount > 0 && dom.fileInputPresent === false) {
          return { ok: false, reason: "X composer media file input is not available on the page." };
        }
        return { ok: true };
      }

      if (envelope.mode === "verify_readback") {
        const raw = envelope.payload && typeof envelope.payload === "object" ? envelope.payload : {};
        const dispatchResponse =
          (raw.dispatchResponse && typeof raw.dispatchResponse === "object" ? raw.dispatchResponse : null) ||
          (raw.fetch && raw.fetch.body && typeof raw.fetch.body === "object" ? raw.fetch.body : null) ||
          (raw.fetch && typeof raw.fetch === "object" ? raw.fetch : null);
        const dom =
          (raw.domReadback && typeof raw.domReadback === "object" ? raw.domReadback : null) ||
          (raw.readbackDom && typeof raw.readbackDom === "object" ? raw.readbackDom : null) ||
          (raw.dom && typeof raw.dom === "object" ? raw.dom : null) ||
          raw;

        const fromDispatch = extractCreatedIdFromDispatch(dispatchResponse);
        const fromToastUrl = extractStatusFromUrl(dom.toastStatusUrl || "");
        const fromArticleUrl = extractStatusFromUrl(dom.matchingPermalink || "");
        const directArticleId = typeof dom.matchingArticleId === "string" && /^\d+$/.test(dom.matchingArticleId.trim())
          ? dom.matchingArticleId.trim()
          : "";

        const tweetId =
          (fromDispatch && fromDispatch.tweetId) ||
          (fromToastUrl && fromToastUrl.tweetId) ||
          (fromArticleUrl && fromArticleUrl.tweetId) ||
          directArticleId ||
          "";
        const permalink =
          (fromDispatch && fromDispatch.permalink) ||
          (fromToastUrl && fromToastUrl.permalink) ||
          (fromArticleUrl && fromArticleUrl.permalink) ||
          null;

        const wantedSnippet = composedText.trim().slice(0, 64);
        const snippetMatched =
          wantedSnippet.length > 0 &&
          typeof dom.matchingSnippet === "string" &&
          dom.matchingSnippet.includes(wantedSnippet);
        const sentToastMatched =
          typeof dom.toastText === "string" &&
          /your post was sent|post was sent/i.test(dom.toastText) &&
          dom.composerOpen === false;

        if (tweetId.length > 0 || snippetMatched || sentToastMatched) {
          return {
            status: "applied",
            output: {
              tweetId: tweetId.length > 0 ? tweetId : null,
              permalink,
              text: composedText
            }
          };
        }

        const composerError = typeof dom.composerError === "string" ? dom.composerError.trim() : "";
        const dispatchError = dispatchResponse && typeof dispatchResponse.validationError === "string"
          ? dispatchResponse.validationError.trim()
          : "";
        if ((composerError.length > 0 && dom.composerOpen === true) || dispatchError.length > 0) {
          return {
            status: "absent",
            output: null,
            reason: composerError || dispatchError
          };
        }

        return {
          status: "unknown",
          output: null,
          reason: "Readback did not observe a created status link or validation error."
        };
      }

      return { ok: false, reason: "Unsupported transform mode for x.post.create@1." };
    }
    """#

    private static let ahrefsKeywordsModuleJS = #"""
    function clampInt(value, fallback, minVal, maxVal) {
      if (typeof value === "number" && Number.isFinite(value)) {
        return Math.max(minVal, Math.min(maxVal, Math.trunc(value)));
      }
      if (typeof value === "string" && value.trim().length > 0) {
        const parsed = Number(value.trim());
        if (Number.isFinite(parsed)) {
          return Math.max(minVal, Math.min(maxVal, Math.trunc(parsed)));
        }
      }
      return fallback;
    }

    function unwrapNetworkEntries(payload) {
      if (payload === null || typeof payload !== "object") return [];
      const items = Array.isArray(payload) ? payload : [payload];
      const out = [];
      for (const item of items) {
        if (!item || typeof item !== "object") continue;
        const url = typeof item.url === "string" ? item.url : "";
        if ("body" in item && ("url" in item || "status" in item || "sequence" in item)) {
          if (item.body !== null && item.body !== undefined && typeof item.body === "object") {
            out.push({ url, body: item.body });
          }
        } else if (typeof item.responseBody === "string") {
          try {
            const parsed = JSON.parse(item.responseBody);
            if (parsed !== null && parsed !== undefined && typeof parsed === "object") {
              out.push({ url, body: parsed });
            }
          } catch (_) {}
        } else {
          out.push({ url, body: item });
        }
      }
      return out;
    }

    function unwrapOkTuple(body) {
      if (Array.isArray(body) && body.length >= 2 && body[0] === "Ok") {
        return body[1];
      }
      return null;
    }

    function decodeAhrefsInputParam(url) {
      if (typeof url !== "string") return null;
      const m = url.match(/[?&]input=([^&]+)/);
      if (!m) return null;
      try {
        const parsed = JSON.parse(decodeURIComponent(m[1]));
        return parsed && typeof parsed === "object" ? parsed : null;
      } catch (_) {
        return null;
      }
    }

    function parseMetricInt(raw) {
      if (raw === null || raw === undefined) return null;
      if (typeof raw === "number") {
        return Number.isFinite(raw) && raw >= 0 ? Math.min(Number.MAX_SAFE_INTEGER, Math.round(raw)) : null;
      }
      if (typeof raw !== "string") return null;
      const cleaned = raw.trim().replace(/^~/, "").replace(/,/g, "");
      if (!cleaned || cleaned === "-" || cleaned.toLowerCase() === "n/a") return null;
      const m = cleaned.match(/^(\d+(?:\.\d+)?)\s*([KkMmBb])?$/);
      if (!m) return null;
      let val = Number(m[1]);
      if (!Number.isFinite(val) || val < 0) return null;
      const suffix = (m[2] || "").toUpperCase();
      if (suffix === "K") val *= 1000;
      else if (suffix === "M") val *= 1000000;
      else if (suffix === "B") val *= 1000000000;
      return Math.min(Number.MAX_SAFE_INTEGER, Math.round(val));
    }

    function parseCurrencyNumber(raw) {
      if (raw === null || raw === undefined) return null;
      if (typeof raw === "number") {
        return Number.isFinite(raw) && raw >= 0 ? Math.round(raw * 100) / 100 : null;
      }
      if (typeof raw !== "string") return null;
      const cleaned = raw.trim().replace(/^\$/, "").replace(/,/g, "");
      if (!cleaned || cleaned === "-" || cleaned.toLowerCase() === "n/a") return null;
      const num = Number(cleaned);
      if (!Number.isFinite(num) || num < 0) return null;
      return Math.round(num * 100) / 100;
    }

    function normalizeParentTopic(raw) {
      if (typeof raw !== "string") return null;
      const trimmed = raw.trim();
      if (!trimmed || trimmed === "-" || trimmed.toLowerCase() === "n/a") return null;
      return trimmed;
    }

    function findKeywordRows(body) {
      if (!body || typeof body !== "object") return null;
      if (Array.isArray(body.keywords)) return body.keywords;
      if (Array.isArray(body.rows)) return body.rows;
      if (body.data && typeof body.data === "object") {
        if (Array.isArray(body.data.keywords)) return body.data.keywords;
        if (Array.isArray(body.data.rows)) return body.data.rows;
        if (Array.isArray(body.data.ideas)) return body.data.ideas;
      }
      return null;
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const defaultCountry = typeof params.country === "string" && params.country.trim().length > 0
        ? params.country.trim().toLowerCase()
        : "us";
      const maxRows = clampInt(params.maxRows, 25, 1, 500);

      if (envelope.mode === "project_network") {
        const entries = unwrapNetworkEntries(envelope.payload);
        let foundContainer = false;
        let resolvedCountry = defaultCountry;
        let inspectedCount = 0;
        const seen = new Set();
        const keywords = [];

        // Track live Ahrefs `/v4/ke*` tuple endpoints (`["Ok", {...}]`).
        let primaryKeyword = typeof params.keyword === "string" ? params.keyword.trim() : "";
        let primaryVolume = null;
        let primaryDifficulty = null;
        let primaryCpc = null;
        let primaryClicks = null;
        let primaryParentTopic = null;
        let foundAhrefsV4 = false;
        const v4Ideas = [];

        for (const entry of entries) {
          const url = entry.url || "";
          const body = entry.body;

          const inputObj = decodeAhrefsInputParam(url);
          if (inputObj) {
            if (!primaryKeyword && typeof inputObj.keyword === "string" && inputObj.keyword.trim().length > 0) {
              primaryKeyword = inputObj.keyword.trim();
            }
            if (typeof inputObj.country === "string" && inputObj.country.trim().length > 0) {
              resolvedCountry = inputObj.country.trim().toLowerCase();
            }
          }

          const okPayload = unwrapOkTuple(body);
          if (okPayload !== null && typeof okPayload === "object") {
            if (url.includes("/v4/keKeywordOverview") && Array.isArray(okPayload) && okPayload[0] && typeof okPayload[0].keyword === "string") {
              foundAhrefsV4 = true;
              inspectedCount += 1;
              if (!primaryKeyword) primaryKeyword = okPayload[0].keyword.trim();
              continue;
            }
            if (url.includes("/v4/keGetSearchVolumeGoogle") || ("volume" in okPayload && "cpc_cents" in okPayload)) {
              foundAhrefsV4 = true;
              inspectedCount += 1;
              if (okPayload.volume !== undefined) primaryVolume = parseMetricInt(okPayload.volume);
              if (typeof okPayload.cpc_cents === "number" && Number.isFinite(okPayload.cpc_cents) && okPayload.cpc_cents >= 0) {
                primaryCpc = Math.round(okPayload.cpc_cents) / 100;
              }
              continue;
            }
            if (url.includes("/v4/keGetDifficulty") || (okPayload.difficulty && typeof okPayload.difficulty === "object" && "difficulty" in okPayload.difficulty)) {
              foundAhrefsV4 = true;
              inspectedCount += 1;
              const diffObj = okPayload.difficulty;
              if (diffObj && typeof diffObj === "object" && diffObj.difficulty !== undefined) {
                primaryDifficulty = parseMetricInt(diffObj.difficulty);
              }
              continue;
            }
            if (url.includes("/v4/keGetClicksGoogle") || ("clicks" in okPayload && "cps" in okPayload)) {
              foundAhrefsV4 = true;
              inspectedCount += 1;
              if (okPayload.clicks !== undefined && okPayload.clicks !== null) {
                primaryClicks = parseMetricInt(okPayload.clicks);
              }
              continue;
            }
            if (url.includes("/v4/keParentTopic") || (typeof okPayload.keyword === "string" && "link" in okPayload)) {
              foundAhrefsV4 = true;
              inspectedCount += 1;
              primaryParentTopic = normalizeParentTopic(okPayload.keyword);
              continue;
            }
            if (url.includes("/v4/keGetGlobalVolume") && Array.isArray(okPayload.volumePortionsByCountry)) {
              foundAhrefsV4 = true;
              inspectedCount += 1;
              if (primaryVolume === null) {
                const match = okPayload.volumePortionsByCountry.find(
                  (c) => c && typeof c.country === "string" && c.country.toLowerCase() === resolvedCountry
                );
                if (match && match.volume !== undefined) {
                  primaryVolume = parseMetricInt(match.volume);
                }
              }
              continue;
            }
            if (url.includes("/v4/keIdeasOverview") && Array.isArray(okPayload.ideas)) {
              foundAhrefsV4 = true;
              for (const idea of okPayload.ideas) {
                inspectedCount += 1;
                if (!idea || typeof idea !== "object") continue;
                const kw = String(idea.keyword || "").trim();
                if (!kw) continue;
                v4Ideas.push({
                  keyword: kw,
                  volume: parseMetricInt(idea.searches !== undefined ? idea.searches : idea.volume)
                });
              }
              continue;
            }
          }

          if (!Array.isArray(body)) {
            if (typeof body.country === "string" && body.country.trim().length > 0) {
              resolvedCountry = body.country.trim().toLowerCase();
            } else if (body.data && typeof body.data.country === "string" && body.data.country.trim().length > 0) {
              resolvedCountry = body.data.country.trim().toLowerCase();
            }
            const rows = findKeywordRows(body);
            if (!rows) continue;
            foundContainer = true;
            for (const row of rows) {
              inspectedCount += 1;
              if (!row || typeof row !== "object") continue;
              const kw = String(row.keyword || row.term || "").trim();
              if (!kw) continue;
              const key = kw.toLowerCase();
              if (seen.has(key)) continue;
              seen.add(key);
              keywords.push({
                keyword: kw,
                volume: parseMetricInt(row.volume !== undefined ? row.volume : row.search_volume),
                difficulty: parseMetricInt(
                  row.difficulty !== undefined
                    ? row.difficulty
                    : (row.kd !== undefined ? row.kd : row.keyword_difficulty)
                ),
                cpc: parseCurrencyNumber(row.cpc),
                clicks: parseMetricInt(row.clicks),
                parentTopic: normalizeParentTopic(
                  row.parentTopic !== undefined ? row.parentTopic : row.parent_topic
                )
              });
            }
          }
        }

        if (foundAhrefsV4 && !foundContainer) {
          foundContainer = true;
          if (primaryKeyword) {
            seen.add(primaryKeyword.toLowerCase());
            keywords.push({
              keyword: primaryKeyword,
              volume: primaryVolume,
              difficulty: primaryDifficulty,
              cpc: primaryCpc,
              clicks: primaryClicks,
              parentTopic: primaryParentTopic
            });
          }
          for (const idea of v4Ideas) {
            const key = idea.keyword.toLowerCase();
            if (seen.has(key)) continue;
            seen.add(key);
            keywords.push({
              keyword: idea.keyword,
              volume: idea.volume,
              difficulty: null,
              cpc: null,
              clicks: null,
              parentTopic: null
            });
          }
        }

        if (!foundContainer) {
          return { ok: false, reason: "Missing Ahrefs keywords container in network payload." };
        }

        return {
          ok: true,
          inspectedCount,
          output: {
            country: resolvedCountry,
            keywords: keywords.slice(0, maxRows)
          }
        };
      }

      if (envelope.mode === "project_dom") {
        const dom = envelope.payload;
        if (!dom || typeof dom !== "object" || dom.containerFound === false) {
          return { ok: false, reason: "Missing Ahrefs keyword table or overview card in DOM payload." };
        }
        const headers = Array.isArray(dom.headers) ? dom.headers.map((h) => String(h || "").trim().toLowerCase()) : [];
        const idxKeyword = headers.findIndex((h) => h === "keyword" || h === "keywords" || h === "term");
        const resolvedCountry = typeof dom.country === "string" && dom.country.trim().length > 0
          ? dom.country.trim().toLowerCase()
          : defaultCountry;

        if (idxKeyword >= 0 && Array.isArray(dom.rows)) {
          const idxVolume = headers.findIndex((h) => h === "volume" || h === "sv" || h === "search volume");
          const idxDifficulty = headers.findIndex((h) => h === "kd" || h === "difficulty" || h === "keyword difficulty");
          const idxCpc = headers.findIndex((h) => h === "cpc");
          const idxClicks = headers.findIndex((h) => h === "clicks");
          const idxParent = headers.findIndex((h) => h === "parent topic" || h === "parent");

          const seen = new Set();
          const keywords = [];
          for (const cells of dom.rows) {
            if (!Array.isArray(cells)) continue;
            const kw = String(cells[idxKeyword] || "").trim();
            if (!kw) continue;
            const key = kw.toLowerCase();
            if (seen.has(key)) continue;
            seen.add(key);
            keywords.push({
              keyword: kw,
              volume: idxVolume >= 0 ? parseMetricInt(cells[idxVolume]) : null,
              difficulty: idxDifficulty >= 0 ? parseMetricInt(cells[idxDifficulty]) : null,
              cpc: idxCpc >= 0 ? parseCurrencyNumber(cells[idxCpc]) : null,
              clicks: idxClicks >= 0 ? parseMetricInt(cells[idxClicks]) : null,
              parentTopic: idxParent >= 0 ? normalizeParentTopic(cells[idxParent]) : null
            });
          }

          return {
            ok: true,
            inspectedCount: dom.rows.length,
            output: {
              country: resolvedCountry,
              keywords: keywords.slice(0, maxRows)
            }
          };
        }

        if (dom.overview && typeof dom.overview === "object" && typeof dom.overview.keyword === "string" && dom.overview.keyword.trim().length > 0) {
          const ov = dom.overview;
          return {
            ok: true,
            inspectedCount: 1,
            output: {
              country: resolvedCountry,
              keywords: [
                {
                  keyword: ov.keyword.trim(),
                  volume: parseMetricInt(ov.volume),
                  difficulty: parseMetricInt(ov.difficulty),
                  cpc: parseCurrencyNumber(ov.cpc),
                  clicks: parseMetricInt(ov.clicks),
                  parentTopic: normalizeParentTopic(ov.parentTopic)
                }
              ]
            }
          };
        }

        return { ok: false, reason: "Keyword column header or overview card not found in Ahrefs DOM." };
      }

      if (envelope.mode === "build_fetch") {
        return { ok: false, reason: "Warm fetch is disabled for ahrefs.keywords.overview@1." };
      }

      return { ok: false, reason: "Unsupported transform mode." };
    }
    """#

    private static let gscPerformanceQueriesModuleJS = #"""
    function clampInt(value, fallback, minVal, maxVal) {
      if (typeof value === "number" && Number.isFinite(value)) {
        return Math.max(minVal, Math.min(maxVal, Math.trunc(value)));
      }
      if (typeof value === "string" && value.trim().length > 0) {
        const parsed = Number(value.trim());
        if (Number.isFinite(parsed)) {
          return Math.max(minVal, Math.min(maxVal, Math.trunc(parsed)));
        }
      }
      return fallback;
    }

    function unwrapNetworkBodies(payload) {
      if (payload === null || typeof payload !== "object") return [];
      if (Array.isArray(payload)) {
        const out = [];
        for (const item of payload) {
          if (!item || typeof item !== "object") continue;
          if ("body" in item && ("url" in item || "status" in item || "sequence" in item)) {
            if (item.body && typeof item.body === "object") out.push(item.body);
          } else if (typeof item.responseBody === "string") {
            try {
              const parsed = JSON.parse(item.responseBody);
              if (parsed && typeof parsed === "object") out.push(parsed);
            } catch (_) {}
          } else {
            out.push(item);
          }
        }
        return out;
      }
      return [payload];
    }

    function parseNonNegativeInt(raw) {
      if (typeof raw === "number") {
        return Number.isFinite(raw) && raw >= 0 ? Math.min(Number.MAX_SAFE_INTEGER, Math.round(raw)) : 0;
      }
      if (typeof raw !== "string") return 0;
      const cleaned = raw.trim().replace(/,/g, "");
      if (!cleaned) return 0;
      const n = Number(cleaned);
      return Number.isFinite(n) && n >= 0 ? Math.min(Number.MAX_SAFE_INTEGER, Math.round(n)) : 0;
    }

    function parseCtrRatio(raw) {
      if (typeof raw === "number") {
        if (!Number.isFinite(raw) || raw < 0) return 0;
        return Math.round(raw * 1000000) / 1000000;
      }
      if (typeof raw !== "string") return 0;
      const trimmed = raw.trim().replace(/,/g, "");
      if (!trimmed) return 0;
      if (trimmed.endsWith("%")) {
        const pct = Number(trimmed.slice(0, -1).trim());
        if (!Number.isFinite(pct) || pct < 0) return 0;
        return Math.round((pct / 100) * 1000000) / 1000000;
      }
      const ratio = Number(trimmed);
      if (!Number.isFinite(ratio) || ratio < 0) return 0;
      return Math.round(ratio * 1000000) / 1000000;
    }

    function parsePositionNumber(raw) {
      if (typeof raw === "number") {
        if (!Number.isFinite(raw) || raw < 0) return 0;
        return Math.round(raw * 100) / 100;
      }
      if (typeof raw !== "string") return 0;
      const cleaned = raw.trim().replace(/,/g, "");
      const num = Number(cleaned);
      if (!Number.isFinite(num) || num < 0) return 0;
      return Math.round(num * 100) / 100;
    }

    function findGscRows(body) {
      if (!body || typeof body !== "object") return null;
      if (Array.isArray(body.rows)) return body.rows;
      if (Array.isArray(body.queries)) return body.queries;
      if (body.data && typeof body.data === "object") {
        if (Array.isArray(body.data.rows)) return body.data.rows;
        if (Array.isArray(body.data.queries)) return body.data.queries;
      }
      return null;
    }

    export function transform(envelope) {
      if (!envelope || typeof envelope !== "object") {
        return { ok: false, reason: "Invalid transform envelope." };
      }
      const params = envelope.params && typeof envelope.params === "object" ? envelope.params : {};
      const maxRows = clampInt(params.maxRows, 25, 1, 500);

      if (envelope.mode === "project_network") {
        const bodies = unwrapNetworkBodies(envelope.payload);
        let foundContainer = false;
        let inspectedCount = 0;
        const seen = new Set();
        const queries = [];

        for (const body of bodies) {
          const rows = findGscRows(body);
          if (!rows) continue;
          foundContainer = true;
          for (const row of rows) {
            inspectedCount += 1;
            if (!row || typeof row !== "object") continue;
            const keyFromArray = Array.isArray(row.keys) && typeof row.keys[0] === "string" ? row.keys[0] : "";
            const query = String(row.query || keyFromArray || "").trim();
            if (!query || seen.has(query)) continue;
            seen.add(query);
            queries.push({
              query,
              clicks: parseNonNegativeInt(row.clicks),
              impressions: parseNonNegativeInt(row.impressions),
              ctr: parseCtrRatio(row.ctr),
              position: parsePositionNumber(row.position)
            });
          }
        }

        if (!foundContainer) {
          return { ok: false, reason: "Missing Search Console query rows container in network payload." };
        }

        return {
          ok: true,
          inspectedCount,
          output: {
            queries: queries.slice(0, maxRows)
          }
        };
      }

      if (envelope.mode === "project_dom") {
        const dom = envelope.payload;
        if (dom && typeof dom === "object" && dom.unverifiedProperty === true) {
          return { ok: false, reason: "Google Search Console property is not verified for this signed-in account." };
        }
        if (!dom || typeof dom !== "object" || dom.containerFound === false || !Array.isArray(dom.headers) || !Array.isArray(dom.rows)) {
          return { ok: false, reason: "Missing Search Console query table in DOM payload." };
        }
        const headers = dom.headers.map((h) => String(h || "").trim().toLowerCase());
        const idxQuery = headers.findIndex((h) => h.includes("quer") || h === "keyword");
        if (idxQuery === -1) {
          return { ok: false, reason: "Query column header not found in Search Console DOM table." };
        }
        const idxClicks = headers.findIndex((h) => h.includes("click"));
        const idxImpressions = headers.findIndex((h) => h.includes("impression"));
        const idxCtr = headers.findIndex((h) => h.includes("ctr"));
        const idxPosition = headers.findIndex((h) => h.includes("position"));

        const seen = new Set();
        const queries = [];
        for (const cells of dom.rows) {
          if (!Array.isArray(cells)) continue;
          const query = String(cells[idxQuery] || "").trim();
          if (!query || seen.has(query)) continue;
          seen.add(query);
          queries.push({
            query,
            clicks: idxClicks >= 0 ? parseNonNegativeInt(cells[idxClicks]) : 0,
            impressions: idxImpressions >= 0 ? parseNonNegativeInt(cells[idxImpressions]) : 0,
            ctr: idxCtr >= 0 ? parseCtrRatio(cells[idxCtr]) : 0,
            position: idxPosition >= 0 ? parsePositionNumber(cells[idxPosition]) : 0
          });
        }

        return {
          ok: true,
          inspectedCount: dom.rows.length,
          output: {
            queries: queries.slice(0, maxRows)
          }
        };
      }

      if (envelope.mode === "build_fetch") {
        return { ok: false, reason: "Warm fetch is disabled for gsc.performance.queries@1." };
      }

      return { ok: false, reason: "Unsupported transform mode." };
    }
    """#

    // MARK: - Offline Replay Fixtures

    private static let xTimelineExpectedItems: JSONValue = .object([
        "items": .array([
            .object([
                "id": .string("1900100200300400001"),
                "authorHandle": .string("builder_a"),
                "authorName": .string("Builder A"),
                "createdAt": .string("2026-12-14T14:20:00.000Z"),
                "text": .string("Shipped deterministic WebKit tab isolation with offline QuickJS fixture grading."),
                "permalink": .string("https://x.com/builder_a/status/1900100200300400001"),
                "externalUrls": .array([
                    .string("https://docs.example.com/webkit-isolation"),
                ]),
                "mediaKind": .string("text"),
                "media": .array([]),
                "quotedPost": .null,
                "article": .null,
                "conversationId": .null,
                "inReplyToId": .null,
                "inReplyToHandle": .null,
                "metrics": .object([
                    "replies": .int(14),
                    "reposts": .int(28),
                    "likes": .int(195),
                    "bookmarks": .int(42),
                    "views": .int(8400),
                ]),
            ]),
            .object([
                "id": .string("1900100200300400002"),
                "authorHandle": .string("research_lab"),
                "authorName": .string("Research Lab"),
                "createdAt": .string("2026-12-14T13:05:00.000Z"),
                "text": .string("Benchmark notes for offscreen scroll pacing across virtualized feeds."),
                "permalink": .string("https://x.com/research_lab/status/1900100200300400002"),
                "externalUrls": .array([
                    .string("https://example.com/scroll-benchmarks"),
                ]),
                "mediaKind": .string("text"),
                "media": .array([]),
                "quotedPost": .null,
                "article": .null,
                "conversationId": .null,
                "inReplyToId": .null,
                "inReplyToHandle": .null,
                "metrics": .object([
                    "replies": .int(6),
                    "reposts": .int(11),
                    "likes": .int(89),
                    "bookmarks": .int(19),
                    "views": .int(3200),
                ]),
            ]),
        ]),
    ])

    private static let xTimelineFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "network_graphql_timeline",
            mode: "project_network",
            params: ["maxItems": .int(30)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/abc123/HomeTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "home": .object([
                                "home_timeline_urt": .object([
                                    "instructions": .array([
                                        .object([
                                            "type": .string("TimelinePinEntry"),
                                            "entry": .object([
                                                "entryId": .string("tweet-1900100200300400001"),
                                                "content": .object([
                                                    "entryType": .string("TimelineTimelineItem"),
                                                    "itemContent": .object([
                                                        "itemType": .string("TimelineTweet"),
                                                        "tweet_results": .object([
                                                            "result": .object([
                                                                "__typename": .string("TweetWithVisibilityResults"),
                                                                "tweet": .object([
                                                                    "rest_id": .string("1900100200300400001"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .object([
                                                                                    "screen_name": .string("builder_a"),
                                                                                    "name": .string("Builder A"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "note_tweet": .object([
                                                                        "note_tweet_results": .object([
                                                                            "result": .object([
                                                                                "text": .string("Shipped deterministic WebKit tab isolation with offline QuickJS fixture grading."),
                                                                                "entity_set": .object([
                                                                                    "urls": .array([
                                                                                        .object([
                                                                                            "expanded_url": .string("https://docs.example.com/webkit-isolation"),
                                                                                        ]),
                                                                                        .object([
                                                                                            "expanded_url": .string("https://x.com/builder_a/status/1900100200300400001"),
                                                                                        ]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "created_at": .string("2026-12-14T14:20:00.000Z"),
                                                                        "full_text": .string("Shipped deterministic WebKit tab isolation..."),
                                                                        "reply_count": .int(14),
                                                                        "retweet_count": .int(28),
                                                                        "favorite_count": .int(195),
                                                                        "bookmark_count": .int(42),
                                                                        "entities": .object(["urls": .array([])]),
                                                                    ]),
                                                                    "views": .object(["count": .string("8400")]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                            ]),
                                        ]),
                                        .object([
                                            "type": .string("TimelineAddEntries"),
                                            "entries": .array([
                                                .object([
                                                    "entryId": .string("tweet-1900100200300400002"),
                                                    "content": .object([
                                                        "entryType": .string("TimelineTimelineItem"),
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "__typename": .string("Tweet"),
                                                                    "rest_id": .string("1900100200300400002"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .object([
                                                                                    "screen_name": .string("research_lab"),
                                                                                    "name": .string("Research Lab"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "created_at": .string("2026-12-14T13:05:00.000Z"),
                                                                        "full_text": .string("Benchmark notes for offscreen scroll pacing across virtualized feeds."),
                                                                        "reply_count": .int(6),
                                                                        "retweet_count": .int(11),
                                                                        "favorite_count": .int(89),
                                                                        "bookmark_count": .int(19),
                                                                        "entities": .object([
                                                                            "urls": .array([
                                                                                .object([
                                                                                    "expanded_url": .string("https://example.com/scroll-benchmarks"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "views": .object(["count": .string("3200")]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                                .object([
                                                    "entryId": .string("promoted-tweet-99"),
                                                    "content": .object([
                                                        "entryType": .string("TimelineTimelineItem"),
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "promotedMetadata": .object(["impressionId": .string("ad_99")]),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "__typename": .string("Tweet"),
                                                                    "rest_id": .string("1900999999999999999"),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                                .object([
                                                    "entryId": .string("tweet-duplicate-1900100200300400001"),
                                                    "content": .object([
                                                        "entryType": .string("TimelineTimelineItem"),
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "__typename": .string("Tweet"),
                                                                    "rest_id": .string("1900100200300400001"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .object([
                                                                                    "screen_name": .string("builder_a"),
                                                                                    "name": .string("Builder A"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object(["full_text": .string("Duplicate")]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                                .object([
                                                    "entryId": .string("cursor-bottom-0"),
                                                    "content": .object([
                                                        "entryType": .string("TimelineTimelineCursor"),
                                                        "value": .string("DAABCgAB"),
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
            expectedInspectedCount: 4,
            expectedOutput: xTimelineExpectedItems
        ),
        CapabilityFixture(
            name: "dom_fallback_timeline",
            mode: "project_dom",
            params: ["maxItems": .int(30)],
            rawPayload: .object([
                "containerFound": .bool(true),
                "articles": .array([
                    .object([
                        "id": .string("1900100200300400001"),
                        "authorHandle": .string("@builder_a"),
                        "authorName": .string("Builder A"),
                        "createdAt": .string("2026-12-14T14:20:00.000Z"),
                        "text": .string("Shipped deterministic WebKit tab isolation with offline QuickJS fixture grading."),
                        "permalink": .string("https://x.com/builder_a/status/1900100200300400001"),
                        "externalUrls": .array([
                            .string("https://docs.example.com/webkit-isolation"),
                            .string("https://x.com/builder_a/status/1900100200300400001"),
                        ]),
                        "replyCount": .string("14"),
                        "repostCount": .string("28"),
                        "likeCount": .string("195"),
                        "bookmarkCount": .string("42"),
                        "viewCount": .string("8.4K"),
                    ]),
                    .object([
                        "id": .string("1900100200300400002"),
                        "authorHandle": .string("research_lab"),
                        "authorName": .string("Research Lab"),
                        "createdAt": .string("2026-12-14T13:05:00.000Z"),
                        "text": .string("Benchmark notes for offscreen scroll pacing across virtualized feeds."),
                        "permalink": .string("https://x.com/research_lab/status/1900100200300400002"),
                        "externalUrls": .array([
                            .string("https://example.com/scroll-benchmarks"),
                        ]),
                        "replyCount": .string("6"),
                        "repostCount": .string("11"),
                        "likeCount": .string("89"),
                        "bookmarkCount": .string("19"),
                        "viewCount": .string("3.2K"),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 2,
            expectedOutput: xTimelineExpectedItems
        ),
        CapabilityFixture(
            name: "network_empty_timeline",
            mode: "project_network",
            params: ["maxItems": .int(30)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/abc123/HomeLatestTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "home": .object([
                                "home_timeline_urt": .object([
                                    "instructions": .array([
                                        .object([
                                            "type": .string("TimelineAddEntries"),
                                            "entries": .array([
                                                .object([
                                                    "entryId": .string("cursor-bottom-0"),
                                                    "content": .object([
                                                        "entryType": .string("TimelineTimelineCursor"),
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
            expectedInspectedCount: 0,
            expectedOutput: .object(["items": .array([])])
        ),
        CapabilityFixture(
            name: "network_following_filters_for_you_and_handles_null_legacy",
            mode: "project_network",
            params: ["feed": .string("following"), "maxItems": .int(5)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/abc123/HomeTimeline"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "home": .object([
                                "home_timeline_urt": .object([
                                    "instructions": .array([
                                        .object([
                                            "type": .string("TimelineAddEntries"),
                                            "entries": .array([
                                                .object([
                                                    "entryId": .string("tweet-1900100200300400010"),
                                                    "content": .object([
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "rest_id": .string("1900100200300400010"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .object([
                                                                                    "screen_name": .string("for_you_author"),
                                                                                    "name": .string("For You Author"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "full_text": .string("Algorithmic recommendation post."),
                                                                        "created_at": .string("2026-12-15T10:00:00.000Z"),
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
                .object([
                    "url": .string("https://x.com/i/api/graphql/def456/HomeLatestTimeline"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "home": .object([
                                "home_timeline_urt": .object([
                                    "instructions": .array([
                                        .object([
                                            "type": .string("TimelineAddEntries"),
                                            "entries": .array([
                                                .object([
                                                    "entryId": .string("tweet-1900100200300400020"),
                                                    "content": .object([
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "rest_id": .string("1900100200300400020"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .null,
                                                                                "core": .object([
                                                                                    "screen_name": .string("following_author"),
                                                                                    "name": .string("Following Author"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "full_text": .string("Chronological post from Following."),
                                                                        "created_at": .string("2026-12-15T11:00:00.000Z"),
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
                "items": .array([
                    .object([
                        "id": .string("1900100200300400020"),
                        "authorHandle": .string("following_author"),
                        "authorName": .string("Following Author"),
                        "createdAt": .string("2026-12-15T11:00:00.000Z"),
                        "text": .string("Chronological post from Following."),
                        "permalink": .string("https://x.com/following_author/status/1900100200300400020"),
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
            name: "network_both_balances_for_you_and_following",
            mode: "project_network",
            params: ["feed": .string("both"), "maxItems": .int(2)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/abc123/HomeTimeline"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "home": .object([
                                "home_timeline_urt": .object([
                                    "instructions": .array([
                                        .object([
                                            "type": .string("TimelineAddEntries"),
                                            "entries": .array([
                                                .object([
                                                    "entryId": .string("tweet-1900100200300400031"),
                                                    "content": .object([
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "rest_id": .string("1900100200300400031"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .object([
                                                                                    "screen_name": .string("fy_one"),
                                                                                    "name": .string("FY One"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "full_text": .string("First For You item."),
                                                                        "created_at": .string("2026-12-15T10:00:00.000Z"),
                                                                    ]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                                .object([
                                                    "entryId": .string("tweet-1900100200300400032"),
                                                    "content": .object([
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "rest_id": .string("1900100200300400032"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .object([
                                                                                    "screen_name": .string("fy_two"),
                                                                                    "name": .string("FY Two"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "full_text": .string("Second For You item."),
                                                                        "created_at": .string("2026-12-15T09:50:00.000Z"),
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
                .object([
                    "url": .string("https://x.com/i/api/graphql/def456/HomeLatestTimeline"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "home": .object([
                                "home_timeline_urt": .object([
                                    "instructions": .array([
                                        .object([
                                            "type": .string("TimelineAddEntries"),
                                            "entries": .array([
                                                .object([
                                                    "entryId": .string("tweet-1900100200300400041"),
                                                    "content": .object([
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "rest_id": .string("1900100200300400041"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .object([
                                                                                    "screen_name": .string("fl_one"),
                                                                                    "name": .string("FL One"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "full_text": .string("First Following item."),
                                                                        "created_at": .string("2026-12-15T10:30:00.000Z"),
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
            expectedInspectedCount: 3,
            expectedOutput: .object([
                "items": .array([
                    .object([
                        "id": .string("1900100200300400031"),
                        "authorHandle": .string("fy_one"),
                        "authorName": .string("FY One"),
                        "createdAt": .string("2026-12-15T10:00:00.000Z"),
                        "text": .string("First For You item."),
                        "permalink": .string("https://x.com/fy_one/status/1900100200300400031"),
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
                    .object([
                        "id": .string("1900100200300400041"),
                        "authorHandle": .string("fl_one"),
                        "authorName": .string("FL One"),
                        "createdAt": .string("2026-12-15T10:30:00.000Z"),
                        "text": .string("First Following item."),
                        "permalink": .string("https://x.com/fl_one/status/1900100200300400041"),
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
            name: "network_rich_media_quote_and_article",
            mode: "project_network",
            params: ["maxItems": .int(10)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/rich123/HomeTimeline"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "home": .object([
                                "home_timeline_urt": .object([
                                    "instructions": .array([
                                        .object([
                                            "type": .string("TimelineAddEntries"),
                                            "entries": .array([
                                                .object([
                                                    "entryId": .string("tweet-1900100200300400099"),
                                                    "content": .object([
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "rest_id": .string("1900100200300400099"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "core": .object([
                                                                                    "screen_name": .string("demo_builder"),
                                                                                    "name": .string("Demo Builder"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "quoted_status_result": .object([
                                                                        "result": .object([
                                                                            "rest_id": .string("1900100200300400088"),
                                                                            "core": .object([
                                                                                "user_results": .object([
                                                                                    "result": .object([
                                                                                        "core": .object([
                                                                                            "screen_name": .string("quoted_dev"),
                                                                                            "name": .string("Quoted Dev"),
                                                                                        ]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                            "legacy": .object([
                                                                                "full_text": .string("Original release notes."),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "article": .object([
                                                                        "article_results": .object([
                                                                            "result": .object([
                                                                                "rest_id": .string("art-42"),
                                                                                "title": .string("Inside Site Capabilities"),
                                                                                "preview_text": .string("Four rungs from WebMCP to human handoff."),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "created_at": .string("2026-12-15T12:00:00.000Z"),
                                                                        "full_text": .string("Quick demo of local media attachment upload."),
                                                                        "conversation_id_str": .string("1900100200300400099"),
                                                                        "extended_entities": .object([
                                                                            "media": .array([
                                                                                .object([
                                                                                    "type": .string("video"),
                                                                                    "media_url_https": .string("https://pbs.twimg.com/ext_tw_video_thumb/thumb.jpg"),
                                                                                    "ext_alt_text": .string("Upload demo video"),
                                                                                    "original_info": .object(["width": .int(1280), "height": .int(720)]),
                                                                                    "video_info": .object([
                                                                                        "variants": .array([
                                                                                            .object(["bitrate": .int(832000), "content_type": .string("video/mp4"), "url": .string("https://video.twimg.com/demo-hd.mp4")]),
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
            ]),
            expectedInspectedCount: 1,
            expectedOutput: .object([
                "items": .array([
                    .object([
                        "id": .string("1900100200300400099"),
                        "authorHandle": .string("demo_builder"),
                        "authorName": .string("Demo Builder"),
                        "createdAt": .string("2026-12-15T12:00:00.000Z"),
                        "text": .string("Quick demo of local media attachment upload."),
                        "permalink": .string("https://x.com/demo_builder/status/1900100200300400099"),
                        "externalUrls": .array([]),
                        "mediaKind": .string("demo"),
                        "media": .array([
                            .object([
                                "type": .string("video"),
                                "url": .string("https://video.twimg.com/demo-hd.mp4"),
                                "altText": .string("Upload demo video"),
                                "width": .int(1280),
                                "height": .int(720),
                            ]),
                        ]),
                        "quotedPost": .object([
                            "id": .string("1900100200300400088"),
                            "authorHandle": .string("quoted_dev"),
                            "authorName": .string("Quoted Dev"),
                            "text": .string("Original release notes."),
                            "permalink": .string("https://x.com/quoted_dev/status/1900100200300400088"),
                        ]),
                        "article": .object([
                            "id": .string("art-42"),
                            "title": .string("Inside Site Capabilities"),
                            "previewText": .string("Four rungs from WebMCP to human handoff."),
                        ]),
                        "conversationId": .string("1900100200300400099"),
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
    ]

    private static let xThreadExpectedOutput: JSONValue = .object([
        "rootPost": .object([
            "id": .string("1900200000000000001"),
            "authorHandle": .string("builder_a"),
            "authorName": .string("Builder A"),
            "createdAt": .string("2026-12-14T10:00:00.000Z"),
            "text": .string("1/ Designing passive network taps for signed-in WebKit tabs."),
            "permalink": .string("https://x.com/builder_a/status/1900200000000000001"),
            "externalUrls": .array([.string("https://docs.example.com/network-tap")]),
            "mediaKind": .string("text"),
            "media": .array([]),
            "quotedPost": .null,
            "article": .null,
            "conversationId": .null,
            "inReplyToId": .null,
            "inReplyToHandle": .null,
            "metrics": .object([
                "replies": .int(8),
                "reposts": .int(15),
                "likes": .int(120),
                "bookmarks": .int(34),
                "views": .int(5100),
            ]),
        ]),
        "authorThread": .array([
            .object([
                "id": .string("1900200000000000002"),
                "authorHandle": .string("builder_a"),
                "authorName": .string("Builder A"),
                "createdAt": .string("2026-12-14T10:02:00.000Z"),
                "text": .string("2/ When an upstream payload shifts schema, Rung 1 bails out to semantic DOM extraction."),
                "permalink": .string("https://x.com/builder_a/status/1900200000000000002"),
                "externalUrls": .array([
                    .string("https://docs.example.com/network-tap"),
                    .string("https://example.com/rung-bailout"),
                ]),
                "mediaKind": .string("text"),
                "media": .array([]),
                "quotedPost": .null,
                "article": .null,
                "conversationId": .null,
                "inReplyToId": .string("1900200000000000001"),
                "inReplyToHandle": .string("builder_a"),
                "metrics": .object([
                    "replies": .int(3),
                    "reposts": .int(7),
                    "likes": .int(64),
                    "bookmarks": .int(18),
                    "views": .int(2900),
                ]),
            ]),
        ]),
        "topReplies": .array([
            .object([
                "id": .string("1900200000000000003"),
                "authorHandle": .string("ops_lead"),
                "authorName": .string("Ops Lead"),
                "createdAt": .string("2026-12-14T10:15:00.000Z"),
                "text": .string("Keeping cookies inside WebKit avoids token exfiltration risks."),
                "permalink": .string("https://x.com/ops_lead/status/1900200000000000003"),
                "externalUrls": .array([]),
                "mediaKind": .string("text"),
                "media": .array([]),
                "quotedPost": .null,
                "article": .null,
                "conversationId": .null,
                "inReplyToId": .string("1900200000000000002"),
                "inReplyToHandle": .string("builder_a"),
                "metrics": .object([
                    "replies": .int(1),
                    "reposts": .int(2),
                    "likes": .int(22),
                    "bookmarks": .int(4),
                    "views": .int(900),
                ]),
            ]),
        ]),
        "externalUrls": .array([
            .string("https://docs.example.com/network-tap"),
            .string("https://example.com/rung-bailout"),
        ]),
    ])

    private static let xThreadFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "network_tweet_detail",
            mode: "project_network",
            params: [
                "tweetId": .string("1900200000000000001"),
                "maxReplies": .int(10),
            ],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/xyz987/TweetDetail"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "threaded_conversation_with_injections_v2": .object([
                                "instructions": .array([
                                    .object([
                                        "type": .string("TimelineAddEntries"),
                                        "entries": .array([
                                            .object([
                                                "entryId": .string("tweet-1900200000000000001"),
                                                "content": .object([
                                                    "entryType": .string("TimelineTimelineItem"),
                                                    "itemContent": .object([
                                                        "itemType": .string("TimelineTweet"),
                                                        "tweet_results": .object([
                                                            "result": .object([
                                                                "__typename": .string("Tweet"),
                                                                "rest_id": .string("1900200000000000001"),
                                                                "core": .object([
                                                                    "user_results": .object([
                                                                        "result": .object([
                                                                            "legacy": .object([
                                                                                "screen_name": .string("builder_a"),
                                                                                "name": .string("Builder A"),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                ]),
                                                                "legacy": .object([
                                                                    "created_at": .string("2026-12-14T10:00:00.000Z"),
                                                                    "full_text": .string("1/ Designing passive network taps for signed-in WebKit tabs."),
                                                                    "reply_count": .int(8),
                                                                    "retweet_count": .int(15),
                                                                    "favorite_count": .int(120),
                                                                    "bookmark_count": .int(34),
                                                                    "entities": .object([
                                                                        "urls": .array([
                                                                            .object(["expanded_url": .string("https://docs.example.com/network-tap")]),
                                                                        ]),
                                                                    ]),
                                                                ]),
                                                                "views": .object(["count": .string("5100")]),
                                                            ]),
                                                        ]),
                                                    ]),
                                                ]),
                                            ]),
                                            .object([
                                                "entryId": .string("conversationthread-1"),
                                                "content": .object([
                                                    "entryType": .string("TimelineTimelineModule"),
                                                    "items": .array([
                                                        .object([
                                                            "entryId": .string("conversationthread-1-tweet-1900200000000000002"),
                                                            "item": .object([
                                                                "itemContent": .object([
                                                                    "itemType": .string("TimelineTweet"),
                                                                    "tweet_results": .object([
                                                                        "result": .object([
                                                                            "__typename": .string("Tweet"),
                                                                            "rest_id": .string("1900200000000000002"),
                                                                            "core": .object([
                                                                                "user_results": .object([
                                                                                    "result": .object([
                                                                                        "legacy": .object([
                                                                                            "screen_name": .string("builder_a"),
                                                                                            "name": .string("Builder A"),
                                                                                        ]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                            "legacy": .object([
                                                                                "created_at": .string("2026-12-14T10:02:00.000Z"),
                                                                                "full_text": .string("2/ When an upstream payload shifts schema, Rung 1 bails out to semantic DOM extraction."),
                                                                                "in_reply_to_status_id_str": .string("1900200000000000001"),
                                                                                "in_reply_to_screen_name": .string("builder_a"),
                                                                                "reply_count": .int(3),
                                                                                "retweet_count": .int(7),
                                                                                "favorite_count": .int(64),
                                                                                "bookmark_count": .int(18),
                                                                                "entities": .object([
                                                                                    "urls": .array([
                                                                                        .object(["expanded_url": .string("https://docs.example.com/network-tap")]),
                                                                                        .object(["expanded_url": .string("https://example.com/rung-bailout")]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                            "views": .object(["count": .string("2900")]),
                                                                        ]),
                                                                    ]),
                                                                ]),
                                                            ]),
                                                        ]),
                                                        .object([
                                                            "entryId": .string("conversationthread-1-tweet-1900200000000000003"),
                                                            "item": .object([
                                                                "itemContent": .object([
                                                                    "itemType": .string("TimelineTweet"),
                                                                    "tweet_results": .object([
                                                                        "result": .object([
                                                                            "__typename": .string("Tweet"),
                                                                            "rest_id": .string("1900200000000000003"),
                                                                            "core": .object([
                                                                                "user_results": .object([
                                                                                    "result": .object([
                                                                                        "legacy": .object([
                                                                                            "screen_name": .string("ops_lead"),
                                                                                            "name": .string("Ops Lead"),
                                                                                        ]),
                                                                                    ]),
                                                                                ]),
                                                                            ]),
                                                                            "legacy": .object([
                                                                                "created_at": .string("2026-12-14T10:15:00.000Z"),
                                                                                "full_text": .string("Keeping cookies inside WebKit avoids token exfiltration risks."),
                                                                                "in_reply_to_status_id_str": .string("1900200000000000002"),
                                                                                "in_reply_to_screen_name": .string("builder_a"),
                                                                                "reply_count": .int(1),
                                                                                "retweet_count": .int(2),
                                                                                "favorite_count": .int(22),
                                                                                "bookmark_count": .int(4),
                                                                                "entities": .object(["urls": .array([])]),
                                                                            ]),
                                                                            "views": .object(["count": .string("900")]),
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
            expectedInspectedCount: 3,
            expectedOutput: xThreadExpectedOutput
        ),
        CapabilityFixture(
            name: "dom_thread_fallback",
            mode: "project_dom",
            params: [
                "tweetId": .string("1900200000000000001"),
                "maxReplies": .int(10),
            ],
            rawPayload: .object([
                "containerFound": .bool(true),
                "articles": .array([
                    .object([
                        "id": .string("1900200000000000001"),
                        "authorHandle": .string("builder_a"),
                        "authorName": .string("Builder A"),
                        "createdAt": .string("2026-12-14T10:00:00.000Z"),
                        "text": .string("1/ Designing passive network taps for signed-in WebKit tabs."),
                        "permalink": .string("https://x.com/builder_a/status/1900200000000000001"),
                        "externalUrls": .array([.string("https://docs.example.com/network-tap")]),
                        "replyCount": .string("8"),
                        "repostCount": .string("15"),
                        "likeCount": .string("120"),
                        "bookmarkCount": .string("34"),
                        "viewCount": .string("5.1K"),
                    ]),
                    .object([
                        "id": .string("1900200000000000002"),
                        "authorHandle": .string("builder_a"),
                        "authorName": .string("Builder A"),
                        "createdAt": .string("2026-12-14T10:02:00.000Z"),
                        "text": .string("2/ When an upstream payload shifts schema, Rung 1 bails out to semantic DOM extraction."),
                        "permalink": .string("https://x.com/builder_a/status/1900200000000000002"),
                        "externalUrls": .array([
                            .string("https://docs.example.com/network-tap"),
                            .string("https://example.com/rung-bailout"),
                        ]),
                        "inReplyToId": .string("1900200000000000001"),
                        "inReplyToHandle": .string("builder_a"),
                        "replyCount": .string("3"),
                        "repostCount": .string("7"),
                        "likeCount": .string("64"),
                        "bookmarkCount": .string("18"),
                        "viewCount": .string("2.9K"),
                    ]),
                    .object([
                        "id": .string("1900200000000000003"),
                        "authorHandle": .string("ops_lead"),
                        "authorName": .string("Ops Lead"),
                        "createdAt": .string("2026-12-14T10:15:00.000Z"),
                        "text": .string("Keeping cookies inside WebKit avoids token exfiltration risks."),
                        "permalink": .string("https://x.com/ops_lead/status/1900200000000000003"),
                        "externalUrls": .array([]),
                        "inReplyToId": .string("1900200000000000002"),
                        "inReplyToHandle": .string("builder_a"),
                        "replyCount": .string("1"),
                        "repostCount": .string("2"),
                        "likeCount": .string("22"),
                        "bookmarkCount": .string("4"),
                        "viewCount": .string("900"),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 3,
            expectedOutput: xThreadExpectedOutput
        ),
    ]

    private static let xBookmarksFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "network_bookmarks",
            mode: "project_network",
            params: ["maxItems": .int(30)],
            rawPayload: .array([
                .object([
                    "url": .string("https://x.com/i/api/graphql/bmk321/Bookmarks"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .object([
                        "data": .object([
                            "bookmark_timeline_v2": .object([
                                "timeline": .object([
                                    "instructions": .array([
                                        .object([
                                            "type": .string("TimelineAddEntries"),
                                            "entries": .array([
                                                .object([
                                                    "entryId": .string("tweet-1900300000000000010"),
                                                    "content": .object([
                                                        "entryType": .string("TimelineTimelineItem"),
                                                        "itemContent": .object([
                                                            "itemType": .string("TimelineTweet"),
                                                            "tweet_results": .object([
                                                                "result": .object([
                                                                    "__typename": .string("Tweet"),
                                                                    "rest_id": .string("1900300000000000010"),
                                                                    "core": .object([
                                                                        "user_results": .object([
                                                                            "result": .object([
                                                                                "legacy": .object([
                                                                                    "screen_name": .string("compiler_dev"),
                                                                                    "name": .string("Compiler Dev"),
                                                                                ]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "legacy": .object([
                                                                        "created_at": .string("2026-12-13T18:45:00.000Z"),
                                                                        "full_text": .string("Zero-dependency QuickJS worker reference with bounded memory and CPU timers."),
                                                                        "reply_count": .int(9),
                                                                        "retweet_count": .int(31),
                                                                        "favorite_count": .int(240),
                                                                        "bookmark_count": .int(112),
                                                                        "entities": .object([
                                                                            "urls": .array([
                                                                                .object(["expanded_url": .string("https://example.com/quickjs-sandbox")]),
                                                                            ]),
                                                                        ]),
                                                                    ]),
                                                                    "views": .object(["count": .string("11200")]),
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
                "items": .array([
                    .object([
                        "id": .string("1900300000000000010"),
                        "authorHandle": .string("compiler_dev"),
                        "authorName": .string("Compiler Dev"),
                        "createdAt": .string("2026-12-13T18:45:00.000Z"),
                        "text": .string("Zero-dependency QuickJS worker reference with bounded memory and CPU timers."),
                        "permalink": .string("https://x.com/compiler_dev/status/1900300000000000010"),
                        "externalUrls": .array([.string("https://example.com/quickjs-sandbox")]),
                        "mediaKind": .string("text"),
                        "media": .array([]),
                        "quotedPost": .null,
                        "article": .null,
                        "conversationId": .null,
                        "inReplyToId": .null,
                        "inReplyToHandle": .null,
                        "metrics": .object([
                            "replies": .int(9),
                            "reposts": .int(31),
                            "likes": .int(240),
                            "bookmarks": .int(112),
                            "views": .int(11200),
                        ]),
                    ]),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "dom_bookmarks_empty",
            mode: "project_dom",
            params: ["maxItems": .int(30)],
            rawPayload: .object([
                "containerFound": .bool(true),
                "articles": .array([]),
            ]),
            expectedInspectedCount: 0,
            expectedOutput: .object(["items": .array([])])
        ),
    ]

    private static let xPostCreateFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "preflight_media_only_ok",
            mode: "verify_preflight",
            params: ["text": .string("")],
            rawPayload: .object([
                "dom": .object([
                    "composerPresent": .bool(true),
                    "fileInputPresent": .bool(true),
                ]),
                "attachmentCount": .int(1),
            ]),
            expectedOutput: .object(["ok": .bool(true)])
        ),
        CapabilityFixture(
            name: "preflight_empty_post_rejected",
            mode: "verify_preflight",
            params: ["text": .string("   ")],
            rawPayload: .object([
                "dom": .object([
                    "composerPresent": .bool(true),
                    "fileInputPresent": .bool(true),
                ]),
                "attachmentCount": .int(0),
            ]),
            expectedOutput: .object([
                "ok": .bool(false),
                "reason": .string("Provide non-empty post text or at least one local media attachment."),
            ])
        ),
        CapabilityFixture(
            name: "readback_applied",
            mode: "verify_readback",
            params: [
                "text": .string("Shipping deterministic site capabilities for isolated WebKit profiles."),
            ],
            rawPayload: .object([
                "dispatchResponse": .null,
                "domReadback": .object([
                    "toastText": .string("Your post was sent."),
                    "toastStatusUrl": .string("https://x.com/builder_a/status/1900400000000000099"),
                    "matchingArticleId": .string("1900400000000000099"),
                    "matchingPermalink": .string("https://x.com/builder_a/status/1900400000000000099"),
                    "matchingSnippet": .string("Shipping deterministic site capabilities for isolated WebKit profiles."),
                    "composerOpen": .bool(false),
                    "composerError": .string(""),
                ]),
            ]),
            expectedOutput: .object([
                "status": .string("applied"),
                "output": .object([
                    "tweetId": .string("1900400000000000099"),
                    "permalink": .string("https://x.com/builder_a/status/1900400000000000099"),
                    "text": .string("Shipping deterministic site capabilities for isolated WebKit profiles."),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "readback_unknown",
            mode: "verify_readback",
            params: [
                "text": .string("Shipping deterministic site capabilities for isolated WebKit profiles."),
            ],
            rawPayload: .object([
                "dispatchResponse": .null,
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
                "reason": .string("Readback did not observe a created status link or validation error."),
            ])
        ),
    ]

    private static let ahrefsExpectedOutput: JSONValue = .object([
        "country": .string("us"),
        "keywords": .array([
            .object([
                "keyword": .string("headless browser automation"),
                "volume": .int(5400),
                "difficulty": .int(38),
                "cpc": .double(3.45),
                "clicks": .int(4100),
                "parentTopic": .string("browser automation"),
            ]),
            .object([
                "keyword": .string("webkit profile isolation"),
                "volume": .int(620),
                "difficulty": .int(19),
                "cpc": .double(1.85),
                "clicks": .int(490),
                "parentTopic": .string("webkit session"),
            ]),
        ]),
    ])

    private static let ahrefsKeywordsFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "network_keywords_json",
            mode: "project_network",
            params: [
                "country": .string("us"),
                "maxRows": .int(25),
            ],
            rawPayload: .array([
                .object([
                    "url": .string("https://app.ahrefs.com/v4/keKeywordsOverview"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .object([
                        "country": .string("us"),
                        "data": .object([
                            "rows": .array([
                                .object([
                                    "keyword": .string("headless browser automation"),
                                    "volume": .int(5400),
                                    "difficulty": .int(38),
                                    "cpc": .double(3.45),
                                    "clicks": .int(4100),
                                    "parent_topic": .string("browser automation"),
                                ]),
                                .object([
                                    "keyword": .string("webkit profile isolation"),
                                    "volume": .int(620),
                                    "difficulty": .int(19),
                                    "cpc": .double(1.85),
                                    "clicks": .int(490),
                                    "parent_topic": .string("webkit session"),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 2,
            expectedOutput: ahrefsExpectedOutput
        ),
        CapabilityFixture(
            name: "dom_keywords_table",
            mode: "project_dom",
            params: [
                "country": .string("us"),
                "maxRows": .int(25),
            ],
            rawPayload: .object([
                "containerFound": .bool(true),
                "headers": .array([
                    .string("Keyword"),
                    .string("KD"),
                    .string("Volume"),
                    .string("CPC"),
                    .string("Clicks"),
                    .string("Parent topic"),
                ]),
                "rows": .array([
                    .array([
                        .string("headless browser automation"),
                        .string("38"),
                        .string("5.4K"),
                        .string("$3.45"),
                        .string("4.1K"),
                        .string("browser automation"),
                    ]),
                    .array([
                        .string("webkit profile isolation"),
                        .string("19"),
                        .string("620"),
                        .string("$1.85"),
                        .string("490"),
                        .string("webkit session"),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 2,
            expectedOutput: ahrefsExpectedOutput
        ),
        CapabilityFixture(
            name: "network_ahrefs_v4_tuples",
            mode: "project_network",
            params: [
                "keyword": .string("headless browser automation"),
                "country": .string("us"),
                "maxRows": .int(10),
            ],
            rawPayload: .array([
                .object([
                    "url": .string("https://app.ahrefs.com/v4/keGetSearchVolumeGoogle?input=%7B%22keyword%22%3A%22headless%20browser%20automation%22%2C%22country%22%3A%22us%22%7D"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .array([
                        .string("Ok"),
                        .object(["volume": .int(5400), "cpc_cents": .int(345)]),
                    ]),
                ]),
                .object([
                    "url": .string("https://app.ahrefs.com/v4/keGetDifficulty"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .array([
                        .string("Ok"),
                        .object(["difficulty": .object(["difficulty": .int(38), "shortage": .int(51)])]),
                    ]),
                ]),
                .object([
                    "url": .string("https://app.ahrefs.com/v4/keGetClicksGoogle"),
                    "method": .string("GET"),
                    "status": .int(200),
                    "body": .array([
                        .string("Ok"),
                        .object(["clicks": .int(4100), "cps": .double(0.76)]),
                    ]),
                ]),
                .object([
                    "url": .string("https://app.ahrefs.com/v4/keParentTopic"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .array([
                        .string("Ok"),
                        .object(["keyword": .string("browser automation"), "volume": .int(12000), "link": .object([:])]),
                    ]),
                ]),
                .object([
                    "url": .string("https://app.ahrefs.com/v4/keIdeasOverview"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .array([
                        .string("Ok"),
                        .object([
                            "ideas": .array([
                                .object(["keyword": .string("webkit profile isolation"), "searches": .int(620)]),
                            ]),
                            "numberOfIdeas": .int(1),
                        ]),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 5,
            expectedOutput: .object([
                "country": .string("us"),
                "keywords": .array([
                    .object([
                        "keyword": .string("headless browser automation"),
                        "volume": .int(5400),
                        "difficulty": .int(38),
                        "cpc": .double(3.45),
                        "clicks": .int(4100),
                        "parentTopic": .string("browser automation"),
                    ]),
                    .object([
                        "keyword": .string("webkit profile isolation"),
                        "volume": .int(620),
                        "difficulty": .null,
                        "cpc": .null,
                        "clicks": .null,
                        "parentTopic": .null,
                    ]),
                ]),
            ])
        ),
        CapabilityFixture(
            name: "dom_ahrefs_overview_card",
            mode: "project_dom",
            params: [
                "keyword": .string("headless browser automation"),
                "country": .string("us"),
                "maxRows": .int(10),
            ],
            rawPayload: .object([
                "containerFound": .bool(true),
                "headers": .array([]),
                "rows": .array([]),
                "overview": .object([
                    "keyword": .string("headless browser automation"),
                    "volume": .string("5.4K"),
                    "difficulty": .string("38"),
                    "cpc": .string("$3.45"),
                    "clicks": .string("4.1K"),
                    "parentTopic": .string("browser automation"),
                ]),
            ]),
            expectedInspectedCount: 1,
            expectedOutput: .object([
                "country": .string("us"),
                "keywords": .array([
                    .object([
                        "keyword": .string("headless browser automation"),
                        "volume": .int(5400),
                        "difficulty": .int(38),
                        "cpc": .double(3.45),
                        "clicks": .int(4100),
                        "parentTopic": .string("browser automation"),
                    ]),
                ]),
            ])
        ),
    ]

    private static let gscExpectedOutput: JSONValue = .object([
        "queries": .array([
            .object([
                "query": .string("macos webkit automation"),
                "clicks": .int(320),
                "impressions": .int(4000),
                "ctr": .double(0.08),
                "position": .double(2.4),
            ]),
            .object([
                "query": .string("isolated browser profile cli"),
                "clicks": .int(90),
                "impressions": .int(1440),
                "ctr": .double(0.0625),
                "position": .double(5.8),
            ]),
        ]),
    ])

    private static let gscPerformanceQueriesFixtures: [CapabilityFixture] = [
        CapabilityFixture(
            name: "network_gsc_rows",
            mode: "project_network",
            params: ["maxRows": .int(25)],
            rawPayload: .array([
                .object([
                    "url": .string("https://search.google.com/search-console/performance/search-analytics/data"),
                    "method": .string("POST"),
                    "status": .int(200),
                    "body": .object([
                        "rows": .array([
                            .object([
                                "keys": .array([.string("macos webkit automation")]),
                                "clicks": .int(320),
                                "impressions": .int(4000),
                                "ctr": .double(0.08),
                                "position": .double(2.4),
                            ]),
                            .object([
                                "keys": .array([.string("isolated browser profile cli")]),
                                "clicks": .int(90),
                                "impressions": .int(1440),
                                "ctr": .double(0.0625),
                                "position": .double(5.8),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 2,
            expectedOutput: gscExpectedOutput
        ),
        CapabilityFixture(
            name: "dom_gsc_table",
            mode: "project_dom",
            params: ["maxRows": .int(25)],
            rawPayload: .object([
                "containerFound": .bool(true),
                "headers": .array([
                    .string("Top queries"),
                    .string("Clicks"),
                    .string("Impressions"),
                    .string("CTR"),
                    .string("Position"),
                ]),
                "rows": .array([
                    .array([
                        .string("macos webkit automation"),
                        .string("320"),
                        .string("4,000"),
                        .string("8%"),
                        .string("2.4"),
                    ]),
                    .array([
                        .string("isolated browser profile cli"),
                        .string("90"),
                        .string("1,440"),
                        .string("6.25%"),
                        .string("5.8"),
                    ]),
                ]),
            ]),
            expectedInspectedCount: 2,
            expectedOutput: gscExpectedOutput
        ),
    ]
}
