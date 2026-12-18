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
export NotificationTimeoutSeconds=1200 MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_PROFILE_DEV_DEBUG=0
work="$(mktemp -d "${TMPDIR:-/tmp}/vapor-private-watch.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$work/cargo}"
developer="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer"
bundle="$work/WatchDocumentTests.xctest/Contents"
mkdir -p "$bundle/MacOS" "$work/home" "$work/tmp"
bounded() {
    perl -e 'alarm shift; exec @ARGV or die $!' "$@"
}

bounded 600 cargo build --locked --offline --target aarch64-apple-darwin --manifest-path "$host/Cargo.toml" \
    -j 2 -p vapor-app-core --no-default-features --features view
cp "$host/crates/vapor-app-core/include/vapor_watch.h" "$work/"
echo 'module VaporWatchTransport { header "vapor_watch.h" export * }' > "$work/module.modulemap"
options=(-j 1 -swift-version 6 -sdk "$(xcrun --sdk macosx --show-sdk-path)"
    -package-name VaporWatchLab -I "$work" -parse-as-library -enable-testing -warnings-as-errors)
build_module() {
    local module="$1"
    shift
    bounded 180 xcrun swiftc "${options[@]}" -target arm64-apple-macosx14.0 -whole-module-optimization -Onone -module-name "$module" \
        -emit-library -static -emit-module -emit-module-path "$work/$module.swiftmodule" -o "$work/lib$module.a" "$@"
}
core="$apple/Sources/VaporMacCore"
build_module VaporSpeechCore "$core"/Speech/*.swift
build_module VaporMacCore "$core"/*.swift "$core"/{Compose,Telemetry}/*.swift
build_module VaporTabLink "$apple"/Sources/VaporTabLink/*.swift
build_module VaporUI "$apple"/Sources/VaporUI/{TabWatchPresentation,BrowserWatch,BrowserWatchSlot}.swift
build_module VaporBrowserUI Sources/VaporBrowserUI/BrowserWatchHold.swift
build_module VaporBrowserRemoteView -D VAPOR_REMOTE_VIEW_LAB \
    Sources/VaporBrowserRemoteView/{RemoteViewAccessUnit,RemoteViewEncoder,RemoteViewSource}.swift
# Keep the SDK sources compatible with the Mac target. The disposable
# bundle also links the native Rust toolchain's macOS 26 standard library.
bounded 90 xcrun swiftc "${options[@]}" -target arm64-apple-macosx26.0 -D VAPOR_REMOTE_VIEW_LAB -D VAPOR_WATCH_PRIVATE_LAB \
    -module-name WatchDocumentTests -F "$developer/Library/Frameworks" -I "$developer/usr/lib" -L "$developer/usr/lib" \
    -Xlinker -rpath -Xlinker "$developer/usr/lib" -Xlinker -rpath -Xlinker "$developer/Library/Frameworks" \
    -L "$work" -L "$CARGO_TARGET_DIR/aarch64-apple-darwin/debug" -emit-library -Xlinker -dead_strip \
    -framework XCTest -framework Security -framework SystemConfiguration \
    -lVaporBrowserUI -lVaporBrowserRemoteView -lVaporUI -lVaporTabLink -lVaporMacCore -lVaporSpeechCore -lvapor_app_core \
    -o "$bundle/MacOS/WatchDocumentTests" Tests/VaporBrowserRemoteViewTests/WatchDocumentTests.swift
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
grep -q 'Executed 5 tests, with 0 failures' "$work/results"
