#!/usr/bin/env bash
# Offline cryptographic tests for signed APT repository metadata.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
APPIMAGE_ARCH=x86_64

_log() { printf '[INFO]  %s\n' "$*"; }
_err() { printf '[ERROR] %s\n' "$*" >&2; }
_die() { _err "$*"; return 1; }

for cmd in gpg gpgv awk grep mktemp date sed dpkg gzip sha256sum wc tr curl; do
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
mkdir -p "$fixture/bin" "$fixture/repo/dists/stable/main/binary-amd64" \
    "$fixture/repo/dists/stable/main/binary-arm64"
export APT_TEST_REPO=https://apt-fixture.invalid/repo
cat > "$fixture/bin/curl" <<'CURL_STUB'
#!/usr/bin/env bash
set -euo pipefail
url=""
target=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) target="$2"; shift 2 ;;
        https://*) url="$1"; shift ;;
        *) shift ;;
    esac
done
case "$url" in
    https://apt-fixture.invalid/test-key.asc)
        source_file="$APT_TEST_FIXTURE/test-key.asc"
        ;;
    https://apt-fixture.invalid/repo/dists/stable/InRelease)
        source_file="${APT_TEST_INRELEASE_OVERRIDE:-$APT_TEST_FIXTURE/repo/dists/stable/InRelease}"
        ;;
    https://apt-fixture.invalid/repo/dists/stable/main/binary-amd64/Packages.gz)
        source_file="$APT_TEST_FIXTURE/repo/dists/stable/main/binary-amd64/Packages.gz"
        if [ "${APT_TEST_BAD_INDEX:-0}" = 1 ]; then source_file="$APT_TEST_FIXTURE/bad-Packages.gz"; fi
        ;;
    https://apt-fixture.invalid/repo/dists/stable/main/binary-arm64/Packages.gz)
        source_file="$APT_TEST_FIXTURE/repo/dists/stable/main/binary-arm64/Packages.gz"
        ;;
    *) echo "Unexpected fixture URL: $url" >&2; exit 22 ;;
esac
[ -n "$target" ] && [ -s "$source_file" ] || exit 23
cp -- "$source_file" "$target"
CURL_STUB
chmod +x "$fixture/bin/curl"
export APT_TEST_FIXTURE="$fixture"
PATH="$fixture/bin:$PATH"
export PATH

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

_log "=== end-to-end verified Chrome APT package lookup ==="
cat > "$fixture/repo/dists/stable/main/binary-amd64/Packages" <<'EOF'
Package: google-chrome-stable
Architecture: amd64
Version: 143.0.7499.192-1
Filename: pool/main/g/google-chrome-stable/old-amd64.deb
SHA256: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

Package: google-chrome-stable
Architecture: amd64
Version: 144.0.7540.0-1
Filename: pool/main/g/google-chrome-stable/new-amd64.deb
SHA256: bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
EOF
cat > "$fixture/repo/dists/stable/main/binary-arm64/Packages" <<'EOF'
Package: google-chrome-stable
Architecture: arm64
Version: 145.0.7600.0-1
Filename: pool/main/g/google-chrome-stable/new-arm64.deb
SHA256: cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
EOF
gzip -n -c "$fixture/repo/dists/stable/main/binary-amd64/Packages" \
    > "$fixture/repo/dists/stable/main/binary-amd64/Packages.gz"
gzip -n -c "$fixture/repo/dists/stable/main/binary-arm64/Packages" \
    > "$fixture/repo/dists/stable/main/binary-arm64/Packages.gz"
amd_sha=$(sha256sum "$fixture/repo/dists/stable/main/binary-amd64/Packages.gz" | awk '{print $1}')
amd_size=$(wc -c < "$fixture/repo/dists/stable/main/binary-amd64/Packages.gz" | tr -d ' ')
arm_sha=$(sha256sum "$fixture/repo/dists/stable/main/binary-arm64/Packages.gz" | awk '{print $1}')
arm_size=$(wc -c < "$fixture/repo/dists/stable/main/binary-arm64/Packages.gz" | tr -d ' ')
cat > "$fixture/repo/dists/stable/Release" <<EOF
Origin: Chrome APT fixture
Date: $(date -u -R)
Valid-Until: $(date -u -d '+1 hour' -R)
SHA256:
 $amd_sha $amd_size main/binary-amd64/Packages.gz
 $arm_sha $arm_size main/binary-arm64/Packages.gz
EOF
gpg --batch --yes --clearsign \
    --output "$fixture/repo/dists/stable/InRelease" \
    "$fixture/repo/dists/stable/Release"

apt_keyring=$(_prepare_apt_key https://apt-fixture.invalid/test-key.asc "$fingerprint" "$fixture/prepared-key")
chrome_amd_metadata=$(_verified_apt_package "$APT_TEST_REPO" stable main \
    google-chrome-stable amd64 "$fixture/verified-amd64" "$apt_keyring" "$fingerprint")
_assert "verified APT lookup selects newest amd64 Chrome and signed digest" \
    "$chrome_amd_metadata" \
    $'144.0.7540.0-1\tpool/main/g/google-chrome-stable/new-amd64.deb\t'"$(printf 'b%.0s' {1..64})"$'\t'"$APT_TEST_REPO/dists/stable/InRelease"$'\t'"$fingerprint"
chrome_arm_metadata=$(_verified_apt_package "$APT_TEST_REPO" stable main \
    google-chrome-stable arm64 "$fixture/verified-arm64" "$apt_keyring" "$fingerprint")
_assert "verified APT lookup selects arm64 Chrome independently" \
    "$chrome_arm_metadata" \
    $'145.0.7600.0-1\tpool/main/g/google-chrome-stable/new-arm64.deb\t'"$(printf 'c%.0s' {1..64})"$'\t'"$APT_TEST_REPO/dists/stable/InRelease"$'\t'"$fingerprint"

_expect_package_rejected() {
    local description="$1"
    shift
    if (
        _die() { _err "$*"; exit 1; }
        "$@"
    ) >/dev/null 2>&1; then
        _assert "$description" accepted rejected
    else
        _assert "$description" rejected rejected
    fi
}
cat > "$fixture/repo/dists/stable/main/binary-amd64/Packages-tampered" <<'EOF'
Package: google-chrome-stable
Architecture: amd64
Version: 999.0.0.0-1
Filename: pool/main/g/google-chrome-stable/tampered.deb
SHA256: dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
EOF
gzip -n -c "$fixture/repo/dists/stable/main/binary-amd64/Packages-tampered" > "$fixture/bad-Packages.gz"
APT_TEST_BAD_INDEX=1 _expect_package_rejected \
    "signed APT lookup rejects a changed Packages index" \
    _verified_apt_package "$APT_TEST_REPO" stable main google-chrome-stable amd64 \
        "$fixture/bad-index" "$apt_keyring" "$fingerprint"
_expect_package_rejected "signed APT lookup rejects the wrong pinned key" \
    _verified_apt_package "$APT_TEST_REPO" stable main google-chrome-stable amd64 \
        "$fixture/wrong-key" "$apt_keyring" "$(printf '0%.0s' {1..40})"

cat > "$fixture/ExpiredRelease" <<EOF
Origin: Chrome APT fixture
Date: $(date -u -d '-2 days' -R)
Valid-Until: $(date -u -d '-1 day' -R)
SHA256:
 $amd_sha $amd_size main/binary-amd64/Packages.gz
EOF
gpg --batch --yes --clearsign --output "$fixture/expired-InRelease" "$fixture/ExpiredRelease"
APT_TEST_INRELEASE_OVERRIDE="$fixture/expired-InRelease" _expect_package_rejected \
    "signed APT lookup rejects expired metadata" \
    _verified_apt_package "$APT_TEST_REPO" stable main google-chrome-stable amd64 \
        "$fixture/expired-metadata" "$apt_keyring" "$fingerprint"

printf '\n%d cryptographic and APT integration checks passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
