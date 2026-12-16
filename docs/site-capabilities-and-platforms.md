# Site capabilities and cross-platform architecture

Vapor Browser runs signed-in site operations through versioned 3-file capability packages (`manifest.json`, `project.js`, and `fixtures.json`) inside the browser engine's per-profile storage. Credentials and `HttpOnly` cookies remain inside the native web view and never copy into standalone scripts.

This document specifies how capability packages scale across web and social sites on macOS, and how the same capability contract maps onto Linux (`WebKitGTK`) and Windows (`WebView2`).

## 4-rung execution model

Every site capability (`<domain>.<resource>.<verb>@<major>`) executes against a single host abstraction (`SiteCapabilityHostDriver` in `Sources/VaporBrowserCore/SiteCapabilityContracts.swift`).

```text
CLI or MCP call (`vapor-browser op run <id> --profile <name>`)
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

## Scaling across web and social sites

### Same-site API origins (`allowedApiOrigins`)

Modern web applications serve dashboard JSON from sibling API subdomains (for example `api.x.com` from `x.com`, `api.stripe.com` from `dashboard.stripe.com`, `api.github.com` from `github.com`, or `us.posthog.com` from `posthog.com`).

`WebKitNetworkTap` captures same-origin and same-site (`eTLD+1` verified by `PublicSuffixList.registrableDomain`) main-frame JSON responses up to 2 MiB per response (8 MiB total across the 32-entry per-tab ring buffer), never recording request headers, request bodies, or cookies, and dropping third-party analytics and ad domains before buffering. Capabilities receive sibling API responses only when they declare the origin explicitly in `rung1.allowedApiOrigins`. HTTPS manifests refuse HTTP downgrades.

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

### Bundled 3-file catalog and site expansion roadmap

Starter built-in capabilities ship in the same 3-file package layout (`manifest.json`, `project.js`, and `fixtures.json`) as user-installed capabilities, stored under `Sources/VaporBrowserCore/BuiltInCapabilities/<domain>/<capability-id>/`, indexed by `catalog.json`, and bundled into `VaporBrowser.app/Contents/Resources/BuiltInCapabilities`. User and project overrides install under `~/.config/vapor-browser/capabilities/<domain>/<capability-id>/`.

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
| Shipped | X, LinkedIn, Bluesky, Ahrefs, Google Search Console | `x.timeline.read@1`, `x.thread.read@1`, `x.bookmarks.read@1`, `x.search.read@1`, `x.profile.read@1`, `x.notifications.read@1`, `x.post.create@1`, `x.reply.create@1`, `x.post.quote@1`, `x.post.engage@1`, `x.post.delete@1`, `x.dm.inbox.read@1`, `x.dm.thread.read@1`, `x.dm.send@1`, `x.profile.relations.read@1`, `x.user.follow@1`, `x.user.moderate@1`, `x.thread.create@1`, `x.analytics.read@1`, `x.lists.read@1`, `x.list.timeline.read@1`, `x.dm.request.respond@1`, `linkedin.feed.read@1`, `linkedin.post.read@1`, `linkedin.profile.read@1`, `linkedin.search.read@1`, `linkedin.notifications.read@1`, `linkedin.post.create@1`, `linkedin.comment.create@1`, `linkedin.post.repost@1`, `linkedin.post.engage@1`, `linkedin.post.delete@1`, `linkedin.dm.inbox.read@1`, `linkedin.dm.thread.read@1`, `linkedin.dm.send@1`, `linkedin.company.list@1`, `linkedin.company.followers.read@1`, `linkedin.company.invitable.read@1`, `linkedin.company.invite_followers@1`, `linkedin.company.post.create@1`, `linkedin.network.connections.read@1`, `linkedin.network.invitations.read@1`, `linkedin.network.connect@1`, `linkedin.network.invitation.respond@1`, `linkedin.analytics.read@1`, `linkedin.company.posts.read@1`, `linkedin.saved.read@1`, `bluesky.feed.read@1`, `bluesky.post.read@1`, `bluesky.profile.read@1`, `bluesky.search.read@1`, `bluesky.notifications.read@1`, `bluesky.post.create@1`, `bluesky.thread.create@1`, `bluesky.post.engage@1`, `bluesky.user.follow@1`, `bluesky.post.delete@1`, `ahrefs.keywords.overview@1`, `gsc.performance.queries@1` | Same-origin GraphQL (`application/graphql` and JSON), v1.1 DM, Lists, and friendships REST + open Shadow DOM piercing, Voyager REST (`stripQuotes` CSRF cookie mirror), ATProto XRPC (`public.api.bsky.app` and `api.bsky.app` same-site tap), offscreen `requestAnimationFrame` modal pumping, `repeat_group` + `matchIndex` thread publishing, and `/v4/ke*` tap + Rung 2 semantic DOM fallback + `--attach` media uploads and preflight guards |
| Shipped | Reddit | `reddit.feed.read@1`, `reddit.comment.create@1` | Read posts and comments. Confirm the Reddit username and target before making a change. |
| Shipped | Substack | `substack.feed.read@1`, `substack.note.create@1` | Check the selected feed and viewer. Read back a note after confirmation. |
| Shipped | Instagram and Threads | `instagram.profile.read@1`, `threads.post.read@1` | Read visible page elements only. Stop at a sign-in dialog or unavailable page. |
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
