#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LIFECYCLE_SWIFT="$REPO_ROOT/Sources/VaporBrowserCore/Lifecycle.swift"

DEFAULT_VERSION="$(sed -nE 's/^[[:space:]]*public[[:space:]]+static[[:space:]]+let[[:space:]]+current[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$LIFECYCLE_SWIFT" | head -n 1)"
DEFAULT_BUILD_NUMBER="$(sed -nE 's/^[[:space:]]*public[[:space:]]+static[[:space:]]+let[[:space:]]+buildNumber[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$LIFECYCLE_SWIFT" | head -n 1)"

BINARY_PATH=""
OUT_DIR="dist"
VERSION="${DEFAULT_VERSION:-0.3.0}"
BUILD_NUMBER="${DEFAULT_BUILD_NUMBER:-3}"

usage() {
    cat <<EOF
Usage: scripts/bundle-app.sh [options]

Assemble and code-sign VaporBrowser.app for macOS with embedded Sparkle.framework.

Options:
  --binary <path>       Path to compiled vapor-browser binary
                        (default: .build/release/vapor-browser; built if missing)
  --out <dir>           Output directory for VaporBrowser.app (default: dist)
  --version <ver>       Bundle short version string (default: ${VERSION})
  --build-number <num>  Bundle build number / CFBundleVersion (default: ${BUILD_NUMBER})
  -h, --help            Show this help message

Environment:
  APPLE_DEVELOPER_ID    Developer ID Application signing identity.
                        If unset, uses ad-hoc signing (\`codesign --sign -\`).
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --binary)
            [[ $# -ge 2 ]] || { echo "error: --binary requires a path argument" >&2; exit 1; }
            BINARY_PATH="$2"
            shift 2
            ;;
        --out)
            [[ $# -ge 2 ]] || { echo "error: --out requires a directory argument" >&2; exit 1; }
            OUT_DIR="$2"
            shift 2
            ;;
        --version)
            [[ $# -ge 2 ]] || { echo "error: --version requires a version argument" >&2; exit 1; }
            VERSION="$2"
            shift 2
            ;;
        --build-number)
            [[ $# -ge 2 ]] || { echo "error: --build-number requires a build number argument" >&2; exit 1; }
            BUILD_NUMBER="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option '$1'" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ -z "$BINARY_PATH" ]]; then
    BINARY_PATH="$REPO_ROOT/.build/release/vapor-browser"
    if [[ ! -x "$BINARY_PATH" || ! -x "$REPO_ROOT/.build/release/vapor-engram-worker" ]]; then
        echo "==> Building vapor-browser (release)..."
        (
            cd "$REPO_ROOT"
            swift build -c release
        )
    fi
fi

WORKER_PATH="$(dirname "$BINARY_PATH")/vapor-engram-worker"
if [[ ! -x "$WORKER_PATH" ]]; then
    echo "error: Engram worker missing beside $BINARY_PATH; build the package with swift build -c release" >&2
    exit 1
fi

CORE_CAPS_DIR=""
for candidate in \
    "$REPO_ROOT/Sources/VaporBrowserCore/BuiltInCapabilities" \
    "$(dirname "$BINARY_PATH")/vapor-browser_VaporBrowserCore.bundle/Contents/Resources/BuiltInCapabilities" \
    "$(dirname "$BINARY_PATH")/vapor-browser_VaporBrowserCore.bundle/BuiltInCapabilities"; do
    if [[ -f "$candidate/catalog.json" ]]; then
        CORE_CAPS_DIR="$candidate"
        break
    fi
done
if [[ -z "$CORE_CAPS_DIR" ]]; then
    echo "error: BuiltInCapabilities catalog missing beside $BINARY_PATH" >&2
    exit 1
fi

if [[ ! -x "$BINARY_PATH" ]]; then
    echo "error: binary not found or not executable at $BINARY_PATH" >&2
    exit 1
fi

# Remote view frame sources, input injection, and encoding never ship before their
# access boundary does. Refuse to bundle a binary that carries any of it; the check's
# lists of names, capabilities, and selectors live in one place.
python3 "$REPO_ROOT/scripts/check-remote-view-fence.py" --root "$REPO_ROOT" --binary "$BINARY_PATH" --binary "$WORKER_PATH"

SPARKLE_SRC="$REPO_ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [[ ! -d "$SPARKLE_SRC" ]]; then
    SPARKLE_SRC="$(find "$REPO_ROOT/.build/artifacts" -path "*/macos-*/Sparkle.framework" -type d 2>/dev/null | head -n 1 || true)"
fi
if [[ -z "$SPARKLE_SRC" || ! -d "$SPARKLE_SRC" ]]; then
    echo "error: Sparkle.framework not found under $REPO_ROOT/.build/artifacts" >&2
    exit 1
fi

if [[ "$OUT_DIR" == *.app ]]; then
    APP_PATH="$OUT_DIR"
else
    APP_PATH="${OUT_DIR%/}/VaporBrowser.app"
fi
CONTENTS_DIR="$APP_PATH/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
SPARKLE_DST="$FRAMEWORKS_DIR/Sparkle.framework"

PHONE_PASSKEY_BUILD="$REPO_ROOT/.build/phone-passkeys"
PHONE_PASSKEY_BINARY="$PHONE_PASSKEY_BUILD/vapor-phone-passkey"
"$SCRIPT_DIR/build-phone-passkeys.sh" --bundle "$BINARY_PATH" "$PHONE_PASSKEY_BINARY"

echo "==> Assembling $APP_PATH (v$VERSION, build $BUILD_NUMBER)..."
rm -rf "$APP_PATH"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"
install -m 755 "$BINARY_PATH" "$MACOS_DIR/vapor-browser"
install -m 755 "$WORKER_PATH" "$MACOS_DIR/vapor-engram-worker"
install -m 755 "$PHONE_PASSKEY_BINARY" "$MACOS_DIR/vapor-phone-passkey"
ditto --norsrc "$REPO_ROOT/Sources/VaporBrowserUI/ProviderMarks" "$RESOURCES_DIR/ProviderMarks"
ditto --norsrc "$CORE_CAPS_DIR" "$RESOURCES_DIR/BuiltInCapabilities"
find "$RESOURCES_DIR/BuiltInCapabilities" -name '.DS_Store' -delete
PHONE_PASSKEY_RES="$RESOURCES_DIR/PhonePasskeys"
mkdir -p "$PHONE_PASSKEY_RES"
install -m 644 "$REPO_ROOT/PhonePasskeys/README.md" "$PHONE_PASSKEY_RES/SOURCE.md"
install -m 644 "$REPO_ROOT/PhonePasskeys/webauthn-authenticator-rs.patch" "$PHONE_PASSKEY_RES/"
install -m 644 "$PHONE_PASSKEY_BUILD"/webauthn-authenticator-rs-*.crate "$PHONE_PASSKEY_RES/"
install -m 644 "$PHONE_PASSKEY_BUILD/third-party-licenses.txt" "$PHONE_PASSKEY_RES/"
{
    cat "$REPO_ROOT/Sources/CQuickJS/LICENSE"
    # Several upstream files carry additional MIT copyright notices.
    printf '\n%s\n' 'Copyright (c) 2016-2017 Fabrice Bellard' 'Copyright (c) 2017-2025 Charlie Gordon' 'Copyright (c) 2023 Marcin Kolny'
} > "$RESOURCES_DIR/QuickJS-LICENSE"
install -m 644 "$REPO_ROOT/Sources/CQuickJS/UNICODE-LICENSE" "$RESOURCES_DIR/Unicode-LICENSE"

ICON_SRC="$REPO_ROOT/Resources/AppIcon.icns"
if [[ -f "$ICON_SRC" ]]; then
    cp "$ICON_SRC" "$RESOURCES_DIR/AppIcon.icns"
else
    echo "warning: AppIcon.icns not found at $ICON_SRC (run scripts/generate-icon.sh)" >&2
fi

echo "==> Embedding Sparkle.framework via ditto..."
ditto "$SPARKLE_SRC" "$SPARKLE_DST"

echo "==> Configuring @rpath on vapor-browser..."
existing_rpaths="$(otool -l "$MACOS_DIR/vapor-browser" | awk '/cmd LC_RPATH/{flag=1; next} flag && /path /{print $2; flag=0}')"
has_frameworks_rpath="false"
while IFS= read -r rpath; do
    [[ -n "$rpath" ]] || continue
    if [[ "$rpath" == "@executable_path/../Frameworks" ]]; then
        has_frameworks_rpath="true"
    elif [[ "$rpath" == *"/.build/"* ]]; then
        install_name_tool -delete_rpath "$rpath" "$MACOS_DIR/vapor-browser"
    fi
done <<< "$existing_rpaths"

if [[ "$has_frameworks_rpath" != "true" ]]; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/vapor-browser"
fi

# Usage reporting is compiled into every build but sends only from an official release: this key,
# set only when the vaportown release workflow signs with the Developer ID, plus the signing team
# checked at run time. Source builds, forks, and ad-hoc signed bundles never send.
OFFICIAL_RELEASE="false"
if [[ "${GITHUB_ACTIONS:-}" == "true" \
      && "${GITHUB_REPOSITORY:-}" == "vaportown/vapor-browser" \
      && "${GITHUB_WORKFLOW_REF:-}" == "vaportown/vapor-browser/.github/workflows/release.yml@refs/heads/main" \
      && -n "${APPLE_DEVELOPER_ID:-}" ]]; then
    OFFICIAL_RELEASE="true"
fi

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>town.vapor.browser</string>
    <key>CFBundleName</key>
    <string>Vapor Browser</string>
    <key>NSBonjourServices</key>
    <array><string>_vapor-tab._tcp</string></array>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Send encrypted screen updates from a shared tab to your paired iPhone on the local network.</string>
    <key>CFBundleDisplayName</key>
    <string>Vapor Browser</string>
    <key>CFBundleExecutable</key>
    <string>vapor-browser</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleURLName</key>
            <string>town.vapor.browser.web</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>http</string>
                <string>https</string>
            </array>
        </dict>
    </array>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Vapor Browser uses Bluetooth to verify that your phone is nearby when you use a passkey.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 XTE Industries LLC. All rights reserved.</string>
    <!-- A general-purpose browser opens HTTP links in WebKit. Native URLSession traffic still uses ATS. -->
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoadsInWebContent</key>
        <true/>
    </dict>
    <key>SUFeedURL</key>
    <string>https://github.com/vaportown/vapor-browser/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key>
    <string>xGTS/XMx40zx4cg4pYuaosFSzpG27wYBP2C+2ik7i44=</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUAutomaticallyUpdate</key>
    <true/>
    <key>VaporOfficialRelease</key>
    <${OFFICIAL_RELEASE}/>
</dict>
</plist>
EOF

sign_item() {
    local target="$1"
    shift
    if [[ -n "${APPLE_DEVELOPER_ID:-}" ]]; then
        codesign --force --options runtime --timestamp --sign "$APPLE_DEVELOPER_ID" "$@" "$target"
    else
        codesign --force --sign - "$@" "$target"
    fi
}

if [[ -n "${APPLE_DEVELOPER_ID:-}" ]]; then
    echo "==> Signing $APP_PATH inside-out with Developer ID ($APPLE_DEVELOPER_ID)..."
else
    echo "==> Signing $APP_PATH inside-out (ad-hoc)..."
fi

SPARKLE_V="$SPARKLE_DST/Versions/B"
if [[ -d "$SPARKLE_V/XPCServices/Installer.xpc" ]]; then
    sign_item "$SPARKLE_V/XPCServices/Installer.xpc"
fi
if [[ -d "$SPARKLE_V/XPCServices/Downloader.xpc" ]]; then
    sign_item "$SPARKLE_V/XPCServices/Downloader.xpc" --preserve-metadata=entitlements
fi
if [[ -f "$SPARKLE_V/Autoupdate" ]]; then
    sign_item "$SPARKLE_V/Autoupdate"
fi
if [[ -f "$SPARKLE_V/Updater.app/Contents/MacOS/Updater" ]]; then
    sign_item "$SPARKLE_V/Updater.app/Contents/MacOS/Updater"
fi
if [[ -d "$SPARKLE_V/Updater.app" ]]; then
    sign_item "$SPARKLE_V/Updater.app"
fi
sign_item "$SPARKLE_DST"
sign_item "$MACOS_DIR/vapor-phone-passkey"
sign_item "$MACOS_DIR/vapor-engram-worker"
sign_item "$MACOS_DIR/vapor-browser"
sign_item "$APP_PATH"

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
echo "==> Bundled $APP_PATH"
