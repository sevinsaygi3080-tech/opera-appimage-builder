#!/usr/bin/env bash
# Shared helper functions for the Opera AppImage builder and its tests.
# Caller supplies _die and APPIMAGE_ARCH before sourcing this file.

_verify_elf() {
    local file="$1"
    local magic
    magic=$(dd if="$file" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n') || true
    [ "$magic" = "7f454c46" ] || _die "File does not look like a valid ELF binary: $file"
}

_verify_elf_arch() {
    local file="$1"
    local machine
    _verify_elf "$file"
    machine=$(LC_ALL=C readelf -h "$file" 2>/dev/null \
        | sed -n 's/^[[:space:]]*Machine:[[:space:]]*//p' | head -n 1) \
        || _die "Could not read ELF architecture: $file"

    case "$APPIMAGE_ARCH:$machine" in
        x86_64:*X86-64*|aarch64:*AArch64*) ;;
        *) _die "Unexpected ELF architecture '$machine' for $APPIMAGE_ARCH: $file" ;;
    esac
}

_sha256_matches() {
    local file="$1"
    local expected="${2#sha256:}"
    local actual
    expected="${expected,,}"
    [[ "$expected" =~ ^[[:xdigit:]]{64}$ ]] || return 2
    actual=$(sha256sum -- "$file" | awk '{print $1}') || return 2
    [ "$actual" = "$expected" ]
}

_verify_sha256() {
    local file="$1"
    local expected="$2"
    _sha256_matches "$file" "$expected" \
        || _die "SHA-256 verification failed for $file"
}

_safe_move() {
    # Cross-filesystem mv is not guaranteed to be atomic: copy, finalize, then remove.
    local src="$1"
    local dst_dir="$2"
    local dst="${dst_dir}/$(basename "$src")"
    local tmp="${dst}.part"

    cp -a "$src" "$tmp" || _die "Could not copy $(basename "$src") to $dst_dir"
    [ -s "$tmp" ] || _die "Copied file is empty: $tmp"
    mv "$tmp" "$dst" || _die "Could not finalize move to $dst"
    rm -f "$src"
}

_ver_sort() {
    # GNU sort -V when available; fall back to numeric component sorting elsewhere.
    if sort --version 2>&1 | grep -q GNU; then
        sort -V
    else
        awk '{
            n = split($0, a, /[._-]/);
            key = "";
            for (i = 1; i <= n; i++) {
                key = key sprintf("%010d", (a[i]+0));
            }
            print key, $0
        }' | sort | awk '{print $NF}'
    fi
}
