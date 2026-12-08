# Remote view qualification

These numbers decide how a remote view can use the `snapshot` frame source: a `WKWebView.takeSnapshot` of the tab's web view, copied into a pixel buffer and encoded as H.264 with VideoToolbox. The code under test is fenced (see `AGENTS.md`); no build that ships contains it.

## How it is measured

Every case that opens a web view runs only in this repository's CI. The required `macOS` job runs the functional cases (`RemoteViewInputTests`, `RemoteViewNativeUITests`, `RemoteViewSourceTests`) with no timing assertion and prints their results in the `Show remote view functional results` step. The `Remote view measurements` workflow, which is not a required check, runs `RemoteViewMeasurementTests` three times on a hosted runner, combines the runs with `scripts/remote-view-measurements.py` (the best run for a capability, the worst for a promise), checks the `view_*` budgets, and uploads every run and a summary as the `remote-view-measurements` artifact. Start it by hand from the Actions tab, or let a pull request that changes the remote view code start it.

The arrangements measured, for a tab whose page is not on the host's screen:

- **Hidden** (B1): the tab window is never ordered in, as agent tabs are; the host paces snapshots. The table ships this.
- **Private switch** (A): a window ordered in off every display with WebKit's private `_windowOcclusionDetectionEnabled` switch off. Test code only, for the record.
- **Off-display**: the same window with the switch left on.
- **Invisible on screen** (B3): a transparent, click-through window that leaves screen captures out, with one column of points on the main display.
- **Inactive policy** (B4): hidden, with `WKPreferences.inactiveSchedulingPolicy` set to `none`.

## Results

Times are milliseconds. The CI runner is an Apple M1 virtual machine with macOS 26.7.2. The columns give the three runs of one measurement job combined (best for a capability, worst for a promise), and the earlier required-group runs for comparison. The Apple M5 Max column, macOS 27.2.1, comes from one run on a development Mac before the web-view cases were limited to CI; it is not repeated.

| Measurement | M1 VM, measurement job | M1 VM, earlier runs | M5 Max, earlier |
| --- | --- | --- | --- |
| Snapshot p50, 1280 by 860 at 1x, hidden (best) | 3.0 | 4.1 to 6.6 | 1.5 |
| Snapshot p50, 1280 by 860 at 2x, hidden (best) | 11.8 | 11.6 to 41.0 | 4.1 |
| Snapshot p95, same row (worst) | 346.5 | 14.0 to 53.3 | 4.5 |
| Snapshot p50, 402 by 760 at 2x, hidden (best) | 4.2 | 5.4 to 8.6 | 2.2 |
| Snapshot p50, heavy page at 2x, hidden (best) | 19.9 | 24.6 to 28.7 | 9.6 |
| Sustained frames a second with encoding, 1280 by 860 at 2x (best) | 16.2 | 9.9 to 23.0 | 63.8 |
| Same at 1x (best) | 58.2 | not measured | not measured |
| Same at 402 by 760, 2x (best) | 31.6 | 46.8 to 49.7 | 148.5 |
| H.264 encode p50, 2560 by 1720 (best) | 17.8 | 18.3 to 23.6 | 10.1 |
| Host CPU at 15 frames a second, percent of one core | 51.0 (2x; the one run of three that kept the pace) | 52.8 to 58.1 (not checked for pace) | 24.4 |
| Host CPU per frame at 15 frames a second, 2x / 1x | 37.1 to 84.1 / 20.1 to 23.8 | | |
| Text input to marker p50 / p95, hidden (worst) | 20.8 / 448.5 | 16.8 to 136 / 966 to 1917 | 4.7 / 6.4 |
| Text input to marker p50 / p95, invisible on screen (worst) | 16.3 / 76.3 | | |
| Pointer input to marker p50 / p95, hidden (worst) | 32.1 / 65.5 | | |

Snapshot times include the copy into an IOSurface-backed pixel buffer. Input-to-marker is host time only: from injecting the input to the first snapshot whose 16-cell marker shows it, with no network, encode, or decode. Host CPU adds the test process, the web content process, and the GPU process; VideoToolbox's encoder service is not counted. The CPU figure counts only runs that delivered at least 90 percent of the target frames: at 2x the runs delivered 23, 60, and 69 of 75, so one counts; at 1x all three kept the pace at 30.5 to 35.5 percent. The encoder reported hardware.

### Arrangements, three runs

| Arrangement | Animation frames a second | Damage hint after a page change | Mutation hint after a page change | Page state |
| --- | --- | --- | --- | --- |
| Hidden (B1) | 0, 0, 0 | none | 3 to 4 ms | hidden |
| Private switch (A) | 28, 50, 61 (earlier: 32, 4, 0, 0, 30) | 7 to 28 ms | 2 to 4 ms | visible |
| Off-display, switch on | 0, 0, 0 | none | 1 to 12 ms | hidden |
| Invisible on screen (B3) | 0, 0, 0 | none | 1 to 2 ms | hidden |
| Inactive policy (B4) | 0, 0, 0 | none | 1 to 2 ms | hidden |

The page change comes from the page's own timer, not from a host script call. The mutation hint is the view script's `MutationObserver` message, which needs no animation frame (B2).

### Motion

The motion page draws an animated WebGL canvas and a 1024 by 1024 2D canvas in animation frames, and plays an H.264 file from the loopback server. Two snapshots 0.5 s apart:

| Arrangement | WebGL | Large 2D canvas | H.264 video |
| --- | --- | --- | --- |
| Hidden, invisible on screen, off-display, inactive policy | never drawn | never drawn | shown and moving, 0.7 to 1.6 s of video in 0.5 s |
| Private switch | shown and moving (in one run of three it did not move) | shown and moving | shown and moving |

The page cannot confirm that WebKit draws the large canvas with the GPU or decodes the video in hardware.

### Host pacing without the page script

With no view script, `RemoteViewSnapshotPacer` in a hidden page: a change the page made from its own timer reached a sent frame in at most 47.4 to 107.7 ms (p50 26 to 37); an unchanging page sent nothing after its first frame across 3 to 5 floor checks; an input started a burst of 2 to 5 frames over 0.33 to 0.42 s. A playing video kept the pacer in a burst for the whole run.

### Secure keyboard input

With the key-window override, focusing a password field turned on secure keyboard input for every app on the host after 32 to 915 ms. It went off 7 to 773 ms after focus moved to a text field, at once when the window closed, and within 98 ms after the process that focused it exited without cleanup. The functional test requires it off within 3 s of the window closing.

## Against the falsifying measurements

The design named three measurements that would disprove the `snapshot` rows of its latency table: a 2x snapshot p50 over 25 ms, a sustained rate under 12 frames a second, or a damage script that does not run in the hidden page.

- **The damage script does not run in a hidden page.** Disproved on macOS 26 and 27, and in every public arrangement measured on macOS 26: hidden, off-display, invisible on screen (B3), and the inactive policy (B4) all ran 0 animation frames a second. Only the private switch ran them, and not reliably on macOS 26 (from 0 to 61 a second across eight runs). The table therefore ships the hidden window with host pacing (B1) on both versions. The `MutationObserver` hint does arrive from a hidden page, in 1 to 12 ms (B2).
- **Snapshot p50 at 2x** holds: 11.8 ms on the M1 virtual machine (best of three) and 4.1 ms on the M5 Max. Its p95 does not: 346.5 ms in the worst run.
- **Sustained rate.** At 1x and at the phone's size it holds (58.2 and 31.6). At full tab size and 2x it is marginal on the M1 virtual machine (16.2 best; earlier runs 9.9 to 23.0), and the paced 15 frames a second held in only one run of three there.

So on the slow host the targets hold at 1x or at the phone's size, and at 2x only at a best run. A physical lowest supported Mac has not been measured.

## What a snapshot does not show

- **Content drawn in animation frames, in a hidden page.** A page that draws WebGL or a canvas from `requestAnimationFrame` never draws it while hidden, so a snapshot shows the canvas blank. `RemoteViewQualification.table` lists `webgl` and `accelerated_canvas` as missed on macOS 26. Content drawn from timers shows (the probe page's canvases and a cross-origin frame appeared in every arrangement), and a playing H.264 video shows and moves.
- **Interface drawn outside the web view:** `<select>` menus, date and colour pickers, context menus, `alert`, `confirm`, and `prompt`, permission prompts, the file panel, and the input method's candidate window. The view script stops the first three from opening (CI checks that no menu, colour panel, or other window opens), context menus are suppressed, dialogs and file requests go to the viewer, and a watchdog closed a menu the script missed in 2.06 s while the main thread kept running.

## Injected keys

WebKit sends a key-down the page did not handle back through `NSApp.sendEvent`. In CI, with a main menu carrying Quit, Close, Find, Settings, Hide, Use Selection for Find, and a Services-style item as sentinels, 7 of 8 injected keys (Command-Q, -W, -F, -H, -E, Command-Shift-L, F5, Escape) came back that way, and the key resend guard dropped all 7: no menu item fired, neither pasteboard changed, and no other window saw a key. The same Command-Q sent to `sendEvent` without the guard's mark fired the Quit sentinel. The test process runs as an accessory app, as the browser does.

What the guard does not cover: an injected key goes through the web view's `interpretKeyEvents`, so the host's active input method sees the non-text keys and shortcuts the injector sends.

## Qualified by hand

- The arrangements on a host with the screen locked and the display asleep, and B3 on a physical display (it failed on the CI virtual machine's display).
- Latency on a physical lowest supported Mac, with a viewer on another device, a network, and a decoder.
- Whether the GPU draws the large canvas, and whether the video is decoded in hardware.
- Camera and microphone requests in the app: in a test process without camera usage strings, WebKit neither granted nor settled the request and never asked the delegate.
- A page that writes the pasteboard after a trusted click: `navigator.clipboard.writeText` was refused (`NotAllowedError`) in the test process.
- Screen Recording capture (the `capture` source), which needs the permission.
