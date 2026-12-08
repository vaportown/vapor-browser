#!/usr/bin/env bash
# Regenerate docs/images from the shipping handoff UI (offscreen AppKit + WKWebView, synthetic page).
# Usage: bash scripts/render-marketing.sh [OUT_DIR]
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/docs/images}"
swift build --package-path "$ROOT_DIR" --disable-sandbox --product vapor-browser -Xswiftc -warnings-as-errors
BIN_PATH="$(swift build --package-path "$ROOT_DIR" --show-bin-path)"
"$BIN_PATH/vapor-browser" render-marketing "$OUT_DIR"
