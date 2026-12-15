// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

extension BuiltInCapabilities {
    // MARK: - Shared LinkedIn Configuration

    static let linkedInOrigin = "https://www.linkedin.com"

    static let linkedInSubjectProbe = SubjectProbeSpec(
        cookieName: "li_at",
        handleSelector: "a[data-view-name='identity-self-profile'], [data-view-name='identity-module'] a[href*='/in/']",
        handleAttribute: "href",
        signedOutSelector: "form[action*='login-submit'], input#username[name='session_key'], input[name='session_key']",
        signedOutOrigins: []
    )

    static let linkedInCookieMirrors: [Rung1CookieMirror] = [
        Rung1CookieMirror(cookieName: "JSESSIONID", headerName: "csrf-token", stripQuotes: true)
    ]

    // MARK: - 14. linkedin.feed.read@1

    public static let linkedInFeedReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.feed.read@1"),
            summary: "Read LinkedIn home feed posts with author metadata, media, reshared posts, and engagement counts.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/feed/foryou/",
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of feed posts to return.",
                    defaultValue: .int(20)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations when falling back to Flagship DOM extraction.",
                    defaultValue: .int(2)
                ),
                CapabilityParamSpec(
                    name: "includeSponsored",
                    type: .boolean,
                    required: false,
                    summary: "Include promoted or sponsored feed posts when true.",
                    defaultValue: .bool(false)
                ),
            ],
            rung1: Rung1Spec(
                warmFetchEnabled: true,
                cookieMirrors: linkedInCookieMirrors
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "[data-testid='mainFeed'], [data-view-name='feed-full-update']"),
                    settleMs: 300,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .scroll,
                    paramName: "scrollPages",
                    value: "down",
                    count: 2,
                    pages: 1.5,
                    settleMs: 600
                ),
            ],
            rung2DomExtractorJS: linkedInFeedDomExtractorJS
        ),
        moduleSource: linkedInFeedReadModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "warm_fetch_feed_updates",
                mode: "project_network",
                params: ["maxItems": .int(10), "includeSponsored": .bool(false)],
                rawPayload: linkedInFeedVoyagerFixtureInput,
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "items": .array([
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000001"),
                            "url": .string("https://www.linkedin.com/posts/ada-lovelace_systems-notes-activity-7000000000000000001"),
                            "authorName": .string("Ada Lovelace"),
                            "authorHandle": .string("ada-lovelace"),
                            "authorHeadline": .string("Systems Engineer at Example Labs"),
                            "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                            "connectionDegree": .string("1st"),
                            "relativeTime": .string("1h"),
                            "text": .string("Published our notes on deterministic browser workflows."),
                            "mediaKind": .string("image"),
                            "media": .array([
                                .object([
                                    "type": .string("image"),
                                    "url": .string("https://media.licdn.com/dms/image/v2/sample/feedshare-shrink_1280/diagram.jpg"),
                                    "altText": .string("Architecture diagram"),
                                    "width": .int(1280),
                                    "height": .int(720),
                                ])
                            ]),
                            "likes": .int(42),
                            "comments": .int(5),
                            "reposts": .int(3),
                            "liked": .bool(false),
                            "isSponsored": .bool(false),
                        ])
                    ])
                ])
            ),
            CapabilityFixture(
                name: "warm_fetch_feed_includes_sponsored_when_requested",
                mode: "project_network",
                params: ["maxItems": .int(10), "includeSponsored": .bool(true)],
                rawPayload: linkedInFeedVoyagerFixtureInput,
                expectedInspectedCount: 2,
                expectedOutput: .object([
                    "items": .array([
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000001"),
                            "url": .string("https://www.linkedin.com/posts/ada-lovelace_systems-notes-activity-7000000000000000001"),
                            "authorName": .string("Ada Lovelace"),
                            "authorHandle": .string("ada-lovelace"),
                            "authorHeadline": .string("Systems Engineer at Example Labs"),
                            "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                            "connectionDegree": .string("1st"),
                            "relativeTime": .string("1h"),
                            "text": .string("Published our notes on deterministic browser workflows."),
                            "mediaKind": .string("image"),
                            "media": .array([
                                .object([
                                    "type": .string("image"),
                                    "url": .string("https://media.licdn.com/dms/image/v2/sample/feedshare-shrink_1280/diagram.jpg"),
                                    "altText": .string("Architecture diagram"),
                                    "width": .int(1280),
                                    "height": .int(720),
                                ])
                            ]),
                            "likes": .int(42),
                            "comments": .int(5),
                            "reposts": .int(3),
                            "liked": .bool(false),
                            "isSponsored": .bool(false),
                        ]),
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000002"),
                            "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000002/"),
                            "authorName": .string("Example Cloud"),
                            "authorHandle": .string("example-cloud"),
                            "authorHeadline": .string("Promoted"),
                            "authorUrl": .string("https://www.linkedin.com/company/example-cloud"),
                            "connectionDegree": .string(""),
                            "relativeTime": .string("Promoted"),
                            "text": .string("Managed databases for high-throughput teams."),
                            "mediaKind": .string("text"),
                            "media": .array([]),
                            "likes": .int(10),
                            "comments": .int(1),
                            "reposts": .int(0),
                            "liked": .bool(false),
                            "isSponsored": .bool(true),
                        ]),
                    ])
                ])
            ),
            CapabilityFixture(
                name: "dom_fallback_flagship_feed",
                mode: "project_dom",
                params: ["maxItems": .int(5)],
                rawPayload: .object([
                    "items": .array([
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000003"),
                            "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000003/"),
                            "authorName": .string("Grace Hopper"),
                            "authorHandle": .string("grace-hopper"),
                            "authorHeadline": .string("Compiler Architect"),
                            "authorUrl": .string("https://www.linkedin.com/in/grace-hopper"),
                            "connectionDegree": .string("1st"),
                            "relativeTime": .string("2h"),
                            "text": .string("Debugging compiler diagnostics in real time."),
                            "mediaKind": .string("text"),
                            "media": .array([]),
                            "likes": .int(18),
                            "comments": .int(4),
                            "reposts": .int(2),
                            "liked": .bool(false),
                            "isSponsored": .bool(false),
                        ])
                    ])
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "items": .array([
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000003"),
                            "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000003/"),
                            "authorName": .string("Grace Hopper"),
                            "authorHandle": .string("grace-hopper"),
                            "authorHeadline": .string("Compiler Architect"),
                            "authorUrl": .string("https://www.linkedin.com/in/grace-hopper"),
                            "connectionDegree": .string("1st"),
                            "relativeTime": .string("2h"),
                            "text": .string("Debugging compiler diagnostics in real time."),
                            "mediaKind": .string("text"),
                            "media": .array([]),
                            "likes": .int(18),
                            "comments": .int(4),
                            "reposts": .int(2),
                            "liked": .bool(false),
                            "isSponsored": .bool(false),
                        ])
                    ])
                ])
            ),
        ]
    )

    // MARK: - 15. linkedin.post.read@1

    public static let linkedInPostReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.post.read@1"),
            summary: "Read a single LinkedIn post and its comments by activity, ugcPost, or share URN.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/feed/update/{{postUrn}}/",
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "postUrn",
                    type: .string,
                    required: true,
                    summary: "LinkedIn post URN (for example urn:li:activity:7000000000000000001)."
                ),
                CapabilityParamSpec(
                    name: "maxComments",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of comments to include (0 omits comments).",
                    defaultValue: .int(25)
                ),
            ],
            rung1: Rung1Spec(
                warmFetchEnabled: true,
                cookieMirrors: linkedInCookieMirrors
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "main [data-testid='expandable-text-box'], main button[aria-label^='Reaction button state:']"),
                    settleMs: 300,
                    timeoutMs: 10_000
                )
            ],
            rung2DomExtractorJS: linkedInPostDomExtractorJS
        ),
        moduleSource: linkedInPostReadModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "warm_fetch_post_and_comments",
                mode: "project_network",
                params: ["postUrn": .string("urn:li:activity:7000000000000000001"), "maxComments": .int(10)],
                rawPayload: linkedInPostVoyagerFixtureInput,
                expectedInspectedCount: 2,
                expectedOutput: .object([
                    "post": .object([
                        "activityUrn": .string("urn:li:activity:7000000000000000001"),
                        "url": .string("https://www.linkedin.com/posts/ada-lovelace_launching-v2-activity-7000000000000000001"),
                        "authorName": .string("Ada Lovelace"),
                        "authorHandle": .string("ada-lovelace"),
                        "authorHeadline": .string("Founder at Example Systems"),
                        "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                        "connectionDegree": .string("1st"),
                        "relativeTime": .string("6d"),
                        "text": .string("Excited to share that we launched Example Systems v2 today."),
                        "mediaKind": .string("text"),
                        "media": .array([]),
                        "likes": .int(64),
                        "comments": .int(14),
                        "reposts": .int(3),
                        "liked": .bool(false),
                        "isSponsored": .bool(false),
                    ]),
                    "comments": .array([
                        .object([
                            "commentUrn": .string("urn:li:fsd_comment:(7000000000000000201,urn:li:ugcPost:7000000000000000101)"),
                            "authorName": .string("Grace Hopper"),
                            "authorHandle": .string("grace-hopper"),
                            "authorHeadline": .string("Principal Engineer"),
                            "authorUrl": .string("https://www.linkedin.com/in/grace-hopper"),
                            "text": .string("Congratulations on the launch!"),
                            "createdAt": .int(1700000000000),
                            "isAuthor": .bool(false),
                        ])
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "build_fetch_post_urn_route",
                mode: "build_fetch",
                params: ["postUrn": .string("urn:li:activity:7000000000000000001")],
                rawPayload: .object(["origin": .string(linkedInOrigin)]),
                expectedOutput: .object([
                    "path": .string("/voyager/api/feed/updates/urn%3Ali%3Aactivity%3A7000000000000000001"),
                    "method": .string("GET"),
                    "headers": .object([
                        "accept": .string("application/vnd.linkedin.normalized+json+2.1"),
                        "x-restli-protocol-version": .string("2.0.0"),
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "dom_fallback_post_detail",
                mode: "project_dom",
                params: ["postUrn": .string("urn:li:activity:7000000000000000001"), "maxComments": .int(10)],
                rawPayload: .object([
                    "post": .object([
                        "activityUrn": .string("urn:li:activity:7000000000000000001"),
                        "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000001/"),
                        "authorName": .string("Ada Lovelace"),
                        "authorHandle": .string("ada-lovelace"),
                        "authorHeadline": .string("Founder at Example Systems"),
                        "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                        "connectionDegree": .string("1st"),
                        "relativeTime": .string("6d"),
                        "text": .string("Excited to share that we launched Example Systems v2 today."),
                        "mediaKind": .string("text"),
                        "media": .array([]),
                        "likes": .int(64),
                        "comments": .int(14),
                        "reposts": .int(3),
                        "liked": .bool(false),
                        "isSponsored": .bool(false),
                    ]),
                    "comments": .array([
                        .object([
                            "commentUrn": .string(""),
                            "authorName": .string("Grace Hopper"),
                            "authorHandle": .string("grace-hopper"),
                            "authorHeadline": .string("Principal Engineer"),
                            "authorUrl": .string("https://www.linkedin.com/in/grace-hopper"),
                            "text": .string("Congratulations on the launch!"),
                            "createdAt": .null,
                            "isAuthor": .bool(false),
                        ])
                    ]),
                ]),
                expectedInspectedCount: 2,
                expectedOutput: .object([
                    "post": .object([
                        "activityUrn": .string("urn:li:activity:7000000000000000001"),
                        "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000001/"),
                        "authorName": .string("Ada Lovelace"),
                        "authorHandle": .string("ada-lovelace"),
                        "authorHeadline": .string("Founder at Example Systems"),
                        "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                        "connectionDegree": .string("1st"),
                        "relativeTime": .string("6d"),
                        "text": .string("Excited to share that we launched Example Systems v2 today."),
                        "mediaKind": .string("text"),
                        "media": .array([]),
                        "likes": .int(64),
                        "comments": .int(14),
                        "reposts": .int(3),
                        "liked": .bool(false),
                        "isSponsored": .bool(false),
                    ]),
                    "comments": .array([
                        .object([
                            "commentUrn": .string(""),
                            "authorName": .string("Grace Hopper"),
                            "authorHandle": .string("grace-hopper"),
                            "authorHeadline": .string("Principal Engineer"),
                            "authorUrl": .string("https://www.linkedin.com/in/grace-hopper"),
                            "text": .string("Congratulations on the launch!"),
                            "createdAt": .null,
                            "isAuthor": .bool(false),
                        ])
                    ]),
                ])
            ),
        ]
    )

    // MARK: - 16. linkedin.profile.read@1

    public static let linkedInProfileReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.profile.read@1"),
            summary: "Read a LinkedIn member profile overview or recent activity posts by public handle.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/in/{{handle}}/",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "posts",
                    pathTemplate: "/in/{{handle}}/recent-activity/all/"
                )
            ],
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "handle",
                    type: .string,
                    required: true,
                    summary: "LinkedIn public profile handle without /in/ (for example ada-lovelace)."
                ),
                CapabilityParamSpec(
                    name: "tab",
                    type: .string,
                    required: false,
                    summary: "Profile section to read: overview or posts.",
                    defaultValue: .string("overview")
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of recent activity posts to return when tab is posts.",
                    defaultValue: .int(20)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations when reading recent activity posts.",
                    defaultValue: .int(2)
                ),
            ],
            rung1: Rung1Spec(
                warmFetchEnabled: true,
                cookieMirrors: linkedInCookieMirrors
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "main h1, main section, main [role='listitem']"),
                    settleMs: 350,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .scroll,
                    paramName: "scrollPages",
                    value: "down",
                    count: 2,
                    pages: 1.5,
                    settleMs: 600,
                    whenParam: "tab",
                    whenEquals: "posts"
                ),
            ],
            rung2DomExtractorJS: linkedInProfileDomExtractorJS
        ),
        moduleSource: linkedInProfileReadModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "warm_fetch_profile_overview_redacts_private_fields",
                mode: "project_network",
                params: ["handle": .string("ada-lovelace"), "tab": .string("overview")],
                rawPayload: .array([
                    .object([
                        "url": .string("https://www.linkedin.com/voyager/api/identity/dash/profiles?q=memberIdentity&memberIdentity=ada-lovelace"),
                        "status": .int(200),
                        "body": .object([
                            "included": .array([
                                .object([
                                    "$type": .string("com.linkedin.voyager.identity.shared.MiniProfile"),
                                    "publicIdentifier": .string("unrelated-viewer"),
                                    "firstName": .string("Other"),
                                    "lastName": .string("Member"),
                                ]),
                                .object([
                                    "$type": .string("com.linkedin.voyager.dash.identity.profile.Profile"),
                                    "entityUrn": .string("urn:li:fsd_profile:ACoAAEXAMPLE"),
                                    "publicIdentifier": .string("ada-lovelace"),
                                    "firstName": .string("Ada"),
                                    "lastName": .string("Lovelace"),
                                    "headline": .string("Founder at Example Systems"),
                                    "summary": .string("Building deterministic developer tools."),
                                    "creatorWebsite": .object([
                                        "text": .string("example.dev  ")
                                    ]),
                                    "displayBadges": .array([
                                        .object(["badgeType": .string("VERIFIED_PROFILE")])
                                    ]),
                                    "emailAddress": .object(["emailAddress": .string("private@example.com")]),
                                    "birthDateOn": .object(["year": .int(1990), "month": .int(10), "day": .int(11)]),
                                ]),
                            ])
                        ]),
                    ])
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "tab": .string("overview"),
                    "profile": .object([
                        "handle": .string("ada-lovelace"),
                        "name": .string("Ada Lovelace"),
                        "firstName": .string("Ada"),
                        "lastName": .string("Lovelace"),
                        "headline": .string("Founder at Example Systems"),
                        "summary": .string("Building deterministic developer tools."),
                        "website": .string("example.dev"),
                        "verified": .bool(true),
                        "url": .string("https://www.linkedin.com/in/ada-lovelace/"),
                    ]),
                    "items": .array([]),
                ])
            ),
            CapabilityFixture(
                name: "build_fetch_skips_warm_fetch_on_posts_tab",
                mode: "build_fetch",
                params: ["handle": .string("ada-lovelace"), "tab": .string("posts")],
                rawPayload: .object(["origin": .string(linkedInOrigin)]),
                expectedOutput: .object(["ok": .bool(false)])
            ),
            CapabilityFixture(
                name: "dom_profile_recent_posts",
                mode: "project_dom",
                params: ["handle": .string("ada-lovelace"), "tab": .string("posts"), "maxItems": .int(5)],
                rawPayload: .object([
                    "tab": .string("posts"),
                    "profile": .object([
                        "handle": .string("ada-lovelace"),
                        "name": .string("Ada Lovelace"),
                        "headline": .string("Founder at Example Systems"),
                        "url": .string("https://www.linkedin.com/in/ada-lovelace/"),
                    ]),
                    "items": .array([
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000003"),
                            "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000003/"),
                            "authorName": .string("Ada Lovelace"),
                            "authorHandle": .string("ada-lovelace"),
                            "authorHeadline": .string("Founder at Example Systems"),
                            "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                            "connectionDegree": .string("1st"),
                            "relativeTime": .string("1h"),
                            "text": .string("Shipping reliable site capabilities for LinkedIn."),
                            "mediaKind": .string("text"),
                            "media": .array([]),
                            "likes": .int(12),
                            "comments": .int(2),
                            "reposts": .int(1),
                            "liked": .bool(false),
                            "isSponsored": .bool(false),
                        ])
                    ]),
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "tab": .string("posts"),
                    "profile": .object([
                        "handle": .string("ada-lovelace"),
                        "name": .string("Ada Lovelace"),
                        "headline": .string("Founder at Example Systems"),
                        "url": .string("https://www.linkedin.com/in/ada-lovelace/"),
                    ]),
                    "items": .array([
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000003"),
                            "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000003/"),
                            "authorName": .string("Ada Lovelace"),
                            "authorHandle": .string("ada-lovelace"),
                            "authorHeadline": .string("Founder at Example Systems"),
                            "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                            "connectionDegree": .string("1st"),
                            "relativeTime": .string("1h"),
                            "text": .string("Shipping reliable site capabilities for LinkedIn."),
                            "mediaKind": .string("text"),
                            "media": .array([]),
                            "likes": .int(12),
                            "comments": .int(2),
                            "reposts": .int(1),
                            "liked": .bool(false),
                            "isSponsored": .bool(false),
                        ])
                    ]),
                ])
            ),
        ]
    )

    // MARK: - 17. linkedin.search.read@1

    public static let linkedInSearchReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.search.read@1"),
            summary: "Search LinkedIn posts or people by keyword across Flagship Web search results.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/search/results/content/?keywords={{query}}",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "people",
                    pathTemplate: "/search/results/people/?keywords={{query}}"
                )
            ],
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "query",
                    type: .string,
                    required: true,
                    summary: "Search query string for LinkedIn."
                ),
                CapabilityParamSpec(
                    name: "tab",
                    type: .string,
                    required: false,
                    summary: "Search result tab: posts or people.",
                    defaultValue: .string("posts")
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of search results to return.",
                    defaultValue: .int(20)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations to load additional search results.",
                    defaultValue: .int(2)
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "main [data-testid='lazy-column'], main [role='listitem']"),
                    settleMs: 500,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .scroll,
                    paramName: "scrollPages",
                    value: "down",
                    count: 2,
                    pages: 1.5,
                    settleMs: 600
                ),
            ],
            rung2DomExtractorJS: linkedInSearchDomExtractorJS
        ),
        moduleSource: linkedInSearchReadModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "dom_search_posts",
                mode: "project_dom",
                params: ["query": .string("rust systems"), "tab": .string("posts"), "maxItems": .int(10)],
                rawPayload: .object([
                    "tab": .string("posts"),
                    "containerFound": .bool(true),
                    "items": .array([
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000001"),
                            "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000001/"),
                            "authorName": .string("Ada Lovelace"),
                            "authorHandle": .string("ada-lovelace"),
                            "authorHeadline": .string("Founder at Example Systems"),
                            "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                            "connectionDegree": .string("1st"),
                            "relativeTime": .string("3d"),
                            "text": .string("Writing deterministic Rust systems services."),
                            "likes": .int(31),
                            "comments": .int(4),
                        ])
                    ]),
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "query": .string("rust systems"),
                    "tab": .string("posts"),
                    "items": .array([
                        .object([
                            "activityUrn": .string("urn:li:activity:7000000000000000001"),
                            "url": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000001/"),
                            "authorName": .string("Ada Lovelace"),
                            "authorHandle": .string("ada-lovelace"),
                            "authorHeadline": .string("Founder at Example Systems"),
                            "authorUrl": .string("https://www.linkedin.com/in/ada-lovelace"),
                            "connectionDegree": .string("1st"),
                            "relativeTime": .string("3d"),
                            "text": .string("Writing deterministic Rust systems services."),
                            "likes": .int(31),
                            "comments": .int(4),
                        ])
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "dom_search_people",
                mode: "project_dom",
                params: ["query": .string("rust engineer"), "tab": .string("people"), "maxItems": .int(10)],
                rawPayload: .object([
                    "tab": .string("people"),
                    "containerFound": .bool(true),
                    "items": .array([
                        .object([
                            "handle": .string("grace-hopper"),
                            "name": .string("Grace Hopper"),
                            "degree": .string("2nd"),
                            "headline": .string("Staff Rust Engineer at Example Corp"),
                            "location": .string("San Francisco, CA"),
                            "profileUrl": .string("https://www.linkedin.com/in/grace-hopper/"),
                        ])
                    ]),
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "query": .string("rust engineer"),
                    "tab": .string("people"),
                    "items": .array([
                        .object([
                            "handle": .string("grace-hopper"),
                            "name": .string("Grace Hopper"),
                            "degree": .string("2nd"),
                            "headline": .string("Staff Rust Engineer at Example Corp"),
                            "location": .string("San Francisco, CA"),
                            "profileUrl": .string("https://www.linkedin.com/in/grace-hopper/"),
                        ])
                    ]),
                ])
            ),
        ]
    )

    // MARK: - 18. linkedin.notifications.read@1

    public static let linkedInNotificationsReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.notifications.read@1"),
            summary: "Read LinkedIn notifications including post interactions, mentions, and network activity.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/notifications/",
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of notifications to return.",
                    defaultValue: .int(20)
                ),
                CapabilityParamSpec(
                    name: "unreadOnly",
                    type: .boolean,
                    required: false,
                    summary: "Return only unread notifications when true.",
                    defaultValue: .bool(false)
                ),
                CapabilityParamSpec(
                    name: "scrollPages",
                    type: .integer,
                    required: false,
                    summary: "Scroll iterations when falling back to Flagship DOM extraction.",
                    defaultValue: .int(1)
                ),
            ],
            rung1: Rung1Spec(
                warmFetchEnabled: true,
                cookieMirrors: linkedInCookieMirrors
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "main [data-testid='lazy-column'] a[href]"),
                    settleMs: 350,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .scroll,
                    paramName: "scrollPages",
                    value: "down",
                    count: 1,
                    pages: 1.2,
                    settleMs: 500
                ),
            ],
            rung2DomExtractorJS: linkedInNotificationsDomExtractorJS
        ),
        moduleSource: linkedInNotificationsReadModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "warm_fetch_notifications",
                mode: "project_network",
                params: ["maxItems": .int(10), "unreadOnly": .bool(false)],
                rawPayload: linkedInNotificationsVoyagerFixtureInput,
                expectedInspectedCount: 2,
                expectedOutput: .object([
                    "items": .array([
                        .object([
                            "entityUrn": .string("urn:li:fsd_notificationCard:(COMMENT_ON_UPDATE,urn:li:uniqueSuffix:1)"),
                            "category": .string("COMMENT_ON_UPDATE"),
                            "headline": .string("Grace Hopper commented on your post: Great write-up!"),
                            "actorHandle": .string("grace-hopper"),
                            "publishedAt": .int(1700000120000),
                            "read": .bool(false),
                            "url": .string("https://www.linkedin.com/in/grace-hopper"),
                        ]),
                        .object([
                            "entityUrn": .string("urn:li:fsd_notificationCard:(SHARED_BY_YOUR_NETWORK,urn:li:uniqueSuffix:2)"),
                            "category": .string("SHARED_BY_YOUR_NETWORK"),
                            "headline": .string("Alan Turing shared a post about deterministic tests."),
                            "actorHandle": .string("alan-turing"),
                            "publishedAt": .int(1700000060000),
                            "read": .bool(true),
                            "url": .string("https://www.linkedin.com/in/alan-turing"),
                        ]),
                    ])
                ])
            ),
            CapabilityFixture(
                name: "warm_fetch_notifications_unread_only",
                mode: "project_network",
                params: ["maxItems": .int(10), "unreadOnly": .bool(true)],
                rawPayload: linkedInNotificationsVoyagerFixtureInput,
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "items": .array([
                        .object([
                            "entityUrn": .string("urn:li:fsd_notificationCard:(COMMENT_ON_UPDATE,urn:li:uniqueSuffix:1)"),
                            "category": .string("COMMENT_ON_UPDATE"),
                            "headline": .string("Grace Hopper commented on your post: Great write-up!"),
                            "actorHandle": .string("grace-hopper"),
                            "publishedAt": .int(1700000120000),
                            "read": .bool(false),
                            "url": .string("https://www.linkedin.com/in/grace-hopper"),
                        ])
                    ])
                ])
            ),
        ]
    )

    // MARK: - 19. linkedin.post.create@1

    public static let linkedInPostCreateV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.post.create@1"),
            summary: "Publish a new post on LinkedIn with optional local image or video attachments after explicit confirmation.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/feed/foryou/",
            safety: .writeConfirmed,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Body text to publish in the LinkedIn post (may be empty only when attaching local media; max 3000 characters)."
                )
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "[data-view-name='share-sharebox-focus'], [role='button'][aria-label='Start a post']"),
                    settleMs: 200,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(cssSelector: "[data-view-name='share-sharebox-focus'], [role='button'][aria-label='Start a post']"),
                    settleMs: 700
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "textbox", scopeSelector: "dialog[data-testid='dialog']"),
                    settleMs: 250,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(role: "textbox", scopeSelector: "dialog[data-testid='dialog']"),
                    paramName: "text",
                    settleMs: 350,
                    whenParam: "text"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[data-view-name='share-sharebox-bottom-bar-media'], button[aria-label='Media']",
                        scopeSelector: "dialog[data-testid='dialog']"
                    ),
                    settleMs: 800,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        role: "button",
                        name: "Upload from computer",
                        scopeSelector: "dialog[data-testid='dialog']"
                    ),
                    settleMs: 250,
                    timeoutMs: 10_000,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        role: "button",
                        name: "Upload from computer",
                        scopeSelector: "dialog[data-testid='dialog']"
                    ),
                    settleMs: 1200,
                    onlyWhenAttachmentsPresent: true,
                    suppressFilePicker: true
                ),
                CapabilityUIStep(
                    kind: .attachFiles,
                    locator: SemanticLocator(
                        cssSelector: "input[type='file']",
                        scopeSelector: "dialog[data-testid='dialog']"
                    ),
                    value: "dialog[data-testid='dialog'] img[src^='blob:'], dialog[data-testid='dialog'] video",
                    settleMs: 500,
                    timeoutMs: 25_000,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        role: "button",
                        name: "Next",
                        scopeSelector: "dialog[data-testid='dialog']"
                    ),
                    settleMs: 150,
                    timeoutMs: 10_000,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        role: "button",
                        name: "Next",
                        scopeSelector: "dialog[data-testid='dialog']"
                    ),
                    settleMs: 900,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "button[data-view-name='share-post']:not([disabled]):not([aria-disabled='true'])",
                        scopeSelector: "dialog[data-testid='dialog']"
                    ),
                    settleMs: 200,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[data-view-name='share-post']:not([disabled]):not([aria-disabled='true'])",
                        scopeSelector: "dialog[data-testid='dialog']"
                    ),
                    settleMs: 1500
                ),
            ],
            writePreflightDomJS: linkedInPostCreatePreflightDomJS,
            writeReadbackDomJS: linkedInComposerReadbackDomJS,
            allowsAttachments: true
        ),
        moduleSource: linkedInPostCreateModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "preflight_ready",
                mode: "verify_preflight",
                params: ["text": .string("Sharing our engineering update.")],
                rawPayload: .object([
                    "dom": .object(["shareTriggerFound": .bool(true), "shareTriggerDisabled": .bool(false)]),
                    "attachmentCount": .int(0),
                ]),
                expectedOutput: .object(["ok": .bool(true)])
            ),
            CapabilityFixture(
                name: "preflight_rejects_empty_text",
                mode: "verify_preflight",
                params: ["text": .string("   ")],
                rawPayload: .object([
                    "dom": .object(["shareTriggerFound": .bool(true), "shareTriggerDisabled": .bool(false)]),
                    "attachmentCount": .int(0),
                ]),
                expectedOutput: .object(["ok": .bool(false), "reason": .string("Post text must not be empty.")])
            ),
            CapabilityFixture(
                name: "readback_applied_when_dialog_closes",
                mode: "verify_readback",
                params: ["text": .string("Sharing our engineering update.")],
                rawPayload: .object([
                    "dom": .object([
                        "composerOpen": .bool(false),
                        "successToast": .bool(true),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object(["text": .string("Sharing our engineering update.")]),
                ])
            ),
            CapabilityFixture(
                name: "readback_absent_on_error_alert_with_composer_open",
                mode: "verify_readback",
                params: ["text": .string("Sharing our engineering update.")],
                rawPayload: .object([
                    "dom": .object([
                        "composerOpen": .bool(true),
                        "successToast": .bool(false),
                        "errorAlert": .string("Something went wrong. Please try again."),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("absent"),
                    "output": .null,
                    "reason": .string("Something went wrong. Please try again."),
                ])
            ),
        ]
    )

    // MARK: - 20. linkedin.comment.create@1

    public static let linkedInCommentCreateV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.comment.create@1"),
            summary: "Post a comment on a LinkedIn update after explicit confirmation.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/feed/update/{{postUrn}}/",
            safety: .writeConfirmed,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "postUrn",
                    type: .string,
                    required: true,
                    summary: "Target LinkedIn post URN (for example urn:li:activity:7000000000000000001)."
                ),
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Comment text to publish (1 to 1250 characters)."
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        role: "textbox",
                        ariaLabel: "Text editor for creating comment",
                        scopeSelector: "main"
                    ),
                    settleMs: 200,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        role: "textbox",
                        ariaLabel: "Text editor for creating comment",
                        scopeSelector: "main"
                    ),
                    settleMs: 250
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        role: "textbox",
                        ariaLabel: "Text editor for creating comment",
                        scopeSelector: "main"
                    ),
                    paramName: "text",
                    settleMs: 500
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "button[data-view-name='comment-post']:not([disabled]):not([aria-disabled='true'])",
                        scopeSelector: "main"
                    ),
                    settleMs: 200,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[data-view-name='comment-post']:not([disabled]):not([aria-disabled='true'])",
                        scopeSelector: "main"
                    ),
                    settleMs: 1500
                ),
            ],
            writePreflightDomJS: linkedInCommentPreflightDomJS,
            writeReadbackDomJS: linkedInCommentReadbackDomJS
        ),
        moduleSource: linkedInCommentCreateModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "preflight_ready",
                mode: "verify_preflight",
                params: [
                    "postUrn": .string("urn:li:activity:7000000000000000001"),
                    "text": .string("Helpful breakdown."),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesUrn": .bool(true),
                        "focalFound": .bool(true),
                        "editorFound": .bool(true),
                        "editorDisabled": .bool(false),
                    ])
                ]),
                expectedOutput: .object(["ok": .bool(true)])
            ),
            CapabilityFixture(
                name: "preflight_rejects_invalid_urn",
                mode: "verify_preflight",
                params: [
                    "postUrn": .string("../invalid"),
                    "text": .string("Helpful breakdown."),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesUrn": .bool(true),
                        "focalFound": .bool(true),
                        "editorFound": .bool(true),
                        "editorDisabled": .bool(false),
                    ])
                ]),
                expectedOutput: .object(["ok": .bool(false), "reason": .string("postUrn must be a valid LinkedIn activity, ugcPost, or share URN.")])
            ),
            CapabilityFixture(
                name: "readback_applied_when_comment_clears_and_renders",
                mode: "verify_readback",
                params: [
                    "postUrn": .string("urn:li:activity:7000000000000000001"),
                    "text": .string("Helpful breakdown."),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "editorPresent": .bool(true),
                        "editorCleared": .bool(true),
                        "snippetMatched": .bool(true),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object([
                        "postUrn": .string("urn:li:activity:7000000000000000001"),
                        "text": .string("Helpful breakdown."),
                    ]),
                ])
            ),
        ]
    )

    // MARK: - 21. linkedin.post.repost@1

    public static let linkedInPostRepostV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.post.repost@1"),
            summary: "Repost a LinkedIn post with your own commentary after explicit confirmation.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/feed/update/{{postUrn}}/",
            safety: .writeConfirmed,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "postUrn",
                    type: .string,
                    required: true,
                    summary: "Target LinkedIn post URN to repost with thoughts."
                ),
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Commentary text to include with the repost (1 to 3000 characters)."
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "button", ariaLabel: "Repost", scopeSelector: "main"),
                    settleMs: 200,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "button", ariaLabel: "Repost", scopeSelector: "main"),
                    settleMs: 600
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "button", name: "Repost with thoughts"),
                    settleMs: 200,
                    timeoutMs: 8_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "button", name: "Repost with thoughts"),
                    settleMs: 900
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "textbox", scopeSelector: "dialog[data-testid='dialog']"),
                    settleMs: 250,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(role: "textbox", scopeSelector: "dialog[data-testid='dialog']"),
                    paramName: "text",
                    settleMs: 350
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "button", name: "Repost", scopeSelector: "dialog[data-testid='dialog']"),
                    settleMs: 200,
                    timeoutMs: 8_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "button", name: "Repost", scopeSelector: "dialog[data-testid='dialog']"),
                    settleMs: 1500
                ),
            ],
            writePreflightDomJS: linkedInRepostPreflightDomJS,
            writeReadbackDomJS: linkedInComposerReadbackDomJS
        ),
        moduleSource: linkedInPostRepostModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "preflight_ready",
                mode: "verify_preflight",
                params: [
                    "postUrn": .string("urn:li:activity:7000000000000000001"),
                    "text": .string("Adding context for builders."),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesUrn": .bool(true),
                        "focalFound": .bool(true),
                        "repostFound": .bool(true),
                        "repostDisabled": .bool(false),
                    ])
                ]),
                expectedOutput: .object(["ok": .bool(true)])
            ),
            CapabilityFixture(
                name: "readback_applied",
                mode: "verify_readback",
                params: [
                    "postUrn": .string("urn:li:activity:7000000000000000001"),
                    "text": .string("Adding context for builders."),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "composerOpen": .bool(false),
                        "successToast": .bool(true),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object([
                        "postUrn": .string("urn:li:activity:7000000000000000001"),
                        "text": .string("Adding context for builders."),
                    ]),
                ])
            ),
        ]
    )

    // MARK: - 22. linkedin.post.engage@1

    public static let linkedInPostEngageV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.post.engage@1"),
            summary: "Like, unlike, instantly repost, save, or unsave a LinkedIn post after explicit confirmation.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/feed/update/{{postUrn}}/",
            safety: .writeConfirmed,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "postUrn",
                    type: .string,
                    required: true,
                    summary: "Target LinkedIn post URN."
                ),
                CapabilityParamSpec(
                    name: "action",
                    type: .string,
                    required: true,
                    summary: "Engagement action: like, unlike, repost, save, or unsave."
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Reaction button state:'][aria-label*='no reaction']",
                        scopeSelector: "main"
                    ),
                    settleMs: 150,
                    timeoutMs: 10_000,
                    whenParam: "action",
                    whenEquals: "like"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Reaction button state:'][aria-label*='no reaction']",
                        scopeSelector: "main"
                    ),
                    settleMs: 900,
                    whenParam: "action",
                    whenEquals: "like"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Reaction button state:']:not([aria-label*='no reaction'])",
                        scopeSelector: "main"
                    ),
                    settleMs: 150,
                    timeoutMs: 10_000,
                    whenParam: "action",
                    whenEquals: "unlike"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Reaction button state:']:not([aria-label*='no reaction'])",
                        scopeSelector: "main"
                    ),
                    settleMs: 900,
                    whenParam: "action",
                    whenEquals: "unlike"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "button", ariaLabel: "Repost", scopeSelector: "main"),
                    settleMs: 150,
                    timeoutMs: 10_000,
                    whenParam: "action",
                    whenEquals: "repost"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "button", ariaLabel: "Repost", scopeSelector: "main"),
                    settleMs: 600,
                    whenParam: "action",
                    whenEquals: "repost"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "button", name: "Repost instantly"),
                    settleMs: 150,
                    timeoutMs: 8_000,
                    whenParam: "action",
                    whenEquals: "repost"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "button", name: "Repost instantly"),
                    settleMs: 1200,
                    whenParam: "action",
                    whenEquals: "repost"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Open control menu for post by']",
                        scopeSelector: "main"
                    ),
                    settleMs: 150,
                    timeoutMs: 10_000,
                    whenParam: "action",
                    whenEquals: "save"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Open control menu for post by']",
                        scopeSelector: "main"
                    ),
                    settleMs: 600,
                    whenParam: "action",
                    whenEquals: "save"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "menuitem", name: "Save"),
                    settleMs: 150,
                    timeoutMs: 8_000,
                    whenParam: "action",
                    whenEquals: "save"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "menuitem", name: "Save"),
                    settleMs: 1000,
                    whenParam: "action",
                    whenEquals: "save"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Open control menu for post by']",
                        scopeSelector: "main"
                    ),
                    settleMs: 150,
                    timeoutMs: 10_000,
                    whenParam: "action",
                    whenEquals: "unsave"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Open control menu for post by']",
                        scopeSelector: "main"
                    ),
                    settleMs: 600,
                    whenParam: "action",
                    whenEquals: "unsave"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "menuitem", name: "Unsave"),
                    settleMs: 150,
                    timeoutMs: 8_000,
                    whenParam: "action",
                    whenEquals: "unsave"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "menuitem", name: "Unsave"),
                    settleMs: 1000,
                    whenParam: "action",
                    whenEquals: "unsave"
                ),
            ],
            writePreflightDomJS: linkedInEngageStateDomJS,
            writeReadbackDomJS: linkedInEngageStateDomJS
        ),
        moduleSource: linkedInPostEngageModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "preflight_blocks_already_liked",
                mode: "verify_preflight",
                params: [
                    "postUrn": .string("urn:li:activity:7000000000000000001"),
                    "action": .string("like"),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesUrn": .bool(true),
                        "focalFound": .bool(true),
                        "reactionFound": .bool(true),
                        "reactionDisabled": .bool(false),
                        "isLiked": .bool(true),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Post is already reacted to."),
                ])
            ),
            CapabilityFixture(
                name: "preflight_allows_save_when_not_saved",
                mode: "verify_preflight",
                params: [
                    "postUrn": .string("urn:li:activity:7000000000000000001"),
                    "action": .string("save"),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesUrn": .bool(true),
                        "focalFound": .bool(true),
                        "hasSave": .bool(true),
                        "hasUnsave": .bool(false),
                    ])
                ]),
                expectedOutput: .object(["ok": .bool(true)])
            ),
            CapabilityFixture(
                name: "readback_confirms_like_applied",
                mode: "verify_readback",
                params: [
                    "postUrn": .string("urn:li:activity:7000000000000000001"),
                    "action": .string("like"),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "focalFound": .bool(true),
                        "isLiked": .bool(true),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object([
                        "postUrn": .string("urn:li:activity:7000000000000000001"),
                        "action": .string("like"),
                    ]),
                ])
            ),
        ]
    )

    // MARK: - 23. linkedin.post.delete@1

    public static let linkedInPostDeleteV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.post.delete@1"),
            summary: "Delete one of your own LinkedIn posts after verifying ownership and receiving explicit confirmation.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/feed/update/{{postUrn}}/",
            safety: .writeConfirmed,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "postUrn",
                    type: .string,
                    required: true,
                    summary: "URN of your own LinkedIn post to delete."
                )
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Open control menu for post by']",
                        scopeSelector: "main"
                    ),
                    settleMs: 150,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label^='Open control menu for post by']",
                        scopeSelector: "main"
                    ),
                    settleMs: 600
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(role: "menuitem", name: "Delete post"),
                    settleMs: 150,
                    timeoutMs: 8_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(role: "menuitem", name: "Delete post"),
                    settleMs: 700
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        role: "button",
                        name: "Delete",
                        scopeSelector: "dialog[data-testid='dialog'], [role='dialog']"
                    ),
                    settleMs: 150,
                    timeoutMs: 8_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        role: "button",
                        name: "Delete",
                        scopeSelector: "dialog[data-testid='dialog'], [role='dialog']"
                    ),
                    settleMs: 1500
                ),
            ],
            writePreflightDomJS: linkedInDeletePreflightDomJS,
            writeReadbackDomJS: linkedInDeleteReadbackDomJS
        ),
        moduleSource: linkedInPostDeleteModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "preflight_allows_own_post",
                mode: "verify_preflight",
                params: ["postUrn": .string("urn:li:activity:7000000000000000001")],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesUrn": .bool(true),
                        "focalFound": .bool(true),
                        "viewerHandle": .string("ada-lovelace"),
                        "authorHandle": .string("ada-lovelace"),
                        "hasYouMarker": .bool(true),
                        "hasDeleteMenuItem": .bool(true),
                    ])
                ]),
                expectedOutput: .object(["ok": .bool(true)])
            ),
            CapabilityFixture(
                name: "preflight_blocks_other_authors_post",
                mode: "verify_preflight",
                params: ["postUrn": .string("urn:li:activity:7000000000000000002")],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesUrn": .bool(true),
                        "focalFound": .bool(true),
                        "viewerHandle": .string("ada-lovelace"),
                        "authorHandle": .string("grace-hopper"),
                        "hasYouMarker": .bool(false),
                        "hasDeleteMenuItem": .bool(false),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Refusing to delete post not owned by the active viewer."),
                ])
            ),
            CapabilityFixture(
                name: "readback_keeps_unknown_if_post_still_present",
                mode: "verify_readback",
                params: ["postUrn": .string("urn:li:activity:7000000000000000001")],
                rawPayload: .object([
                    "dom": .object([
                        "postStillPresent": .bool(true),
                        "navigatedAway": .bool(true),
                        "deletedToast": .bool(false),
                        "notFoundBanner": .bool(false),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("unknown"),
                    "output": .null,
                    "reason": .string("Post controls remained visible after delete confirmation."),
                ])
            ),
            CapabilityFixture(
                name: "readback_applied_when_post_removed",
                mode: "verify_readback",
                params: ["postUrn": .string("urn:li:activity:7000000000000000001")],
                rawPayload: .object([
                    "dom": .object([
                        "postStillPresent": .bool(false),
                        "navigatedAway": .bool(false),
                        "deletedToast": .bool(true),
                        "notFoundBanner": .bool(false),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object([
                        "postUrn": .string("urn:li:activity:7000000000000000001"),
                        "deleted": .bool(true),
                    ]),
                ])
            ),
        ]
    )

    // MARK: - Shared LinkedIn QuickJS Helpers

    private static let linkedInSharedHelpersJS = #"""
    function liClean(text) {
      return String(text == null ? '' : text).replace(/\s+/g, ' ').trim();
    }

    function liRawTrimmedLength(text) {
      return String(text == null ? '' : text).trim().length;
    }

    function liValidPostUrn(raw) {
      const s = String(raw == null ? '' : raw).trim();
      if (/^urn:li:(activity|ugcPost|share):[0-9]{5,24}$/.test(s)) return s;
      return null;
    }

    function liNormalizeHandle(raw) {
      let s = String(raw == null ? '' : raw).trim();
      s = s.replace(/^https?:\/\/(?:www\.)?linkedin\.com\/(?:in|company|showcase)\//i, '');
      s = s.replace(/^\/?(?:in|company|showcase)\//i, '');
      s = s.replace(/^@+/, '');
      s = s.split(/[/?#]/)[0].trim();
      if (!/^[A-Za-z0-9._-]{1,120}$/.test(s)) return '';
      return s;
    }

    function liHandleFromUrl(url) {
      const s = String(url == null ? '' : url);
      const m = s.match(/\/(?:in|company|showcase)\/([^/?#]+)/i);
      if (!m) return '';
      try {
        return decodeURIComponent(m[1]);
      } catch (_) {
        return m[1];
      }
    }

    function liCleanAuthorUrl(url) {
      const s = String(url == null ? '' : url).trim();
      if (!s) return '';
      const q = s.indexOf('?');
      const base = q >= 0 ? s.slice(0, q) : s;
      return base.replace(/\/+$/, '');
    }

    function liExtractActivityUrn(raw) {
      const s = String(raw == null ? '' : raw);
      const m = s.match(/urn:li:(?:activity|ugcPost|share):[0-9]+/);
      return m ? m[0] : '';
    }

    function liIndexIncluded(included) {
      const map = Object.create(null);
      if (!Array.isArray(included)) return map;
      for (const item of included) {
        if (!item || typeof item !== 'object') continue;
        if (typeof item.entityUrn === 'string' && item.entityUrn) {
          map[item.entityUrn] = item;
        }
        if (typeof item.dashEntityUrn === 'string' && item.dashEntityUrn) {
          map[item.dashEntityUrn] = item;
        }
        if (typeof item.urn === 'string' && item.urn && !map[item.urn]) {
          map[item.urn] = item;
        }
      }
      return map;
    }

    function liTextModel(node) {
      if (!node) return '';
      if (typeof node === 'string') return liClean(node);
      if (typeof node.text === 'string') return liClean(node.text);
      if (node.text && typeof node.text.text === 'string') return liClean(node.text.text);
      return '';
    }

    function liCleanDegree(raw) {
      return liClean(raw).replace(/^[•·\-\s]+/, '').replace(/[•·\-\s]+$/, '').trim();
    }

    function liCleanRelativeTime(raw) {
      return liClean(raw).replace(/[•·]+/g, ' ').replace(/\s+/g, ' ').trim();
    }

    function liExtractVectorImage(imgModel) {
      if (!imgModel || typeof imgModel !== 'object') return null;
      const attrs = Array.isArray(imgModel.attributes) ? imgModel.attributes : [];
      let bestUrl = '';
      let bestW = 0;
      let bestH = 0;
      for (const attr of attrs) {
        const vi = attr && (attr.vectorImage || (attr.detailData && attr.detailData.vectorImage));
        if (!vi || typeof vi.rootUrl !== 'string' || !Array.isArray(vi.artifacts)) continue;
        for (const art of vi.artifacts) {
          if (!art || typeof art.fileIdentifyingUrlPathSegment !== 'string') continue;
          const w = Number(art.width || 0);
          const h = Number(art.height || 0);
          if (w * h >= bestW * bestH) {
            bestW = w;
            bestH = h;
            bestUrl = vi.rootUrl + art.fileIdentifyingUrlPathSegment;
          }
        }
      }
      if (!bestUrl) return null;
      const alt = typeof imgModel.accessibilityText === 'string' ? liClean(imgModel.accessibilityText) : '';
      return {
        type: 'image',
        url: bestUrl,
        altText: alt === 'No alternative text description for this image' ? '' : alt,
        width: bestW,
        height: bestH
      };
    }

    function liExtractUpdateV2(updateV2, byUrn, wrapper, depth) {
      if (!updateV2 || typeof updateV2 !== 'object') return null;
      const d = depth || 0;
      const meta = updateV2.updateMetadata || {};
      const actor = updateV2.actor || {};
      const rawUrn = meta.urn || (wrapper && wrapper.urn) || updateV2.entityUrn || updateV2.dashEntityUrn || '';
      const activityUrn = liExtractActivityUrn(rawUrn);
      const isSponsored = Boolean(
        (wrapper && wrapper.isSponsored === true)
        || String(updateV2.entityUrn || '').includes('sponsoredContent')
        || String(rawUrn).includes('sponsoredContent')
      );

      const shareUrl = updateV2.socialContent && typeof updateV2.socialContent.shareUrl === 'string'
        ? updateV2.socialContent.shareUrl
        : (wrapper && typeof wrapper.permalink === 'string'
          ? wrapper.permalink
          : (activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : ''));

      const actorUrl = actor.navigationContext && typeof actor.navigationContext.actionTarget === 'string'
        ? liCleanAuthorUrl(actor.navigationContext.actionTarget)
        : '';
      const authorHandle = liHandleFromUrl(actorUrl);
      const authorName = liTextModel(actor.name);
      const authorHeadline = liTextModel(actor.description);
      const connectionDegree = liCleanDegree(liTextModel(actor.supplementaryActorInfo));
      const relativeTime = liCleanRelativeTime(liTextModel(actor.subDescription));
      const text = liTextModel(updateV2.commentary);

      const media = [];
      let mediaKind = 'text';
      let article = null;
      const content = updateV2.content;
      if (content && typeof content === 'object') {
        const ctype = String(content.$type || '');
        if (Array.isArray(content.images)) {
          for (const im of content.images) {
            const parsed = liExtractVectorImage(im);
            if (parsed) media.push(parsed);
          }
          if (media.length > 0) mediaKind = 'image';
        }
        if (ctype.includes('Video')) {
          mediaKind = 'video';
          const thumb = liExtractVectorImage(content.thumbnail || content.firstFrame);
          if (thumb) media.push(Object.assign({}, thumb, { type: 'video' }));
        } else if (ctype.includes('Article') || content.title) {
          const artTitle = liTextModel(content.title);
          const artSub = liTextModel(content.subtitle);
          const artUrl = content.navigationContext && typeof content.navigationContext.actionTarget === 'string'
            ? content.navigationContext.actionTarget
            : '';
          if (artTitle || artUrl) {
            article = { title: artTitle, subtitle: artSub, url: artUrl };
            if (mediaKind === 'text') mediaKind = 'article';
          }
          const artImg = liExtractVectorImage(content.largeImage || content.image);
          if (artImg && media.length === 0) media.push(artImg);
        } else if (content.image && media.length === 0) {
          const singleImg = liExtractVectorImage(content.image);
          if (singleImg) {
            media.push(singleImg);
            if (mediaKind === 'text') mediaKind = 'image';
          }
        }
      }

      let socialDetail = null;
      if (typeof updateV2['*socialDetail'] === 'string') {
        socialDetail = byUrn[updateV2['*socialDetail']] || null;
      } else if (updateV2.socialDetail && typeof updateV2.socialDetail === 'object') {
        socialDetail = updateV2.socialDetail;
      }
      let counts = null;
      if (socialDetail && typeof socialDetail['*totalSocialActivityCounts'] === 'string') {
        counts = byUrn[socialDetail['*totalSocialActivityCounts']] || null;
      }
      if (!counts && activityUrn) {
        counts = byUrn['urn:li:fs_socialActivityCounts:' + activityUrn]
          || byUrn['urn:li:fsd_socialActivityCounts:' + activityUrn]
          || null;
      }
      const likes = Number((counts && counts.numLikes != null) ? counts.numLikes : (socialDetail && socialDetail.likes && socialDetail.likes.paging ? socialDetail.likes.paging.total : 0)) || 0;
      const comments = Number((counts && counts.numComments != null) ? counts.numComments : (socialDetail && socialDetail.comments && socialDetail.comments.paging ? socialDetail.comments.paging.total : 0)) || 0;
      const reposts = Number((counts && counts.numShares != null) ? counts.numShares : 0) || 0;
      const liked = Boolean((counts && counts.liked === true) || (socialDetail && socialDetail.liked === true));

      const out = {
        activityUrn,
        url: shareUrl,
        authorName,
        authorHandle,
        authorHeadline,
        authorUrl: actorUrl,
        connectionDegree,
        relativeTime,
        text,
        mediaKind,
        media,
        likes,
        comments,
        reposts,
        liked,
        isSponsored
      };
      if (article) out.article = article;

      if (d < 1) {
        let reshared = null;
        if (typeof updateV2['*resharedUpdate'] === 'string') {
          reshared = byUrn[updateV2['*resharedUpdate']] || null;
        } else if (updateV2.resharedUpdate && typeof updateV2.resharedUpdate === 'object') {
          reshared = updateV2.resharedUpdate;
        }
        if (reshared) {
          const parsedReshare = liExtractUpdateV2(reshared, byUrn, null, d + 1);
          if (parsedReshare && (parsedReshare.text || parsedReshare.authorName)) {
            out.resharedPost = parsedReshare;
          }
        }
      }

      if (!out.text && !out.authorName && !out.activityUrn && !out.article && !out.resharedPost) {
        return null;
      }
      return out;
    }

    function liWarmHeaders() {
      return {
        accept: 'application/vnd.linkedin.normalized+json+2.1',
        'x-restli-protocol-version': '2.0.0'
      };
    }

    function liNormalizeDomPost(raw) {
      if (!raw || typeof raw !== 'object') return null;
      const activityUrn = liExtractActivityUrn(raw.activityUrn || raw.url || '');
      const text = liClean(raw.text);
      const authorName = liClean(raw.authorName);
      if (!text && !authorName && !activityUrn) return null;
      return {
        activityUrn,
        url: liClean(raw.url || (activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : '')),
        authorName,
        authorHandle: liNormalizeHandle(raw.authorHandle || liHandleFromUrl(raw.authorUrl || '')),
        authorHeadline: liClean(raw.authorHeadline),
        authorUrl: liCleanAuthorUrl(raw.authorUrl || ''),
        connectionDegree: liCleanDegree(raw.connectionDegree),
        relativeTime: liCleanRelativeTime(raw.relativeTime),
        text,
        mediaKind: liClean(raw.mediaKind) || 'text',
        media: Array.isArray(raw.media) ? raw.media : [],
        likes: Number(raw.likes || 0) || 0,
        comments: Number(raw.comments || 0) || 0,
        reposts: Number(raw.reposts || 0) || 0,
        liked: Boolean(raw.liked),
        isSponsored: Boolean(raw.isSponsored)
      };
    }

    function liUnwrapDom(payload) {
      if (!payload || typeof payload !== 'object') return {};
      if (payload.domReadback && typeof payload.domReadback === 'object') return payload.domReadback;
      if (payload.readbackDom && typeof payload.readbackDom === 'object') return payload.readbackDom;
      if (payload.dom && typeof payload.dom === 'object') return payload.dom;
      return payload;
    }
    """#

    // MARK: - QuickJS Transform Modules

    private static let linkedInFeedReadModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 50));
      const includeSponsored = params.includeSponsored === true;

      if (mode === 'build_fetch') {
        const fetchCount = Math.max(5, Math.min(maxItems + (includeSponsored ? 0 : 8), 50));
        return {
          ok: true,
          path: '/voyager/api/feed/updates?q=feed&count=' + fetchCount,
          method: 'GET',
          headers: liWarmHeaders()
        };
      }

      if (mode === 'project_network') {
        const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
        const items = [];
        const seen = Object.create(null);
        for (const ex of exchanges) {
          const body = ex && ex.body;
          if (!body || typeof body !== 'object') continue;
          const included = Array.isArray(body.included) ? body.included : [];
          const byUrn = liIndexIncluded(included);
          const wrappersByValue = Object.create(null);
          for (const inc of included) {
            if (inc && inc.$type === 'com.linkedin.voyager.feed.Update' && typeof inc['*value'] === 'string') {
              wrappersByValue[inc['*value']] = inc;
            }
          }
          const orderedUrns = body.data && Array.isArray(body.data['*elements']) ? body.data['*elements'] : [];
          const candidatePairs = [];
          for (const elemUrn of orderedUrns) {
            const w = byUrn[elemUrn];
            if (w && typeof w['*value'] === 'string' && byUrn[w['*value']]) {
              candidatePairs.push({ u2: byUrn[w['*value']], wrapper: w });
            } else if (w && w.$type === 'com.linkedin.voyager.feed.render.UpdateV2') {
              candidatePairs.push({ u2: w, wrapper: wrappersByValue[w.entityUrn] || null });
            }
          }
          if (candidatePairs.length === 0) {
            for (const inc of included) {
              if (inc && inc.$type === 'com.linkedin.voyager.feed.render.UpdateV2') {
                candidatePairs.push({ u2: inc, wrapper: wrappersByValue[inc.entityUrn] || null });
              }
            }
          }
          for (const pair of candidatePairs) {
            const parsed = liExtractUpdateV2(pair.u2, byUrn, pair.wrapper, 0);
            if (!parsed) continue;
            if (!includeSponsored && parsed.isSponsored) continue;
            const dedupeKey = parsed.activityUrn || (parsed.authorHandle + '|' + parsed.text.slice(0, 80));
            if (seen[dedupeKey]) continue;
            seen[dedupeKey] = true;
            items.push(parsed);
            if (items.length >= maxItems) break;
          }
          if (items.length >= maxItems) break;
        }
        return { ok: items.length > 0, inspectedCount: items.length, output: { items } };
      }

      if (mode === 'project_dom') {
        const rawItems = envelope && envelope.payload && Array.isArray(envelope.payload.items) ? envelope.payload.items : [];
        const items = [];
        for (const raw of rawItems) {
          const parsed = liNormalizeDomPost(raw);
          if (!parsed) continue;
          if (!includeSponsored && parsed.isSponsored) continue;
          items.push(parsed);
          if (items.length >= maxItems) break;
        }
        return { ok: items.length > 0, inspectedCount: items.length, output: { items } };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInPostReadModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const postUrn = liValidPostUrn(params.postUrn);
      const rawMaxComments = params.maxComments != null ? Number(params.maxComments) : 25;
      const maxComments = Number.isFinite(rawMaxComments) ? Math.max(0, Math.min(Math.floor(rawMaxComments), 100)) : 25;

      if (mode === 'build_fetch') {
        if (!postUrn) return { ok: false, reason: 'postUrn must be a valid LinkedIn activity, ugcPost, or share URN.' };
        return {
          ok: true,
          path: '/voyager/api/feed/updates/' + encodeURIComponent(postUrn),
          method: 'GET',
          headers: liWarmHeaders()
        };
      }

      if (mode === 'project_network') {
        const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
        for (const ex of exchanges) {
          const body = ex && ex.body;
          if (!body || typeof body !== 'object') continue;
          const included = Array.isArray(body.included) ? body.included : [];
          const byUrn = liIndexIncluded(included);
          const wrapper = body.data && typeof body.data === 'object' ? body.data : null;
          let u2 = null;
          if (wrapper && typeof wrapper['*value'] === 'string' && byUrn[wrapper['*value']]) {
            u2 = byUrn[wrapper['*value']];
          }
          if (!u2) {
            u2 = included.find((inc) => inc && inc.$type === 'com.linkedin.voyager.feed.render.UpdateV2') || null;
          }
          const post = liExtractUpdateV2(u2, byUrn, wrapper, 0);
          if (!post) continue;

          const comments = [];
          const seenComment = Object.create(null);
          for (const inc of included) {
            if (comments.length >= maxComments) break;
            if (!inc || inc.$type !== 'com.linkedin.voyager.feed.Comment') continue;
            const cUrn = liClean(inc.dashEntityUrn || inc.entityUrn || '');
            const text = liTextModel(inc.commentV2 || inc.comment);
            if (!text) continue;
            if (cUrn && seenComment[cUrn]) continue;
            if (cUrn) seenComment[cUrn] = true;
            const c = inc.commenterForDashConversion || inc.commenter || {};
            const navUrl = liCleanAuthorUrl(c.navigationUrl || '');
            comments.push({
              commentUrn: cUrn,
              authorName: liTextModel(c.title),
              authorHandle: liHandleFromUrl(navUrl),
              authorHeadline: liClean(c.subtitle),
              authorUrl: navUrl,
              text,
              createdAt: typeof inc.createdTime === 'number' ? inc.createdTime : null,
              isAuthor: Boolean(c.author === true)
            });
          }
          return {
            ok: true,
            inspectedCount: 1 + comments.length,
            output: { post, comments }
          };
        }
        return { ok: false, inspectedCount: 0, output: { post: null, comments: [] } };
      }

      if (mode === 'project_dom') {
        const payload = (envelope && envelope.payload) || {};
        const post = liNormalizeDomPost(payload.post);
        if (!post) return { ok: false, inspectedCount: 0, output: { post: null, comments: [] } };
        const rawComments = Array.isArray(payload.comments) ? payload.comments : [];
        const comments = [];
        for (const c of rawComments) {
          if (comments.length >= maxComments) break;
          if (!c || typeof c !== 'object') continue;
          const text = liClean(c.text);
          if (!text) continue;
          comments.push({
            commentUrn: liClean(c.commentUrn),
            authorName: liClean(c.authorName),
            authorHandle: liNormalizeHandle(c.authorHandle || liHandleFromUrl(c.authorUrl || '')),
            authorHeadline: liClean(c.authorHeadline),
            authorUrl: liCleanAuthorUrl(c.authorUrl || ''),
            text,
            createdAt: typeof c.createdAt === 'number' ? c.createdAt : null,
            isAuthor: Boolean(c.isAuthor === true)
          });
        }
        return { ok: true, inspectedCount: 1 + comments.length, output: { post, comments } };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInProfileReadModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const handle = liNormalizeHandle(params.handle);
      const tab = liClean(params.tab || 'overview').toLowerCase() === 'posts' ? 'posts' : 'overview';
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 50));

      if (mode === 'build_fetch') {
        if (!handle) return { ok: false, reason: 'Invalid LinkedIn profile handle.' };
        if (tab === 'posts') {
          return { ok: false };
        }
        return {
          ok: true,
          path: '/voyager/api/identity/dash/profiles?q=memberIdentity&memberIdentity=' + encodeURIComponent(handle),
          method: 'GET',
          headers: liWarmHeaders()
        };
      }

      if (mode === 'project_network') {
        const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
        const wantedLower = handle.toLowerCase();
        for (const ex of exchanges) {
          const body = ex && ex.body;
          const included = body && Array.isArray(body.included) ? body.included : [];
          const byUrn = liIndexIncluded(included);
          const elemUrns = body && body.data && Array.isArray(body.data['*elements']) ? body.data['*elements'] : [];
          let p = null;
          for (const urn of elemUrns) {
            const candidate = byUrn[urn];
            if (candidate && typeof candidate.publicIdentifier === 'string' && candidate.publicIdentifier.length > 0) {
              p = candidate;
              break;
            }
          }
          if (!p && wantedLower) {
            p = included.find((inc) => inc
              && inc.$type === 'com.linkedin.voyager.dash.identity.profile.Profile'
              && typeof inc.publicIdentifier === 'string'
              && inc.publicIdentifier.toLowerCase() === wantedLower)
              || included.find((inc) => inc
                && typeof inc.publicIdentifier === 'string'
                && inc.publicIdentifier.toLowerCase() === wantedLower)
              || null;
          }
          if (!p) {
            p = included.find((inc) => inc
              && inc.$type === 'com.linkedin.voyager.dash.identity.profile.Profile'
              && typeof inc.publicIdentifier === 'string'
              && inc.publicIdentifier.length > 0)
              || null;
          }
          if (!p) continue;
          const firstName = liClean(p.firstName);
          const lastName = liClean(p.lastName);
          const name = liClean([firstName, lastName].filter(Boolean).join(' '));
          const verified = Array.isArray(p.displayBadges)
            && p.displayBadges.some((b) => b && String(b.badgeType || '').toUpperCase().includes('VERIFIED'));
          const pub = liNormalizeHandle(p.publicIdentifier) || handle;
          const profile = {
            handle: pub,
            name,
            firstName,
            lastName,
            headline: liClean(p.headline),
            summary: liClean(p.summary),
            website: liTextModel(p.creatorWebsite),
            verified,
            url: 'https://www.linkedin.com/in/' + pub + '/'
          };
          return {
            ok: true,
            inspectedCount: 1,
            output: { tab: 'overview', profile, items: [] }
          };
        }
        return { ok: false, inspectedCount: 0, output: { tab, profile: null, items: [] } };
      }

      if (mode === 'project_dom') {
        const payload = (envelope && envelope.payload) || {};
        const rawProfile = payload.profile && typeof payload.profile === 'object' ? payload.profile : {};
        const pub = liNormalizeHandle(rawProfile.handle || handle);
        const profile = {
          handle: pub,
          name: liClean(rawProfile.name),
          headline: liClean(rawProfile.headline),
          url: liClean(rawProfile.url || (pub ? 'https://www.linkedin.com/in/' + pub + '/' : ''))
        };
        if (typeof rawProfile.location === 'string' && liClean(rawProfile.location)) profile.location = liClean(rawProfile.location);
        if (typeof rawProfile.about === 'string' && liClean(rawProfile.about)) profile.about = liClean(rawProfile.about);
        if (typeof rawProfile.website === 'string' && liClean(rawProfile.website)) profile.website = liClean(rawProfile.website);
        if (typeof rawProfile.followers === 'string' && liClean(rawProfile.followers)) profile.followers = liClean(rawProfile.followers);
        if (typeof rawProfile.connections === 'string' && liClean(rawProfile.connections)) profile.connections = liClean(rawProfile.connections);

        const rawItems = Array.isArray(payload.items) ? payload.items : [];
        const items = [];
        for (const raw of rawItems) {
          const parsed = liNormalizeDomPost(raw);
          if (!parsed) continue;
          items.push(parsed);
          if (items.length >= maxItems) break;
        }
        const inspectedCount = tab === 'posts' ? items.length : (profile.name ? 1 : 0);
        return {
          ok: tab === 'posts' ? (items.length > 0 || Boolean(profile.name)) : Boolean(profile.name),
          inspectedCount,
          output: { tab, profile, items }
        };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInSearchReadModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const query = liClean(params.query);
      const tab = liClean(params.tab || 'posts').toLowerCase() === 'people' ? 'people' : 'posts';
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 50));

      if (mode === 'project_dom') {
        const payload = (envelope && envelope.payload) || {};
        const rawItems = Array.isArray(payload.items) ? payload.items : [];
        const containerFound = payload.containerFound === true;
        const items = [];
        const seen = Object.create(null);

        if (tab === 'people') {
          for (const raw of rawItems) {
            if (!raw || typeof raw !== 'object') continue;
            const handle = liNormalizeHandle(raw.handle || liHandleFromUrl(raw.profileUrl || ''));
            const name = liClean(raw.name);
            if (!handle && !name) continue;
            const key = handle || name.toLowerCase();
            if (seen[key]) continue;
            seen[key] = true;
            items.push({
              handle,
              name,
              degree: liCleanDegree(raw.degree),
              headline: liClean(raw.headline),
              location: liClean(raw.location),
              profileUrl: liClean(raw.profileUrl || (handle ? 'https://www.linkedin.com/in/' + handle + '/' : ''))
            });
            if (items.length >= maxItems) break;
          }
        } else {
          for (const raw of rawItems) {
            if (!raw || typeof raw !== 'object') continue;
            const activityUrn = liExtractActivityUrn(raw.activityUrn || raw.url || '');
            const text = liClean(raw.text);
            const authorName = liClean(raw.authorName);
            if (!text && !authorName && !activityUrn) continue;
            const key = activityUrn || (authorName + '|' + text.slice(0, 80));
            if (seen[key]) continue;
            seen[key] = true;
            items.push({
              activityUrn,
              url: liClean(raw.url || (activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : '')),
              authorName,
              authorHandle: liNormalizeHandle(raw.authorHandle || liHandleFromUrl(raw.authorUrl || '')),
              authorHeadline: liClean(raw.authorHeadline),
              authorUrl: liCleanAuthorUrl(raw.authorUrl || ''),
              connectionDegree: liCleanDegree(raw.connectionDegree),
              relativeTime: liCleanRelativeTime(raw.relativeTime),
              text,
              likes: Number(raw.likes || 0) || 0,
              comments: Number(raw.comments || 0) || 0
            });
            if (items.length >= maxItems) break;
          }
        }

        return {
          ok: items.length > 0 || containerFound,
          inspectedCount: items.length,
          output: { query, tab, items }
        };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInNotificationsReadModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 50));
      const unreadOnly = params.unreadOnly === true;

      if (mode === 'build_fetch') {
        const fetchCount = Math.max(5, Math.min(unreadOnly ? maxItems * 2 : maxItems, 50));
        return {
          ok: true,
          path: '/voyager/api/voyagerIdentityDashNotificationCards?q=notifications&count=' + fetchCount,
          method: 'GET',
          headers: liWarmHeaders()
        };
      }

      if (mode === 'project_network') {
        const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
        const items = [];
        const seen = Object.create(null);
        let sawRecognizedContainer = false;
        let totalCardsSeen = 0;
        for (const ex of exchanges) {
          const body = ex && ex.body;
          if (!body || typeof body !== 'object') continue;
          if (body.data && body.data.$type === 'com.linkedin.restli.common.CollectionResponse' && Array.isArray(body.data['*elements'])) {
            sawRecognizedContainer = true;
          }
          const included = Array.isArray(body.included) ? body.included : [];
          for (const card of included) {
            if (!card || typeof card.$type !== 'string' || (!card.$type.includes('NotificationCard') && !card.$type.includes('notifications.Card'))) {
              continue;
            }
            const headline = liTextModel(card.headline);
            if (!headline) continue;
            totalCardsSeen += 1;
            sawRecognizedContainer = true;
            const isRead = Boolean(card.read === true);
            if (unreadOnly && isRead) continue;
            const urn = liClean(card.entityUrn || card.objectUrn || '');
            if (urn && seen[urn]) continue;
            if (urn) seen[urn] = true;
            const catMatch = urn.match(/fsd_notificationCard:\(([A-Z0-9_]+),/);
            const target = card.headerImage && typeof card.headerImage.actionTarget === 'string'
              ? card.headerImage.actionTarget
              : '';
            const actorHandle = liHandleFromUrl(target);
            const url = target
              ? (target.startsWith('http') ? target : 'https://www.linkedin.com' + (target.startsWith('/') ? target : '/' + target))
              : '';
            items.push({
              entityUrn: urn,
              category: catMatch ? catMatch[1] : 'NOTIFICATION',
              headline,
              actorHandle,
              publishedAt: typeof card.publishedAt === 'number' ? card.publishedAt : null,
              read: isRead,
              url
            });
            if (items.length >= maxItems) break;
          }
          if (items.length >= maxItems) break;
        }
        const ok = items.length > 0 || (sawRecognizedContainer && (unreadOnly || totalCardsSeen === 0));
        return { ok, inspectedCount: items.length, output: { items } };
      }

      if (mode === 'project_dom') {
        const payload = (envelope && envelope.payload) || {};
        const containerFound = payload.containerFound === true;
        const rawItems = Array.isArray(payload.items) ? payload.items : [];
        const items = [];
        for (const raw of rawItems) {
          if (!raw || typeof raw !== 'object') continue;
          const headline = liClean(raw.headline || raw.text);
          if (!headline) continue;
          const isRead = Boolean(raw.read === true);
          if (unreadOnly && isRead) continue;
          items.push({
            entityUrn: liClean(raw.entityUrn || raw.activityUrn || ''),
            category: liClean(raw.category || 'NOTIFICATION'),
            headline,
            actorHandle: liNormalizeHandle(raw.actorHandle || liHandleFromUrl(raw.url || '')),
            publishedAt: typeof raw.publishedAt === 'number' ? raw.publishedAt : null,
            read: isRead,
            url: liClean(raw.url || '')
          });
          if (items.length >= maxItems) break;
        }
        return { ok: items.length > 0 || (containerFound && unreadOnly), inspectedCount: items.length, output: { items } };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInPostCreateModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const rawText = typeof params.text === 'string' ? params.text : '';
      const rawLen = liRawTrimmedLength(rawText);
      const text = liClean(rawText);

      if (mode === 'verify_preflight') {
        const raw = envelope && envelope.payload && typeof envelope.payload === 'object' ? envelope.payload : {};
        const dom = liUnwrapDom(raw);
        const attachmentCount = typeof raw.attachmentCount === 'number' ? raw.attachmentCount : 0;
        if (rawLen === 0 && attachmentCount === 0) {
          return { ok: false, reason: 'Post text must not be empty.' };
        }
        if (rawLen > 3000) {
          return { ok: false, reason: 'Post text exceeds LinkedIn 3000-character limit.' };
        }
        if (dom.shareTriggerFound !== true) {
          return { ok: false, reason: 'LinkedIn Start a post composer trigger was not found on /feed/.' };
        }
        if (dom.shareTriggerDisabled === true) {
          return { ok: false, reason: 'LinkedIn Start a post composer trigger is disabled.' };
        }
        return { ok: true };
      }

      if (mode === 'verify_readback') {
        const dom = liUnwrapDom(envelope && envelope.payload);
        const err = liClean(dom.errorAlert);
        const confirmed = dom.composerOpen === false || dom.successToast === true;
        if (confirmed && !err) {
          return { status: 'applied', output: { text } };
        }
        if (err && dom.composerOpen === true && dom.successToast !== true) {
          return { status: 'absent', output: null, reason: err };
        }
        if (err) {
          return { status: 'unknown', output: null, reason: err };
        }
        return { status: 'unknown', output: null, reason: 'LinkedIn post composer remained open after submit.' };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInCommentCreateModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const postUrn = liValidPostUrn(params.postUrn);
      const rawText = typeof params.text === 'string' ? params.text : '';
      const rawLen = liRawTrimmedLength(rawText);
      const text = liClean(rawText);

      if (mode === 'verify_preflight') {
        if (!postUrn) {
          return { ok: false, reason: 'postUrn must be a valid LinkedIn activity, ugcPost, or share URN.' };
        }
        if (rawLen === 0) return { ok: false, reason: 'Comment text must not be empty.' };
        if (rawLen > 1250) return { ok: false, reason: 'Comment text exceeds LinkedIn 1250-character limit.' };
        const dom = liUnwrapDom(envelope && envelope.payload);
        if (dom.pageMatchesUrn !== true) {
          return { ok: false, reason: 'Open page URL does not match target postUrn.' };
        }
        if (dom.focalFound !== true) {
          return { ok: false, reason: 'Target LinkedIn post did not render on the detail page.' };
        }
        if (dom.editorFound !== true || dom.editorDisabled === true) {
          return { ok: false, reason: 'Comment editor is unavailable or disabled on this post.' };
        }
        return { ok: true };
      }

      if (mode === 'verify_readback') {
        const dom = liUnwrapDom(envelope && envelope.payload);
        const err = liClean(dom.errorAlert);
        const confirmed = dom.snippetMatched === true || (dom.editorPresent === true && dom.editorCleared === true);
        if (confirmed && !err) {
          return { status: 'applied', output: { postUrn, text } };
        }
        if (err && dom.editorPresent === true && dom.editorCleared !== true && dom.snippetMatched !== true) {
          return { status: 'absent', output: null, reason: err };
        }
        if (err) {
          return { status: 'unknown', output: null, reason: err };
        }
        return { status: 'unknown', output: null, reason: 'Comment readback did not observe a rendered comment or cleared editor.' };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInPostRepostModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const postUrn = liValidPostUrn(params.postUrn);
      const rawText = typeof params.text === 'string' ? params.text : '';
      const rawLen = liRawTrimmedLength(rawText);
      const text = liClean(rawText);

      if (mode === 'verify_preflight') {
        if (!postUrn) {
          return { ok: false, reason: 'postUrn must be a valid LinkedIn activity, ugcPost, or share URN.' };
        }
        if (rawLen === 0) return { ok: false, reason: 'Repost commentary text must not be empty.' };
        if (rawLen > 3000) return { ok: false, reason: 'Repost text exceeds LinkedIn 3000-character limit.' };
        const dom = liUnwrapDom(envelope && envelope.payload);
        if (dom.pageMatchesUrn !== true) {
          return { ok: false, reason: 'Open page URL does not match target postUrn.' };
        }
        if (dom.focalFound !== true || dom.repostFound !== true || dom.repostDisabled === true) {
          return { ok: false, reason: 'Target LinkedIn post or Repost control is unavailable.' };
        }
        return { ok: true };
      }

      if (mode === 'verify_readback') {
        const dom = liUnwrapDom(envelope && envelope.payload);
        const err = liClean(dom.errorAlert);
        const confirmed = dom.composerOpen === false || dom.successToast === true;
        if (confirmed && !err) {
          return { status: 'applied', output: { postUrn, text } };
        }
        if (err && dom.composerOpen === true && dom.successToast !== true) {
          return { status: 'absent', output: null, reason: err };
        }
        if (err) {
          return { status: 'unknown', output: null, reason: err };
        }
        return { status: 'unknown', output: null, reason: 'Repost dialog remained open after submit.' };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInPostEngageModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const postUrn = liValidPostUrn(params.postUrn);
      const action = liClean(params.action).toLowerCase();
      const validActions = ['like', 'unlike', 'repost', 'save', 'unsave'];

      if (mode === 'verify_preflight') {
        if (!postUrn) {
          return { ok: false, reason: 'postUrn must be a valid LinkedIn activity, ugcPost, or share URN.' };
        }
        if (!validActions.includes(action)) {
          return { ok: false, reason: 'action must be one of: like, unlike, repost, save, unsave.' };
        }
        const dom = liUnwrapDom(envelope && envelope.payload);
        if (dom.pageMatchesUrn !== true) {
          return { ok: false, reason: 'Open page URL does not match target postUrn.' };
        }
        if (dom.focalFound !== true) {
          return { ok: false, reason: 'Target LinkedIn post did not render on the detail page.' };
        }
        if (action === 'like') {
          if (dom.reactionFound !== true || dom.reactionDisabled === true) {
            return { ok: false, reason: 'Reaction button is unavailable or disabled on this post.' };
          }
          if (dom.isLiked === true) {
            return { ok: false, reason: 'Post is already reacted to.' };
          }
        } else if (action === 'unlike') {
          if (dom.reactionFound !== true || dom.reactionDisabled === true) {
            return { ok: false, reason: 'Reaction button is unavailable or disabled on this post.' };
          }
          if (dom.isLiked !== true) {
            return { ok: false, reason: 'Post does not currently have a reaction to remove.' };
          }
        } else if (action === 'repost') {
          if (dom.repostFound !== true || dom.repostDisabled === true) {
            return { ok: false, reason: 'Repost button is unavailable or disabled on this post.' };
          }
        } else if (action === 'save') {
          if (dom.hasUnsave === true) {
            return { ok: false, reason: 'Post is already saved.' };
          }
          if (dom.hasSave !== true) {
            return { ok: false, reason: 'Save menu item is unavailable on this post.' };
          }
        } else if (action === 'unsave') {
          if (dom.hasSave === true && dom.hasUnsave !== true) {
            return { ok: false, reason: 'Post is not currently saved.' };
          }
          if (dom.hasUnsave !== true) {
            return { ok: false, reason: 'Unsave menu item is unavailable on this post.' };
          }
        }
        return { ok: true };
      }

      if (mode === 'verify_readback') {
        const dom = liUnwrapDom(envelope && envelope.payload);
        const err = liClean(dom.errorAlert);
        if (action === 'like') {
          if (dom.isLiked === true && !err) {
            return { status: 'applied', output: { postUrn, action } };
          }
          if (err && dom.isLiked === false) {
            return { status: 'absent', output: null, reason: err };
          }
          return { status: 'unknown', output: null, reason: err || 'Reaction button did not transition to an active reaction.' };
        }
        if (action === 'unlike') {
          if (dom.isLiked === false && !err) {
            return { status: 'applied', output: { postUrn, action } };
          }
          if (err && dom.isLiked === true) {
            return { status: 'absent', output: null, reason: err };
          }
          return { status: 'unknown', output: null, reason: err || 'Reaction button remained reacted after unlike.' };
        }
        if (action === 'repost') {
          if (dom.successToast === true && !err) {
            return { status: 'applied', output: { postUrn, action } };
          }
          return { status: 'unknown', output: null, reason: err || 'Repost readback did not observe a repost confirmation toast.' };
        }
        if (action === 'save') {
          if ((dom.hasUnsave === true || dom.savedToast === true) && !err) {
            return { status: 'applied', output: { postUrn, action } };
          }
          if (err && dom.hasSave === true && dom.hasUnsave !== true) {
            return { status: 'absent', output: null, reason: err };
          }
          return { status: 'unknown', output: null, reason: err || 'Post did not transition to saved state.' };
        }
        if (action === 'unsave') {
          if ((dom.hasSave === true || dom.unsavedToast === true) && !err) {
            return { status: 'applied', output: { postUrn, action } };
          }
          if (err && dom.hasUnsave === true && dom.hasSave !== true) {
            return { status: 'absent', output: null, reason: err };
          }
          return { status: 'unknown', output: null, reason: err || 'Post did not transition to unsaved state.' };
        }
        return { status: 'unknown', output: null, reason: 'Unsupported engagement action.' };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    private static let linkedInPostDeleteModuleJS = linkedInSharedHelpersJS + #"""
    export function transform(envelope) {
      const mode = envelope && envelope.mode;
      const params = (envelope && envelope.params) || {};
      const postUrn = liValidPostUrn(params.postUrn);

      if (mode === 'verify_preflight') {
        if (!postUrn) {
          return { ok: false, reason: 'postUrn must be a valid LinkedIn activity, ugcPost, or share URN.' };
        }
        const dom = liUnwrapDom(envelope && envelope.payload);
        if (dom.pageMatchesUrn !== true) {
          return { ok: false, reason: 'Open page URL does not match target postUrn.' };
        }
        if (dom.focalFound !== true) {
          return { ok: false, reason: 'Target LinkedIn post did not render on the detail page.' };
        }
        if (dom.voyagerUrnMatched === false) {
          return { ok: false, reason: 'Voyager update metadata did not match target postUrn.' };
        }
        const viewer = liNormalizeHandle(dom.viewerHandle).toLowerCase();
        const author = liNormalizeHandle(dom.authorHandle).toLowerCase();
        const ownsPost = Boolean(
          dom.hasDeleteMenuItem === true
          && dom.hasYouMarker === true
          && viewer
          && author
          && viewer === author
        );
        if (!ownsPost) {
          return { ok: false, reason: 'Refusing to delete post not owned by the active viewer.' };
        }
        return { ok: true };
      }

      if (mode === 'verify_readback') {
        const dom = liUnwrapDom(envelope && envelope.payload);
        const err = liClean(dom.errorAlert);
        if (dom.postStillPresent === true) {
          if (err) {
            return { status: 'absent', output: null, reason: err };
          }
          return { status: 'unknown', output: null, reason: 'Post controls remained visible after delete confirmation.' };
        }
        if (dom.postStillPresent === false && (dom.deletedToast === true || dom.notFoundBanner === true || dom.navigatedAway === true || dom.voyagerGone === true)) {
          if (err) {
            return { status: 'unknown', output: null, reason: err };
          }
          return { status: 'applied', output: { postUrn, deleted: true } };
        }
        return { status: 'unknown', output: null, reason: err || 'Delete readback could not confirm post removal.' };
      }

      return { ok: false, reason: 'Unsupported mode ' + mode };
    }
    """#

    // MARK: - Live DOM Extractors & Write Preflight/Readback Scripts

    private static let linkedInFeedDomExtractorJS = #"""
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const parseCount = (s) => {
      const m = clean(s).replace(/,/g, '').match(/([0-9]+(?:\.[0-9]+)?)\s*([KkMm])?/);
      if (!m) return 0;
      const n = parseFloat(m[1]);
      if (!Number.isFinite(n)) return 0;
      const suffix = (m[2] || '').toLowerCase();
      if (suffix === 'k') return Math.round(n * 1000);
      if (suffix === 'm') return Math.round(n * 1000000);
      return Math.round(n);
    };
    const handleFromUrl = (href) => {
      const m = String(href || '').match(/\/(?:in|company|showcase)\/([^/?#]+)/i);
      if (!m) return '';
      try { return decodeURIComponent(m[1]); } catch (_) { return m[1]; }
    };
    const cleanUrl = (href) => {
      const s = String(href || '').trim();
      if (!s) return '';
      try {
        const u = new URL(s, window.location.origin);
        return u.origin + u.pathname.replace(/\/+$/, '');
      } catch (_) {
        return s.split('?')[0].replace(/\/+$/, '');
      }
    };

    const updates = Array.from(document.querySelectorAll('[data-view-name="feed-full-update"]'));
    const items = [];
    for (const u of updates) {
      const commentaryEl = u.querySelector('[data-view-name="feed-commentary"], [data-testid="expandable-text-box"]');
      const reactionBtn = u.querySelector('[data-view-name="reaction-button"], button[aria-label^="Reaction button state:"]');
      if (!commentaryEl && !reactionBtn) continue;

      const actorLink = Array.from(u.querySelectorAll('a[href*="/in/"], a[href*="/company/"], a[href*="/showcase/"]'))
        .find((a) => clean(a.innerText).length > 0)
        || u.querySelector('a[href*="/in/"], a[href*="/company/"], a[href*="/showcase/"]');
      const authorUrl = actorLink ? cleanUrl(actorLink.getAttribute('href')) : '';
      const authorHandle = handleFromUrl(authorUrl);
      const rawActorText = actorLink ? clean(actorLink.innerText) : '';
      const parts = rawActorText.split(/\s*[•·]\s*/);
      const authorName = clean(parts[0] || '');
      const connectionDegree = clean(parts[1] || '');
      const text = commentaryEl ? clean(commentaryEl.innerText) : '';
      const commentBtn = u.querySelector('[data-view-name="feed-comment-button"], button[aria-label="Comment"]');
      const repostBtn = u.querySelector('[data-view-name="feed-share-button"], button[aria-label="Repost"]');
      const reactionAria = reactionBtn ? String(reactionBtn.getAttribute('aria-label') || '') : '';
      const liked = Boolean(reactionAria && !/no reaction/i.test(reactionAria));
      const urnMatch = u.outerHTML.match(/urn:li:(?:activity|ugcPost|share):[0-9]+/);
      const activityUrn = urnMatch ? urnMatch[0] : '';
      const images = Array.from(u.querySelectorAll('[data-view-name="feed-update-image"] img, [data-view-name="feed-article-image"] img'))
        .filter((img) => img.src && !img.src.startsWith('data:'))
        .map((img) => ({
          type: 'image',
          url: img.src,
          altText: clean(img.getAttribute('alt')),
          width: Number(img.naturalWidth || img.width || 0),
          height: Number(img.naturalHeight || img.height || 0)
        }));
      const hasVideo = Boolean(u.querySelector('video, [data-view-name="media-video-play-pause"]'));
      const mediaKind = hasVideo ? 'video' : (images.length > 0 ? 'image' : 'text');
      const subDesc = u.querySelector('[data-view-name="feed-actor-sub-description"]');
      const subLines = String((subDesc || u).innerText || '').split('\n').slice(0, 6).map(clean);
      const isSponsored = subLines.some((line) => /^Promoted$/i.test(line));

      items.push({
        activityUrn,
        url: activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : '',
        authorName,
        authorHandle,
        authorHeadline: '',
        authorUrl,
        connectionDegree,
        relativeTime: '',
        text,
        mediaKind,
        media: images,
        likes: parseCount(reactionBtn ? reactionBtn.innerText : ''),
        comments: parseCount(commentBtn ? commentBtn.innerText : ''),
        reposts: parseCount(repostBtn ? repostBtn.innerText : ''),
        liked,
        isSponsored
      });
    }
    return { items };
    """#

    private static let linkedInPostDomExtractorJS = #"""
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const parseCount = (s) => {
      const m = clean(s).replace(/,/g, '').match(/([0-9]+(?:\.[0-9]+)?)\s*([KkMm])?/);
      if (!m) return 0;
      const n = parseFloat(m[1]);
      if (!Number.isFinite(n)) return 0;
      const suffix = (m[2] || '').toLowerCase();
      if (suffix === 'k') return Math.round(n * 1000);
      if (suffix === 'm') return Math.round(n * 1000000);
      return Math.round(n);
    };
    const handleFromUrl = (href) => {
      const m = String(href || '').match(/\/(?:in|company|showcase)\/([^/?#]+)/i);
      if (!m) return '';
      try { return decodeURIComponent(m[1]); } catch (_) { return m[1]; }
    };
    const cleanUrl = (href) => {
      const s = String(href || '').trim();
      if (!s) return '';
      try {
        const u = new URL(s, window.location.origin);
        return u.origin + u.pathname.replace(/\/+$/, '');
      } catch (_) {
        return s.split('?')[0].replace(/\/+$/, '');
      }
    };
    const main = document.querySelector('main') || document.body;
    const textBoxes = Array.from(main.querySelectorAll('[data-testid="expandable-text-box"]'));
    const reactionBtn = main.querySelector('button[aria-label^="Reaction button state:"]');
    const commentBtn = main.querySelector('button[aria-label="Comment"]');
    const repostBtn = main.querySelector('button[aria-label="Repost"]');
    const postUrnMatch = (location.href + ' ' + main.innerHTML).match(/urn:li:(?:activity|ugcPost|share):[0-9]+/);
    const activityUrn = postUrnMatch ? postUrnMatch[0] : '';
    const authorLink = Array.from(main.querySelectorAll('a[href*="/in/"], a[href*="/company/"]'))
      .filter((a) => !a.closest('aside'))
      .find((a) => /[•·]\s*(?:You|1st|2nd|3rd|Following)/i.test(clean(a.innerText)))
      || Array.from(main.querySelectorAll('a[href*="/in/"], a[href*="/company/"]')).find((a) => !a.closest('aside'));
    const authorHref = authorLink ? cleanUrl(authorLink.getAttribute('href')) : '';
    const authorRaw = authorLink ? clean(authorLink.innerText) : '';
    const authorParts = authorRaw.split(/\s*[•·]\s*/);
    const reactionAria = reactionBtn ? String(reactionBtn.getAttribute('aria-label') || '') : '';

    const post = {
      activityUrn,
      url: activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : location.href,
      authorName: clean(authorParts[0] || ''),
      authorHandle: handleFromUrl(authorHref),
      authorHeadline: '',
      authorUrl: authorHref,
      connectionDegree: clean(authorParts[1] || ''),
      relativeTime: '',
      text: textBoxes[0] ? clean(textBoxes[0].innerText) : '',
      mediaKind: main.querySelector('video') ? 'video' : 'text',
      media: [],
      likes: parseCount(reactionBtn ? reactionBtn.innerText : ''),
      comments: parseCount(commentBtn ? commentBtn.innerText : ''),
      reposts: parseCount(repostBtn ? repostBtn.innerText : ''),
      liked: Boolean(reactionAria && !/no reaction/i.test(reactionAria)),
      isSponsored: false
    };

    const comments = [];
    for (const box of textBoxes.slice(1)) {
      const container = box.closest('[role="listitem"], article') || box.parentElement?.parentElement?.parentElement;
      const cLink = container ? container.querySelector('a[href*="/in/"], a[href*="/company/"]') : null;
      const cHref = cLink ? cleanUrl(cLink.getAttribute('href')) : '';
      const cName = cLink ? clean(cLink.innerText).split(/\s*[•·]\s*/)[0] : '';
      comments.push({
        commentUrn: '',
        authorName: clean(cName),
        authorHandle: handleFromUrl(cHref),
        authorHeadline: '',
        authorUrl: cHref,
        text: clean(box.innerText),
        createdAt: null,
        isAuthor: false
      });
    }
    return { post, comments };
    """#

    private static let linkedInProfileDomExtractorJS = #"""
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const parseCount = (s) => {
      const m = clean(s).replace(/,/g, '').match(/([0-9]+(?:\.[0-9]+)?)\s*([KkMm])?/);
      if (!m) return 0;
      const n = parseFloat(m[1]);
      if (!Number.isFinite(n)) return 0;
      const suffix = (m[2] || '').toLowerCase();
      if (suffix === 'k') return Math.round(n * 1000);
      if (suffix === 'm') return Math.round(n * 1000000);
      return Math.round(n);
    };
    const handleFromUrl = (href) => {
      const m = String(href || '').match(/\/in\/([^/?#]+)/i);
      if (!m) return '';
      try { return decodeURIComponent(m[1]); } catch (_) { return m[1]; }
    };
    const cleanUrl = (href) => {
      const s = String(href || '').trim();
      if (!s) return '';
      try {
        const u = new URL(s, window.location.origin);
        return u.origin + u.pathname.replace(/\/+$/, '');
      } catch (_) {
        return s.split('?')[0].replace(/\/+$/, '');
      }
    };
    const main = document.querySelector('main') || document.body;
    const isPosts = location.pathname.includes('/recent-activity');
    const handle = handleFromUrl(location.href);

    if (isPosts) {
      const listItems = Array.from(main.querySelectorAll('[role="listitem"]'));
      const items = [];
      let profileName = '';
      for (const li of listItems) {
        const textBox = li.querySelector('[data-testid="expandable-text-box"]');
        const reactionBtn = li.querySelector('button[aria-label^="Reaction button state:"]');
        if (!textBox && !reactionBtn) continue;
        const urnMatch = li.outerHTML.match(/urn:li:(?:activity|ugcPost|share):[0-9]+/);
        const activityUrn = urnMatch ? urnMatch[0] : '';
        const aLinks = Array.from(li.querySelectorAll('a[href*="/in/"], a[href*="/company/"]'));
        const actorLink = aLinks.find((a) => /[•·]\s*(?:You|1st|2nd|3rd|Following)/i.test(clean(a.innerText)))
          || aLinks.find((a) => clean(a.innerText).length > 0)
          || aLinks[0];
        const aHref = actorLink ? cleanUrl(actorLink.getAttribute('href')) : '';
        const aRaw = actorLink ? clean(actorLink.innerText) : '';
        const aParts = aRaw.split(/\s*[•·]\s*/);
        const authorName = clean(aParts[0] || '');
        if (!profileName && handleFromUrl(aHref).toLowerCase() === handle.toLowerCase()) {
          profileName = authorName;
        }
        const commentBtn = li.querySelector('button[aria-label="Comment"]');
        const repostBtn = li.querySelector('button[aria-label="Repost"]');
        const reactionAria = reactionBtn ? String(reactionBtn.getAttribute('aria-label') || '') : '';
        items.push({
          activityUrn,
          url: activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : '',
          authorName,
          authorHandle: handleFromUrl(aHref),
          authorHeadline: '',
          authorUrl: aHref,
          connectionDegree: clean(aParts[1] || ''),
          relativeTime: '',
          text: textBox ? clean(textBox.innerText) : clean(li.innerText).slice(0, 400),
          mediaKind: li.querySelector('video') ? 'video' : 'text',
          media: [],
          likes: parseCount(reactionBtn ? reactionBtn.innerText : ''),
          comments: parseCount(commentBtn ? commentBtn.innerText : ''),
          reposts: parseCount(repostBtn ? repostBtn.innerText : ''),
          liked: Boolean(reactionAria && !/no reaction/i.test(reactionAria)),
          isSponsored: false
        });
      }
      return {
        tab: 'posts',
        profile: {
          handle,
          name: profileName,
          headline: '',
          url: handle ? 'https://www.linkedin.com/in/' + handle + '/' : location.href
        },
        items
      };
    }

    const h1 = main.querySelector('h1, h2');
    const name = h1 ? clean(h1.innerText) : clean(document.title.replace(/^\(\d+\)\s*/, '').replace(/\s*\|\s*LinkedIn$/i, ''));
    const topSection = (h1 && h1.closest('section')) || main.querySelector('section');
    const topLines = topSection ? String(topSection.innerText || '').split('\n').map(clean).filter(Boolean) : [];
    const nameIdx = topLines.findIndex((line) => line === name);
    const headline = nameIdx >= 0 && topLines[nameIdx + 1] ? topLines[nameIdx + 1] : '';
    const followersLink = main.querySelector('a[href*="/followers"]');
    const connectionsLink = main.querySelector('a[href*="/connections"]');
    const websiteLink = main.querySelector('a[href*="/safety/go/"]');
    const sections = Array.from(main.querySelectorAll('section'));
    const aboutSec = sections.find((s) => {
      const hd = s.querySelector('h2');
      return hd && /^About$/i.test(clean(hd.innerText));
    });
    const aboutText = aboutSec ? clean(aboutSec.innerText).replace(/^About\s*/i, '') : '';
    return {
      tab: 'overview',
      profile: {
        handle,
        name,
        headline,
        about: aboutText.slice(0, 1200),
        website: websiteLink ? clean(websiteLink.innerText) : '',
        followers: followersLink ? clean(followersLink.innerText) : '',
        connections: connectionsLink ? clean(connectionsLink.innerText) : '',
        url: handle ? 'https://www.linkedin.com/in/' + handle + '/' : location.href
      },
      items: []
    };
    """#

    private static let linkedInSearchDomExtractorJS = #"""
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const parseCount = (s) => {
      const m = clean(s).replace(/,/g, '').match(/([0-9]+(?:\.[0-9]+)?)\s*([KkMm])?/);
      if (!m) return 0;
      const n = parseFloat(m[1]);
      if (!Number.isFinite(n)) return 0;
      const suffix = (m[2] || '').toLowerCase();
      if (suffix === 'k') return Math.round(n * 1000);
      if (suffix === 'm') return Math.round(n * 1000000);
      return Math.round(n);
    };
    const handleFromUrl = (href) => {
      const m = String(href || '').match(/\/(?:in|company|showcase)\/([^/?#]+)/i);
      if (!m) return '';
      try { return decodeURIComponent(m[1]); } catch (_) { return m[1]; }
    };
    const cleanUrl = (href) => {
      const s = String(href || '').trim();
      if (!s) return '';
      try {
        const u = new URL(s, window.location.origin);
        return u.origin + u.pathname.replace(/\/+$/, '');
      } catch (_) {
        return s.split('?')[0].replace(/\/+$/, '');
      }
    };
    const main = document.querySelector('main') || document.body;
    const lazy = main.querySelector('[data-testid="lazy-column"]');
    const containerFound = Boolean(lazy || main.querySelector('[role="listitem"]') || /no results found/i.test(clean(main.innerText)));
    const isPeople = location.pathname.includes('/search/results/people');

    if (isPeople) {
      const seen = new Set();
      const items = [];
      const cards = Array.from(main.querySelectorAll('[role="listitem"]'));
      const candidates = cards.length > 0 ? cards : Array.from(main.querySelectorAll('a[href*="/in/"]')).map((a) => a.closest('div') || a);
      for (const card of candidates) {
        const profileLink = Array.from(card.querySelectorAll('a[href*="/in/"]')).find((a) => clean(a.innerText).length > 0)
          || card.querySelector('a[href*="/in/"]');
        if (!profileLink) continue;
        const href = cleanUrl(profileLink.getAttribute('href'));
        const handle = handleFromUrl(href);
        if (!handle || seen.has(handle)) continue;
        seen.add(handle);
        const rawLines = String(card.innerText || '').split('\n').map(clean).filter(Boolean);
        const firstLine = rawLines[0] || clean(profileLink.innerText);
        const nameParts = firstLine.split(/\s*[•·]\s*/);
        const name = clean(nameParts[0] || '');
        const degree = clean(nameParts[1] || '');
        const headline = rawLines[1] && !/^(Connect|Message|Follow)$/i.test(rawLines[1]) ? rawLines[1] : '';
        const location = rawLines[2] && !/^(Connect|Message|Follow|Current:)/i.test(rawLines[2]) ? rawLines[2] : '';
        items.push({
          handle,
          name,
          degree,
          headline,
          location,
          profileUrl: href ? href + '/' : 'https://www.linkedin.com/in/' + handle + '/'
        });
      }
      return { tab: 'people', containerFound, items };
    }

    const searchRoot = lazy || main;
    const cards = Array.from(searchRoot.querySelectorAll('[role="listitem"]'));
    const fallbackCards = cards.length > 0 ? cards : Array.from(searchRoot.children).filter((c) => clean(c.innerText).length > 20);
    const items = [];
    for (const card of fallbackCards) {
      const fullText = clean(card.innerText);
      if (!fullText || /^Are these results helpful/i.test(fullText)) continue;
      const authorLink = Array.from(card.querySelectorAll('a[href*="/in/"], a[href*="/company/"], a[href*="/showcase/"]'))
        .find((a) => clean(a.innerText).length > 0);
      if (!authorLink) continue;
      const authorHref = cleanUrl(authorLink.getAttribute('href'));
      const authorParts = clean(authorLink.innerText).split(/\s*[•·]\s*/);
      const textBox = card.querySelector('[data-testid="expandable-text-box"]');
      const updateLink = card.querySelector('a[href*="/feed/update/"], a[href*="urn:li:activity"]');
      const urnMatch = ((updateLink ? updateLink.getAttribute('href') : '') + ' ' + card.outerHTML).match(/urn:li:(?:activity|ugcPost|share):[0-9]+/);
      const activityUrn = urnMatch ? urnMatch[0] : '';
      const reactionBtn = card.querySelector('button[aria-label^="Reaction button state:"]');
      const commentBtn = card.querySelector('button[aria-label="Comment"]');
      const text = textBox ? clean(textBox.innerText) : fullText.replace(/^Feed post\s*/i, '').slice(0, 500);
      if (!text) continue;
      items.push({
        activityUrn,
        url: activityUrn ? 'https://www.linkedin.com/feed/update/' + activityUrn + '/' : '',
        authorName: clean(authorParts[0] || ''),
        authorHandle: handleFromUrl(authorHref),
        authorHeadline: '',
        authorUrl: authorHref,
        connectionDegree: clean(authorParts[1] || ''),
        relativeTime: '',
        text,
        likes: parseCount(reactionBtn ? reactionBtn.innerText : ''),
        comments: parseCount(commentBtn ? commentBtn.innerText : '')
      });
    }
    return { tab: 'posts', containerFound, items };
    """#

    private static let linkedInNotificationsDomExtractorJS = #"""
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const handleFromUrl = (href) => {
      const m = String(href || '').match(/\/(?:in|company)\/([^/?#]+)/i);
      if (!m) return '';
      try { return decodeURIComponent(m[1]); } catch (_) { return m[1]; }
    };
    const main = document.querySelector('main') || document.body;
    const lazy = main.querySelector('[data-testid="lazy-column"]');
    const containerFound = Boolean(lazy);
    const rows = Array.from((lazy || main).children).filter((c) => clean(c.innerText).length > 8);
    const items = [];
    for (const row of rows) {
      const headline = clean(row.innerText);
      if (!headline) continue;
      const actorLink = row.querySelector('a[href*="/in/"], a[href*="/company/"]');
      const postLink = row.querySelector('a[href*="highlightedUpdateUrn"], a[href*="/feed/update/"]');
      const rawUrl = postLink ? String(postLink.getAttribute('href') || '') : (actorLink ? String(actorLink.getAttribute('href') || '') : '');
      let decodedUrn = '';
      try {
        const m = decodeURIComponent(rawUrl).match(/urn:li:(?:activity|ugcPost|share):[0-9]+/);
        if (m) decodedUrn = m[0];
      } catch (_) {}
      let url = '';
      if (rawUrl) {
        try { url = new URL(rawUrl, window.location.origin).href; } catch (_) { url = rawUrl; }
      }
      items.push({
        entityUrn: decodedUrn,
        category: 'NOTIFICATION',
        headline,
        actorHandle: actorLink ? handleFromUrl(actorLink.getAttribute('href')) : '',
        publishedAt: null,
        read: false,
        url
      });
    }
    return { containerFound, items };
    """#

    private static let linkedInPostCreatePreflightDomJS = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    let trigger = null;
    for (let i = 0; i < 32; i += 1) {
      trigger = document.querySelector('[data-view-name="share-sharebox-focus"], [role="button"][aria-label="Start a post"]');
      if (trigger) break;
      await sleep(250);
    }
    const disabled = trigger ? Boolean(trigger.disabled || trigger.getAttribute('aria-disabled') === 'true') : false;
    return {
      shareTriggerFound: Boolean(trigger),
      shareTriggerDisabled: disabled
    };
    """#

    private static let linkedInComposerReadbackDomJS = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const isVisible = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const st = window.getComputedStyle(el);
      if (!st || st.display === 'none' || st.visibility === 'hidden') return false;
      if (el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true') return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };
    const isComposerOpen = () => {
      const dialogs = Array.from(document.querySelectorAll('dialog[data-testid="dialog"]')).filter(isVisible);
      return dialogs.some((d) => {
        if (d.querySelector('button[data-view-name="share-post"]')) return true;
        const hasTextbox = Boolean(d.querySelector('[role="textbox"]'));
        const hasRepostBtn = Array.from(d.querySelectorAll('button')).some((b) => /^Repost$/i.test(clean(b.innerText)));
        return hasTextbox && hasRepostBtn;
      });
    };
    for (let i = 0; i < 24; i += 1) {
      if (!isComposerOpen()) break;
      await sleep(250);
    }
    const toasts = Array.from(document.querySelectorAll('[role="alert"], [data-testid="toasts-title"]'))
      .filter(isVisible)
      .map((el) => clean(el.innerText))
      .filter(Boolean);
    const toastText = toasts.join(' | ');
    const successToast = /post successful|repost successful|view post/i.test(toastText);
    const errorAlert = /error|failed|couldn.?t|unable|something went wrong|try again/i.test(toastText) ? toastText : '';
    return {
      composerOpen: isComposerOpen(),
      successToast,
      errorAlert
    };
    """#

    private static let linkedInCommentPreflightDomJS = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const postUrn = clean(params && params.postUrn);
    let pageMatchesUrn = false;
    try {
      pageMatchesUrn = Boolean(postUrn && decodeURIComponent(location.href).includes(postUrn));
    } catch (_) {
      pageMatchesUrn = Boolean(postUrn && location.href.includes(postUrn));
    }
    let focal = null;
    let editor = null;
    for (let i = 0; i < 20; i += 1) {
      const main = document.querySelector('main') || document.body;
      focal = main.querySelector('button[aria-label^="Reaction button state:"], [data-testid="expandable-text-box"]');
      editor = main.querySelector('[role="textbox"][aria-label="Text editor for creating comment"]');
      if (focal && editor) break;
      await sleep(250);
    }
    const disabled = editor ? Boolean(editor.disabled || editor.getAttribute('aria-disabled') === 'true') : false;
    return {
      pageMatchesUrn,
      focalFound: Boolean(focal),
      editorFound: Boolean(editor),
      editorDisabled: disabled
    };
    """#

    private static let linkedInCommentReadbackDomJS = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const isVisible = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const st = window.getComputedStyle(el);
      if (!st || st.display === 'none' || st.visibility === 'hidden') return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };
    const snippet = clean(params && params.text).slice(0, 48).toLowerCase();
    let editorPresent = false;
    let editorCleared = false;
    let snippetMatched = false;
    for (let i = 0; i < 20; i += 1) {
      const main = document.querySelector('main') || document.body;
      const ed = main.querySelector('[role="textbox"][aria-label="Text editor for creating comment"]');
      editorPresent = Boolean(ed);
      editorCleared = Boolean(ed && clean(ed.innerText).length === 0);
      const boxes = Array.from(main.querySelectorAll('[data-testid="expandable-text-box"]')).slice(1);
      snippetMatched = Boolean(snippet && boxes.some((b) => clean(b.innerText).toLowerCase().includes(snippet)));
      if ((editorPresent && editorCleared) && snippetMatched) break;
      await sleep(250);
    }
    const alerts = Array.from(document.querySelectorAll('[role="alert"]'))
      .filter(isVisible)
      .map((el) => clean(el.innerText))
      .filter((t) => /error|failed|couldn.?t|unable|something went wrong|try again/i.test(t));
    return {
      editorPresent,
      editorCleared,
      snippetMatched,
      errorAlert: alerts.join(' | ')
    };
    """#

    private static let linkedInRepostPreflightDomJS = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const postUrn = clean(params && params.postUrn);
    let pageMatchesUrn = false;
    try {
      pageMatchesUrn = Boolean(postUrn && decodeURIComponent(location.href).includes(postUrn));
    } catch (_) {
      pageMatchesUrn = Boolean(postUrn && location.href.includes(postUrn));
    }
    let focal = null;
    let repostBtn = null;
    for (let i = 0; i < 20; i += 1) {
      const main = document.querySelector('main') || document.body;
      focal = main.querySelector('button[aria-label^="Reaction button state:"], [data-testid="expandable-text-box"]');
      repostBtn = main.querySelector('button[aria-label="Repost"]');
      if (focal && repostBtn) break;
      await sleep(250);
    }
    const disabled = repostBtn ? Boolean(repostBtn.disabled || repostBtn.getAttribute('aria-disabled') === 'true') : false;
    return {
      pageMatchesUrn,
      focalFound: Boolean(focal),
      repostFound: Boolean(repostBtn),
      repostDisabled: disabled
    };
    """#

    private static let linkedInEngageStateDomJS = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const isVisible = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const st = window.getComputedStyle(el);
      if (!st || st.display === 'none' || st.visibility === 'hidden') return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };
    const readCsrf = () => {
      const m = document.cookie.match(/(?:^|;\s*)JSESSIONID=([^;]+)/);
      if (!m) return '';
      let val = m[1].trim();
      try { val = decodeURIComponent(val); } catch (_) {}
      if (val.length >= 2 && val.startsWith('"') && val.endsWith('"')) val = val.slice(1, -1);
      return val;
    };
    const action = clean(params && params.action).toLowerCase();
    const postUrn = clean(params && params.postUrn);
    let main = document.querySelector('main') || document.body;
    let reactionBtn = null;
    let repostBtn = null;
    let menuBtn = null;
    for (let i = 0; i < 20; i += 1) {
      main = document.querySelector('main') || document.body;
      reactionBtn = main.querySelector('button[aria-label^="Reaction button state:"]');
      repostBtn = main.querySelector('button[aria-label="Repost"]');
      menuBtn = main.querySelector('button[aria-label^="Open control menu for post by"]');
      if (reactionBtn || repostBtn || menuBtn) break;
      await sleep(250);
    }

    const reactionAria = reactionBtn ? String(reactionBtn.getAttribute('aria-label') || '') : '';
    const isLiked = Boolean(reactionBtn && reactionAria && !/no reaction/i.test(reactionAria));

    let hasSave = false;
    let hasUnsave = false;
    if ((action === 'save' || action === 'unsave') && postUrn) {
      try {
        const csrf = readCsrf();
        if (csrf) {
          const res = await fetch('/voyager/api/feed/updates/' + encodeURIComponent(postUrn), {
            credentials: 'same-origin',
            headers: {
              'csrf-token': csrf,
              'x-restli-protocol-version': '2.0.0',
              accept: 'application/vnd.linkedin.normalized+json+2.1'
            }
          });
          if (res.ok) {
            const data = await res.json();
            const inc = Array.isArray(data && data.included) ? data.included : [];
            const byUrn = Object.create(null);
            for (const x of inc) {
              if (x && typeof x.entityUrn === 'string') byUrn[x.entityUrn] = x;
            }
            const focalRef = data && data.data && typeof data.data['*value'] === 'string' ? data.data['*value'] : '';
            const focalU2 = focalRef ? byUrn[focalRef] : null;
            const actionsRef = focalU2 && focalU2.updateMetadata && (focalU2.updateMetadata['*updateActions'] || focalU2.updateMetadata.actionsUrn);
            const focalActions = actionsRef ? byUrn[actionsRef] : null;
            let matchedSave = null;
            if (focalActions && Array.isArray(focalActions.actions)) {
              for (const act of focalActions.actions) {
                const saveRef = act && act['*saveAction'];
                if (typeof saveRef === 'string' && byUrn[saveRef]) {
                  matchedSave = byUrn[saveRef];
                  break;
                }
              }
            }
            if (!matchedSave) {
              const saveActions = inc.filter((x) => x && typeof x.$type === 'string' && x.$type.includes('SaveAction'));
              matchedSave = saveActions.find((s) => typeof s.entityUrn === 'string' && s.entityUrn.includes(postUrn)) || null;
            }
            if (matchedSave && typeof matchedSave.saved === 'boolean') {
              hasSave = !matchedSave.saved;
              hasUnsave = matchedSave.saved;
            }
          }
        }
      } catch (_) {}
    }

    const toastText = Array.from(document.querySelectorAll('[role="alert"], [data-testid="toasts-title"]'))
      .filter(isVisible)
      .map((el) => clean(el.innerText))
      .filter(Boolean)
      .join(' | ');
    const errorAlert = /error|failed|couldn.?t|unable|something went wrong|try again/i.test(toastText) ? toastText : '';

    let pageMatchesUrn = false;
    try {
      pageMatchesUrn = Boolean(postUrn && decodeURIComponent(location.href).includes(postUrn));
    } catch (_) {
      pageMatchesUrn = Boolean(postUrn && location.href.includes(postUrn));
    }

    return {
      pageMatchesUrn,
      focalFound: Boolean(reactionBtn || repostBtn || menuBtn),
      reactionFound: Boolean(reactionBtn),
      reactionDisabled: reactionBtn ? Boolean(reactionBtn.disabled || reactionBtn.getAttribute('aria-disabled') === 'true') : false,
      isLiked,
      repostFound: Boolean(repostBtn),
      repostDisabled: repostBtn ? Boolean(repostBtn.disabled || repostBtn.getAttribute('aria-disabled') === 'true') : false,
      hasSave,
      hasUnsave,
      successToast: /repost successful/i.test(toastText),
      savedToast: /item saved|saved to your/i.test(toastText),
      unsavedToast: /removed from saved|unsaved/i.test(toastText),
      errorAlert
    };
    """#

    private static let linkedInDeletePreflightDomJS = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const handleFromUrl = (href) => {
      const m = String(href || '').match(/\/in\/([^/?#]+)/i);
      if (!m) return '';
      try { return decodeURIComponent(m[1]); } catch (_) { return m[1]; }
    };
    const readCsrf = () => {
      const m = document.cookie.match(/(?:^|;\s*)JSESSIONID=([^;]+)/);
      if (!m) return '';
      let val = m[1].trim();
      try { val = decodeURIComponent(val); } catch (_) {}
      if (val.length >= 2 && val.startsWith('"') && val.endsWith('"')) val = val.slice(1, -1);
      return val;
    };
    const postUrn = clean(params && params.postUrn);

    let main = document.querySelector('main') || document.body;
    let menuBtn = null;
    for (let i = 0; i < 20; i += 1) {
      main = document.querySelector('main') || document.body;
      menuBtn = main.querySelector('button[aria-label^="Open control menu for post by"]');
      if (menuBtn) break;
      await sleep(250);
    }

    // Authoritatively resolve viewer handle, focal post author, and focal DELETE permission from Voyager.
    let viewerHandle = '';
    let voyagerAuthorHandle = '';
    let voyagerHasYou = false;
    let hasDeleteMenuItem = false;
    let voyagerUrnMatched = false;
    try {
      const csrf = readCsrf();
      if (csrf) {
        const hdrs = {
          'csrf-token': csrf,
          'x-restli-protocol-version': '2.0.0',
          accept: 'application/vnd.linkedin.normalized+json+2.1'
        };
        const [meRes, postRes] = await Promise.all([
          fetch('/voyager/api/me', { credentials: 'same-origin', headers: hdrs }),
          postUrn ? fetch('/voyager/api/feed/updates/' + encodeURIComponent(postUrn), { credentials: 'same-origin', headers: hdrs }) : Promise.resolve(null)
        ]);
        if (meRes && meRes.ok) {
          const meData = await meRes.json();
          const inc = Array.isArray(meData && meData.included) ? meData.included : [];
          const me = inc.find((x) => x && typeof x.publicIdentifier === 'string' && x.publicIdentifier.length > 0);
          if (me) viewerHandle = me.publicIdentifier;
        }
        if (postRes && postRes.ok) {
          const pData = await postRes.json();
          const inc = Array.isArray(pData && pData.included) ? pData.included : [];
          const byUrn = Object.create(null);
          for (const x of inc) {
            if (x && typeof x.entityUrn === 'string') byUrn[x.entityUrn] = x;
          }
          const focalRef = pData && pData.data && typeof pData.data['*value'] === 'string' ? pData.data['*value'] : '';
          const focalU2 = focalRef ? byUrn[focalRef] : null;
          if (focalU2 && focalU2.$type === 'com.linkedin.voyager.feed.render.UpdateV2') {
            const metaUrn = (focalU2.updateMetadata && typeof focalU2.updateMetadata.urn === 'string' ? focalU2.updateMetadata.urn : '')
              || (pData.data && typeof pData.data.urn === 'string' ? pData.data.urn : '');
            voyagerUrnMatched = Boolean(metaUrn && metaUrn.includes(postUrn));
            const actionsRef = focalU2.updateMetadata && (focalU2.updateMetadata['*updateActions'] || focalU2.updateMetadata.actionsUrn);
            const focalActions = actionsRef ? byUrn[actionsRef] : null;
            if (focalActions && Array.isArray(focalActions.actions)) {
              hasDeleteMenuItem = focalActions.actions.some((a) => String(a && a.actionType || '') === 'DELETE');
            }
            if (focalU2.actor) {
              const target = focalU2.actor.navigationContext && typeof focalU2.actor.navigationContext.actionTarget === 'string'
                ? focalU2.actor.navigationContext.actionTarget
                : '';
              voyagerAuthorHandle = handleFromUrl(target);
              const supp = focalU2.actor.supplementaryActorInfo && typeof focalU2.actor.supplementaryActorInfo.text === 'string'
                ? focalU2.actor.supplementaryActorInfo.text
                : '';
              voyagerHasYou = /[•·]\s*You\b/i.test(supp);
            }
          }
        }
      }
    } catch (_) {}

    if (!viewerHandle) {
      const selfLink = document.querySelector('a[data-view-name="identity-self-profile"], [data-view-name="identity-module"] a[href*="/in/"]');
      if (selfLink) viewerHandle = handleFromUrl(selfLink.getAttribute('href'));
    }

    // Inspect strictly the first focal author header link in <main> (never a comment or reshared child link).
    const postAuthorLinks = Array.from(main.querySelectorAll('a[href*="/in/"]'))
      .filter((a) => !a.closest('aside'));
    const focalAuthorLink = postAuthorLinks.find((a) => /[•·]\s*(?:You|1st|2nd|3rd|Following)\b/i.test(clean(a.innerText)))
      || postAuthorLinks.find((a) => clean(a.innerText).length > 0)
      || postAuthorLinks[0]
      || null;
    const domAuthorHandle = focalAuthorLink ? handleFromUrl(focalAuthorLink.getAttribute('href')) : '';
    const domHasYou = Boolean(focalAuthorLink && /[•·]\s*You\b/i.test(clean(focalAuthorLink.innerText)));
    const authorHandle = (voyagerAuthorHandle && domAuthorHandle && voyagerAuthorHandle.toLowerCase() !== domAuthorHandle.toLowerCase())
      ? ''
      : (voyagerAuthorHandle || domAuthorHandle);
    const hasYouMarker = Boolean(voyagerHasYou && (domHasYou || !domAuthorHandle));

    let pageMatchesUrn = false;
    try {
      pageMatchesUrn = Boolean(postUrn && decodeURIComponent(location.href).includes(postUrn));
    } catch (_) {
      pageMatchesUrn = Boolean(postUrn && location.href.includes(postUrn));
    }

    return {
      pageMatchesUrn,
      voyagerUrnMatched,
      focalFound: Boolean(menuBtn),
      viewerHandle,
      authorHandle,
      hasYouMarker,
      hasDeleteMenuItem
    };
    """#

    private static let linkedInDeleteReadbackDomJS = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const clean = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    const isVisible = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const st = window.getComputedStyle(el);
      if (!st || st.display === 'none' || st.visibility === 'hidden') return false;
      const rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    };
    const readCsrf = () => {
      const m = document.cookie.match(/(?:^|;\s*)JSESSIONID=([^;]+)/);
      if (!m) return '';
      let val = m[1].trim();
      try { val = decodeURIComponent(val); } catch (_) {}
      if (val.length >= 2 && val.startsWith('"') && val.endsWith('"')) val = val.slice(1, -1);
      return val;
    };
    const targetUrn = clean(params && params.postUrn);
    const urlHasTargetUrn = () => {
      if (!targetUrn) return false;
      try { return decodeURIComponent(location.href).includes(targetUrn); } catch (_) { return location.href.includes(targetUrn); }
    };
    const targetStillOnPage = () => {
      const main = document.querySelector('main') || document.body;
      const hasMenu = Boolean(main.querySelector('button[aria-label^="Open control menu for post by"]'));
      if (urlHasTargetUrn()) {
        return hasMenu;
      }
      return Boolean(targetUrn && main.innerHTML.includes(targetUrn));
    };
    for (let i = 0; i < 20; i += 1) {
      if (!targetStillOnPage()) break;
      await sleep(250);
    }

    let voyagerGone = false;
    let postStillPresent = targetStillOnPage();
    if (targetUrn) {
      try {
        const csrf = readCsrf();
        if (csrf) {
          const res = await fetch('/voyager/api/feed/updates/' + encodeURIComponent(targetUrn), {
            credentials: 'same-origin',
            headers: {
              'csrf-token': csrf,
              'x-restli-protocol-version': '2.0.0',
              accept: 'application/vnd.linkedin.normalized+json+2.1'
            }
          });
          if (res.status === 404 || res.status === 410) {
            voyagerGone = true;
            postStillPresent = false;
          }
        }
      } catch (_) {}
    }

    const toastText = Array.from(document.querySelectorAll('[role="alert"], [data-testid="toasts-title"]'))
      .filter(isVisible)
      .map((el) => clean(el.innerText))
      .filter(Boolean)
      .join(' | ');
    const bodyText = clean((document.querySelector('main') || document.body).innerText).slice(0, 400);
    const navigatedAway = Boolean(targetUrn && !urlHasTargetUrn());
    return {
      postStillPresent,
      voyagerGone,
      navigatedAway,
      deletedToast: /post deleted|deleted your post|successfully deleted/i.test(toastText),
      notFoundBanner: /no longer available|post cannot be displayed|doesn.?t exist/i.test(bodyText),
      errorAlert: /error|failed|couldn.?t|unable|something went wrong|try again/i.test(toastText) ? toastText : ''
    };
    """#

    // MARK: - Synthetic Public Offline Fixtures

    private static let linkedInFeedVoyagerFixtureInput: JSONValue = .array([
        .object([
            "url": .string("https://www.linkedin.com/voyager/api/feed/updates?q=feed&count=10"),
            "status": .int(200),
            "body": .object([
                "data": .object([
                    "*elements": .array([
                        .string("urn:li:fs_feedUpdate:(V2,urn:li:activity:7000000000000000001)"),
                        .string("urn:li:fs_feedUpdate:(SU&V2,urn:li:sponsoredContentV2:(urn:li:activity:7000000000000000002,urn:li:sponsoredCreative:1))"),
                    ])
                ]),
                "included": .array([
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.Update"),
                        "entityUrn": .string("urn:li:fs_feedUpdate:(V2,urn:li:activity:7000000000000000001)"),
                        "urn": .string("urn:li:activity:7000000000000000001"),
                        "isSponsored": .bool(false),
                        "*value": .string("urn:li:fs_updateV2:(urn:li:activity:7000000000000000001,MAIN_FEED)"),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.render.UpdateV2"),
                        "entityUrn": .string("urn:li:fs_updateV2:(urn:li:activity:7000000000000000001,MAIN_FEED)"),
                        "updateMetadata": .object(["urn": .string("urn:li:activity:7000000000000000001")]),
                        "socialContent": .object(["shareUrl": .string("https://www.linkedin.com/posts/ada-lovelace_systems-notes-activity-7000000000000000001")]),
                        "actor": .object([
                            "name": .object(["text": .string("Ada Lovelace")]),
                            "description": .object(["text": .string("Systems Engineer at Example Labs")]),
                            "supplementaryActorInfo": .object(["text": .string("   \u{2022} 1st")]),
                            "subDescription": .object(["text": .string("1h \u{2022}   ")]),
                            "navigationContext": .object(["actionTarget": .string("https://www.linkedin.com/in/ada-lovelace?miniProfileUrn=urn%3Ali%3Afs_miniProfile%3A1")]),
                        ]),
                        "commentary": .object(["text": .object(["text": .string("Published our notes on deterministic browser workflows.")])]),
                        "content": .object([
                            "$type": .string("com.linkedin.voyager.feed.render.ImageComponent"),
                            "images": .array([
                                .object([
                                    "accessibilityText": .string("Architecture diagram"),
                                    "attributes": .array([
                                        .object([
                                            "vectorImage": .object([
                                                "rootUrl": .string("https://media.licdn.com/dms/image/v2/sample/feedshare-"),
                                                "artifacts": .array([
                                                    .object([
                                                        "width": .int(480),
                                                        "height": .int(270),
                                                        "fileIdentifyingUrlPathSegment": .string("shrink_480/diagram.jpg"),
                                                    ]),
                                                    .object([
                                                        "width": .int(1280),
                                                        "height": .int(720),
                                                        "fileIdentifyingUrlPathSegment": .string("shrink_1280/diagram.jpg"),
                                                    ]),
                                                ]),
                                            ])
                                        ])
                                    ]),
                                ])
                            ]),
                        ]),
                        "*socialDetail": .string("urn:li:fs_socialDetail:urn:li:activity:7000000000000000001"),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.SocialDetail"),
                        "entityUrn": .string("urn:li:fs_socialDetail:urn:li:activity:7000000000000000001"),
                        "liked": .bool(false),
                        "*totalSocialActivityCounts": .string("urn:li:fs_socialActivityCounts:urn:li:activity:7000000000000000001"),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.shared.SocialActivityCounts"),
                        "entityUrn": .string("urn:li:fs_socialActivityCounts:urn:li:activity:7000000000000000001"),
                        "numLikes": .int(42),
                        "numComments": .int(5),
                        "numShares": .int(3),
                        "liked": .bool(false),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.Update"),
                        "entityUrn": .string("urn:li:fs_feedUpdate:(SU&V2,urn:li:sponsoredContentV2:(urn:li:activity:7000000000000000002,urn:li:sponsoredCreative:1))"),
                        "urn": .string("urn:li:sponsoredContentV2:(urn:li:activity:7000000000000000002,urn:li:sponsoredCreative:1)"),
                        "isSponsored": .bool(true),
                        "*value": .string("urn:li:fs_updateV2:(urn:li:sponsoredContentV2:(urn:li:activity:7000000000000000002,urn:li:sponsoredCreative:1),MAIN_FEED)"),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.render.UpdateV2"),
                        "entityUrn": .string("urn:li:fs_updateV2:(urn:li:sponsoredContentV2:(urn:li:activity:7000000000000000002,urn:li:sponsoredCreative:1),MAIN_FEED)"),
                        "updateMetadata": .object(["urn": .string("urn:li:activity:7000000000000000002")]),
                        "actor": .object([
                            "name": .object(["text": .string("Example Cloud")]),
                            "description": .object(["text": .string("Promoted")]),
                            "subDescription": .object(["text": .string("Promoted")]),
                            "navigationContext": .object(["actionTarget": .string("https://www.linkedin.com/company/example-cloud/")]),
                        ]),
                        "commentary": .object(["text": .object(["text": .string("Managed databases for high-throughput teams.")])]),
                        "*socialDetail": .string("urn:li:fs_socialDetail:urn:li:activity:7000000000000000002"),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.SocialDetail"),
                        "entityUrn": .string("urn:li:fs_socialDetail:urn:li:activity:7000000000000000002"),
                        "liked": .bool(false),
                        "*totalSocialActivityCounts": .string("urn:li:fs_socialActivityCounts:urn:li:activity:7000000000000000002"),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.shared.SocialActivityCounts"),
                        "entityUrn": .string("urn:li:fs_socialActivityCounts:urn:li:activity:7000000000000000002"),
                        "numLikes": .int(10),
                        "numComments": .int(1),
                        "numShares": .int(0),
                        "liked": .bool(false),
                    ]),
                ]),
            ]),
        ])
    ])

    private static let linkedInPostVoyagerFixtureInput: JSONValue = .array([
        .object([
            "url": .string("https://www.linkedin.com/voyager/api/feed/updates/urn%3Ali%3Aactivity%3A7000000000000000001"),
            "status": .int(200),
            "body": .object([
                "data": .object([
                    "$type": .string("com.linkedin.voyager.feed.Update"),
                    "urn": .string("urn:li:activity:7000000000000000001"),
                    "permalink": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000001"),
                    "isSponsored": .bool(false),
                    "*value": .string("urn:li:fs_updateV2:(urn:li:activity:7000000000000000001,FEED_DETAIL)"),
                ]),
                "included": .array([
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.render.UpdateV2"),
                        "entityUrn": .string("urn:li:fs_updateV2:(urn:li:activity:7000000000000000001,FEED_DETAIL)"),
                        "updateMetadata": .object(["urn": .string("urn:li:activity:7000000000000000001")]),
                        "socialContent": .object(["shareUrl": .string("https://www.linkedin.com/posts/ada-lovelace_launching-v2-activity-7000000000000000001")]),
                        "actor": .object([
                            "name": .object(["text": .string("Ada Lovelace")]),
                            "description": .object(["text": .string("Founder at Example Systems")]),
                            "supplementaryActorInfo": .object(["text": .string("   \u{2022} 1st")]),
                            "subDescription": .object(["text": .string("6d \u{2022}   ")]),
                            "navigationContext": .object(["actionTarget": .string("https://www.linkedin.com/in/ada-lovelace")]),
                        ]),
                        "commentary": .object(["text": .object(["text": .string("Excited to share that we launched Example Systems v2 today.")])]),
                        "*socialDetail": .string("urn:li:fs_socialDetail:urn:li:activity:7000000000000000001"),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.SocialDetail"),
                        "entityUrn": .string("urn:li:fs_socialDetail:urn:li:activity:7000000000000000001"),
                        "liked": .bool(false),
                        "*totalSocialActivityCounts": .string("urn:li:fs_socialActivityCounts:urn:li:activity:7000000000000000001"),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.shared.SocialActivityCounts"),
                        "entityUrn": .string("urn:li:fs_socialActivityCounts:urn:li:activity:7000000000000000001"),
                        "numLikes": .int(64),
                        "numComments": .int(14),
                        "numShares": .int(3),
                        "liked": .bool(false),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.feed.Comment"),
                        "dashEntityUrn": .string("urn:li:fsd_comment:(7000000000000000201,urn:li:ugcPost:7000000000000000101)"),
                        "commenterForDashConversion": .object([
                            "title": .object(["text": .string("Grace Hopper")]),
                            "subtitle": .string("Principal Engineer"),
                            "navigationUrl": .string("https://www.linkedin.com/in/grace-hopper"),
                            "author": .bool(false),
                        ]),
                        "commentV2": .object(["text": .string("Congratulations on the launch!")]),
                        "createdTime": .int(1700000000000),
                    ]),
                ]),
            ]),
        ])
    ])

    private static let linkedInNotificationsVoyagerFixtureInput: JSONValue = .array([
        .object([
            "url": .string("https://www.linkedin.com/voyager/api/voyagerIdentityDashNotificationCards?q=notifications&count=10"),
            "status": .int(200),
            "body": .object([
                "included": .array([
                    .object([
                        "$type": .string("com.linkedin.voyager.dash.identity.notifications.Card"),
                        "entityUrn": .string("urn:li:fsd_notificationCard:(COMMENT_ON_UPDATE,urn:li:uniqueSuffix:1)"),
                        "headline": .object(["text": .string("Grace Hopper commented on your post: Great write-up!")]),
                        "headerImage": .object(["actionTarget": .string("/in/grace-hopper")]),
                        "publishedAt": .int(1700000120000),
                        "read": .bool(false),
                    ]),
                    .object([
                        "$type": .string("com.linkedin.voyager.dash.identity.notifications.Card"),
                        "entityUrn": .string("urn:li:fsd_notificationCard:(SHARED_BY_YOUR_NETWORK,urn:li:uniqueSuffix:2)"),
                        "headline": .object(["text": .string("Alan Turing shared a post about deterministic tests.")]),
                        "headerImage": .object(["actionTarget": .string("/in/alan-turing")]),
                        "publishedAt": .int(1700000060000),
                        "read": .bool(true),
                    ]),
                ])
            ]),
        ])
    ])
}
