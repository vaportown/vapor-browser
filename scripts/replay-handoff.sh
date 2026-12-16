#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

# Real, offscreen AppKit/WKWebView journey.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export VLINT_WALK_DIR="${VLINT_WALK_DIR:-${RA_WALK_DIR:-$ROOT_DIR/.vlint/handoff-preview}}"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
# Hand off, respond to a passkey request, or review a workflow in the same tab.
# A test identifier remains available for a focused edit.
filter='VaporBrowserUITests\.(HandoffLayout|HandoffSession|BrowserElementPicker|PasskeyBridge|WorkflowPrompt|WorkflowDocument)Tests/'
if [[ -n "${1:-}" ]]; then filter="$1"; fi
swift test --package-path "$ROOT_DIR" --disable-sandbox -j 2 --filter "$filter"
