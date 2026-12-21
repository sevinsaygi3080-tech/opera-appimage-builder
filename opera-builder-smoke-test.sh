#!/usr/bin/env bash
# End-to-end checks for AppImages produced by opera-builder.sh.
set -Eeuo pipefail
shopt -s nullglob

ARCH="${ARCH:-$(uname -m)}"
case "$ARCH" in
    x86_64) APPIMAGE_ARCH=x86_64 ;;
    aarch64|arm64) APPIMAGE_ARCH=aarch64 ;;
    *) printf 'Unsupported smoke-test architecture: %s\n' "$ARCH" >&2; exit 1 ;;
esac

appimages=(./*-${APPIMAGE_ARCH}.AppImage)
if [ "${#appimages[@]}" -eq 0 ]; then
    printf 'No %s AppImages found to smoke-test.\n' "$APPIMAGE_ARCH" >&2
    exit 1
fi

if [ ! -s ./SHA256SUMS ]; then
    printf 'SHA256SUMS is missing or empty.\n' >&2
    exit 1
fi
if ! sha256sum --check --quiet SHA256SUMS; then
    printf 'One or more files listed in SHA256SUMS failed verification.\n' >&2
    exit 1
fi

for appimage in "${appimages[@]}"; do
    appimage_sha=$(sha256sum -- "$appimage" | awk '{print $1}')
    if ! grep -Fqx -- "$appimage_sha  ${appimage#./}" SHA256SUMS; then
        printf 'AppImage is not covered by SHA256SUMS: %s\n' "$appimage" >&2
        exit 1
    fi
done

for appimage in "${appimages[@]}"; do
    [ -s "$appimage" ] || {
        printf 'AppImage is missing or empty: %s\n' "$appimage" >&2
        exit 1
    }

    machine=$(LC_ALL=C readelf -h "$appimage" 2>/dev/null \
        | sed -n 's/^[[:space:]]*Machine:[[:space:]]*//p' | head -n 1) \
        || {
            printf 'Could not read AppImage ELF header: %s\n' "$appimage" >&2
            exit 1
        }
    case "$APPIMAGE_ARCH:$machine" in
        x86_64:*X86-64*|aarch64:*AArch64*) ;;
        *) printf 'Unexpected AppImage architecture (%s): %s\n' "$machine" "$appimage" >&2; exit 1 ;;
    esac

    printf 'Smoke-testing %s...\n' "$appimage"
    test_home=$(mktemp -d)
    if ! output=$(APPIMAGE_EXTRACT_AND_RUN=1 HOME="$test_home" \
        timeout --signal=TERM --kill-after=10s 45s \
        "$appimage" --headless --no-sandbox --disable-gpu \
        --disable-dev-shm-usage --version 2>&1); then
        printf 'AppImage launch failed: %s\n%s\n' "$appimage" "$output" >&2
        rm -rf -- "$test_home"
        exit 1
    fi
    rm -rf -- "$test_home"
    if [ -z "$output" ]; then
        printf 'AppImage returned no version output: %s\n' "$appimage" >&2
        exit 1
    fi
    printf '%s\n' "$output"
done

printf 'All %s AppImage smoke tests passed.\n' "$APPIMAGE_ARCH"
