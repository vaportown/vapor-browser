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

ROWS_TO_FILL

## Against the falsifying measurements

FALSIFY_TO_FILL

## What a snapshot cannot show

SNAPSHOT_TO_FILL

## Qualified by hand

HAND_TO_FILL
