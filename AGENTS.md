# Vapor Browser (`vapor-browser`) — Agent Instructions

## Native macOS UI & Performance Standard

- **Always use custom Rex-native UI components**: Never use stock macOS `NSMenu` popups, `NSPopUpButton`, SwiftUI `Menu`, `Picker`, `.contextMenu`, or stock Aqua `NSButton`/chrome for in-app selectors, menus, buttons, or overlays. (The standard macOS app menu bar for Copy/Paste/Quit in `main.swift` is the only system `NSMenu`.)
- **GPU-composited 120Hz responsiveness**: All native AppKit views and custom controls must be layer-backed (`wantsLayer = true`, `layerContentsRedrawPolicy = .onSetNeedsDisplay`), use `CALayer` / `CATransaction` for hover and press state transitions (never CPU `draw(_:)` mutation for state changes), and match Vapor's matte charcoal (`#1e1f22`) palette and monospace typography.
- **Smooth scrolling**: Any scrollable native surface in Vapor Browser must use layer-backed `NSScrollView` (`wantsLayer = true`, `layerContentsRedrawPolicy = .onSetNeedsDisplay`) with custom matte overlay scrollers — never unstyled Aqua scrollers or layout-churning scroll containers.

## Build & Verification

- Verify macOS builds with:
  ```bash
  swift build --disable-sandbox -Xswiftc -warnings-as-errors
  ```
- Run tests with:
  ```bash
  swift test
  ```
- Daemon checks start a private daemon on a free port with a temporary `HOME`; they never touch the daemon on 7846:
  ```bash
  python3 scripts/test-login-handoff.py "$(swift build --show-bin-path)/vapor-browser"
  python3 scripts/test-daemon-profiles.py "$(swift build --show-bin-path)/vapor-browser"
  python3 scripts/test-daemon-hardening.py "$(swift build --show-bin-path)/vapor-browser"
  ```

## Daemon request admission

- Every HTTP request passes `RequestAdmission` (`Sources/VaporBrowserCore/RequestAdmission.swift`) before a route runs. A request can operate a signed-in profile, so the daemon refuses any `Origin` it was not told to allow, refuses preflights, refuses a `Host` it does not listen on, and sends no CORS headers by default.
- Never add a wildcard `Access-Control-Allow-Origin`, and never add a route that bypasses `admit(_:)`. A new client that runs in a web page needs an explicit `--allow-origin`, not a looser default.
- The decision is made from `HTTPRequestHead` alone, before the body is read. Keep the parser strict: a duplicate or malformed `Host`, `Origin` or `Authorization` is an error, never a guess.
- Mistakes fail closed. A missing or empty token, an invalid origin, or a non-loopback listener without a token stops the daemon from starting.
- Cover any change to the rules in `Tests/VaporBrowserCoreTests/RequestAdmissionTests.swift` and `HTTPRequestHeadTests.swift`.

## Handoff journey

- Use full Xcode (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`), since the standalone Command Line Tools omit XCTest.
- Start with the pinned `bunx --package https://github.com/vaportown/ra/releases/download/v0.4.1/hraness-ra-0.4.1.tgz ra map complete-browser-handoff`. Replay the same command with `walk complete-browser-handoff` through `host-run --mode=heavy --lane=mac-ui` and inspect all four PNG checkpoints.
- This journey runs the actual AppKit footer and WKWebView offscreen with synthetic HTML, a nonpersistent website store, and no network or frontmost window. Synthetic windows cannot become key or main. It exercises resizing, page submission, actual handoff waiter results and window visibility, Return to agent, explicit Hide, and cancellation recovery. Native journey replays use the `mac-ui` lane. The required macOS CI job captures the same four checkpoints in its synthetic `handoff-preview` artifact; inspect them before delivery.

## Standalone browser journey

- Use the pinned `bunx --package https://github.com/vaportown/ra/releases/download/v0.4.1/hraness-ra-0.4.1.tgz ra map browse-from-address` to read the checkpoints. Run the same command with `walk browse-from-address` through `host-run --mode=heavy --lane=mac-ui` with full Xcode and inspect the four PNGs.
- The journey renders the shipping AppKit window and WKWebView offscreen with a nonpersistent website store and simulated WebKit HTTP(S) responses. It opens a valid HTTP address, rejects an unsupported scheme at minimum window size, and opens a valid HTTPS page after the error. Keep focus and live accounts out of this fixture.
- CI also verifies the packaged app opens an HTTP link through LaunchServices with a loopback server and an isolated bundle identifier. To replay after building, run `python3 scripts/test-desktop-launch.py "$(swift build --show-bin-path)/vapor-browser"` through the `mac-ui` lane. This smoke test opens a window.

## File upload journey

- Map and walk `attach-a-file` with the pinned ra command and the `mac-ui` lane. This journey uses the real offscreen browser and WebKit file input with a temporary file and scripted picker responses. It verifies cancellation, the selected bytes in the form, and dismissal across navigation. Inspect checkpoints 08 and 09.

## Cookie settings journey

- Map and walk `inspect-site-cookies` with the pinned ra command on the `mac-ui` lane. The offscreen fixture uses two temporary WebKit stores and verifies the matching-session link, cancellation, individual deletion and store-scoped clear-all.

- Map and walk `browse-session-history` with the same pinned ra command and mac-ui lane. Its synthetic history and offscreen window exercise Needs you, chronological sessions, history search, human visit attribution, and Back/Forward. Inspect checkpoints 05–07.

## Workflow confirmation journey

- Map and walk `confirm-workflow-step` with the same pinned ra command and `mac-ui` lane as the handoff journey. It uses an offscreen native tab window to verify review details, one-time approval, explicit cancellation and closing the tab. Inspect `05-workflow-confirmation.png` in the replay output.

## README and site images

- `docs/images/handoff-*.png` are rendered by the shipping window code, not drawn. `vapor-browser render-marketing <dir>` (`Sources/VaporBrowser/MarketingRenderer.swift`) builds the real handoff window offscreen with a nonpersistent website store and a synthetic sign-in page, and writes 2080×1400 PNGs. No network, no frontmost window, no real account.
- After changing the handoff footer or window chrome, regenerate them: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer host-run --mode=heavy --lane=mac-ui --label=vapor-browser-screens --artifacts=docs/images -- bash scripts/render-marketing.sh`, look at each image, and commit them with the change. vapor.town serves copies of the same files from `apps/web/public/product/` in vaportown/vaportown; update those too.
- Keep README claims to what ships. It is WebKit, macOS only, and Google sign-in may be refused; say so where the README compares it with Chrome.

## Required test execution budgets

- `scripts/check-budgets.sh` strictly compiles and discovers every XCTest case, then measures native execution separately from SwiftPM package planning. The Foundation core retains its 6,000 ms limit; cold AppKit/WebKit tests have a separate required 10,000 ms limit in the same CI job.
- Core cases execute serially. Native cases run in two simultaneous XCTest processes. The original native suite stays serial in its process, along with new cases by default. The independent home and cookie fixtures use the second process. Both cold launches, all offscreen PNG checkpoints and the slower process’s exit count toward the single 10,000 ms wall-clock limit.
- The runner uses the active build directory and verifies each discovered identity starts and passes exactly once, both within its assigned process and across the native suite. Missing, duplicate, skipped, failed, foreign or unsupported cases, process failures and timeouts fail the gate. Both required budget groups always run. Runner regression tests are required by the same gate. Adopting Swift Testing requires an intentional runner migration.

## Daemon safety rules

- Pages may only move a tab's main frame (links, `location`, `window.open`, `target="_blank"`, server redirects) to `http:`/`https:` (and `about:blank`). `WebNavigationPolicy` in `Sources/VaporBrowserCore/DaemonPolicy.swift` decides. Exemptions: the navigation to the exact URL the agent asked for with `open`/`navigate` (not where it redirects), and back/forward/reload, including a page's `history.back()`: history holds only navigations that were allowed when they happened, so revisiting one cannot reach a new scheme.
- The daemon never writes files a caller names. Screenshot `path` is saved by the client (`vapor-browser screenshot --out`, or the `vapor-browser mcp` bridge).
- Tabs that are visible, minimized, or in an active handoff are never reaped or evicted. A memory *warning* only reclaims tabs idle past the idle TTL.
- A person's Quit (⌘Q) hides windows; only signals, logout/restart and Sparkle's relaunch stop the daemon. The LaunchAgent uses `KeepAlive = true`.
- A downloaded update installs when the daemon is idle (`UpdateInstallGate`: no visible or minimized window, no handoff, nothing in flight, no tab used for 5 minutes), retried every minute. Sparkle's relaunch is a no-argument LaunchServices start, which restarts the LaunchAgent (`kickstart -k`) when the running daemon reports another version, so launchd loads the new bundle even if KeepAlive respawned the old one first.
- A timed-out `open` keeps its tab (with a `warning`) only if the page committed; a load that failed or never committed closes the tab.
- Sparkle never runs in a copy bundled inside another app (for example `Vapor.app/Contents/Helpers/VaporBrowser.app`); the parent app updates it.

## Releases

- Releases happen automatically: when a version bump lands on `main` and CI passes on that commit, `.github/workflows/release.yml` (triggered by `workflow_run` of `CI`) builds, signs, notarizes and publishes `vX.Y.Z` with the Sparkle appcast.
- Never push `v*` tags by hand. The release creates the tag; a hand-pushed tag either blocks the release (the tag already exists) or races it.
- One version bump per PR. Bump `VaporBrowserVersion.current` and `buildNumber` (+1) in `Sources/VaporBrowserCore/Lifecycle.swift`, the assertion in `Tests/VaporBrowserCoreTests/LifecycleTests.swift`, and add a `## X.Y.Z` entry to `CHANGELOG.md` (the release notes come from it).
- An unreleased version is never skipped for good: the release gate is "tag does not exist", so the next push to `main` whose CI passes releases it. A docs-only push does not run CI; re-run CI on `main` or use the workflow's manual dispatch.
