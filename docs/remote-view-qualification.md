# Remote view qualification

These numbers decide how a remote view can use the `snapshot` frame source: a `WKWebView.takeSnapshot` of the tab's web view, copied into a pixel buffer and encoded as H.264 with VideoToolbox. The code under test is fenced (see `AGENTS.md`); no build that ships contains it.

## How it is measured

Every case that opens a web view runs only on GitHub's hosted runners for this repository. The required `macOS` job runs the functional cases (`RemoteViewInputTests`, `RemoteViewNativeUITests`, `RemoteViewSourceTests`) with no timing assertion and uploads their results as the `remote-view-functional` artifact. The `Remote view measurements` workflow is not a required check. It starts after CI completes, or by hand, never beside CI. It runs `RemoteViewMeasurementTests` three times and combines the runs with `scripts/remote-view-measurements.py`, taking the best run for a capability and the worst for a promise. It fails when a budget in `budgets.json` is exceeded or a measurement could not be taken. It lists every design target the runner misses under "Targets missed on this runner", and it uploads every run and the summary as the `remote-view-measurements` artifact.

The arrangements measured, for a tab whose page is not on the host's screen:

- **Hidden** (B1): the tab window is never ordered in, as agent tabs are; the host paces snapshots. The table ships this.
- **Private switch** (A): a window ordered in off every display with WebKit's private `_windowOcclusionDetectionEnabled` switch off. Test code only, for the record.
- **Off-display**: the same window with the switch left on.
- **Invisible on screen** (B3): a transparent, click-through window that leaves screen captures out, with one column of points on the main display.
- **Inactive policy** (B4): hidden, with `WKPreferences.inactiveSchedulingPolicy` set to `none`.

## Results

Figures were measured across 9 runs (three measurement jobs of three runs each) on GitHub's hosted Apple M1 virtual machine with macOS 26.7.2. A range gives the lowest and highest run. A later run outside a range is a new reading, not a contradiction. Times are milliseconds. The Apple M5 Max figures (macOS 27.2.1) come from one run on a development Mac, before the web-view cases were limited to CI, and are not repeated.

| Measurement | M1 virtual machine, 9 runs | M5 Max, 1 run |
| --- | --- | --- |
| Snapshot p50, 1280 by 860 at 1x, hidden | 3.0 to 15.5 | 1.5 |
| Snapshot p50 / p95, 1280 by 860 at 2x, hidden | 10.1 to 30.4 / 13.5 to 698.1 | 4.1 / 4.5 |
| Snapshot p50, 402 by 760 at 2x, hidden | 4.2 to 12.7 | 2.2 |
| Snapshot p50, heavy page at 2x, hidden | 18.9 to 44.0 | 9.6 |
| Sustained frames a second with encoding, 1280 by 860 at 2x | 8.2 to 22.1 | 63.8 |
| Same at 1x | 24.1 to 74.3 | not measured |
| Same at 402 by 760, 2x | 7.9 to 45.0 | 148.5 |
| H.264 encode p50, 2560 by 1720 / 1280 by 860 | 17.4 to 27.0 / 6.9 to 11.0 | 10.1 / not measured |
| Host CPU at a paced 15 frames a second, 2x: frames delivered of 75 | 23 to 76 (at least 68 in 3 of 9 runs) | |
| Host CPU in those 3 runs, percent of one core | 43.1 to 51.0 | 24.4 |
| Host CPU at 15 frames a second, 1x (69 to 76 frames) | 22.2 to 35.5 | |
| Text input to marker p50 / p95, hidden | 11.1 to 20.8 / 25.3 to 448.5 | 4.7 / 6.4 |
| Pointer input to marker p50 / p95, hidden | 20.0 to 36.3 / 26.6 to 77.3 | |
| Text input to marker p50 / p95, invisible on screen | 12.0 to 20.8 / 26.4 to 360.9 | |

Snapshot times include the copy into an IOSurface-backed pixel buffer. Input-to-marker is host time only: from injecting the input to the first snapshot whose 16-cell marker shows it, with no network, encode, or decode; no sample was missed. Host CPU adds the test process, the web content process, and the GPU process; VideoToolbox's encoder service is not counted. The encoder reported hardware in every run.

### Arrangements

| Arrangement | Animation frames a second, 9 runs | Damage hint after a page change | Mutation hint after a page change |
| --- | --- | --- | --- |
| Hidden (B1) | 0 in every run | none | 3 to 24 ms |
| Private switch (A) | 0 to 62 (28, 50, 61, 25, 61, 5, 62, 0, 1) | 0 to 28 ms | 1 to 6 ms |
| Off-display, switch on | 0 in every run | none | 1 to 18 ms |
| Invisible on screen (B3) | 0 in every run | none | 1 to 16 ms |
| Inactive policy (B4) | 0 in every run | none | 1 to 19 ms |

The page change comes from the page's own timer, not from a host script call. The mutation hint is the view script's `MutationObserver` message, which needs no animation frame (B2). Earlier required-group runs, before the split, measured the private switch at 32, 4, 0, 0, and 30 frames a second.

### Motion

The motion page draws an animated WebGL canvas and a 1024 by 1024 2D canvas in animation frames, and plays a 3 s H.264 file in a loop from the loopback server. Two snapshots 0.5 s apart, in all 9 runs:

| Arrangement | WebGL | Large 2D canvas | H.264 video |
| --- | --- | --- | --- |
| Hidden, off-display, invisible on screen, inactive policy | never drawn | never drawn | shown and moving |
| Private switch | shown; moving in 8 of 9 runs | shown and moving | shown and moving |

The page cannot confirm that WebKit draws the large canvas with the GPU or decodes the video in hardware.

### Host pacing without the page script

`RemoteViewSnapshotPacer`, in a hidden page with no view script, across 9 runs:

- A change the page made from its own timer reached a sent frame in 47.4 to 107.7 ms at most (p50 17.0 to 46.7).
- An unchanging page sent nothing after its first frame, across 1 to 5 floor checks.
- An input started a burst of 2 to 5 frames over 0.32 to 0.42 s.
- A playing video kept the pacer in a burst for the whole run.

### Secure keyboard input

With the key-window override, focusing a password field turned on secure keyboard input for every app on the host. Across 9 runs:

| Event | Time to the change |
| --- | --- |
| Secure input on, after the field took focus | 19 to 919 ms |
| Off, after focus moved to a text field | 7 to 905 ms |
| Off, after the window closed | at once in every run |
| Off, after the process that focused it exited without cleanup | 0 to 98 ms |

The functional test requires secure input off within 3 s of the window closing.

## Against the falsifying measurements

The design named three measurements that would disprove the `snapshot` rows of its latency table: a 2x snapshot p50 over 25 ms, a sustained rate under 12 frames a second, or a damage script that does not run in the hidden page.

- **The damage script does not run in a hidden page.** This is disproved on macOS 26 and 27, and in every public arrangement measured on macOS 26: hidden, off-display, invisible on screen (B3), and the inactive policy (B4) all ran 0 animation frames a second in every run. Only the private switch ran them, and on macOS 26 it was not reliable (0 to 62 a second). The table therefore ships the hidden window with host pacing (B1) on both versions. The `MutationObserver` hint does arrive from a hidden page (B2).
- **Snapshot p50 at 2x.** The best run of each job holds (10.1 to 11.8 ms), and the gate `view_snapshot_ms_p50` checks that best run. Single runs reached 30.4 ms. The p95 reached 698.1 ms.
- **Sustained rate at full tab size, 2x.** This is reported, not gated. Runs ranged from 8.2 to 22.1 frames a second, and a paced 15 frames a second was kept in 3 of 9 runs. The gate `view_sustained_fps_min` checks 1x at full size and 2x at the phone's size, best run of three; those held in every job. Single runs at the phone's size fell to 7.9.

So, on this virtual machine, the targets hold at 1x or at the phone's size in a job's best run, and at full size and 2x only in some runs. A physical lowest supported Mac has not been measured.

## What a snapshot does not show

- **Content drawn in animation frames, in a hidden page.** A page that draws WebGL or a canvas from `requestAnimationFrame` never draws it while hidden, so a snapshot shows the canvas blank. `RemoteViewQualification.table` lists `webgl` and `accelerated_canvas` as missed on macOS 26. Content drawn from timers does show: the probe page's canvases and a cross-origin frame appeared in every arrangement. A playing H.264 video shows and moves.
- **Interface drawn outside the web view:** `<select>` menus, date and colour pickers, context menus, `alert`, `confirm`, and `prompt`, permission prompts, the file panel, and the input method's candidate window. The view script stops the first three from opening, and CI checks that no menu, colour panel, or other window opens. Context menus are suppressed, and dialogs and file requests go to the viewer. A watchdog closed a menu the script missed in 2.06 s while the main thread kept running.

## Injected keys

WebKit sends a key-down the page did not handle back through `NSApp.sendEvent`. In CI, the test host is an accessory app, as the browser is, with a main menu whose sentinel items are Quit, Close, Find, Settings, Hide, Use Selection for Find, and a Services-style item.

7 of 8 injected keys came back that way: Command-Q, -W, -F, -H, -E, Command-Shift-L, F5, and Escape were sent. The key resend guard dropped all 7 before AppKit routed them. No menu item fired and neither pasteboard changed. The same Command-Q, not built by the injector and sent to `sendEvent`, fired the Quit sentinel, so the test sees the path it guards.

**What the guard covers:** everything AppKit does with a key that reaches `NSApp.sendEvent`, which includes menu key equivalents, Services shortcuts, and routing to the key window.

**What it does not cover:**

- The test process is never activated, so it has no key window. The test therefore shows nothing about delivery to another window of an active app.
- An injected key also goes through the web view's `interpretKeyEvents` before any resend (see the open items).

## Open items for the slices that build on this

- **Input method and key bindings.** Injected non-text keys and shortcuts reach the host's active input method, through the web view's input context, and the person's key-binding file, `~/Library/KeyBindings/DefaultKeyBinding.dict`, through the text system:
  - An input method that holds a composition can consume or reinterpret Enter, Escape, Tab, or the arrows.
  - A key binding can map a key to any command, `paste:` included.
  - A third-party input method sees the viewer's editing keys.
  - A later slice keeps injected keys away from both, for example with an input context that has no input sources while a viewer controls, and tests that in CI with a non-Roman input source and a binding that maps a key to `paste:`.
- **The resend guard in the product.** The product's application class must be `RemoteViewApplication`, or carry the same `sendEvent` check, before any key is injected. `RemoteViewKeyResendGuard.install()` can only swap an application whose class is `NSApplication` itself, and the injector refuses keys until the guard is installed.
- **A watchdog for the key-window override.** A hung main thread keeps the override on, and with it secure keyboard input for a focused password field, until the process is killed. A watchdog off the main thread must end the view, or the process, when the main thread stops answering.
- **Compositions.** The injector refuses compositions until the view script has reported the focused field, and refuses them in a password field. The focus kind is not reset when focus leaves a field, which errs toward refusing.

## Qualified by hand

- The arrangements on a host with the screen locked and the display asleep, and B3 on a physical display (it ran no animation frames on the CI virtual machine's display). If B3 is reconsidered, it needs its own review: it would put a signed-in page in the host's window list and accessibility tree.
- Latency on a physical lowest supported Mac, with a viewer on another device, a network, and a decoder.
- Whether the GPU draws the large canvas, and whether the video is decoded in hardware.
- Camera and microphone requests in the app: in a test process without camera usage strings, WebKit neither granted nor settled the request and never asked the delegate.
- A page that writes the pasteboard after a trusted click: `navigator.clipboard.writeText` was refused (`NotAllowedError`) in the test process.
- Screen Recording capture (the `capture` source), which needs the permission.
