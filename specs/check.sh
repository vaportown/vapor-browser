#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> Checking the TLC installer and cache..."
python3 -B "$SCRIPT_DIR/test_tla2tools.py"

echo "==> Running trace validator self-test..."
python3 "$SCRIPT_DIR/validate_trace.py" --self-test

if ! java -version >/dev/null 2>&1; then
    if [[ "${CI:-false}" == "true" ]]; then
        echo "A Java runtime is required for formal verification in CI." >&2
        exit 1
    fi
    echo "==> Java runtime not installed; skipping TLC model checking."
    exit 0
fi

JAR_PATH=""
# Never run an unverified jar from a shared temporary directory, cache, or override.
if [[ -n "${TLA2TOOLS_JAR:-}" ]]; then
    JAR_PATH="$(python3 "$SCRIPT_DIR/tla2tools.py" --verify "$TLA2TOOLS_JAR")"
elif [[ "${CI:-false}" == "true" ]]; then
    JAR_PATH="$(python3 "$SCRIPT_DIR/tla2tools.py")"
else
    for candidate in "$HOME/.local/share/tla2tools.jar" "/opt/homebrew/share/tla2tools.jar" "/usr/local/lib/tla2tools.jar"; do
        if [[ -f "$candidate" ]]; then
            JAR_PATH="$(python3 "$SCRIPT_DIR/tla2tools.py" --verify "$candidate")"
            break
        fi
    done
    if [[ -z "${JAR_PATH:-}" ]]; then
        echo "==> No TLC jar installed. Run python3 specs/tla2tools.py to enable local model checking."
        exit 0
    fi
fi
echo "==> Verified TLC at $JAR_PATH"

TMP_META="$(mktemp -d)"
trap 'rm -rf "$TMP_META"' EXIT

(
    cd "$SCRIPT_DIR"
    for model in BrowserSession EngramExecution SiteAdmission; do
        echo "==> Running TLC on $model.tla..."
        java -XX:+UseParallelGC -cp "$JAR_PATH" tlc2.TLC \
            -deadlock -workers auto -metadir "$TMP_META/$model" \
            -config "$model.cfg" "$model.tla"
    done
)

echo "==> All TLA+ checks and trace validations passed."
