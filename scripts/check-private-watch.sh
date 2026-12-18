#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

# Compile trusted local sources into an isolated, opt-in XCTest bundle.
# Runs without an app window, WebKit view, simulator or personal signing identity.
set -euo pipefail
umask 077
[[ $# == 2 ]] || { echo "Usage: $0 <vapor-mac checkout> <vapor checkout>" >&2; exit 2; }
apple="$(cd "$1" && pwd -P)"
host="$(cd "$2" && pwd -P)"
cd "$(dirname "$0")/.."
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo 'Run on an Apple silicon Mac.' >&2; exit 2; }
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export NotificationTimeoutSeconds=1800 MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_PROFILE_DEV_DEBUG=0
work="$(mktemp -d "${TMPDIR:-/tmp}/vapor-private-watch.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$work/cargo}"
developer="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer"
bundle="$work/WatchDocumentTests.xctest/Contents"
mkdir -p "$bundle/MacOS" "$work/home" "$work/tmp"
bounded() {
    perl -e 'alarm shift; exec @ARGV or die $!' "$@"
}

# Match the host SDK's compiler and std deployment minimum. A system
# cargo can select a newer-OS std even with MACOSX_DEPLOYMENT_TARGET set.
toolchain="$(cd "$host" && rustup show active-toolchain | cut -d' ' -f1)"
export RUSTC="$(rustup which --toolchain "$toolchain" rustc)"
bounded 1200 rustup run "$toolchain" cargo build --locked --offline --release --target aarch64-apple-darwin \
    --manifest-path "$host/Cargo.toml" -j 2 -p vapor-app-core --no-default-features --features view
library="$CARGO_TARGET_DIR/aarch64-apple-darwin/release"
bounded 90 xcrun otool -l "$library/libvapor_app_core.a" | awk '
    /LC_BUILD_VERSION/ { modern = 1 }
    / minos / && modern { versions[$NF]++; modern = 0 }
    /LC_VERSION_MIN_MACOSX/ { legacy = 1 }
    / version / && legacy { versions[$NF]++; legacy = 0 }
    END {
        for (v in versions) {
            count += versions[v]
            split(v, part, "[.]")
            if (v !~ /^[0-9]+[.][0-9]+([.][0-9]+)?$/ || part[1] + 0 > 14 ||
                (part[1] + 0 == 14 && (part[2] + 0 > 0 || part[3] + 0 > 0))) {
                print "Unsupported macOS minimum " v > "/dev/stderr"
                exit 1
            }
        }
        if (!count) exit 1
    }'
cp "$host/crates/vapor-app-core/include/vapor_watch.h" "$work/"
echo 'module VaporWatchTransport { header "vapor_watch.h" export * }' > "$work/module.modulemap"
package=VaporWatchLab
tab="$apple/Sources/VaporTabLink"
if [[ "${VAPOR_WATCH_CODEC_TESTS:-0}" == 1 ]]; then
    export NotificationTimeoutSeconds=3000
    bounded 830 python3 scripts/check-private-watch-codec.py "$work" "$apple" "$library" "${VAPOR_WATCH_ACTION_TESTS:-0}"
    package=connected
    tab="$work/connected/Vendor/VaporTabLink"
fi
options=(-j 1 -swift-version 6 -sdk "$(xcrun --sdk macosx --show-sdk-path)"
    -package-name "$package" -I "$work" -parse-as-library -enable-testing -warnings-as-errors)
build_module() {
    local module="$1"
    shift
    bounded 180 xcrun swiftc "${options[@]}" -target arm64-apple-macosx14.0 -whole-module-optimization -Onone -module-name "$module" \
        -emit-library -static -emit-module -emit-module-path "$work/$module.swiftmodule" -o "$work/lib$module.a" "$@"
}
core="$apple/Sources/VaporMacCore"
build_module VaporSpeechCore "$core"/Speech/*.swift
build_module VaporMacCore "$core"/*.swift "$core"/{Compose,Telemetry}/*.swift
expected=6
ui=(Sources/VaporBrowserUI/BrowserWatchHold.swift)
if [[ "${VAPOR_WATCH_ACTION_TESTS:-0}" == 1 ]]; then
    expected=9
    options+=(-D VAPOR_PRIVATE_TAB_CONTROL)
    ui+=(Sources/VaporBrowserUI/{PhoneOffer,PhonePicture,PhoneWebPage,PhonePageBridge,BrowserWatchFocus}.swift)
fi
if [[ "$package" == connected ]]; then
    options+=(-I "$work/codec")
    expected=$((expected + 1))
fi
build_module VaporTabLink "$tab"/*.swift
build_module VaporUI "$apple"/Sources/VaporUI/{TabWatchPresentation,BrowserWatch,BrowserWatchSlot}.swift
build_module VaporBrowserUI -D VAPOR_BROWSER_PRIVATE_WATCH "${ui[@]}"
build_module VaporBrowserRemoteView -D VAPOR_REMOTE_VIEW_LAB \
    Sources/VaporBrowserRemoteView/{RemoteViewAccessUnit,RemoteViewEncoder,RemoteViewSource}.swift
# The viewer inherits only its local control stream as stdin. The returned
# status bytes report colors observed by the actual offscreen presentation.
link=(-target arm64-apple-macosx14.0 -D VAPOR_REMOTE_VIEW_LAB -D VAPOR_WATCH_PRIVATE_LAB
    -L "$work" -L "$library" -Xlinker -dead_strip
    -framework Security -framework SystemConfiguration -lbsm
    -lVaporUI -lVaporTabLink -lVaporMacCore -lVaporSpeechCore -lvapor_app_core)
bounded 90 xcrun swiftc "${options[@]}" "${link[@]}" -D VAPOR_WATCH_VIEWER_PROCESS -module-name WatchViewer \
    -o "$work/private-watch-viewer" Tests/VaporBrowserRemoteViewTests/WatchProcessTests.swift
if [[ "$package" == connected ]]; then link+=(-L "$bundle/Frameworks" -lVaporWatchCodec); fi
bounded 90 xcrun swiftc "${options[@]}" "${link[@]}" \
    -module-name WatchDocumentTests -F "$developer/Library/Frameworks" -I "$developer/usr/lib" -L "$developer/usr/lib" \
    -Xlinker -rpath -Xlinker "$developer/usr/lib" -Xlinker -rpath -Xlinker "$developer/Library/Frameworks" \
    -emit-library -framework XCTest -lVaporBrowserUI -lVaporBrowserRemoteView \
    -o "$bundle/MacOS/WatchDocumentTests" Tests/VaporBrowserRemoteViewTests/{WatchDocumentTests,WatchProcessTests,WatchActionTests}.swift
if [[ "$package" == connected ]]; then
    cmp "$work/Contents/Frameworks/libVaporWatchCodec.dylib" "$bundle/Frameworks/libVaporWatchCodec.dylib"
    bounded 25 xcrun otool -L "$bundle/MacOS/WatchDocumentTests" | awk '
        /VaporWatchCodec/ { total++; if ($1 == "@loader_path/../Frameworks/libVaporWatchCodec.dylib") direct++ }
        END { if (total != 1 || direct != 1) exit 1 }'
fi
python3 - "$bundle/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as info:
    plistlib.dump({'CFBundleExecutable': 'WatchDocumentTests', 'CFBundleIdentifier': 'town.vapor.WatchDocumentTests',
                   'CFBundlePackageType': 'BNDL', 'CFBundleVersion': '1'}, info)
PY
runner="$(xcrun --find xctest)"
policy='(version 1)(allow default)(deny network*)(allow network-bind (local udp "localhost:*"))(allow network-inbound network-outbound (remote udp "localhost:*"))'
HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp/" \
    bounded 65 /usr/bin/sandbox-exec -p "$policy" "$runner" "$work/WatchDocumentTests.xctest" 2>&1 | tee "$work/results"
grep -q "Executed $expected tests, with 0 failures" "$work/results"
