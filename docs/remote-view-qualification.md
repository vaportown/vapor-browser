# Remote view qualification

These numbers decide whether a remote view can use the `snapshot` frame source: a `WKWebView.takeSnapshot` of the tab's web view, copied into a pixel buffer and encoded as H.264 with VideoToolbox. The code under test is fenced (see `AGENTS.md`); no build that ships contains it.

`Tests/VaporBrowserRemoteViewTests` measures them on the bundled probe page in offscreen windows with a non-persistent store and two loopback origins, and writes a results file:

```bash
VAPOR_VIEW_RESULTS=/tmp/remote-view.json swift test --filter VaporBrowserRemoteViewTests
VAPOR_VIEW_SAMPLES_FACTOR=5 swift test --filter RemoteViewQualificationTests   # more samples
```

CI prints its results file in the `Show remote view qualification results` step.

## Results

Times are milliseconds. "Hidden" is a tab window that is never ordered in, as agent tabs are. "Offscreen" is a window ordered in at a position off every display with WebKit's window occlusion detection switched off.

Two hosts: an Apple M5 Max with macOS 27.2.1 (the first quiet run; a later run with other work on the Mac measured roughly twice the times), and the CI runner, an Apple M1 virtual machine with macOS 26.7.2 (three runs, each figure in run order). Neither is a physical lowest supported Mac.

| Measurement | M5 Max, macOS 27 | M1 virtual machine, macOS 26 |
| --- | --- | --- |
| Snapshot p50 / p95, 1280 by 860 at 1x, hidden | 1.5 / 1.6 | 6.6, 4.1 / 11.5, 5.5 |
| Snapshot p50 / p95, 1280 by 860 at 2x, hidden | 4.1 / 4.5 | 16.3, 41.0, 11.6 / 19.8, 53.3, 14.0 |
| Snapshot p50 / p95, 1280 by 860 at 2x, offscreen | 4.3 / 4.5 | 18.8, 14.6, 18.5 / 32.4, 20.5, 35.0 |
| Snapshot p50 / p95, 402 by 760 at 2x, hidden | 2.2 / 2.4 | 7.4, 8.6, 5.4 / 12.5, 19.7, 33.2 |
| Snapshot p50 / p95, heavy page at 2x, hidden | 9.6 / 9.9 | 28.7, 24.6, 25.8 / 33.3, 36.2, 42.1 |
| Sustained frames a second with encoding, 1280 by 860 at 2x | 63.8 | 9.9, 23.0, 14.6 |
| Sustained frames a second with encoding, 402 by 760 at 2x | 148.5 | 49.7, 48.6, 46.8 |
| H.264 encode p50 / p95, 2560 by 1720 | 10.1 / 10.4 | 21.3, 18.3, 23.6 / 43.6, 24.3, 30.3 |
| H.264 encode p50 / p95, 804 by 1520 | 3.6 / 5.6 | 9.4, 9.0, 8.8 / 13.2, 14.2, 14.7 |
| Host CPU at 15 frames a second, percent of one core | 24.4 | 52.8, 54.4, 58.1 |
| Text input to marker p50 / p95, offscreen | 4.8 / 6.1 | 21.8, 25.4, 13.7 / 159, 105, 857 |
| Text input to marker p50 / p95, hidden | 4.7 / 6.4 | 16.8, 136, 26.1 / 966, 1416, 1917 |
| Pointer input to marker p50 / p95, offscreen | 4.9 / 8.0 | 28.9, 27.4, 29.4 / 38.8, 131.8, 35.7 |
| Animation frames a second: hidden, offscreen, offscreen without the switch | 0, 60, 0 | 0, 32 then 4, 0 |
| Damage hint after a DOM change: hidden, offscreen | none, 5 to 19 | none, 39 then 15 |

Snapshot times include the copy into an IOSurface-backed pixel buffer. Input-to-marker is host time only: from injecting the input to the first snapshot whose 16-cell marker shows it, with no network, encode, or decode. Host CPU adds the test process, the web content process, and the GPU process; VideoToolbox's encoder service is not counted. The encoder reported hardware on both hosts. A fourth CI run on a slow runner (unrelated tests also ran three times their usual time) measured a 2x snapshot p50 of 34.4 ms and 7.1 frames a second at full tab size; its rerun measured 12.8 ms and 20.3 frames a second.

## Against the falsifying measurements

The design named three measurements that would disprove the `snapshot` rows of its latency table: a 2x snapshot p50 over 25 ms, a sustained rate under 12 frames a second, or a damage script that does not run in the hidden page.

- **The damage script does not run in a hidden page.** On both macOS versions, a hidden tab window and a window ordered in off every display both leave the page hidden: no animation frames, throttled timers, and no damage hints. This disproves the targets for the hidden window the browser uses today. The page stays visible, and the script runs, only in a window ordered in off every display with WebKit's private `_windowOcclusionDetectionEnabled` switch off (option 2). `RemoteViewQualification.table` chooses option 2 for macOS 26 and 27, which puts a private WebKit property on the remote view path.
- **Snapshot p50 at 2x** holds on the M5 Max (4 ms). On the M1 virtual machine it held in five of six rows (11.6 to 18.8 ms) and failed once (41.0 ms, with an 18.5 ms copy, during a run where unchanged native tests also ran slow). The heavy page sits at the limit there (24.6 to 28.7 ms).
- **Sustained rate at 1280 by 860, 2x, with encoding** holds on the M5 Max (64) and fails or barely holds on the M1 virtual machine (9.9, 23.0, 14.6). At the phone size it holds on both (47 or more).
- **Tail latency.** On the M1 virtual machine, text input reached the marker at p50 14 to 26 ms but p95 up to 1.9 s, so the 140 ms p95 of the direct `snapshot` row is at risk on slow hosts before any network time.

So: on a current fast Mac the measurements support the `snapshot` targets, with option 2. On the slowest host measured they do not hold reliably at full tab size and 2x; a lower scale or the phone's width does. A physical lowest supported Mac has not been measured.

## What a snapshot cannot show

Every in-page probe case showed in a snapshot on both macOS versions and in every visibility option: a WebGL canvas, a large 2D canvas, a software 2D canvas, a `<video>` playing a canvas stream, a cross-origin frame from a second loopback origin, and marked text from an input method. The probe draws constant colours, so this shows presence, not motion.

What no snapshot shows, because WebKit draws it outside the web view: `<select>` menus, date and colour pickers, context menus, `alert`, `confirm`, and `prompt`, permission prompts, the file panel, and the input method's candidate window. The view script stops the first three from opening (CI checks that no menu opens), context menus are suppressed, dialogs and file requests go to the viewer, and a watchdog closes a menu the script missed within 2.1 s while the main thread keeps running.

## Qualified by hand

- The visibility table on a host with the screen locked and the display asleep.
- Latency on a physical lowest supported Mac and with a viewer on another device, a network, and a decoder.
- Motion: whether video and WebGL frames advance in snapshots, not only appear.
- Camera and microphone requests in the app: in a test process without camera usage strings, WebKit neither granted nor settled the request and never asked the delegate.
- A context menu, `<select>`, date, and colour picker opened at this Mac: these, the camera case, the password field, and the menu watchdog run only in CI, because a failure would open a menu or panel on the person's screen or turn on secure keyboard input.
- Secure keyboard input: with the key-window override, a focused password field turns on secure keyboard input for every app on the host (two of three CI runs), and in two CI runs it stayed on for at least 3 s after focus moved to a text field. The remote view must turn the override off, or close the window, when it stops driving a tab. Also, input-method compositions into a password field were refused, as macOS forces Roman input there.
- A page that writes the pasteboard after a trusted click: `navigator.clipboard.writeText` was refused (`NotAllowedError`) in the test process.
- Screen Recording capture (`capture` source), which needs the permission.
