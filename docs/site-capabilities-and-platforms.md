# Site capabilities and cross-platform architecture

Vapor Browser runs signed-in site operations through versioned 3-file capability packages (`manifest.json`, `project.js`, and `fixtures.json`) inside the browser engine's per-profile storage. Credentials and `HttpOnly` cookies remain inside the native web view and never copy into standalone scripts.

This document specifies how capability packages scale across web and social sites on macOS, and how the same capability contract maps onto Linux (`WebKitGTK`) and Windows (`WebView2`).

## 4-rung execution model

Every site capability (`<domain>.<resource>.<verb>@<major>`) executes against a single host abstraction (`SiteCapabilityHostDriver` in `Sources/VaporBrowserCore/SiteCapabilityContracts.swift`).

```text
CLI or MCP call (`vapor-browser op run <id> --profile <name>`)
  -> Return a matching receipt or reserve one site operation for this profile
  -> SQLite WAL receipt claim (`key`, canonical request signature)
  -> Tab acquisition + `ViewerSubjectParity` probe (cookie hash, handle, SSO origin check)
  -> Rung 0:  W3C WebMCP (`navigator.modelContext`)
  -> Rung 1a: Passive JSON network tap (same-origin + allowlisted same-site API origins)
  -> Rung 1b: In-tab `warmFetch` (relative path + allowlisted API origins + cookie mirrors)
  -> Rung 2:  Bounded semantic UI steps + offscreen scroll + isolated-world DOM projection
  -> Rung 3:  Native human handoff window (`Return to agent`)
  -> QuickJS zero-I/O projector (`EngramSandbox`) + recursive secret scrub + SQLite receipt commit
```

Two invariants govern fallback across every site:

- **Monotonic read bailout (`ReadOnlyBailout`):** Read capabilities (`safety: "read"`) descend in strict order from Rung 0 through Rung 2 up to `--max-rung`, recording `rungUsed`, `degradedFrom`, and `inspectedCount`.
- **Single-transport confirmed writes (`ConfirmedWriteSafety`):** Write capabilities (`safety: "write_confirmed"`) prepare a 15-minute `EngramWritePlan`, verify live origin and subject parity before dispatch, fence concurrent unsettled writes per `(origin, subject, capability)` in `EngramLedger`, select one transport, refuse fallback retries once dispatch starts, and require `verify_readback` (`applied`, `absent`, or `unknown`).

## Check a pause or a failing integration

Use one named profile for Instagram and Threads to keep their sessions together. Sign in to each site when it asks. Check the selected viewer on each site before continuing.

```sh
vapor-browser op health --profile instagram
vapor-browser op run instagram.profile.read@1 --profile instagram --params '{"handle":"instagram"}'
vapor-browser op run threads.profile.read@1 --profile instagram --params '{"handle":"threads"}'
```

### When to wait

Vapor Browser runs one site operation at a time per profile and registrable domain on this Mac. Instagram, threads.com, and threads.net share a limit. The two sites keep separate results and cookies. Another caller gets a busy response while the first caller holds the lock.

A viewer probe can link a verified handle or subject across profiles. The first probe in a new profile can open a tab before Browser recognizes that viewer. Instagram and Threads do not supply a verified viewer ID to these reads. A profile you visit identifies the target, so Browser never treats it as the signed-in viewer.

The limit covers reads, preparation, confirmation, reconciliation, and automatic capture scrolling. Manual browsing and direct tab commands have separate controls. Keep using the same profile and wait out a pause.

| Result | Next action |
| --- | --- |
| An operation finished | Browser waits at least two seconds between operations, or five seconds after confirmation. Automated page steps start at least 500 ms apart. |
| Another operation holds the lock | Wait for it to finish. The busy caller can reuse its key. |
| Service or execution failure | Wait at least 30 seconds. |
| Rate limit, sign-in, exhausted read paths, or uncertain write | Wait at least 60 seconds. Resolve any sign-in or write uncertainty before continuing. |
| `approval_not_shown` from `op confirm` | The review window never reached the screen, so nothing was written or declined. Ask the person, then confirm the same plan again before it expires. |
| Repeated errors | The delay doubles up to 30 minutes. A longer `Retry-After` takes precedence. |

A refusal ends the attempt, including a recognized API error inside HTTP 200. Browser can try a different read path when a projection rejects the response. A write uses one transport. If its result is `unknown`, verify the effect on the site. Record conclusive evidence with `op confirm <planId> --reconcile applied` or `--reconcile absent`. Leave the plan pending when the evidence is inconclusive.

Choose a 64-character hexadecimal `--key` before a read. After an interruption, repeat the command with the same key, parameters, profile, and subject plus `--recover`. Recovery checks the receipt without visiting the site. A replay adds no health sample.

### Read the health report

`op health --profile <name>` and `browser_op_health` return up to 128 recent groups. Each group covers one site, operation, revision, and phase. The local history database keeps the last 100 observations per group for up to 31 days, with an overall cap of 8,192. An empty list means the profile has no recent observations.

| Field | Meaning |
| --- | --- |
| `retryAfterMs` | Remaining wait for this profile and site when you requested the report. Zero means the deadline passed. An active operation can hold the lock. |
| `successRate` | `successes / attempts`, from 0 to 1. Sign-in, wrong viewer, unavailable content, and cancellation do not count as attempts. The field is absent with no attempts. |
| `phase` | A prepared plan, a confirmation, and a reconciliation have separate results. Automatic capture records the scroll result separately. |
| `lastSuccessAtMs`, `lastFailureAtMs` | Most recent success and failure in the window, measured from the Unix epoch in milliseconds. |
| `degraded` | Results with a failed earlier read path. Check `rungUsed` and `degradedFrom` in the receipt. |
| `drift` | Reads that exhausted the eligible paths. Check a fixture before attributing the failure to a site change. |
| `rejectedProjections` | Rejections by read path, including cases where a later path succeeded. |
| `changedInputs` | Rejections with an unfamiliar structure after a previous success on the same path. |

Browser compares bounded digests of field names and types. The network comparison samples the last response body. A different structure can reflect an optional field or an empty list. Health samples omit page values, request parameters, and viewer identifiers. The rate limiter keeps separate digests for viewer matching.

## Repair a read

Export a bundled read into a new directory. Save the `revisionDigest` printed by the command.

```sh
vapor-browser op export threads.profile.read@1 --out ./profile-read
```

For a local example, duplicate the `profile` case in `fixtures.json` and append it with a distinct name. In the copy, rename `rawPayload.description` to `rawPayload.bio`. Keep the expected result. Run this test and check that the new case fails.

```sh
vapor-browser op test --dir ./profile-read
```

In `project.js`, replace `clean(page.description)` with `clean(page.description ?? page.bio)`. Run the test again. When every case passes, use the revision from the export.

```sh
vapor-browser op repair ./profile-read --base <revisionDigest-from-export>
vapor-browser op inspect threads.profile.read@1
```

A repair applies to this Browser installation across profiles. It changes the offline JavaScript projection. Browser keeps the bundled page steps, request builder, origins, and sign-in checks. A change to those rules or to a write requires a reviewed package update. Keep the manifest and every prior test case intact. Use synthetic fixtures without page text, personal details, or credentials.

Browser checks that the prior projector fails at least one added case and the replacement passes them all. If the active revision changed during editing, export it again and reapply the change. To roll back, pass the revision printed by `op repair`.

```sh
vapor-browser op restore threads.profile.read@1 --base <revisionDigest-from-repair>
```

Use `op export <id> --bundled --out <new-directory>` to compare with the shipped files. When the bundled operation or its fixtures change, Browser stops using the local repair. Follow the restore command in the error, then retest before applying a new repair.

## Scaling across web and social sites

### Same-site API origins (`allowedApiOrigins`)

Modern web applications serve dashboard JSON from sibling API subdomains (for example `api.x.com` from `x.com`, `api.stripe.com` from `dashboard.stripe.com`, `api.github.com` from `github.com`, or `us.posthog.com` from `posthog.com`).

`WebKitNetworkTap` captures same-origin and same-site (`eTLD+1` verified by `PublicSuffixList.registrableDomain`) main-frame JSON responses up to 2 MiB per response (8 MiB total across the 32-entry per-tab ring buffer), never recording request headers, request bodies, or cookies, and dropping third-party analytics and ad domains before buffering. Capabilities receive sibling API responses only when they declare the origin explicitly in `rung1.allowedApiOrigins`. HTTPS manifests refuse HTTP downgrades.

### Chat services on another registrable domain

The tap and `warmFetch` never reach an API on a different registrable domain. Bluesky chat runs on the signed-in person's PDS, and Reddit Chat runs on `matrix.redditspace.com`. A signed-in Bluesky page reads everything else from the PDS too, so the Bluesky feed, post, and profile reads skip the tap when signed in and read the page. The Bluesky search and notifications reads always read the page. A Rung 2 extractor can call such a service with the session token the site keeps in its own storage, under four rules that review enforces for every package that does so:

- The extractor fixes the origin in its source (`https://matrix.redditspace.com`) or takes it only from the site's stored session for the same person. It requires `https:`, drops userinfo, and uses only `URL.origin`.
- It sends `GET` requests with `credentials: 'omit'` and the token in one header. Parameters reach the request only through fixed patterns or `URLSearchParams`.
- The token, raw headers, and error bodies never enter the extractor's result. Errors carry only a short service error code.
- The requests change nothing a person or the other side of a conversation can see: no read receipts, no read markers, and no presence (`set_presence=offline`).

The manifest's `summary` and the shipped capability table name the service. A package outside these rules needs a reviewed change to this section first.

### Page services that refuse every request (`ignoredRefusalPaths`)

After a read's first click, scroll, or navigation, a 401, 403, 408, 429, or 5xx from any same-origin path stops the read, so a throttle or block caused by the read ends it. Some pages call a service that refuses every request in Browser. TikTok's comment panel and Activity call its web messaging service under `/tiktok/v1/im/`, which always answers 403. A read manifest can list up to 8 such path prefixes in `ignoredRefusalPaths`. Each prefix names at least two whole path segments and ends with `/`, so `/tiktok/v1/im/` never matches `/tiktok/v1/imx` or `/tiktok/v1/im`. A prefix cannot overlap the read's `tapUrlSubstrings` or cover its entry paths. Browser then ignores a plain 401 or 403 from those paths on the read's own origin. A 429, a `Retry-After`, or a refusal from the read's own `tapUrlSubstrings` still stops the read. Writes cannot use the field.

### Cross-origin SSO sign-out detection (`signedOutOrigins`)

Signed-out sessions on SaaS and social dashboards frequently redirect to a dedicated authentication origin (such as `auth.ahrefs.com`, `idmsa.apple.com`, or Google sign-in). `SubjectProbeSpec.signedOutOrigins` declares expected authentication origins so `SiteCapabilityStore` escalates directly to Rung 3 human handoff (`state: "handoff_required"`, `reason: "signed_out"`) while keeping temporary tabs open for sign-in. Redirects to undeclared origins fail closed with `origin_mismatch`.

### Parameterized entry paths and feed switching

- **`entryPathRules`:** Capabilities declare optional parameter-driven URL overrides (`whenParamPresent` -> `pathTemplate`) evaluated before `entryPathTemplate`, so callers can jump straight to `/keywords-explorer/google/{{country}}/overview?keyword={{keyword}}` on Ahrefs or `/search-console/performance/search-analytics?resource_id={{site}}` on Google Search Console.
- **`tapPreSteps` and conditional steps (`whenParam` / `whenEquals`):** Read capabilities can switch UI views before polling `NetworkTap` (for example selecting `For you`, `Following`, or `both` on X) and wait up to `tapWaitMs` (capped at 15 s) for SPA hydration before scrolling or degrading to Rung 2.

### Onboarding new sites with `op capture` and `teach --capture-network`

Adding a new site starts from a live signed-in tab rather than hand-coding JSON parsers:

```sh
# Non-interactive capture on an open tab
vapor-browser op capture <tabId> --as stripe.invoices.list@1 --out ./caps/stripe-invoices --scroll-pages 1

# Interactive capture: browse or click in the native window, then choose Return to agent
vapor-browser teach <tabId> --as github.pulls.list@1 --capture-network --out ./caps/github-pulls

# Edit project.js if needed, verify offline fixtures, and install
vapor-browser op test --dir ./caps/stripe-invoices
vapor-browser op install --dir ./caps/stripe-invoices
```

The daemon scrubs every captured URL (removing credentials and redacting sensitive query keys and JWTs) and recursively redacts sensitive JSON fields before returning a `CapabilityCaptureSnapshot`. The CLI runs `SiteCapabilityCompiler` locally so the daemon never writes caller-chosen paths. Every scaffolded package includes positive, empty-match, and schema-drift fixtures graded offline inside `CQuickJS`.

### Package storage

The app ships `manifest.json`, `project.js`, and `fixtures.json` for each operation in `Sources/VaporBrowserCore/BuiltInCapabilities`. The catalog lists the package IDs. Keep personal source files in a directory you control. Use a distinct ID for a personal package and run `op install --dir <directory>` after each edit.

Browser saves a verified snapshot under `~/.config/vapor-browser/capabilities/<domain>/<capability-id>/`. It switches versions with an atomic rename. If Browser reports that local files predate verification, inspect the three files and reinstall personal packages from that directory. For a bundled ID, keep a copy of your edits and use the restore command from the error.

### Social platform matrix and modeling precedents

Every social platform added to Vapor Browser follows one modeling contract so agents and multi-platform tools can operate across sites without per-site translation tables:

1. **Seven canonical surface areas and `archetype` tags:** Every capability manifest declares an optional `archetype` (`vapor-browser op list --archetype <prefix>` and `browser_op_list`) mapping platform-specific identifiers onto shared traits:
   - **Feed and discovery:** `social.feed.read`, `social.search.read`
   - **Detail and discussion:** `social.post.read`
   - **Publishing:** `social.post.create`, `social.thread.create`, `social.reply.create`, `social.post.quote`, `social.post.repost`, `social.post.delete`
   - **Engagement:** `social.post.engage` (one capability with an `allowedValues` action enum and preflight state verification instead of separate per-reaction capabilities)
   - **Social graph and relationships:** `social.profile.read`, `social.graph.read`, `social.graph.follow`, `social.graph.moderate`, `social.graph.invitations.read`, `social.graph.invitation.respond`
   - **Direct messaging:** `social.dm.inbox.read`, `social.dm.thread.read`, `social.dm.send`, `social.dm.request.respond`
   - **Analytics, curation, and organization pages:** `social.notifications.read`, `social.analytics.read`, `social.saved.read`, `social.lists.read`, `social.org.list`, `social.org.posts.read`, `social.org.followers.read`, `social.org.invitable.read`, `social.org.invite_followers`, `social.org.post.create`
2. **Parameter and pagination conventions:**
   - Declare closed string options with `allowedValues` on `CapabilityParamSpec` (normalized case-insensitively before opening a tab) and structured string lists with `type: "array"` rather than comma-delimited strings where values may contain prose.
   - Use `maxItems` for list ceilings, `unreadOnly` for inbox and notification filters, `tab` for tabbed views, and `cursor` input with `nextCursor` / `hasMore` output where APIs support resumable pagination.
   - Use bounded `repeat_group` steps (`item`, `index`, `index1`, `isFirst`, and `isLast` loop variables, max 25 iterations, no nested loops or navigation) and optional `SemanticLocator.matchIndex` (`"0"`..`"99"`, `"last"`, or `"{{index}}"` / `"{{index1}}"`) for multi-part mutations such as thread publishing under a single human confirmation.
3. **Multi-identity and actor scoping:** Shared verbs (`dm.*`, `notifications.read`, `analytics.read`, `comment.create`, `post.engage`, `post.delete`) accept an explicit optional actor or container parameter (`companyId` on LinkedIn, `publication` on Substack, `channelId` on YouTube, `subreddit` on Reddit). Sub-namespaces (`linkedin.company.*`) are reserved for organization-only resources with no personal equivalent (`company.list`, `company.invitable.read`, `company.invite_followers`). Whenever an actor scope is active, `verify_preflight` must assert the visible page or modal actor and include that identity in `summaryDetail`.
4. **Canonical output fields alongside platform extras:** Social projections expose consistent core fields (`id`, `url`, `author`, `text`, `createdAt`, `metrics`, and `media` on posts; `messageId`, `threadId`, `sender`, `text`, and `deliveredAtMs` on DMs) alongside additive platform-specific identifiers (`tweetId`, `postUrn`, `atUri`).
5. **Onboarding and write-safety checklist:** New capabilities follow four verification gates:
   - Prefer Rung 1a passive `network_tap` (JSON and `application/graphql`) without hardcoded rotating query hashes, and scope Rung 2 DOM selectors away from floating docks and overlays.
   - Freeze resolved targets and UI branch selectors in `verify_preflight` (`resolved` and `summaryDetail`).
   - Verify post-dispatch readback (`applied`, `absent`, or `unknown`) with zero silent retries once dispatch starts.
   - Ship offline QuickJS fixtures covering positive, empty, schema-drift, wrong-target, and conflicting-signal cases.

| Wave | Target sites | Representative capabilities | Primary transport pattern |
| :--- | :--- | :--- | :--- |
| Shipped | X, LinkedIn, Bluesky, Ahrefs, Google Search Console | `x.timeline.read@1`, `x.thread.read@1`, `x.bookmarks.read@1`, `x.search.read@1`, `x.profile.read@1`, `x.notifications.read@1`, `x.post.create@1`, `x.reply.create@1`, `x.post.quote@1`, `x.post.engage@1`, `x.post.delete@1`, `x.dm.inbox.read@1`, `x.dm.thread.read@1`, `x.dm.send@1`, `x.profile.relations.read@1`, `x.user.follow@1`, `x.user.moderate@1`, `x.thread.create@1`, `x.analytics.read@1`, `x.lists.read@1`, `x.list.timeline.read@1`, `x.dm.request.respond@1`, `linkedin.feed.read@1`, `linkedin.post.read@1`, `linkedin.profile.read@1`, `linkedin.search.read@1`, `linkedin.notifications.read@1`, `linkedin.post.create@1`, `linkedin.comment.create@1`, `linkedin.post.repost@1`, `linkedin.post.engage@1`, `linkedin.post.delete@1`, `linkedin.dm.inbox.read@1`, `linkedin.dm.thread.read@1`, `linkedin.dm.send@1`, `linkedin.company.list@1`, `linkedin.company.followers.read@1`, `linkedin.company.invitable.read@1`, `linkedin.company.invite_followers@1`, `linkedin.company.post.create@1`, `linkedin.network.connections.read@1`, `linkedin.network.invitations.read@1`, `linkedin.network.connect@1`, `linkedin.network.invitation.respond@1`, `linkedin.analytics.read@1`, `linkedin.company.posts.read@1`, `linkedin.saved.read@1`, `bluesky.feed.read@1`, `bluesky.post.read@1`, `bluesky.profile.read@1`, `bluesky.search.read@1`, `bluesky.notifications.read@1`, `bluesky.post.create@1`, `bluesky.thread.create@1`, `bluesky.post.engage@1`, `bluesky.user.follow@1`, `bluesky.post.delete@1`, `ahrefs.keywords.overview@1`, `gsc.performance.queries@1` | Same-origin GraphQL (`application/graphql` and JSON), v1.1 DM, Lists, and friendships REST + open Shadow DOM piercing, Voyager REST (`stripQuotes` CSRF cookie mirror), ATProto XRPC (`public.api.bsky.app` and `api.bsky.app` same-site tap, signed out only), offscreen `requestAnimationFrame` modal pumping, `repeat_group` + `matchIndex` thread publishing, and `/v4/ke*` tap + Rung 2 semantic DOM fallback + `--attach` media uploads and preflight guards |
| Shipped | Reddit | `reddit.feed.read@1`, `reddit.comment.create@1` | Read posts and comments. Confirm the Reddit username and target before making a change. |
| Shipped | Substack | `substack.feed.read@1`, `substack.note.create@1` | Check the selected feed and viewer. Read back a note after confirmation. |
| Shipped | Instagram and Threads | `instagram.profile.read@1`, `instagram.notifications.read@1`, `instagram.saved.read@1`, `instagram.search.read@1`, `threads.post.read@1`, `threads.notifications.read@1`, `threads.search.read@1` | Read visible page elements only. Stop at a sign-in dialog or unavailable page. Opening Instagram notifications clears its badge. Instagram search lists posts and reels for words or a hashtag. It lists no people, because a people search records the query in your recent searches. Threads search reads the Top, Recent, or Profiles tab. |
| Shipped | Instagram and Threads writes | `instagram.post.engage@1`, `instagram.comment.create@1`, `instagram.user.follow@1`, `threads.post.create@1`, `threads.comment.create@1`, `threads.post.engage@1`, `threads.user.follow@1` | Each preflight records the signed-in viewer from the navigation and the target from the address and page references, and names both in the confirmation. Each click or fill re-checks that viewer, the target, and that no dialog covers the page in the same WebKit call. Instagram likes and saves, and Threads likes, act in the post's own action row. Unfollow clicks Following, then confirms only in a menu or dialog that names the same person. A comment, reply, or post reads back as applied only when exactly one matching item by the viewer appears and the composer clears. Text left in the composer reads back as absent. Threads repost is left out, because Repost opens a menu. |
| Shipped | Direct messages on Bluesky, Instagram, and Reddit | `bluesky.dm.inbox.read@1`, `bluesky.dm.thread.read@1`, `instagram.dm.inbox.read@1`, `instagram.dm.thread.read@1`, `reddit.dm.inbox.read@1`, `reddit.dm.thread.read@1`, `bluesky.dm.send@1`, `instagram.dm.send@1`, `reddit.dm.send@1` | Instagram inbox and thread GraphQL responses through the passive tap. Bluesky chat and Reddit Chat answer from a different registrable domain (the person's PDS and `matrix.redditspace.com`), so the isolated-world extractor calls them in the page with the session the site stores, and never returns the token. Bluesky and Reddit reads open no conversation and send no read receipt. Opening an Instagram thread marks it seen. Each send names the recipient in the confirmation and reads the message back. Bluesky and Reddit read it back from the chat service, and Instagram from the open thread. Bluesky and Reddit sends fill and click only inside the one visible conversation, through Reddit's open shadow roots. Instagram types in the confirmed thread and sends with Return. A Bluesky send to a handle without a conversation starts one from the profile. A Reddit send needs an existing direct chat. |
| Shipped | Direct messages on Telegram Web | `telegram.dm.inbox.read@1`, `telegram.dm.thread.read@1`, `telegram.dm.send@1` | Telegram Web A (`web.telegram.org/a/`) talks MTProto over a websocket, so the isolated-world extractor reads the rendered chat list and scrolls it in bounded steps. Both reads use the All chats list and stop at a folder, the archive, search, or the passcode lock screen. The thread read opens the chat in Telegram's Quick Preview (Alt+click), which never marks messages read or sends read receipts, reads the loaded messages, and closes the preview. If Telegram opens the chat normally instead, the read closes it and fails. Forum and community chats open only as a normal chat, so the thread read refuses them. A focused page marks unread reactions read even in the preview, so both reads stop when the Telegram tab is in front of the person. Loading Telegram Web can show the person online for a moment. A background tab loads more chats and older messages slowly or not at all, so a short result reports `hasMore: null`. `telegram.dm.send@1` takes the numeric `threadId` from the inbox read. Its preparation reads the chat list without opening the chat, names the chat title and the signed-in person in the confirmation, and refuses a forum, a community, a chat with an unsent draft, and a chat missing from All chats. The confirmed send opens the chat, which marks its messages read, then types and sends only after checking that the signed-in person, header, message list, and title match what the person confirmed. It refuses text that one of the person's loaded messages already shows. The read-back reports the message sent only when the newest own message carries the text and a sent or read tick, reports `unknown` for a clock or any second match, and closes the chat. A chat without a message box, such as a channel the person cannot post in, sends nothing and reports `absent`. If a check stops the send after the text is typed, the read-back reports `absent` and the text stays in that chat as a draft, which Telegram syncs to the person's other devices, and later sends to that chat refuse until the person sends or deletes it. |
| Shipped | Direct messages on WhatsApp Web | `whatsapp.dm.inbox.read@1`, `whatsapp.dm.thread.read@1`, `whatsapp.dm.send@1` | WhatsApp Web talks to its servers over an encrypted websocket and names no chat id in the page, so the isolated-world extractor reads the rendered chat list and uses the chat title as `threadId`. WhatsApp draws only the rows that fit its window and draws no more while the tab is hidden, so a read takes the top of the list, about 20 chats, and reports the list's size as `totalCount`. `unreadOnly` reads through WhatsApp's Unread filter and `archived` reads the Archived list, and both return the tab to All chats. Opening a chat with unread messages marks them read and sends read receipts, whatever the focus, so the thread read opens only a chat whose row shows no unread count, mark, or mention, and refuses the rest. WhatsApp marks messages that arrive while a chat is open read only in a focused window, so both reads stop when the WhatsApp tab is in front of the person. The thread read refuses to start while a chat is open, closes the chat it opened when it finishes, and fails if the chat stays open. Both reads report QR sign-in, the app lock, and another window holding the session (the "Use here" prompt, which they never click), fail while WhatsApp downloads messages from the phone, and pass on a "Computer not connected" notice. Media messages report a `kind` such as `photo`, `voice`, or `document`, with the caption or placeholder text. `whatsapp.dm.send@1` takes the chat title from the inbox read as `threadId` and works only on a WhatsApp tab that has finished loading, so run the inbox read first. Its preparation reads the drawn chat list without opening the chat and refuses a title that two drawn chats share, a chat with an unsent draft, and a chat outside the top of the list. The confirmed send opens the chat, which marks its messages read and sends read receipts, then types and sends only while that row is selected and the header shows the title. It refuses text that any loaded message in the chat already shows. If the chat list moves between preparation and confirmation, the send stops. The read-back reports the message sent only when the newest own message carries the text and a tick, reports `unknown` for a clock or any second match, and closes the chat. If a check stops the send after the text is typed, the read-back reports `absent` and the text stays in that chat as a draft, and later sends to that chat refuse until the person sends or deletes it. |
| Shipped | Ahrefs Site Explorer, Keywords Explorer, Rank Tracker, and Site Audit | `ahrefs.site.overview@1`, `ahrefs.site.backlinks@1`, `ahrefs.site.refdomains@1`, `ahrefs.site.organic_keywords@1`, `ahrefs.site.top_pages@1`, `ahrefs.site.competitors@1`, `ahrefs.keywords.ideas@1`, `ahrefs.keywords.serp@1`, `ahrefs.rank_tracker.read@1`, `ahrefs.site_audit.issues@1` | Passive tap of same-origin `/v4/` JSON (`["Ok", payload]` envelopes) with column positions from the request `shape`, a shared report-table DOM fallback, and wait-for-table or scroll steps for late reports. Rank Tracker and keyword ideas read the report table only, because their responses name no project or seed keyword. A successful read needs the requested target, mode, country, keyword, or project confirmed by the page or response, and one unrecognized row fails the read. Converts cents to dollars. |
| Shipped | Hacker News | `hn.feed.read@1`, `hn.post.read@1`, `hn.profile.read@1`, `hn.search.read@1`, `hn.notifications.read@1`, `hn.saved.read@1`, `hn.comment.create@1`, `hn.post.engage@1`, `hn.post.create@1` | Server-rendered pages on `news.ycombinator.com` read by the isolated-world extractor, with same-origin fetches for profile lists, replies, favorites, and upvoted items. Search opens the public `hn.algolia.com` JSON endpoint as its page and needs no sign-in. Replies, saved lists, and writes need a signed-in profile. Each write freezes the username from the top bar and the item or submit form, then fills and clicks only inside that form or the item's own vote and favorite links. A comment is read back from the person's comments page, a story from their submissions page, and a vote or favorite from the item page. A "posting too fast" page, an expired form, or a closed item reads back as `absent` with a reason. |
| Shipped | TikTok | `tiktok.feed.read@1`, `tiktok.post.read@1`, `tiktok.profile.read@1`, `tiktok.search.read@1`, `tiktok.notifications.read@1` | Passive tap of same-origin `/api/` JSON that the page requests and signs itself (`/api/recommend/item_list/`, `/api/following/item_list/`, `/api/post/item_list/`, `/api/search/general/full/`, `/api/search/item/full/`, `/api/search/user/full/`, and `/api/notice/multi/`). A read never builds a request or copies `X-Bogus` or `msToken`. The post read and every fallback read the page data in `script#__UNIVERSAL_DATA_FOR_REHYDRATION__` and the drawn cards, and check the requested video, handle, query, or tab against the page. The post read opens the comment panel and returns the top-level comments the page draws. In Browser, TikTok answers the profile video list with an empty body, so a profile read returns the header with `videosLoaded: false` unless the grid draws. Opening Activity shows the All tab first, and the web app sends `is_mark_read` for each tab it opens, so any notifications read may mark every notification read. Only the Followers tab reads the notice response. Other tabs read the drawn list, and a filtered tab fails unless every row is of that tab's kind, so rows from the All list are never returned as another tab. Opening a feed plays videos, and a post page likely autoplays its video, so TikTok probably counts both as views. A search may be added to TikTok's search history (unverified). TikTok's web messaging service answers 403 in Browser, so `/messages` stays empty and there are no message reads. The post and Activity reads list `/tiktok/v1/im/` in `ignoredRefusalPaths`, because the comment panel and Activity call that service. |
| Next builder ops | GitHub, Stripe, PostHog, Cloudflare, App Store Connect | `github.notifications.read@1`, `stripe.invoices.list@1`, `posthog.insights.read@1`, `cloudflare.zones.read@1`, `asc.builds.read@1` | Same-origin and sibling `allowedApiOrigins` JSON tap + `entryPathRules` |

## Cross-platform operating system design (macOS, Linux, and Windows)

Vapor Browser ships on macOS (`WKWebView` + AppKit). Linux and Windows engine qualification probes already run in CI under `qualification/native-engines/linux.c` (`WebKitGTK`) and `qualification/native-engines/windows/Program.cs` (`WebView2`). Extending the full daemon to Linux and Windows preserves the same HTTP, MCP, CLI, SQLite receipt, and 3-file capability package contracts while swapping only the host engine and native handoff window layer.

### Shared core versus OS host boundary

| Layer | Shared across all OS targets | OS-specific host adapter |
| :--- | :--- | :--- |
| Protocol and CLI | HTTP `/health`, `/v1/features`, `/profiles`, `/rpc`, `/mcp`, CLI parser, `ToolOutputCap` | LaunchAgent (`launchd`), `systemd --user` unit, Windows Service or startup entry |
| Profile identity | `StoreId` deterministic UUIDv5 (`7B6E3A40-9C2D-4F18-B5A1-3E8D7C6B5A49`) | Engine data store binding per UUID |
| Capability runtime | `SiteCapabilityContracts`, `SiteCapabilityStore`, `SiteCapabilityCompiler`, `EngramLedger`, `PublicSuffixList`, SQLite WAL receipts, `VaporEngramWorker` (`CQuickJS`) | `SiteCapabilityHostDriver` implementation (tab lifecycle, JS eval worlds, network tap, handoff UI) |
| Passkeys and handoff | WebAuthn CBOR/COSE authenticator logic and `HandoffSession` state machine | Keychain (macOS), Secret Service / `libsecret` (Linux), DPAPI / Credential Manager (Windows) |

### Engine mapping across operating systems

| Capability primitive | macOS (`WKWebView`, shipped) | Linux (`WebKitGTK 6.0` / GTK4) | Windows (`WebView2` / Chromium) |
| :--- | :--- | :--- | :--- |
| Persistent profile isolation | `WKWebsiteDataStore(forIdentifier: uuid)` | `WebKitNetworkSession(data_directory, cache_directory)` under `~/.local/share/vapor-browser/profiles/<uuid>` | `CoreWebView2Environment` with `userDataFolder` under `%LOCALAPPDATA%\VaporBrowser\profiles\<uuid>` |
| Ephemeral tabs | `WKWebsiteDataStore.nonPersistent()` | `webkit_network_session_new_ephemeral()` | `CoreWebView2ControllerOptions.IsInPrivateModeEnabled` or disposable temp `userDataFolder` |
| Document-start `NetworkTap` hook | `WKUserScript(.atDocumentStart, mainFrameOnly: true)` + `WKScriptMessageHandler` | `webkit_user_content_manager_add_script` (`WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START`, top frame) + `register_script_message_handler` | `AddScriptToExecuteOnDocumentCreatedAsync` + `WebMessageReceived` (main frame check via `Source`) |
| Isolated DOM extraction world | `WKContentWorld.world(name: "VaporBrowserSiteCap")` | Named script world via `webkit_web_view_evaluate_javascript(..., world_name)` | Isolated script injection via `AddScriptToExecuteOnDocumentCreatedAsync` or CDP `Page.createIsolatedWorld` |
| Cookie subject hash (`HttpOnly`) | `httpCookieStore.allCookies()` | `WebKitCookieManager` (`webkit_cookie_manager_get_cookies`) | `CoreWebView2CookieManager.GetCookiesAsync(origin)` |
| Offscreen virtualized scroll | Scoped `requestAnimationFrame` timer shim in `WebKitScroll.swift` | Same JS `requestAnimationFrame` shim in hidden GTK4 window or offscreen Xvfb/Wayland surface | Same JS shim plus `--disable-background-timer-throttling` on `CoreWebView2EnvironmentOptions` |
| Human handoff and write approval | Matte `#1e1f22` AppKit window + `HandoffFooter` + `WorkflowPrompt` | GTK4 window with custom CSS matching `#1e1f22` matte bar and `Return to agent` / `Cancel` buttons | Win32 / WebView2 host window with matte `#1e1f22` footer bar and confirmation dialog |
| Process sandbox | WebKit XPC content sandbox + `VaporEngramWorker` zero-I/O process | `webkit_web_context_set_sandbox_enabled(TRUE)` (GTK3/4) + bubblewrap / seccomp on `vapor-engram-worker` | Chromium AppContainer + Windows Job Object (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`) on `vapor-engram-worker` |

### Core language boundary choice

Two build topologies can share `VaporBrowserCore` across macOS, Linux, and Windows:

1. **Swift Package Manager across all three OS targets (recommended first step):** `VaporBrowserCore` depends on Foundation, SQLite3, CryptoKit (`swift-crypto` on Linux/Windows), and `CQuickJS`. Replacing Apple-only `Network.framework` (`VaporHttpServer`) with POSIX/Winsock sockets or `swift-nio` behind a thin transport facade keeps one language, one test suite (`SiteCapabilityTests`), and one `SiteCapabilityHostDriver` protocol. Linux binds C `libwebkitgtk-6.0` through a Swift system library target (`CWebKitGTK`); Windows binds `WebView2Loader` via Swift/Win32 COM interop or a thin C++ helper DLL.
2. **Rust daemon host + shared capability JSON/QuickJS contract:** If Windows Swift COM maintenance proves slower than expected, the OS daemon shell (`serve`, HTTP/MCP, SQLite WAL, `WebView2` / `WebKitGTK` host) can live in a sibling Rust crate sharing the exact 3-file package schema, `CQuickJS` worker binary, and Python E2E harness (`scripts/test-site-capabilities.py`). Because `CapabilityManifest`, `CapabilityReceipt`, `EngramWritePlan`, and `project.js` are JSON and ES modules, capability packages remain byte-identical under either host implementation.

### Qualification gates before enabling Linux or Windows releases

Each OS engine must pass four falsifying checks in CI before shipping user builds:

1. **Sandbox and profile isolation:** Two profiles opened on the same loopback origin keep cookies and `localStorage` disjoint across daemon restart, with the web content sandbox active.
2. **Offscreen virtualized scroll:** A hidden tab mounts at least 30 virtualized rows across 4 scroll steps without stealing window focus (`scripts/test-site-capabilities.py` parity).
3. **Same-site `NetworkTap` and `warmFetch`:** Same-origin and allowlisted sibling-origin JSON exchanges capture, third-party origins drop before buffering, and HTTPS-to-HTTP downgrades fail closed.
4. **Handoff and `EngramLedger` write fence:** Cross-origin SSO redirects open the native handoff window, and a simulated crash after write dispatch holds the `indeterminate` fence across restart until explicit readback reconciliation.
