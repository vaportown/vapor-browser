# Watch package admission

The private build tests how Vapor Browser can encode a picture from a held tab. Distribution refuses the private transport and the encoder. There is no release switch in this test.

## Repeat the package check

Use trusted checkouts on an Apple silicon Mac with macOS 26 or later, Xcode 27.3 build 27C47, a Rustup toolchain, and the pinned dependencies cached. Use an Apple checkout that signs the invitation, opening and separate tap and scroll offer off the main thread. The host checkout needs the optional Watch interface. The tested host is [Vapor 0.7.63](https://github.com/vaportown/vapor/tree/3866611be5d9c7cc529455023703bd794f4e34e4).

```sh
VAPOR_WATCH_CODEC_TESTS=1 bash scripts/check-private-watch.sh ../vapor-mac ../vapor
VAPOR_WATCH_CODEC_TESTS=1 VAPOR_WATCH_ACTION_TESTS=1 bash scripts/check-private-watch.sh ../vapor-mac ../vapor
```

The first run checks seven cases. The second checks ten. Both use a temporary home, generated images, disposable keys, and connections confined to this Mac. A separate viewer process must show both test colors and clear its presentation after withdrawal. Revoking approval between pixel preparation and encoding must stop that encoder permanently. The interactive run also rejects stale pictures and changes to the document. Neither command runs the application, opens a web view, or requests biometric verification.

The script compiles the app for arm64 macOS 14. It uses the same codec bytes in the test bundle's Frameworks directory. Both callers refer directly to `@loader_path/../Frameworks/libVaporWatchCodec.dylib`. The encoder takes a memory image and a validity check. It cannot choose a tab, connect to a peer, or inject input. The parser, encoder, error declaration, and C interface have separate source pins. The library's imports, exports, and dependencies must match their complete reviewed lists. The executable and library must each fail the distribution check for their own expected markers.

When a pin changes, review the source diff and compare the complete sorted output of `xcrun nm -ju`, `xcrun nm -gjU`, and the dependency names from `xcrun otool -L` against a build with the earlier toolchain. Each digest covers one name per line in byte order with a final newline. Reject extra capabilities, changed loader paths, unexpected slices, and unreviewed interfaces. Record the compiler and both source revisions with the review.

Both checks build a disposable release executable with two SwiftPM workers. Set `VAPOR_WATCH_CODEC_JOBS=1` to use a single worker. Choose a lightly loaded Mac with the pinned Xcode build. A 600-second timeout stops the build and its workers. Keep the log with the load averages and repeat the check when the Mac has capacity.

## Check the paired product privately

Use the paired SDK arguments from the Browser agent guide. Add `VAPOR_WATCH_QUALIFY_PAIR=1` to the paired codec and action checks.

```sh
VAPOR_WATCH_QUALIFY_PAIR=1 VAPOR_WATCH_CODEC_TESTS=1 VAPOR_WATCH_ACTION_TESTS=1 \
  bash scripts/check-private-paired-watch.sh ../vapor-mac "$SDK" "$ARCHIVE_SHA256" "$WATCH_HEADER_SHA256" "$PAIRED_HEADER_SHA256"
```

The rehearsal uses the Apple and host revisions in `scripts/qualify-private-watch-pair.py`. Review the host source and rebuild the pinned SDK before replacing the archive digest. Review every added, removed and changed Apple file before replacing the transport digest. It covers all staged Swift files in name order, including the separately compiled encoder. Each line is the lowercase SHA-256 of the file, two spaces, its basename and a newline. The digest is the SHA-256 of those lines. Both headers and the codec have independent pins.

The executable may call the three reviewed encoder symbols and export the four Watch bridge functions. It cannot import a VideoToolbox compression function directly. The loader resolves the codec at its fixed adjacent path. The rehearsal removes build paths, signs independent copies with the hardened runtime and no entitlements, then rechecks the signatures, library lists, symbols, architecture and deployment target. The paired tests load the same signed codec bytes. Verify all seventeen cases and both shipping refusals. The signing step is ad hoc and offline. It provides no Developer ID, notarization or device evidence.

### Expand the picture and return to its window

Use Apple commit `64a322f1691e4dec3d2c4090040ef74421b5c4fb` or its reviewed integration. The test uses the panel’s actual viewport and checks the 52 transport source files against the pin above during paired qualification. Use an Apple silicon Mac on macOS 26 with full Xcode. From the Browser root, set absolute paths to the Apple checkout and the SDK and supply the independent archive and header hashes.

```bash
export VAPOR_WATCH_APPLE="$(cd ../vapor-mac && pwd -P)"
export VAPOR_WATCH_SDK="$(cd "$SDK" && pwd -P)"
export VAPOR_WATCH_ARCHIVE_SHA256="$ARCHIVE_SHA256"
export VAPOR_WATCH_HEADER_SHA256="$WATCH_HEADER_SHA256"
export VAPOR_WATCH_PAIRED_HEADER_SHA256="$PAIRED_HEADER_SHA256"
cd Tests/VaporBrowserRemoteViewTests
vlint_package=https://github.com/vaportown/vlint/releases/download/v0.9.2/vaportown-vlint-0.9.2.tgz
bunx --package "$vlint_package" vlint map expand-paired-watch
bunx --package "$vlint_package" vlint walk expand-paired-watch
```

The headless replay uses the decoded picture from a temporary Browser socket. A view-only visit can expand without granting input. A separately authorized visit pans right and taps at 62.5% of the visible width. Exactly one tap reaches the synthetic page at 75% of the full width. A different pin cannot end the visit. Returning through the original pin withdraws the picture and resolves only the original Browser request. A duplicate or replacement request selects nothing. The replay stops before activating a window. It supplies no signed-device evidence.

## Rehearse the complete bundle

Use the verified Vapor Browser 0.13.5 (65) ZIP from the signed public release. Check the archive against its published digest and Sparkle signature before using it. The archive is an input only. Run from the Browser repository with Python 3.11 or later and the paired SDK pins from the previous check.

```sh
VAPOR_WATCH_REHEARSE_ARCHIVE="$ARCHIVES/VaporBrowser-0.13.5-macos.zip" \
  VAPOR_WATCH_QUALIFY_PAIR=1 VAPOR_WATCH_CODEC_TESTS=1 VAPOR_WATCH_ACTION_TESTS=1 \
  bash scripts/check-private-paired-watch.sh ../vapor-mac "$SDK" "$ARCHIVE_SHA256" "$WATCH_HEADER_SHA256" "$PAIRED_HEADER_SHA256"
```

The rehearsal checks the exact archive length and SHA-256 before extraction, verifies the signed app and its ticket, then copies only its two helpers, Sparkle framework and resources into a temporary bundle. It adds the freshly built private executable and codec. The lab has a separate identifier, no URL schemes or update feed, and an ad hoc signature. It never installs or launches the app. Every nested executable must retain its original digest and Developer ID signature. Both distribution checks must still refuse the lab. Expect all seventeen paired checks to pass and the temporary bundle to be removed.

The public input declares only `_vapor-tab._tcp`. The private Watch bundle also declares `_vapor-watch._tcp` for the listener and receiver. Check that the corresponding private iPhone project adds the same service. Loopback skips discovery, so a passing loopback test cannot demonstrate access to the local network.

## Prepare a protected signing run

The current release workflow publishes the signed app. Never use it for a private qualification. Before a signed device exercise, review a separate staging workflow with these controls.

1. Select an immutable, reviewed main commit with passing CI. Record the exact Browser, Apple transport and SDK revisions, compiler, source hashes and archive pins. Build from protected sources with read-only permissions. Keep test peers and signing credentials off the build worker.
2. In a protected private signing environment, accept only the approved build manifest and matching binaries. Verify their inputs and dependencies again. Use fixed signing commands with the existing Developer ID policy, hardened runtime and library validation. Sign the codec and nested helpers before the app. Verify every architecture, notarize and staple the ticket.
3. Provide the final executable and codec digests to a second reviewer through a trusted channel. That reviewer checks the private device package below before transfer to the dedicated test Mac. Keep the ZIP restricted to the approved test devices and expire the temporary copy after testing.
4. Grant no release or repository write permissions. Do not create a tag, release, public artifact, Sparkle signature or appcast. A successful staging run provides evidence for release review. It cannot turn on Watch in a distribution.

## Inspect a private device package

Reserve a dedicated test Mac and use synthetic identities and pages only. The signed peer requires the same bundle identifier and Developer ID team as the public Browser. Never put the private copy on a Mac with an installed Browser or service. The display name must be `Private Browser Watch`. Keep personal sign-ins, signing credentials and release access off the test Mac.

Private Watch builds omit the update controller, service manager and telemetry sender. The daemon reports updates off and has no pending update. The `check-updates` command prints the private policy without reading an appcast or contacting the installed service. The build keeps the reviewed framework and loader checks.

On the review Mac, use the independently supplied values for the final signed executable and codec. The private checker requires the exact XML metadata in `expected_metadata` from `scripts/check-private-watch-stage.py`, serialized with Python's `plistlib.dumps` and sorted keys. It rejects URL registrations, additional services and update feeds. It checks the same program inventory, ticket, signatures and linkage as the release checker.

```sh
python3 -IB scripts/check-private-watch-stage.py "$STAGE/VaporBrowser.app" \
  --version "$VERSION" --build "$BUILD" \
  --app-digest "$REVIEWED_BROWSER_SHA256" --codec-digest "$REVIEWED_CODEC_SHA256"
```

This inspection cannot create a signed package or authorize its distribution. The disposable lab bundle and the public release must both fail it. Exercise these refusals without a signer or device using `python3 -IB scripts/test-staged-watch.py`.

## Inspect a staged release candidate

Use an isolated, read-only copy of `VaporBrowser.app` from the reviewed archive on a Mac with full Xcode and Python 3.11 or newer. Supply the version, build number, and two SHA-256 digests from an independent review. The digests cover the final signed executable and signed codec bytes. Do not derive them from the copy under inspection.

```sh
python3 -I scripts/check-staged-watch.py "$STAGE/VaporBrowser.app" \
  --version "$VERSION" --build "$BUILD" \
  --app-digest "$REVIEWED_BROWSER_SHA256" --codec-digest "$REVIEWED_CODEC_SHA256"
```

The checker uses the local signing tools. It never launches or modifies the app. It checks every executable architecture, the Developer ID team and role, hardened runtime, entitlements, and the presence of a stapled ticket. It also checks the fixed codec path, the two allowed search paths, the reviewed symbol lists, and the worker and phone helper restrictions.

The existing public app lacks the codec. The private rehearsal has ad hoc signatures. Both must fail. A future signed pair still needs separate Gatekeeper assessment, ticket validation, a verified Sparkle archive, and device testing. The distribution check continues to reject Watch.

## Evidence needed before distribution

1. **Pin the inputs.** Review and import the exact Apple transport revision, build the host archive from a reviewed tag, and pin its header, architecture, deployment target, and exported functions. Keep the test capture and injection target outside the product. Preserve the default build without Watch until the signed pair passes.
2. **Check every binary.** Replace the private marker refusal only for a specific reviewed app and its adjacent signed library. Keep the app free of direct compression symbols. Require the approved library path, reviewed dependencies, source and symbol pins, a matching Developer ID team, hardened runtime, and library validation. Verify nested signatures before signing the app and repeat the checks on the notarized archive. Reject a missing, substituted, moved, or extra library. Keep the worker, helpers, RPC, command line, and agent tools outside the permission boundary.
3. **Exercise the signed pair.** On a dedicated Mac, offer a synthetic HTTPS document from a persistent handoff. Verify the exact receiver, the held document, the origin, and a fresh presence challenge before the first picture. Confirm that watching alone cannot send input. For a separate visit, require both approvals and send a single tap or scroll on the displayed picture. Repeat with a changed row, a replaced document at the same URL, a cancelled prompt, stale pixels, local stop, lost foreground, and a stalled signer. Require immediate withdrawal and fresh consent on retry. Record status and timing without recording page contents or credentials.
4. **Qualify the phone separately.** Require a pairing-bound authenticated channel, per-visit consent, physical-device and simulator SDK slices, and measured network and revocation behavior. Use the [transport evaluation](https://github.com/vaportown/vapor/blob/3866611be5d9c7cc529455023703bd794f4e34e4/crates/vapor-view/EVALUATION.md) and [page capture measurements](remote-view-qualification.md). A grant to receive still images cannot authorize video. Test both directions of the ±500 ms clock limit and confirm the authenticated clock warning and withdrawal without extending picture life. Reject input without fresh approval from each device. On denial, require a fresh visit for watching alone.
