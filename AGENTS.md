<!-- hraness-vapor:start -->
## Working on Vapor

Before changing Vapor, read the original project requests, full conversations, notes, and reviews you have permission to use. Keep private material local. Treat history as evidence. Give the most recent direction the most weight. State what the person wants to accomplish in their words and name any gaps in the evidence.

Question the model behind the problem. Compare different approaches with the same example, including what you can remove or reuse. Check primary sources where the choice depends on them. Coordinate with active work. Keep each fact in one place.

Prove the smallest useful change from start to finish before extending it. Try an interruption and a bad input. For a screen, use it from a fresh start at narrow and wide sizes. Check what people can see and do while data changes. Measure before and after. Lead with the result, show the evidence, and say what remains untested.
<!-- hraness-vapor:end -->

# Vapor Browser (`vapor-browser`): agent instructions

## Native macOS UI and performance standard

- **Always use custom Rex-native UI components**: Never use stock macOS `NSMenu` popups, `NSPopUpButton`, SwiftUI `Menu`, `Picker`, `.contextMenu`, or stock Aqua `NSButton` or chrome for in-app selectors, menus, buttons, or overlays. (The standard macOS app menu bar for Copy, Paste, and Quit in `main.swift` is the only system `NSMenu`.)
- **GPU-composited 120 Hz responsiveness**: All native AppKit views and custom controls must be layer-backed (`wantsLayer = true`, `layerContentsRedrawPolicy = .onSetNeedsDisplay`), use `CALayer` and `CATransaction` for hover and press state transitions (never CPU `draw(_:)` mutation for state changes), and match Vapor's matte charcoal (`#1e1f22`) palette and monospace typography.
- **Smooth scrolling**: Any scrollable native view in Vapor Browser must use layer-backed `NSScrollView` (`wantsLayer = true`, `layerContentsRedrawPolicy = .onSetNeedsDisplay`) with custom matte overlay scrollers, never unstyled Aqua scrollers or layout-churning scroll containers.

## Writing and documentation standards (`WRITING.md` & `STYLE.md`)

Use the [Vapor README guide](https://github.com/vaportown/.github/blob/main/README_GUIDELINES.md#keep-readmes-and-vaportown-aligned) for the opening and first example. Keep a copyable [Ask your agent](https://github.com/vaportown/.github/blob/main/DOCUMENTATION_GUIDELINES.md#offer-a-copyable-agent-prompt) request beside the manual setup steps. After a shared section changes, [update the website from the merged README](https://github.com/vaportown/vaportown/blob/main/docs/engineering/content-review.md#update-a-developer-guide).

All coding and writing agents must read and obey synced [`WRITING.md`](WRITING.md) and [`STYLE.md`](STYLE.md) (canonical source in `vaportown/.github`) before touching any copy, `README.md`, `docs/*.md`, `skills/vapor-browser/SKILL.md`, CLI help or error strings, or AppKit UI labels:

- **Builder-to-builder register:** Lead with the user's capability in concrete developer English, state the mechanism that makes it true in one sentence, and show an executable command or representative output immediately.
- **Punctuation and casing:** Zero em dashes (`U+2014`) in authored prose, Oxford comma everywhere (`Claude Code, Codex, and Antigravity`), sentence case for headings, buttons, and table headers, and zero exclamation marks or all-caps emphasis.
- **Banned lexicon:** Never use AI-slop vocabulary (*delve, seamless, robust, powerful, unlock, empower, elevate, landscape, harness* as a verb, *battle-tested, first-class*), filler intensifiers (*simply, just, easily, effortlessly, cleanly, genuinely, really*), self-grading adjectives (*calm, honest, plain, clear, real, checked, lightweight, thoughtful*), or PR-diff markers (*now, no longer, still, existing, formerly, v0.2*) outside `CHANGELOG.md`.
- **Backstage vs. frontstage:** Explain user-facing capabilities such as demonstrated workflows (`teach`, `capabilities`, and `run`) and session history in concrete developer terms first, and keep internal TLA+ and state-machine identifiers (`BrowserSessionLedger`, `NoStaleRefAction`, `EngramExecution.tla`) inside `## Verification & architecture`.
- **Canonical names and URLs:** Write `Vapor` and `Vapor Browser` in prose (`vapor-browser` for the CLI binary; `VaporBrowser.app` for the macOS bundle). Point every repository and raw asset URL to `vaportown/*` (never `hraness/*`).

## Agent rules installed on a person's machine

`vapor-browser setup-agents` writes global agent instructions and a copy of `SKILL.md` for each harness it detects. `scripts/install.sh` runs it by default. Pass `--no-agent-rules` to skip it. Use `vapor-browser setup-agents --uninstall` to remove managed rules and skills. Uninstall leaves edited skills, linked skill files, and linked Antigravity rule files in place. `--agent <claude|codex|antigravity|all>` limits the run to one harness or forces all three, and `--dry-run` reports changes without writing.

| Harness | Detected by | Rules | Skill |
| --- | --- | --- | --- |
| Claude Code | `$CLAUDE_CONFIG_DIR`, else `~/.claude` | Marked block in `CLAUDE.md` there | `skills/vapor-browser/SKILL.md` there |
| Codex | `$CODEX_HOME`, else `~/.codex` | Marked block in `AGENTS.md` there | `skills/vapor-browser/SKILL.md` there |
| Antigravity | `~/.gemini` | Dedicated file `~/.gemini/config/rules/vapor-browser.md` | `~/.gemini/config/skills/vapor-browser/SKILL.md` |

- The marked block sits between `<!-- vapor-browser:start -->` and `<!-- vapor-browser:end -->`. Never edit text outside it in a person's file.
- The Antigravity rule file starts with `---`, `trigger: always_on`, `---`. Antigravity discards a rule file whose trigger it does not recognize, so keep that exact spelling.
- Every harness loads this text into every session on the machine of whoever installs Vapor Browser. Keep it generic: no details of one person's machine, sign-ins, profiles, paths, or workflow. Address "the person", never "the owner" or "the user".
- Follow [`STYLE.md`](STYLE.md) in the rules and the skill: no em dashes, no banned words, and sentences of 28 words or fewer. Keep the rules block short.
- Keep the rules block (`AgentRulesInstaller.managedBlock` in `Sources/VaporBrowserCore/AgentSetup.swift`) consistent with `skills/vapor-browser/SKILL.md`. `VaporSkillDocument.markdown` in `Snapshot.swift` must match `SKILL.md` byte for byte; `SnapshotTests` fails when they differ.
- Protect the person's files. If a file cannot be read as UTF-8 text, skip that harness and name the file in the outcome. Replace or remove a skill only when its frontmatter says `name: vapor-browser` and its SHA-256 matches a shipped copy. When changing `SKILL.md`, append the new digest to `shippedSkillDigests` in `AgentSetup.swift`. Keep previous digests for upgrades. Delete the Antigravity rule only if its frontmatter and one marked block occupy the whole file.
- Check every current and previous setup path, even for `--agent` with one harness. Skip installation if one file serves different roles. Never rewrite or remove a hard-linked file, even if its other path lies outside the setup directories. Never remove a shared file, a symlink, or a file under a linked directory up to and including the harness root. Write through a symlink to independent dotfiles so the link survives.
- Changing an install path needs a migration. List the previous path in `legacyInstructionsFiles` or `legacySkillFiles`, remove only what Vapor Browser wrote there (the marked block, or a skill matching a shipped digest), and report it in the outcome's `migrations`. `--uninstall` cleans the previous paths too. The previous Antigravity paths were `~/AGENTS.md` and `~/.gemini/antigravity-cli/skills/vapor-browser/SKILL.md`.
- Cover changes in `Tests/VaporBrowserCoreTests/AgentSetupTests.swift`. Tests use a temporary home through `AgentSetupEnvironment`; never run `setup-agents` or `scripts/install.sh` against a real home directory to test a change.

## Names and required behaviour (`vapor-spec`)

- [`vaportown/vapor-spec`](https://github.com/vaportown/vapor-spec) defines the name of each Vapor concept and the behaviour each product must show. `.spec/` pins one commit of it. Use the glossary's words in new code, interface text, and documents: a harness is one AI subscription set up on a machine, and a session is one conversation with a harness.
- The `Detect changed scopes` job checks each pull request. Merge requires `Required`, which fails if a CI job fails or is cancelled. The spec check rejects new uses of retired names, unknown statement IDs, and an index that differs from the locked commit.
- Cite the statement a change implements or tests with a marker comment. The vapor-spec README shows the syntax.
- Never edit `.spec/index.json` or `.spec/lock.json` by hand, and never raise a count in `.spec/ledger.json`. An exception in `.spec/repo.json` needs a reason a reviewer would accept.

<!-- claim[spec.pin] -->
Read the passkey algorithm rule at this product’s pinned revision with [Cumulus](https://github.com/vaportown/cumulus) 0.13. Run these commands from the repository root with a trusted vapor-spec clone beside it. The clone must contain the commit in `.spec/lock.json`.

<!-- watch[spec.pin] -->
```sh
cumulus spec show crypto.passkey.alg-explicit
cumulus spec check --verify-pin ../vapor-spec --diff-base origin/main
VAPOR_SPEC_DIR=../vapor-spec sh ../vapor-spec/tool/ci-check.sh origin/main
```

<!-- watch[spec.pin] -->
The native check compares `.spec/index.json` with the index at the locked commit. Run the last command before pushing. It uses the checker from that commit.

<!-- watch[spec.pin] -->
Try a conflicting rule in memory. Only `spec.pin` should reopen. A date edit in the lock file leaves the claim alone.

<!-- watch[spec.pin] -->
```sh
cumulus probe .spec/index.json --pointer /statements/crypto.passkey.alg-explicit/text --value '"Store only the public key."' --json
```

## Build and verification

- Verify repository hygiene and macOS builds with:
  ```bash
  bash scripts/verify-repo.sh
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
- The decision is made from `HTTPRequestHead` alone, before the body is read. Keep the parser strict: a duplicate or malformed `Host`, `Origin`, or `Authorization` is an error, never a guess.
- Mistakes fail closed. A missing or empty token, an invalid origin, or a non-loopback listener without a token stops the daemon from starting.
- Cover any change to the rules in `Tests/VaporBrowserCoreTests/RequestAdmissionTests.swift` and `HTTPRequestHeadTests.swift`.

## Review instructions with Cumulus

Run [Cumulus](https://github.com/vaportown/cumulus) 0.13 or later from this directory to test which edits reopen a review.

<!-- claim[browser.review] -->
```sh
cumulus affected --since origin/main --selectors
cumulus test
cumulus explain browser.tools
cumulus candidates --uncovered
cumulus check --require-reviews --summary
```

<!-- watch[browser.review] -->
Keep the full list for local review. Reserve `--changes-only` for comparing source revisions. On the saved edit from `docs.skill-tools`, a source comparison shows `browser.setup-files` and misses the changed passage in `browser.cli-mcp`.

Copy path casing from `git ls-files`. Pair a breaking edit with an unrelated edit nearby in [the test cases](cumulus.tests.json). Keep each `before` match unique and list every affected claim in `expect`. Adding `--dry-run` to the installer call must reopen `browser.setup`. Changing the plugin default should match nothing.

Use `"kind": "document"` to test a passage. Change a qualifier beside a quote and leave the quote intact. Test the skill as both a document and a source. Changing its MCP advice affects `browser.cli-mcp`. Setup checks the digest of the entire skill before replacing it. A source case for the same edit should flag `browser.setup-files`. A saved edit triggers both reviews. A different command in a journey should break `browser.journeys`. Include the claim in `expectBroken` so the test also catches removal of the command check.

[The selectors](cumulus.json) link the README, this guide, and the skill to platform requirements, installer choices, MCP behavior, and [vlint replays](vlint.journeys.json). Verify the observed count and the command examples against the tests. Use a temporary home and synthetic profiles. For `browser.profiles`, compare two tabs in one profile, a second profile, and a temporary tab. Follow the profile name through the store lookup and UUID calculation, then compare both diagram themes with the README. Inspect affected passages before updating a selector or recording evidence. CI requires evidence for every claim, including the text surrounding each quote.

Look up a provider notice in the registry. Omit `--registry-only` in a checkout to see the passages. Cumulus reads local files. Open both official guides every 30 days and after a notice. Compare the README examples with the output of each `mcp-config` command with and without `--json`.

- `cumulus references https://antigravity.google/docs/mcp/ --registry-only` finds the global and workspace paths. Keep the trailing slash.
- `cumulus references https://code.claude.com/docs/en/mcp --registry-only` finds the registration scopes and the skill's tool search advice. Check the default with `claude mcp add --help`. Do not run the printed registration command.

Replay the desktop and handoff groups when the mapped commands or instructions change and every 180 days. Compare the fresh checkpoints with the complete map. Test output limits with `python3 scripts/test-cli-output.py "$(swift build --show-bin-path)/vapor-browser"`. See `maxAgeDays` in each claim for its review interval. Use `cumulus record ID supported --evidence "Revision and observed result" > review.next.json`. Inspect the result before replacing `cumulus.reviews.json`.

## Browser actions and journey coverage

Use the shared controls in `Sources/VaporBrowserUI/BrowserSurface.swift`. Start with the effect a person expects, then choose the treatment.

| Intent | Control | Example |
| --- | --- | --- |
| Commit the one action in focus | Label with `.inverted` | Return to agent, replaced by Open link during editing |
| Leave or change the current mode | Label with `.secondary` | Cancel, Hide, Close, Reset filter |
| Choose between identities | Equal-width `.secondary` labels with no default | Two saved passkeys |
| Remove data | `.destructive` label and a review naming the scope | Remove cookie, Clear all cookies |
| Navigate using a familiar toolbar command | Symbol, tooltip, and accessibility label | Back, Forward, Reload, History, Settings |
| Scan a list of destinations | Category symbol with title and context | A site, session, or handoff |

- The first visit gives one way to start and the shortcut back. Keep web search opt-in when the address field searches local history. At 420 by 280 points, keep the usage notice readable and every suggestion reachable by scrolling and arrow keys.
- At 560 by 388 points, keep the page result, handoff instruction, and active action visible together. Escape closes the link editor before it can cancel a handoff. A review never approves on Return.
- `vlint.journeys.json` groups offscreen tests by desktop window and handoff tab. Run `bash scripts/replay-desktop-browser.sh testAddressNavigationAndRecovery` or `bash scripts/replay-handoff.sh HandoffLayoutTests` for a focused edit. Omit the argument to capture the group.
- Add each checkpoint to a step and test its outcome in XCTest. Include steps without images for cancellation, interruption, and other outcomes that a picture cannot demonstrate. The native budget runner compares each attempt’s fresh PNGs with the map when `VLINT_WALK_DIR` is set. A shared capture counts once.

## Replay all Browser journeys

Use Bun and full Xcode. The map groups the journeys by command. The walk runs each group once, with a separate folder under `.vlint/walks` for each command.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
bunx --package https://github.com/vaportown/vlint/releases/download/v0.9.2/vaportown-vlint-0.9.2.tgz vlint map --summary
bunx --package https://github.com/vaportown/vlint/releases/download/v0.9.2/vaportown-vlint-0.9.2.tgz vlint walk --all
```

## Handoff journey

- Use the pinned `vlint map return-to-browser-window` and `vlint walk return-to-browser-window` commands with full Xcode. This headless test checks window selection before activation. Confirm the original request selects only its own window. Closed, replaced and ambiguous requests must select none.
- Use the pinned `vlint map pin-browser-in-mission` and `vlint walk pin-browser-in-mission` commands with full Xcode. This headless replay checks the Browser client's requests and replies. It needs no running daemon. Check the Mission subject after a conflict, a manual unpin, and a change of active pass. Fall back to a session read only if the installed client lacks the context command.
- Use full Xcode (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`), since the standalone Command Line Tools omit XCTest.
- Start with the pinned `bunx --package https://github.com/vaportown/vlint/releases/download/v0.9.2/vaportown-vlint-0.9.2.tgz vlint map complete-browser-handoff`. Replay the same command with `walk complete-browser-handoff` and inspect all four PNG checkpoints.
- This journey runs the AppKit footer and `WKWebView` offscreen with synthetic HTML, a nonpersistent website store, and no network or frontmost window. Synthetic windows cannot become key or main. It exercises resizing, page submission, handoff waiter results and window visibility, Return to agent, explicit Hide, and cancellation recovery. Offscreen AppKit and `WKWebView` journeys may run directly; never bring a window in front of the owner's active screen. The required macOS CI job captures the same four checkpoints in its synthetic `handoff-preview` artifact; inspect them before delivery.

- Map and walk `stop-watching-a-tab` with the same pinned package. Inspect **Stop sharing** at 1,100 and 560 points, the restored handoff actions, and the separate paired Mac status. Check the local Watch choice, pending Vapor transfer and read-only notice at 560 points. This fixture keeps its window hidden and needs no phone, keys or live page. The separate WebKit approval and replacement case runs only on GitHub-hosted macOS.
- Use the pinned package to map and walk `choose-watch-device` on the offscreen runner. Check that Cancel, Paired iPhone and This Mac select different outcomes. Device selection alone must never approve access. Only private builds with both transports offer the choice. The existing iPhone sharing button stays separate.
- Run `vlint walk choose-watch-access` with the same pinned package on the dedicated offscreen runner. Check the origin, the two limits, and the warning about changes to the site in a 560-point window. Both buttons must stay disabled for half a second. Cancel, watch only, and tap and scroll must return separate results. This journey runs the actual review sheet without opening a service or asking for personal approval.
- Use the same offscreen runner to map and walk `choose-phone-watch-access`. Inspect all three images. Confirm that the sheet names the paired iPhone, the original site and the new site after cancellation. Both approvals require a fresh half-second hold. Replaying a click from the dismissed sheet must leave the new choice pending.
- Run `vlint walk approve-embedded-passkey` with the same pinned package and full Xcode. Allow loopback connections for the synthetic sites. Inspect both origins on the two confirmation sheets and the sample phone QR sheet. The replay uses disposable keys and requires neither a phone nor a signed-in profile.

- Run `vlint walk review-passkey-offer` with the same package. Inspect **Use passkey** at 560 and 1100 points and the **Use phone** review sheet. Confirm that a support check leaves the button hidden and returning control cancels the request.

## Standalone browser journey

- Use the pinned `bunx --package https://github.com/vaportown/vlint/releases/download/v0.9.2/vaportown-vlint-0.9.2.tgz vlint map browse-from-address` to read the checkpoints. Run the same command with `walk browse-from-address` with full Xcode and inspect each PNG.
- The journey renders the shipping AppKit window and `WKWebView` offscreen with a nonpersistent website store and simulated WebKit HTTP(S) responses. It opens a valid HTTP address, rejects an unsupported scheme at minimum window size, and opens a valid HTTPS page after the error. Keep focus and live accounts out of this fixture.
- CI also verifies the packaged app opens an HTTP link through LaunchServices with a loopback server and an isolated bundle identifier. This smoke test (`python3 scripts/test-desktop-launch.py "$(swift build --show-bin-path)/vapor-browser"`) opens a window, so run it in CI, never in front of the owner's active screen.

## File upload verification

- Map and walk `attach-a-file` with the pinned `vlint` command. The offscreen WebKit page uses a temporary file and scripted picker responses to verify cancellation, the selected bytes in the form, and dismissal on navigation. Inspect checkpoints 08 and 09.

## Cookie settings and session history journeys

- Map and walk `inspect-site-cookies` with the pinned `vlint` command. The offscreen fixture uses two temporary WebKit stores and verifies the matching-session link, cancellation, individual deletion, and store-scoped clear-all.
- Map and walk `browse-session-history` with the same pinned `vlint` command. Its synthetic history and offscreen window exercise Needs you, chronological sessions, history search, direct visit attribution, and Back and Forward navigation. Inspect checkpoints 05 through 13. Check the project and site icon, the arrival of a new visit, and the selected row after Back. Compare the personal lists before Back and after Forward. Verify that Back selects Arrival board after the open session moves to the top. To isolate the scroll and recovery path, use `bash scripts/replay-desktop-browser.sh testContinuousHistoryAndReturnToPlace` with full Xcode on macOS. The fixture uses synthetic records and never opens a site.

## Workflow confirmation journey

- Map and walk `confirm-workflow-step` with the same pinned `vlint` command as the handoff journey. It uses an offscreen native tab window to verify review details, one-time approval, explicit cancellation, and closing the tab. Inspect `05-workflow-confirmation.png` in the replay output.

## README and site images

- `docs/images/handoff-*.png` are rendered by the shipping window code, not drawn by hand. `vapor-browser render-marketing <dir>` (`Sources/VaporBrowser/MarketingRenderer.swift`) builds the handoff window offscreen with a nonpersistent website store and a synthetic sign-in page, and writes `2080×1400` PNGs. The fixture stays offline and offscreen and uses a synthetic profile.
- After changing the handoff footer or window chrome, regenerate them: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bash scripts/render-marketing.sh`, inspect each image, and commit them with the change. Check `apps/web/public/product/` in `vaportown/vaportown` and update any copies there too. The interactive handoff demo lives in `apps/web/src/components/BrowserHandoffDemo.tsx`.
- Keep README claims to what ships. It is WebKit, macOS only, and Google sign-in may be refused; state these limits where the README compares it with Chrome.

## Required test execution budgets

- `scripts/check-budgets.sh` compiles and discovers every XCTest case, then measures native execution separately from SwiftPM package planning. The Foundation core keeps its 6,000 ms limit; cold AppKit and WebKit tests have a separate required limit in the same CI job, set per runner CPU model in `budgets.json`.
- Foundation runs in seven XCTest processes. Keep unassigned suites and the trace export in the first. Run `FAULT_SIMULATION` in its own process with its SQLite journal, private packages and restart. Keep setup and repairs on disposable packages in `PRIVATE_CORE`, catalog grading, the QuickJS repair projection `REPAIR_PROJECTION` and the batch worker stop and pause cases in `CATALOG_CORE`, packet and database cases in `OPERATION_CORE`, and private histories, Substack, offline public social fixtures and the remaining site cases in `HISTORY_CORE`. Both seeded in-memory ledgers run together in `LEDGER_CORE`. Each setup test owns a fresh home. Each database, history and ledger fixture uses private temporary files or in-memory data. Keep `RedditCapabilityTests` in the same process as `BuiltInCapabilitiesTests`. The large projection has a wall clock deadline and the bulk grader starts workers across all cores. Each worker process grades up to eight fixtures of one package, each in a fresh QuickJS runtime with its own limits, and `runTransformsConcurrently` batches test transforms the same way. A worker waiting for its next input has only a 60-second idle bound. The two-second bound starts when the input's length arrives. If a worker stops before it receives an input, a new worker gets that input once. Keep the 30 hidden-content projections in `ProviderFixtureCoverageTests` beside the grader so two batches of worker processes do not start together. The MCP repair case reuses the catalog loaded for grading. Every process must pass. The 6,000 ms wall clock runs from the first launch until the last exit.
- Native cases run in eight concurrent XCTest processes. New cases stay in the first process by default. Keep both element pickers and the verification page there to reuse their WebKit view. The second runs handoff navigation, isolated page waits, cookie storage, social reads and the Substack editor in `INDEPENDENT_UI`. The third runs address navigation, embedded approval and simulated public pages in `WINDOW_UI`. The fourth runs scrolling, the passkey chooser and the Watch destination review in `HISTORY_UI`. The fifth shares a nonpersistent store for provider readback, Reddit and file pickers in `FIXTURE_UI`. Its hidden-tab chooser owns its window and checkpoints. The sixth runs the session list, search continuation, paired iPhone access review and the workflow document in `SESSION_UI`. The seventh runs compact and history suggestions, handoff layout and lifetime cases, the pasted link, conditional sign-in without an offer and the local Watch permission review in `HANDOFF_UI`. The eighth runs the synthetic cookie list and seven independent passkey and phone approval cases in `PHONE_REVIEW_UI`. Keep their disposable keys, sheets and WebKit content controllers separate. Each process owns its history directories and checkpoint names. Count all cold launches, all offscreen PNG checkpoints and the last process exit in the existing native test and startup budgets.
- Each budget times its XCTest processes from launch to the exit of the last one, after the build and test discovery. Native limits are set per runner CPU model (`maxByCpu`, capped by `max`; an unknown model is judged against `max` with a warning on a pull request and fails a push to main). The native group always runs three times, because one run of the same code read 3.8 to 14.9 s on Apple M1 (Virtual) runners. `native_ui_test_sum_ms` judges the slowest process's sum of each test's fastest time: 9,500 ms on M1 (0 of 203 jobs over; it catches about 3.8 s on a median job, and comes down when the M1 spread does or the M1 runners are retired) and 5,000 ms on M2 Pro (provisional; about 1.3 s). `native_ui_startup_ms` judges process start and exit, the fastest of three of the whole run less that run's test sum: 1,000 ms on both (M1 read 73 to 251 ms in 192 jobs; it catches about 0.86 s). A failed case in any run fails the gate, and a native process still running after 30 s is ended as hung. The job summary prints the runner CPU, every reading, each limit's regression size, and every limit a pull request changes (`max` and each model, base -> head).
- Known flakes, so a repeat is recognised and counted rather than rerun away: `HandoffLayoutTests/testVerificationPageAndHandoffControlsRemainUsable` failed once in 120 launches (December 2026, M1, throwaway matrix run 48261350492) with `XCTUnwrap failed: expected non-nil value of type "Result<NSImage, Error>"` at `HandoffLayoutTests.swift:145`: `takeSnapshot` delivered nothing within 5 s on a loaded runner (test 7.2 s). On December 17, 2026, the large Reddit thread projection exceeded its worker limit on M1 in run 50166823833 while the catalog graded fixtures in a separate process. Keep the worker limits intact and record each repeat's run and date here. On December 17, 2026, run 50168626562 on M1 closed the watchdog menu in 2.11 seconds with 10 main-thread ticks while open. The check requires more than 10. All 445 core tests passed, but core and native time budgets also failed. On December 17, 2026, all 94 native cases passed in runs 50172946321 and 50177530057 on M1. The slowest process took 9,632 ms and 9,843 ms against the 9,500 ms limit. On December 17, 2026, run 50189189457 recorded 10,416 ms on M1. On December 18, 2026 UTC, M1 run 50198994310 closed the menu in 2.07 seconds with 9 ticks. All 445 core and 95 native cases passed. The core group took 12,957 ms and the native sum was 9,767 ms. On December 18 UTC, run 50201185313 passed the core and native budgets on M1. The menu closed in 2.02 seconds with 10 ticks. Inspect the first tick and longest gap in the hosted artifact when this repeats. On December 18 UTC, M1 run 50214539149 passed all 100 native cases and 68 checkpoints. Its history worker took 9,787 ms against 9,500 ms. The two independent passkey choice cases now run in the fixture worker. Both M1 attempts of run 50223113399 on December 18 UTC passed all 445 core cases, 101 native cases three times and 35 remote cases. Core took 6,628 and 5,481 ms. Native reached 9,979 and 10,639 ms. In the second attempt, all five process sums together took 48,739 ms, above the combined 47,500 ms capacity. The session fixtures now run in a sixth process with the same timing and coverage gates. M1 run 50225829529 on December 18 UTC passed every case again. Core reached 8,315 ms. Native reached 9,575 ms, with layout cases and the chooser now split across the session and window processes. The core workers now separate isolated histories and databases from the other offline tests.
- On December 18 UTC, M1 run 50227390294 passed all 101 native cases three times. The five-process fixture group reached 9,818 ms. Its rerun timed out twice at a shared assertion in `HandoffSessionTests/testHistoryControlsFollowLocalHandoffAndSheetLifetime`. Check the first failed navigation and WebKit state if it recurs. All five steps now share a 15-second deadline, with at most five seconds for one page. Keep the native time and coverage gates intact.
- On December 18 UTC, both attempts of M1 run 50230742274 passed all 446 Foundation cases but the second process took 7,358 and 5,762 ms of test time. The 30 projections for conflicting page identities and hidden content ran alongside catalog grading and took 1,324 and 870 ms. Check the process totals before changing how tests are grouped.
- On December 18 UTC, M1 run 50231010242 passed all 445 core cases and all 101 native cases three times. Core reached 6,919 ms with 3,519 ms in the site fault simulation, and native reached 9,680 ms. The menu closed in 2.09 seconds with 10 ticks, a 135 ms first tick and a 1,080 ms gap. The probe now requests a main run loop callback every 50 ms with only one pending at a time. Count only callbacks requested and delivered while the same menu is tracking. Keep the real menu, watchdog and requirement for more than 10 ticks.
- On December 18 UTC, M1 run 50234013087 passed all 445 core, 101 native and 35 remote cases. Each of the three native passes captured all 71 checkpoints. The watchdog counted 29 callbacks with a 598 ms longest gap. Core took 8,610 ms, including 6,001 ms for the 20-seed SQLite fault simulation. The native sum reached 11,276 ms. Keep the database and the seeded restart together. The offscreen native workers now report their rendering activity until the XCTest bundle finishes. Keep activation prohibited.
- On December 18 UTC, M1 run 50237500135 passed all 446 Foundation cases in 6,780 ms. The worker running the seeded fault simulation spent 3,878 ms on that case and 6,355 ms on all its cases. Native passed at 8,786 ms and the open menu serviced 38 callbacks. Browser 0.13.3 changed journal reads and added two Foundation cases. Compare all 448 cases on that revision before attributing any change to worker placement.
- On December 18 UTC, M1 run 50240288264 passed all 448 Foundation cases in 7,099 ms, above the 6,000 ms limit. Its retry spent 2.047 seconds reading 20,000 one-byte chunks and failed the two-second assertion. Native passed at 8,717 and 7,828 ms. Compare Browser 0.13.4 with its in-place reads, extra framing test and identical payload before moving more workers. Keep both timing limits.
- On December 18 UTC, M1 run 50246988015 passed all 449 Foundation, 101 native and 35 remote cases. The first remote run spent 45.964 seconds in the text and composition case. On retry, remote took 43,536 ms and Foundation took 4,022 ms. The fifth native process reached 9,549 ms. Keep both simulated public sites together in their own views. Their session worker already has a nonpersistent store. Keep all six processes, three native passes, checkpoints and timing limits.
- On December 18 UTC, both attempts of M1 run 50252584038 passed all 449 Foundation, 101 native and 35 remote cases. Native passed at 9,168 and 8,923 ms. Foundation took 7,103 and 6,701 ms. The site worker spent 4,946 and 3,723 ms on the seeded restart and 6,860 and 6,143 ms overall. Run that restart alone. Its sibling cases can reuse the history worker's bundled catalog. Keep the same 6,000 ms limit from process launch through the last exit.
- On December 18 UTC, M1 run 50258258634 passed all 449 Foundation cases in 4,386 ms. All 101 native cases passed three times, with 71 distinct checkpoints each time. Every native worker exceeded 9,500 ms. Their sums totaled 60,531 ms against a combined capacity of 57,000 ms. Keep the explicit handoff group separate. The verification page still shares the picker’s view. Keep every cold launch, assertion and checkpoint in the timed runs.
- On December 18 UTC, both attempts of M1 run 50264145588 passed all 457 Foundation, 101 native and 35 remote cases. Each native pass produced 71 checkpoints. Foundation took 5,886 and 6,537 ms. Native reached 10,135 ms on the cookie worker and 10,411 ms on the session worker. The next assignment moved six isolated passkey cases off those workers. Start the offscreen application before creating the first cookie window and require prohibited activation before ordering offscreen windows.
- On December 18 UTC, M1 run 50275785527 passed every case twice and produced all 71 checkpoints on each native pass. The native workers took 11,735 and 10,035 ms against 9,500 ms. The latter run spent 5,910 ms on the two-store cookie review and 7,007 ms on history. Keep the synthetic cookie list off the history worker and split the two independent conditional sign-in tests between session and phone review. Reassigning these three cases and the workflow document across 21 complete hosted logs gave a median of 7,865 ms, previously 8,244 ms. Only actual hosted measurements decide the gate.
- On December 18 UTC, M1 run 50281134200 hit the large Reddit projection deadline and took 12,068 ms in Foundation and 11,416 ms in native tests. The same commit passed every case on retry, with 7,887 ms in Foundation and 13,123 ms in native tests. Six workers exceeded 9,500 ms. Six processes independently loaded all 85 starter packages. Keep the full store, CLI and catalog grading checks. A test that needs one named starter can load its complete package by ID. In six alternating local runs, all 457 Foundation cases, 101 native cases and 71 images passed. Median native CPU time fell from 16,740 to 16,008 ms. In ten separate runs, checking setup links without reading extended attributes reduced median CPU time for the 38 setup cases from 821 to 678 ms. Keep the hosted deadlines and timing limits unchanged.
- On December 18 UTC, both attempts of M1 run 50308580767 passed all 457 Foundation cases but took 6,359 and 6,139 ms. Native measured 9,858 and 8,812 ms. A profile showed the seeded simulation waiting on XCTest’s Swift error handler. In 16 alternating M4 Max trials, running odd and even seeds in two tasks reduced median test time from 1,382 to 1,187 ms and process CPU from 1,303 to 1,214 ms. Keep all 100 seeds, 150 steps per seed, per-step checks and exact totals. The seven Foundation processes still have 6,000 ms together on the hosted runner.
- On December 18 UTC, M1 run 50316714517 passed Foundation in 5,794 ms. All 103 native cases passed three times with 77 images per attempt. The session worker took 11,275 ms and was slowest in all four recent hosted measurements. Replaying the existing timings with handoff navigation, pasted link and conditional sign-in on their new workers lowered the projected median from 9,335 to 8,726 ms. The projected maximum of 9,767 ms still exceeded 9,500 ms. Keep the full hosted test and startup limits.
- On December 18 UTC, both attempts of M1 run 50324883733 passed all 457 Foundation, 103 native and 35 remote cases. Each native pass produced 77 distinct checkpoints. Foundation took 7,209 and 7,069 ms. Native reached 11,382 and 9,826 ms against 9,500 ms. The session worker was slowest both times. Moving the simulated public pages, chooser and search continuation to their new workers reduced the projected median across seven hosted logs from 9,466 to 9,365 ms. The first attempt still projects 10,857 ms. Its combined 76,639 ms exceeds the 76,000 ms available across eight processes. Keep every deadline and checkpoint. Only actual hosted measurements decide the gate.
- The same seven logs contain 457 unique Foundation cases each. Moving 19 repairs that use private stores or synthetic transforms beside setup reduced the projected median for the slower of those two processes from 5,394 to 4,874 ms and the maximum from 6,475 to 5,686 ms. The projected median across all seven processes stayed at 5,396 ms. These sums exclude startup. In six interleaved pairs on an M4 Max, checking each trace event with one lookup reduced median simulation CPU time from 1,240 to 975 ms. The 100 seeds, 150 steps per seed and ordered diagnostics stayed intact. Keep both the full trace checks and the hosted wall clock limit.
- On December 18 UTC, main runs 50346520282 and 50352514085 took 6,805 and 7,098 ms in Foundation on M1, while run 50351398659 of a branch with the same code and more fixtures took 4,081 ms on the same runner image. Every Foundation process read about 6 seconds, so the three-core runner was short of CPU. Starting one QuickJS worker per fixture took most of that CPU. Batching up to eight fixtures of one package per worker cut local Foundation CPU time from between 16.0 and 17.4 seconds to between 12.4 and 12.9 seconds, and the catalog process from about 6.3 to 3.4 seconds. Every fixture is graded. Keep one module per worker process.
- The runner uses the active build directory and verifies each discovered identity starts and passes once, both within its assigned process and across the native suite. Missing, duplicate, skipped, failed, foreign, or unsupported cases, process failures, and timeouts fail the gate. All three required budget groups run on every check, along with runner regression tests. The log identifies the three slowest tests and any unfinished case in each process. Adopting Swift Testing requires an intentional runner migration.

## Remote view code is fenced

- `Sources/VaporBrowserRemoteView` holds the remote view frame source, encoder, input injection, key-window override, and page script. No product or non-test target may depend on it, and every file in it is wrapped in `#if VAPOR_REMOTE_VIEW_LAB`, which `Package.swift` defines for debug builds alone. Nothing under `Sources/`, `skills/`, or `mcpb/` may name it, and no route, `/rpc` command, MCP tool, CLI command, socket, or XPC service may reach it until the view channel, the hold, and the presence check ship.
- `python3 scripts/check-remote-view-fence.py --binary <path>` enforces this. It checks capabilities as well as names: no product source may send synthesized events to a view's responders, use the text input client or the tracking-area owner, override `isKeyWindow`, compress video, or call WebKit's private selectors, and a fenced file holds one `#if` block with no top-level `#else`. `check-budgets.sh` runs it on the debug build, the optimized build job on the release build, and `bundle-app.sh` on the binaries it bundles. Change the fence only with its regression tests in `scripts/test-remote-view-fence.py`.
- `Tests/VaporBrowserRemoteViewTests` drives the bundled probe page in tab windows from two loopback origins. Every case that opens a web view, overrides the key window, focuses a password field, or injects input runs only on GitHub's hosted runners. A workflow sets `VAPOR_VIEW_HOST_TESTS=1`, and the cases also require `GITHUB_ACTIONS=true` and `RUNNER_ENVIRONMENT=github-hosted`. On a Mac where a person works they skip with the reason printed. The local budget runner selects `RemoteViewInputModelTests`, `RemoteViewStatePathTests`, and `RemoteViewCodecTests`. Only workflows set the switch. Never set it on a Mac where a person works.
- `swift test --filter RemoteViewCodecTests` uses synthetic pixels, a VideoToolbox encoder, and a separate decoder. It opens no windows. To exercise both WebRTC peers over a simulated link, build the test example in a trusted sibling Vapor checkout and pass its absolute path. The test verifies the received pixels, ordered input, and refusal of late messages after disconnection.
  ```sh
  (cd ../vapor && cargo build -p vapor-view-peers --example view_lab)
  VAPOR_VIEW_LAB_BRIDGE="$PWD/../vapor/target/debug/examples/view_lab" swift test --filter RemoteViewCodecTests
  ```
- The required macOS CI job builds `view_lab` and `watch_lab` from the public Vapor commit pinned in `.github/workflows/ci.yml`. When updating the pin, check the record formats against `ViewLabPeer.swift` and `ViewLabWatch.swift`. Replay both sets of tests. Only a GitHub-hosted runner can run `RemoteViewPeerTests`. It sends a hidden WebKit page through both peers, applies the returned click and text, reads the updated marker from the decoded video, and rejects stale and disconnected input. Look for `webrtc_webkit` in the `remote-view-functional` artifact.
- The hosted lab requires `VAPOR_VIEW_LAB_BINDING=1` and discovery of the local Watch approval and same-URL replacement case in `PhonePageTests`. An empty `B` request returns the 32-byte viewer offer digest followed by the 32-byte host answer digest. The helper refuses `B` after disconnect. The watch tests compare signed bytes with Rust vectors and reject a changed selection or either replaced peer. A missing or failed digest query fails the hosted run. To check the same pair locally, prefix the codec command above with `VAPOR_VIEW_LAB_BINDING=1`. These tests use disposable signing keys. Device presence requires separate verification.
- To verify a read-only watch locally, use the pinned commit in a trusted sibling Vapor checkout. The Swift fixture checks both negotiated fingerprints and the exact signed answer before connecting. It sends signed heartbeat responses and picture metadata through the reliable channel. Each picture must match the received RTP timestamp, revision, and H.264 bytes. The challenge stays inside the test. No web view opens.
  ```sh
  (cd ../vapor && cargo build --locked -p vapor-view-peers --example watch_lab)
  VAPOR_WATCH_LAB_BRIDGE="$PWD/../vapor/target/debug/examples/watch_lab" swift test --filter ViewLabWatchTests
  ```
- On Apple silicon with macOS 26 or later, Xcode 26 or later, a Rustup toolchain and the locked Cargo dependencies already cached, run `bash scripts/check-private-watch.sh ../vapor-mac ../vapor` against trusted checkouts containing the watch slot, Mac binding, encoder and optional Apple bridge. The script checks that the optional Rust archive supports macOS 14 and compiles the sources directly into a temporary XCTest bundle. It leaves shipping dependencies and the pinned TabLink snapshot untouched. All six cases must pass with no skips. The fixture signs with disposable keys and sends generated black and white frames through two connected loopback sockets. It checks the real slot, a changed pin or process, local stop, and failed and duplicate publication. A separate viewer process also receives a disposable stream, validates the signed invitation, opens its own loopback socket and displays both colors before local withdrawal clears the presentation. It never launches the apps or requests a personal grant. This does not qualify hardware presence or code signing.
- To exercise the separate input permission, run `VAPOR_WATCH_ACTION_TESTS=1 bash scripts/check-private-watch.sh ../vapor-mac ../vapor` with the optional signed action protocol available on the Apple side. All nine checks must pass. The three additional cases test the isolated page script with a synthetic DOM, a typed document channel, and disposable approvals over loopback using generated frames. They reject stale pictures and page changes. This mode never opens a real WebKit page. Keep `VAPOR_PRIVATE_TAB_CONTROL` disabled in distributions. It requires both private Watch prerequisites and a new choice on each side before any input.
- To qualify the separate encoder, use Xcode 27.3 build 27C47 on Apple silicon and run `VAPOR_WATCH_CODEC_TESTS=1 bash scripts/check-private-watch.sh ../vapor-mac ../vapor`. Repeat with `VAPOR_WATCH_ACTION_TESTS=1`. The read-only run requires seven cases and the interactive run requires ten. Both build a temporary optimized executable, check its library path, prove that the release check rejects both binaries, and exercise the same library in the loopback tests. Neither run launches or installs the app. Read [Watch package admission](docs/private-watch-admission.md) before changing the compiler, import pins, or release guard.
- For paired phone checks, use a trusted Apple checkout containing `BrowserWatchPhone.provider`, `BrowserWatchViewport.swift` and `BrowserWatchTap.swift`, and the macOS 14 SDK built with only the private `paired-watch` feature as described in the Apple checkout’s `scripts/check-private-paired-watch.sh`. Run `bash scripts/check-private-paired-watch.sh ../vapor-mac SDK_DIRECTORY ARCHIVE_SHA256 WATCH_HEADER_SHA256 PAIRED_HEADER_SHA256` here with independently verified hashes. On Apple silicon with macOS 26 and full Xcode, all thirteen cases must pass. Nine exercise the service using generated keys, synthetic pixels and a temporary Browser socket over loopback. A late authenticated record must stop the visit and show the clock warning. A tampered record must stop it without that warning. Losing window permission during a pairing check must suppress the reply even without a notification. Closing an old connection cannot stop a new visit in the same window. Four cases exercise the Apple viewer through the real provider and slot. Verify that Stop clears a decoded picture, that a replaced document cannot request media approval, and that loss of foreground on either device stops an in-flight capture. Switching back to the Browser window must never restore the old approval.
- Repeat with `VAPOR_WATCH_CODEC_TESTS=1 VAPOR_WATCH_ACTION_TESTS=1`. This builds a disposable optimized app with both private transports and input support, checks the paired transport symbol and runs all seventeen cases with the same codec. Watching remains read-only by default. The four additional cases cover a separate choice on both devices, a fresh input signature and withdrawal during a press and expansion of the pinned picture. A new permission requires a new visit. Keep `VAPOR_PRIVATE_PAIRED_WATCH`, `VAPOR_PRIVATE_TAB_CONTROL` and `VaporWatchPairedTransport` disabled in distributions. These checks do not exercise a real Keychain, pairing, physical device or local network permission.
- The private `expand-paired-watch` journey has its own [map](Tests/VaporBrowserRemoteViewTests/vlint.journeys.json) so the ordinary offscreen suite remains independent of the private SDK. Follow the [private setup](docs/private-watch-admission.md) and use the pinned `vlint map expand-paired-watch` and `vlint walk expand-paired-watch` from `Tests/VaporBrowserRemoteViewTests`. Check the clipped and moved picture refusals, one correctly mapped tap, withdrawal, and the original Browser request before activation. Keep the signed pair and physical phone checks separate.
- The Mac Watch button requires a private build with both `VAPOR_BROWSER_PRIVATE_WATCH` and the optional `VaporWatchTransport` module. Keep both disabled in distributions. Browser initiates one local approval for the held document. Pending approval does not grant page access. Only the selected, authorized foreground Vapor process can receive watch pictures. A different process, local action, replacement, hidden window or expired approval ends the visit. The iPhone action keeps its own pairing and foreground rules.
- The required group runs the functional cases, with no timing assertion. `RemoteViewMeasurementTests` runs only in the `Remote view measurements` workflow (not required), which starts after CI completes or by hand, never beside CI; it runs three times, combined by `scripts/remote-view-measurements.py`, which checks the `view_*` budgets and uploads the results. `RemoteViewQualification.table` needs a row for each macOS the measurements run on; results are in `docs/remote-view-qualification.md`.

## Daemon safety rules

- Pages may move a tab's main frame (links, `location`, `window.open`, `target="_blank"`, and server redirects) only to `http:` and `https:` (and `about:blank`). `WebNavigationPolicy` in `Sources/VaporBrowserCore/DaemonPolicy.swift` decides. Exemptions: the navigation to the exact URL the agent requested with `open` or `navigate` (not where it redirects), and back, forward, or reload, including a page's `history.back()`, because history holds only navigations that were allowed when they happened.
- The daemon never writes files a caller names. Screenshot `path` is saved by the client (`vapor-browser screenshot --out`, or the `vapor-browser mcp` bridge).
- Tabs that are visible, minimized, or in an active handoff are never reaped or evicted. A memory warning reclaims only tabs idle past the idle TTL.
- Pressing Quit (`⌘Q`) hides windows; only signals, logout or restart, and Sparkle's relaunch stop the daemon. The LaunchAgent uses `KeepAlive = true`.
- A downloaded update installs after a minute of idle checks. Every 15 seconds the service checks for open tabs, open connections, and visible desktop windows. A busy sample resets `ServiceIdleTracker`. Activity between checks can go unseen. Sparkle checks again before installing and retries every minute. Under `ServiceRestartPolicy`, only the LaunchAgent job restarts into a replacement on disk. Sparkle relaunches the app through LaunchServices without arguments. When the running daemon reports a different version, the installed bundle restarts the LaunchAgent with `kickstart -k`.
- A timed-out `open` keeps its tab (with a `warning`) only if the page committed; a load that failed or never committed closes the tab.
- Sparkle never runs in a copy bundled inside another app (for example `Vapor.app/Contents/Helpers/VaporBrowser.app`); the parent app updates it.

## Releases

- Releases happen automatically: when a version bump lands on `main` and CI passes on that commit, `.github/workflows/release.yml` (triggered by `workflow_run` of `CI`) builds, signs, notarizes, and publishes `vX.Y.Z` with the Sparkle appcast.
- Never push `v*` tags by hand. The release creates the tag; a hand-pushed tag either blocks the release (the tag already exists) or races it.
- One version bump per PR. Bump `VaporBrowserVersion.current` and `buildNumber` (+1) in `Sources/VaporBrowserCore/Lifecycle.swift`, the assertion in `Tests/VaporBrowserCoreTests/LifecycleTests.swift`, and add a `## X.Y.Z` entry to `CHANGELOG.md` (the release notes come from it).
- An unreleased version is never skipped permanently: the release gate is "tag does not exist", so the next push to `main` whose CI passes releases it. Re-run CI on `main` or use workflow manual dispatch if a commit skipped CI.
