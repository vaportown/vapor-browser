#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

# A private listener, generated keys and a synthetic picture. No real
# Browser window, phone, sign-in, Keychain item or Bonjour advertisement.
set -euo pipefail
umask 077
if [[ $# == 1 && "${1:-}" == --journey ]]; then
    export VAPOR_WATCH_ACTION_TESTS=1
    set -- "${VAPOR_WATCH_APPLE:?}" "${VAPOR_WATCH_SDK:?}" "${VAPOR_WATCH_ARCHIVE_SHA256:?}" \
        "${VAPOR_WATCH_HEADER_SHA256:?}" "${VAPOR_WATCH_PAIRED_HEADER_SHA256:?}"
fi
[[ $# == 5 ]] || {
    echo "Usage: $0 APPLE_CHECKOUT SDK_DIRECTORY ARCHIVE_SHA256 WATCH_HEADER_SHA256 PAIRED_HEADER_SHA256" >&2
    exit 2
}
[[ "$(uname -sm)" == "Darwin arm64" && "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ]] || {
    echo "Use an Apple silicon Mac with macOS 26 or later." >&2
    exit 2
}
apple="$(cd "$1" && pwd -P)"
sdk="$(cd "$2" && pwd -P)"
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export NotificationTimeoutSeconds=1500
# The socket name, including the synthetic home, must fit inside sun_path.
work="$(mktemp -d /tmp/vbphone.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
work="$(cd "$work" && pwd -P)"
mkdir -p "$work/paired" "$work/home" "$work/tmp"
lib="$work/libvapor_app_core.a"
cp "$sdk/target/aarch64-apple-darwin/release/libvapor_app_core.a" "$lib"
cp "$sdk/include/vapor_watch.h" "$work/"
cp "$sdk/include/vapor_watch_paired.h" "$work/paired/"
check_hash() {
    if [[ ! "$2" =~ ^[a-f0-9]{64}$ || "$(shasum -a 256 "$1" | cut -d' ' -f1)" != "$2" ]]; then
        echo "Unexpected SHA-256 for $(basename "$1")." >&2
        exit 1
    fi
}
check_hash "$lib" "$3"
check_hash "$work/vapor_watch.h" "$4"
check_hash "$work/paired/vapor_watch_paired.h" "$5"
echo 'module VaporWatchTransport { header "vapor_watch.h" export * }' >"$work/module.modulemap"
echo 'module VaporWatchPairedTransport { header "vapor_watch_paired.h" export * }' >"$work/paired/module.modulemap"

developer="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer"
suite="$work/WatchDocumentTests.xctest"
bundle="$suite/Contents"
tab="$apple/Sources/VaporTabLink"
mkdir -p "$bundle/MacOS"
flags=(-swift-version 6 -j 1 -warnings-as-errors -parse-as-library -package-name connected
    -target arm64-apple-macosx14.0 -I "$work" -I "$work/paired" -D VAPOR_PRIVATE_PAIRED_WATCH)
link=(-framework Security -framework SystemConfiguration -framework XCTest -lbsm)
if [[ "${VAPOR_WATCH_ACTION_TESTS:-0}" == 1 ]]; then flags+=(-D VAPOR_PRIVATE_TAB_CONTROL); fi
codec_mode=(--paired)
if [[ -n "${VAPOR_WATCH_REHEARSE_ARCHIVE:-}" && "${VAPOR_WATCH_QUALIFY_PAIR:-0}" != 1 ]]; then
    echo 'The complete package rehearsal requires the private paired qualification.' >&2
    exit 2
fi
if [[ "${VAPOR_WATCH_QUALIFY_PAIR:-0}" == 1 ]]; then
    if [[ "${VAPOR_WATCH_CODEC_TESTS:-0}" != 1 || "${VAPOR_WATCH_ACTION_TESTS:-0}" != 1 ]]; then
        echo 'Qualification requires the private codec and paired action checks.' >&2
        exit 2
    fi
    codec_mode+=(--qualify)
fi
if [[ "${VAPOR_WATCH_CODEC_TESTS:-0}" == 1 ]]; then
    timeout 830 python3 -B scripts/check-private-watch-codec.py "$work" "$apple" "$work" "${VAPOR_WATCH_ACTION_TESTS:-0}" "${codec_mode[@]}"
    tab="$work/connected/Vendor/VaporTabLink"
    flags+=(-I "$work/codec")
    link+=(-L "$bundle/Frameworks" -lVaporWatchCodec)
fi
build_module() {
    local name="$1"
    shift
    timeout 180 xcrun --sdk macosx swiftc "${flags[@]}" -module-name "$name" -whole-module-optimization \
        -enable-testing -emit-library -static -emit-module -emit-module-path "$work/$name.swiftmodule" \
        -o "$work/lib$name.a" "$@"
}
build_module VaporTabLink "$tab"/*.swift
core="$apple/Sources/VaporMacCore"
build_module VaporSpeechCore "$core"/Speech/*.swift
build_module VaporMacCore "$core"/*.swift "$core"/{Compose,Telemetry}/*.swift
build_module VaporUI "$apple"/Sources/VaporUI/{TabWatchPresentation,BrowserWatch,BrowserWatchSlot,BrowserWatchPhoneGrant,BrowserWatchPhone,BrowserWatchViewport,BrowserWatchTap}.swift
build_module VaporBrowserCore Sources/VaporBrowserCore/SessionBrowserNeed.swift
build_module VaporBrowserUI -D VAPOR_BROWSER_PRIVATE_WATCH \
    Sources/VaporBrowserUI/{BrowserWatchHold,BrowserWatchPhone,PhoneEnvelope,PhoneIdentity,PhoneSocket}.swift
sources=(Tests/VaporBrowserRemoteViewTests/WatchPaired{,Panel}Tests.swift)
if [[ "${VAPOR_WATCH_ACTION_TESTS:-0}" == 1 ]]; then
    sources+=(Tests/VaporBrowserRemoteViewTests/WatchPaired{Action,Expansion}Tests.swift)
fi
timeout 90 xcrun --sdk macosx swiftc "${flags[@]}" -D VAPOR_REMOTE_VIEW_LAB -D VAPOR_WATCH_PRIVATE_LAB \
    -module-name WatchPairedTests -F "$developer/Library/Frameworks" -I "$developer/usr/lib" -L "$developer/usr/lib" \
    -Xlinker -rpath -Xlinker "$developer/usr/lib" -Xlinker -rpath -Xlinker "$developer/Library/Frameworks" \
    -emit-library "${link[@]}" -L "$work" -lVaporBrowserUI -lVaporBrowserCore -lVaporUI -lVaporMacCore -lVaporSpeechCore -lVaporTabLink "$lib" \
    -o "$bundle/MacOS/WatchPairedTests" "${sources[@]}"
if [[ "${VAPOR_WATCH_CODEC_TESTS:-0}" == 1 ]]; then
    cmp "$work/Contents/Frameworks/libVaporWatchCodec.dylib" "$bundle/Frameworks/libVaporWatchCodec.dylib"
    timeout 20 xcrun otool -L "$bundle/MacOS/WatchPairedTests" | awk '
        /VaporWatchCodec/ { total++; if ($1 == "@loader_path/../Frameworks/libVaporWatchCodec.dylib") direct++ }
        END { if (total != 1 || direct != 1) exit 1 }'
fi
python3 - "$bundle/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as info:
    plistlib.dump({'CFBundleExecutable': 'WatchPairedTests', 'CFBundleIdentifier': 'town.vapor.WatchPairedTests',
                   'CFBundlePackageType': 'BNDL', 'CFBundleVersion': '1'}, info)
PY
runner="$(xcrun --sdk macosx --find xctest)"
HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp/" \
    timeout 75 "$runner" "$suite" 2>&1 | tee "$work/results"
python3 - "$work/results" "${VAPOR_WATCH_ACTION_TESTS:-0}" "${sources[@]}" <<'PY'
from collections import Counter
from pathlib import Path
import re
import sys
expected = Counter(case for name in sys.argv[3:] for case in re.findall(r'func (test\w+)\(', Path(name).read_text()))
actual = Counter(re.findall(r" (test\w+)\]' passed \(", Path(sys.argv[1]).read_text()))
if actual['testPhonePanelWithdrawsDecodedPictureWhenBrowserStops'] != 1:
    raise SystemExit('Missing the view-only withdrawal check.')
if actual['testPhonePanelWithdrawsWhenAnotherBrowserWindowBecomesKey'] != 1:
    raise SystemExit('Missing the source window withdrawal check.')
if actual['testWindowLossDuringCredentialCheckRejectsReplyWithoutNotification'] != 1:
    raise SystemExit('Missing the suspended source window check.')
if actual['testLateClosePreservesTheNewVisitInTheSameWindow'] != 1:
    raise SystemExit('Missing the same-window replacement check.')
if actual['testExpandedTapAndReturnStayWithTheOriginalPinnedRequest'] != int(sys.argv[2] == '1'):
    raise SystemExit('Expanded input coverage differs from the selected access mode.')
if not expected or expected != actual or set(actual.values()) != {1}:
    raise SystemExit('Expected every paired Browser case to pass exactly once.')
PY
