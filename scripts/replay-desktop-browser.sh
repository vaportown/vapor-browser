#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

# Real, offscreen AppKit and WKWebView journey.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export VLINT_WALK_DIR="${VLINT_WALK_DIR:-${RA_WALK_DIR:-$ROOT_DIR/.vlint/desktop-browser-preview}}"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
filter="DesktopBrowserWindowTests/${1:-testAddressNavigationAndRecovery}"
swift test --package-path "$ROOT_DIR" --disable-sandbox --filter "$filter"
