#!/usr/bin/env bash
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$ROOT/PhonePasskeys"
BUILD="$ROOT/.build/phone-passkeys"
VERSION="0.5.5"
CHECKSUM="779e9c80ff248c7e12ea967f909249101f6e86f70fccd742d4b66c490c1710b4"
ARCHIVE="$BUILD/webauthn-authenticator-rs-$VERSION.crate"
PATCH="$SOURCE/webauthn-authenticator-rs.patch"
UPSTREAM="$BUILD/webauthn-authenticator-rs"
mkdir -p "$BUILD/src"

if [[ ! -f "$ARCHIVE" ]]; then
    DOWNLOAD="$(mktemp "$BUILD/upstream.XXXXXX")"
    trap 'rm -f "$DOWNLOAD"' EXIT
    curl --proto '=https' --tlsv1.2 --fail --silent --show-error --location --retry 3 \
        "https://static.crates.io/crates/webauthn-authenticator-rs/webauthn-authenticator-rs-$VERSION.crate" -o "$DOWNLOAD"
    printf '%s  %s\n' "$CHECKSUM" "$DOWNLOAD" | shasum -a 256 --check --status
    mv "$DOWNLOAD" "$ARCHIVE"
fi
printf '%s  %s\n' "$CHECKSUM" "$ARCHIVE" | shasum -a 256 --check --status

STAMP="$CHECKSUM $(shasum -a 256 < "$PATCH")"
if [[ ! -f "$UPSTREAM/.vapor-patch" || "$(cat "$UPSTREAM/.vapor-patch")" != "$STAMP" ]]; then
    STAGING="$(mktemp -d "$BUILD/upstream.XXXXXX")"
    tar -xzmf "$ARCHIVE" --strip-components 1 -C "$STAGING"
    patch -s -d "$STAGING" -p1 < "$PATCH"
    printf '%s\n' "$STAMP" > "$STAGING/.vapor-patch"
    rm -rf "$UPSTREAM"
    mv "$STAGING" "$UPSTREAM"
fi

copy_if_changed() {
    if [[ ! -f "$2" ]] || ! cmp -s "$1" "$2"; then
        cp "$1" "$2"
    fi
}

copy_if_changed "$SOURCE/Cargo.toml" "$BUILD/Cargo.toml"
copy_if_changed "$SOURCE/src/main.rs" "$BUILD/src/main.rs"
export MACOSX_DEPLOYMENT_TARGET=14.0
# The app bundle depends only on system libraries. In particular, it must work without Homebrew.
export OPENSSL_NO_VENDOR=0

case "${1:-}" in
    --lock)
        # Maintainer operation when changing dependencies.
        cargo generate-lockfile --manifest-path "$BUILD/Cargo.toml"
        cp "$BUILD/Cargo.lock" "$SOURCE/Cargo.lock"
        ;;
    --test)
        copy_if_changed "$SOURCE/Cargo.lock" "$BUILD/Cargo.lock"
        cargo test --locked --manifest-path "$BUILD/Cargo.toml"
        cargo clippy --locked --manifest-path "$BUILD/Cargo.toml" --all-targets -- -D warnings
        ;;
    --bundle)
        [[ $# -eq 3 ]] || exit 2
        BROWSER="$2"
        OUTPUT="$3"
        copy_if_changed "$SOURCE/Cargo.lock" "$BUILD/Cargo.lock"
        BROWSER_ARCHS="$(lipo -archs "$BROWSER")"
        read -r -a ARCHS <<< "$BROWSER_ARCHS"
        BINARIES=()
        NOTICES="$BUILD/third-party-licenses.txt"
        : > "$NOTICES"
        for ARCH in "${ARCHS[@]}"; do
            case "$ARCH" in
                arm64) TARGET=aarch64-apple-darwin ;;
                x86_64) TARGET=x86_64-apple-darwin ;;
                *) echo "Unsupported macOS architecture $ARCH" >&2; exit 1 ;;
            esac
            cargo build --locked --release --manifest-path "$BUILD/Cargo.toml" --target "$TARGET"
            printf '\nPhone passkey worker dependencies for %s\n' "$ARCH" >> "$NOTICES"
            python3 "$ROOT/scripts/phone-passkey-licenses.py" "$BUILD/Cargo.toml" "$TARGET" >> "$NOTICES"
            BINARIES+=("$BUILD/target/$TARGET/release/vapor-phone-passkey")
        done
        mkdir -p "$(dirname "$OUTPUT")"
        if [[ ${#BINARIES[@]} -eq 1 ]]; then
            install -m 755 "${BINARIES[0]}" "$OUTPUT"
        else
            lipo -create "${BINARIES[@]}" -output "$OUTPUT"
        fi
        ;;
    *)
        echo "Usage: $0 --test | --bundle <vapor-browser> <output> | --lock" >&2
        exit 2
        ;;
esac
