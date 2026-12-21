#!/usr/bin/env bash
# Offline tests for the checksum and coverage gate in opera-builder-smoke-test.sh.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
ARCH=$(uname -m)
case "$ARCH" in
    x86_64) APPIMAGE_ARCH=x86_64 ;;
    aarch64|arm64) APPIMAGE_ARCH=aarch64 ;;
    *) printf 'Unsupported fixture architecture: %s\n' "$ARCH" >&2; exit 1 ;;
esac

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
appimage="Opera-Web-Browser-smoke-fixture-${APPIMAGE_ARCH}.AppImage"
echo_binary=$(type -P echo)
[ -n "$echo_binary" ] || { printf 'Could not locate an echo executable fixture.\n' >&2; exit 1; }
cp "$echo_binary" "$fixture/$appimage"

# A tiny native ELF stands in for an AppImage: it prints the passed --version
# flags and exits, letting the real smoke-test script exercise its integrity gate.
(
    cd "$fixture"
    sha256sum -- "$appimage" > SHA256SUMS
    ARCH="$ARCH" bash "$SCRIPT_DIR/opera-builder-smoke-test.sh"
)
printf '[PASS] valid checksum and complete AppImage coverage accepted\n'

if (
    cd "$fixture"
    printf '%064d  %s\n' 0 "$appimage" > SHA256SUMS
    ARCH="$ARCH" bash "$SCRIPT_DIR/opera-builder-smoke-test.sh" >/dev/null 2>&1
); then
    printf '[FAIL] corrupted checksum was accepted\n' >&2
    exit 1
fi
printf '[PASS] corrupted checksum rejected\n'

if (
    cd "$fixture"
    sha256sum -- "$echo_binary" > SHA256SUMS
    ARCH="$ARCH" bash "$SCRIPT_DIR/opera-builder-smoke-test.sh" >/dev/null 2>&1
); then
    printf '[FAIL] unlisted AppImage was accepted\n' >&2
    exit 1
fi
printf '[PASS] AppImage missing from checksum manifest rejected\n'
