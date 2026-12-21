#!/usr/bin/env bash
# Offline cryptographic tests for signed APT repository metadata.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
APPIMAGE_ARCH=x86_64

_log() { printf '[INFO]  %s\n' "$*"; }
_err() { printf '[ERROR] %s\n' "$*" >&2; }
_die() { _err "$*"; return 1; }

for cmd in gpg gpgv awk grep mktemp date sed; do
    command -v "$cmd" >/dev/null 2>&1 || {
        printf 'Required command not found: %s\n' "$cmd" >&2
        exit 2
    }
done

. "$SCRIPT_DIR/opera-builder-lib.sh"

pass=0
fail=0
_assert() {
    local description="$1" actual="$2" expected="$3"
    if [ "$actual" = "$expected" ]; then
        _log "PASS: $description"
        pass=$((pass + 1))
    else
        _err "FAIL: $description (got='$actual', want='$expected')"
        fail=$((fail + 1))
    fi
}

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export GNUPGHOME="$fixture/gnupg"
mkdir -m 0700 "$GNUPGHOME"

gpg --batch --passphrase '' --quick-generate-key \
    'Opera AppImage APT test key (ephemeral)' rsa2048 sign 0 >/dev/null 2>&1
fingerprint=$(gpg --batch --with-colons --list-keys \
    | awk -F: '$1 == "pub" { primary = 1; next } $1 == "sub" { primary = 0; next } $1 == "fpr" && primary { print toupper($10); exit }')
gpg --batch --armor --export "$fingerprint" > "$fixture/test-key.asc"
gpg --batch --yes --dearmor --output "$fixture/test-key.gpg" "$fixture/test-key.asc"

if _apt_key_fingerprint_matches "$fixture/test-key.asc" "$fingerprint"; then
    _assert "pinned primary key fingerprint accepted" yes yes
else
    _assert "pinned primary key fingerprint accepted" no yes
fi
if GNUPGHOME="$fixture/nonexistent-gnupghome" \
    _apt_key_fingerprint_matches "$fixture/test-key.asc" "$fingerprint"; then
    _assert "key fingerprint inspection works without a pre-existing GPG home" yes yes
else
    _assert "key fingerprint inspection works without a pre-existing GPG home" no yes
fi
if _apt_key_fingerprint_matches "$fixture/test-key.asc" "$(printf '0%.0s' {1..40})"; then
    _assert "wrong primary key fingerprint rejected" no yes
else
    _assert "wrong primary key fingerprint rejected" yes yes
fi

release_date=$(date -u -R)
valid_until=$(date -u -d '+1 hour' -R)
cat > "$fixture/Release" <<EOF
Origin: Test repository
Date: $release_date
Valid-Until: $valid_until
SHA256:
 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 1234 main/binary-amd64/Packages.gz
EOF
gpg --batch --yes --clearsign --output "$fixture/InRelease" "$fixture/Release"
if _verify_apt_inrelease_signature "$fixture/test-key.gpg" "$fixture/InRelease" "$fingerprint"; then
    _assert "valid InRelease signature from pinned key accepted" yes yes
else
    _assert "valid InRelease signature from pinned key accepted" no yes
fi
if _verify_apt_inrelease_signature "$fixture/test-key.gpg" "$fixture/InRelease" "$(printf '0%.0s' {1..40})" >/dev/null 2>&1; then
    _assert "valid signature from unpinned key rejected" no yes
else
    _assert "valid signature from unpinned key rejected" yes yes
fi

sed 's/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/' \
    "$fixture/InRelease" > "$fixture/InRelease.tampered"
if _verify_apt_inrelease_signature "$fixture/test-key.gpg" "$fixture/InRelease.tampered" "$fingerprint" >/dev/null 2>&1; then
    _assert "tampered InRelease rejected" no yes
else
    _assert "tampered InRelease rejected" yes yes
fi

printf '\n%d cryptographic checks passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
