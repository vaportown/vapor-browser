#!/bin/sh
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

set -eu

REPO="${VAPOR_BROWSER_REPO:-vaportown/vapor-browser}"
APP_DIR="${APP_DIR:-$HOME/Applications}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/.local/bin}"
INSTALL_VAPOR_PLUGIN=false
INSTALL_AGENT_RULES=true
FROM_RELEASE=false
RELEASE_VERSION=""

usage() {
    cat <<'EOF'
Usage: install.sh [options]

Install VaporBrowser.app into <app-dir> and put both vapor-browser and
vapor-browser-mcp in <prefix>. Run vapor-browser-mcp without arguments for stdio MCP.
When piped via `curl ... | sh` (or when --from-release / --version is passed),
downloads the prebuilt signed macOS release from GitHub Releases and verifies
its SHA-256 checksum. When run from a local checkout without --from-release,
builds VaporBrowser.app from source.

Options:
  --app-dir <dir>     App bundle directory (default: ~/Applications or $APP_DIR)
  --prefix <dir>      CLI and MCP launcher directory (default: ~/.local/bin or $INSTALL_DIR)
  --vapor-plugin      Also install ~/.config/vapor/plugins/browser/plugin.toml
  --no-agent-rules    Skip installing global agent rules and SKILL.md (Claude Code, Codex, and Antigravity)
  --from-release      Download prebuilt release from GitHub Releases instead of building
  --version <X.Y.Z>   Install a specific release version (implies --from-release)
  -h, --help          Show this help message
EOF
}

expand_tilde() {
    case "$1" in
        "~")
            printf '%s\n' "$HOME"
            ;;
        "~/"*)
            printf '%s/%s\n' "$HOME" "${1#\~/}"
            ;;
        *)
            printf '%s\n' "$1"
            ;;
    esac
}

while [ $# -gt 0 ]; do
    case "$1" in
        --app-dir)
            if [ $# -lt 2 ]; then
                echo "error: --app-dir requires a directory argument" >&2
                exit 1
            fi
            APP_DIR="$2"
            shift 2
            ;;
        --prefix)
            if [ $# -lt 2 ]; then
                echo "error: --prefix requires a directory argument" >&2
                exit 1
            fi
            INSTALL_DIR="$2"
            shift 2
            ;;
        --vapor-plugin)
            INSTALL_VAPOR_PLUGIN=true
            shift
            ;;
        --no-agent-rules)
            INSTALL_AGENT_RULES=false
            shift
            ;;
        --from-release)
            FROM_RELEASE=true
            shift
            ;;
        --version)
            if [ $# -lt 2 ]; then
                echo "error: --version requires a version argument (e.g. 0.2.0)" >&2
                exit 1
            fi
            RELEASE_VERSION="${2#v}"
            FROM_RELEASE=true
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

if [ "$(uname -s)" != "Darwin" ]; then
    echo "error: vapor-browser requires macOS (detected $(uname -s))" >&2
    exit 1
fi

LOCAL_REPO_ROOT=""
if [ -n "${0:-}" ] && [ -f "$0" ]; then
    SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
    CANDIDATE_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
    if [ -f "$CANDIDATE_ROOT/Package.swift" ] && [ -f "$CANDIDATE_ROOT/scripts/bundle-app.sh" ]; then
        LOCAL_REPO_ROOT="$CANDIDATE_ROOT"
    fi
fi

if [ -z "$LOCAL_REPO_ROOT" ]; then
    FROM_RELEASE=true
fi

STAGE_DIR="$(mktemp -d)"
APP_STAGE=""
cleanup() {
    # Restore the app before touching the download volume, which may be gone.
    if [ -n "$APP_STAGE" ]; then
        if [ -d "$APP_STAGE/previous.app" ]; then
            if [ ! -e "$APP_DEST" ] && [ ! -L "$APP_DEST" ] &&
                mv "$APP_STAGE/previous.app" "$APP_DEST"; then
                echo "Restored $APP_DEST." >&2
            else
                echo "Your previous app is at $APP_STAGE/previous.app." >&2
                APP_STAGE=""
            fi
        fi
        if [ -n "$APP_STAGE" ]; then rm -rf "$APP_STAGE"; fi
    fi
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if [ "$FROM_RELEASE" = "true" ]; then
    if [ -z "$RELEASE_VERSION" ]; then
        echo "==> Resolving latest vapor-browser release from github.com/${REPO}..."
        LATEST_URL="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/${REPO}/releases/latest" || true)"
        TAG="${LATEST_URL##*/}"
        case "$TAG" in
            v*)
                RELEASE_VERSION="${TAG#v}"
                ;;
            *)
                echo "error: could not resolve latest release tag for ${REPO} (got: '${LATEST_URL}')" >&2
                echo "hint: specify --version <X.Y.Z> or build from a local checkout." >&2
                exit 1
                ;;
        esac
    else
        TAG="v${RELEASE_VERSION}"
    fi

    ARCHIVE_NAME="VaporBrowser-${RELEASE_VERSION}-macos.zip"
    BASE_URL="https://github.com/${REPO}/releases/download/${TAG}"

    echo "==> Downloading ${ARCHIVE_NAME} (${TAG})..."
    curl -fsSL "${BASE_URL}/${ARCHIVE_NAME}" -o "${STAGE_DIR}/${ARCHIVE_NAME}"
    curl -fsSL "${BASE_URL}/SHA256SUMS" -o "${STAGE_DIR}/SHA256SUMS"

    echo "==> Verifying SHA-256 checksum..."
    (
        cd "$STAGE_DIR"
        shasum -a 256 -c SHA256SUMS
    )

    echo "==> Extracting ${ARCHIVE_NAME}..."
    mkdir -p "${STAGE_DIR}/extracted"
    ditto -xk "${STAGE_DIR}/${ARCHIVE_NAME}" "${STAGE_DIR}/extracted"

    APP_SRC="${STAGE_DIR}/extracted/VaporBrowser.app"
    if [ ! -d "$APP_SRC" ]; then
        echo "error: expected VaporBrowser.app inside ${ARCHIVE_NAME}" >&2
        exit 1
    fi
else
    echo "==> Building vapor-browser (release)..."
    (
        cd "$LOCAL_REPO_ROOT"
        swift build -c release
    )

    BIN_SRC="${LOCAL_REPO_ROOT}/.build/release/vapor-browser"
    if [ ! -x "$BIN_SRC" ]; then
        echo "error: expected built binary at $BIN_SRC" >&2
        exit 1
    fi

    "${LOCAL_REPO_ROOT}/scripts/bundle-app.sh" --binary "$BIN_SRC" --out "$STAGE_DIR"
    APP_SRC="${STAGE_DIR}/VaporBrowser.app"
fi

APP_DIR="$(expand_tilde "$APP_DIR")"
INSTALL_DIR="$(expand_tilde "$INSTALL_DIR")"
mkdir -p "$APP_DIR"
APP_DIR="$(CDPATH= cd -- "$APP_DIR" && pwd)"
mkdir -p "$INSTALL_DIR"
INSTALL_DIR="$(CDPATH= cd -- "$INSTALL_DIR" && pwd)"

APP_DEST="${APP_DIR%/}/VaporBrowser.app"
APP_BIN="${APP_DEST}/Contents/MacOS/vapor-browser"

# Only the absolute link this installer makes belongs to it. A broken link
# to a different app also belongs to its creator.
CLI="${INSTALL_DIR}/vapor-browser"
if { [ -e "$CLI" ] || [ -L "$CLI" ]; } &&
   { [ ! -L "$CLI" ] || [ "$(readlink "$CLI")" != "$APP_BIN" ]; }; then
    echo "error: $CLI is in use. Choose a different --prefix." >&2
    exit 1
fi

# Keep the launcher outside the signed bundle so it also works with pinned releases.
MCP_BIN="${INSTALL_DIR}/vapor-browser-mcp"
cat > "$STAGE_DIR/vapor-browser-mcp" <<'EOF'
#!/bin/sh
exec "${0%/*}/vapor-browser" mcp "$@"
EOF

if [ -e "$MCP_BIN" ] || [ -L "$MCP_BIN" ]; then
    if [ -L "$MCP_BIN" ] || [ ! -f "$MCP_BIN" ] || ! cmp -s "$STAGE_DIR/vapor-browser-mcp" "$MCP_BIN"; then
        echo "error: $MCP_BIN is in use. Choose a different directory with --prefix." >&2
        exit 1
    fi
fi

browser_bundle() {
    [ ! -L "$1" ] && [ -x "$1/Contents/MacOS/vapor-browser" ] &&
        [ "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist")" = town.vapor.browser ]
}

# A failed copy must leave a working app. Stage on the destination volume so
# that both moves are renames, even with --app-dir on another drive.
APP_STAGE=$(mktemp -d "$APP_DIR/.vapor-browser.XXXXXXXX")
ditto "$APP_SRC" "$APP_STAGE/VaporBrowser.app"
if ! browser_bundle "$APP_STAGE/VaporBrowser.app"; then
    echo "error: the copy of VaporBrowser.app is incomplete." >&2
    exit 1
fi
if [ -e "$APP_DEST" ] || [ -L "$APP_DEST" ]; then
    if ! browser_bundle "$APP_DEST"; then
        echo "error: move $APP_DEST aside or choose another --app-dir." >&2
        exit 1
    fi
    mv "$APP_DEST" "$APP_STAGE/previous.app"
fi
mv "$APP_STAGE/VaporBrowser.app" "$APP_DEST"
rm -rf "$APP_STAGE/previous.app"
echo "==> Installed $APP_DEST"

ln -sfn "$APP_BIN" "${INSTALL_DIR}/vapor-browser"
echo "==> Symlinked ${INSTALL_DIR}/vapor-browser -> $APP_BIN"

install -m 755 "$STAGE_DIR/vapor-browser-mcp" "$MCP_BIN"
echo "==> Installed $MCP_BIN"

if [ "$INSTALL_AGENT_RULES" = "true" ]; then
    echo "==> Installing global agent rules and SKILL.md (Claude Code, Codex, and Antigravity)..."
    "${INSTALL_DIR}/vapor-browser" setup-agents || echo "warning: setup-agents failed; run 'vapor-browser setup-agents' manually." >&2
fi

if [ "$INSTALL_VAPOR_PLUGIN" = "true" ]; then
    PLUGIN_DIR="${HOME}/.config/vapor/plugins/browser"
    mkdir -p "$PLUGIN_DIR"
    cat > "${PLUGIN_DIR}/plugin.toml" <<EOF
name = "browser"
mode = "mcp"
command = ["${INSTALL_DIR}/vapor-browser", "mcp"]
description = "Shared multi-profile macOS WKWebView browser daemon"
EOF
    echo "==> Installed Vapor plugin manifest at ${PLUGIN_DIR}/plugin.toml"
fi

cat <<EOF

Next steps:
  1. Ensure ${INSTALL_DIR} is on your PATH.
  2. (Optional) Run the shared daemon automatically via LaunchAgent:

     vapor-browser service install

  3. Sign in once to a persistent profile (interactive human handoff):

     vapor-browser login work

  4. Connect your coding agent(s):

     # CLI-first skill for terminal agents (Claude Code, Codex, OpenCode, Antigravity):
     vapor-browser skill

     # Or print ready-to-paste MCP configuration (stdio / remote HTTP):
     vapor-browser mcp-config
EOF
