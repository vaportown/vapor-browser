# Watch package admission

The private build tests how Vapor Browser can encode a picture from a held tab. Distribution refuses the private transport and the encoder. There is no release switch in this test.

## Repeat the package check

Use trusted checkouts on an Apple silicon Mac with macOS 26 or later, Xcode 27.3 build 27C47, a Rustup toolchain, and the pinned dependencies cached. The Apple checkout must include the separate host signer and the signed tap and scroll offer. The host checkout needs the optional Watch interface. The tested host is [Vapor 0.7.63](https://github.com/vaportown/vapor/tree/3866611be5d9c7cc529455023703bd794f4e34e4).

```sh
VAPOR_WATCH_CODEC_TESTS=1 bash scripts/check-private-watch.sh ../vapor-mac ../vapor
VAPOR_WATCH_CODEC_TESTS=1 VAPOR_WATCH_ACTION_TESTS=1 bash scripts/check-private-watch.sh ../vapor-mac ../vapor
```

The first run checks seven cases. The second checks ten. Both use a temporary home, generated images, disposable keys, and connections confined to this Mac. A separate viewer process must show both test colors and clear its presentation after withdrawal. Revoking approval between pixel preparation and encoding must stop that encoder permanently. The interactive run also rejects stale pictures and changes to the document. Neither command runs the application, opens a web view, or requests biometric verification.

The script compiles the app for arm64 macOS 14. It uses the same codec bytes in the test bundle's Frameworks directory. Both callers refer directly to `@loader_path/../Frameworks/libVaporWatchCodec.dylib`. The encoder takes a memory image and a validity check. It cannot choose a tab, connect to a peer, or inject input. The parser, encoder, error declaration, and C interface have separate source pins. The library's imports, exports, and dependencies must match their complete reviewed lists. The executable and library must each fail the distribution check for their own expected markers.

When a pin changes, review the source diff and compare the complete sorted output of `xcrun nm -ju`, `xcrun nm -gjU`, and the dependency names from `xcrun otool -L` against a build with the earlier toolchain. Each digest covers one name per line in byte order with a final newline. Reject extra capabilities, changed loader paths, unexpected slices, and unreviewed interfaces. Record the compiler and both source revisions with the review.

## Evidence needed before distribution

1. **Pin the inputs.** Review and import the exact Apple transport revision, build the host archive from a reviewed tag, and pin its header, architecture, deployment target, and exported functions. Keep the test capture and injection target outside the product. Preserve the default build without Watch until the signed pair passes.
2. **Check every binary.** Replace the private marker refusal only for a specific reviewed app and its adjacent signed library. Keep the app free of direct compression symbols. Require the approved library path, reviewed dependencies, source and symbol pins, a matching Developer ID team, hardened runtime, and library validation. Verify nested signatures before signing the app and repeat the checks on the notarized archive. Reject a missing, substituted, moved, or extra library. Keep the worker, helpers, RPC, command line, and agent tools outside the permission boundary.
3. **Exercise the signed pair.** On a dedicated Mac, offer a synthetic HTTPS document from a persistent handoff. Verify the exact receiver, the held document, the origin, and a fresh presence challenge before the first picture. Confirm that watching alone cannot send input. For a separate visit, require both approvals and send a single tap or scroll on the displayed picture. Repeat with a changed row, a replaced document at the same URL, a cancelled prompt, stale pixels, local stop, lost foreground, and a stalled signer. Require immediate withdrawal and fresh consent on retry. Record status and timing without recording page contents or credentials.
4. **Qualify the phone separately.** The loopback interface cannot reach another device. Require a pairing-bound authenticated channel, per-visit consent, physical-device and simulator SDK slices, and measured network and revocation behavior. Use the [transport evaluation](https://github.com/vaportown/vapor/blob/3866611be5d9c7cc529455023703bd794f4e34e4/crates/vapor-view/EVALUATION.md) and [page capture measurements](remote-view-qualification.md). A grant to receive still images cannot authorize video.
