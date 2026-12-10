#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

# Code-enforced build & test-time budget gate for vaportown/vapor-browser.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 "$ROOT_DIR/scripts/test-budget-runner-tests.py"
python3 "$ROOT_DIR/scripts/test-remote-view-fence.py"
python3 "$ROOT_DIR/scripts/test-remote-view-measurements.py"
TEST_LIST="$(mktemp)"
trap 'rm -f "$TEST_LIST"' EXIT
# Strictly build the CLI executable and discover every test target before timing native execution.
swift build --package-path "$ROOT_DIR" --product vapor-browser -Xswiftc -warnings-as-errors
swift test --package-path "$ROOT_DIR" -Xswiftc -warnings-as-errors list > "$TEST_LIST"
BIN_PATH="$(swift build --package-path "$ROOT_DIR" --show-bin-path)"
# The fenced remote view code never reaches the CLI; the release job checks the release binary.
python3 "$ROOT_DIR/scripts/check-remote-view-fence.py" --root "$ROOT_DIR" --binary "$BIN_PATH/vapor-browser"
python3 "$ROOT_DIR/scripts/test-budget-runner.py" "$ROOT_DIR" "$BIN_PATH" "$TEST_LIST"
