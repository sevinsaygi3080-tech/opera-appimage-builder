#!/usr/bin/env bash
# opera-builder-test.sh — opera-builder.sh yardımcı fonksiyonlarını test eder.
# İndirme yapmaz, appimagetool gerektirmez.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
case "$(uname -m)" in
    x86_64) APPIMAGE_ARCH=x86_64; DEB_ARCH=amd64 ;;
    aarch64|arm64) APPIMAGE_ARCH=aarch64; DEB_ARCH=arm64 ;;
    *) printf 'Unsupported test architecture: %s\n' "$(uname -m)" >&2; exit 1 ;;
esac

# Loglama
_log()  { printf '[INFO]  %s\n' "$*"; }
_err()  { printf '[ERROR] %s\n' "$*" >&2; }
# Test ortamında _die exit yerine return 1 yapar
_die()  { _err "$*"; return 1; }

pass=0; fail=0

_assert() {
    local desc="$1" got="$2" want="$3"
    if [ "$got" = "$want" ]; then
        _log "PASS: $desc"
        pass=$((pass + 1))
    else
        _err "FAIL: $desc  (got='$got'  want='$want')"
        fail=$((fail + 1))
    fi
}

. "$SCRIPT_DIR/opera-builder-lib.sh"

# ---- TESTLER ----

_log "=== _ver_sort ==="
result=$(printf '1.10.0\n1.9.0\n1.2.0\n' | _ver_sort | tail -1)
_assert "en büyük sürüm seçildi" "$result" "1.10.0"

result=$(printf 'opera-stable_100.0.0_amd64.deb\nopera-stable_99.0.9999_amd64.deb\n' | _ver_sort | tail -1)
_assert "opera 100 > 99" "$result" "opera-stable_100.0.0_amd64.deb"

_log "=== _safe_move ==="
t_src=$(mktemp); t_dst=$(mktemp -d)
echo "data" > "$t_src"
t_name=$(basename "$t_src")
_safe_move "$t_src" "$t_dst"
_assert "hedef oluştu"      "$([ -f "$t_dst/$t_name" ] && echo yes || echo no)" "yes"
_assert "kaynak silindi"    "$([ -f "$t_src"           ] && echo yes || echo no)" "no"

concurrent_root=$(mktemp -d)
mkdir -p "$concurrent_root/one" "$concurrent_root/two"
printf 'first writer\n' > "$concurrent_root/one/shared.bin"
printf 'second writer\n' > "$concurrent_root/two/shared.bin"
_safe_move "$concurrent_root/one/shared.bin" "$t_dst" & move_pid1=$!
_safe_move "$concurrent_root/two/shared.bin" "$t_dst" & move_pid2=$!
wait "$move_pid1" && move_status1=0 || move_status1=$?
wait "$move_pid2" && move_status2=0 || move_status2=$?
_assert "eşzamanlı taşıma çağrıları başarılı" "$((move_status1 + move_status2))" "0"
final_content=$(cat "$t_dst/shared.bin")
case "$final_content" in
    "first writer"|"second writer") _assert "hedef dosya bütün kaldı" "ok" "ok" ;;
    *) _assert "hedef dosya bütün kaldı" "bad" "ok" ;;
esac
part_count=$(find "$t_dst" -maxdepth 1 -name 'shared.bin.part.*' -print | wc -l | tr -d ' ')
_assert "geçici parça dosyası kalmadı" "$part_count" "0"
source_count=$(find "$concurrent_root" -type f -name shared.bin | wc -l | tr -d ' ')
_assert "eşzamanlı taşınan kaynaklar kaldırıldı" "$source_count" "0"
rm -rf "$concurrent_root"
rm -rf "$t_dst"

_log "=== _atomic_cache_copy ==="
cache_race=$(mktemp -d)
printf 'cache payload from writer one\n' > "$cache_race/one"
printf 'cache payload from writer two\n' > "$cache_race/two"
chmod 0640 "$cache_race/one" "$cache_race/two"
_atomic_cache_copy "$cache_race/one" "$cache_race/shared" & cache_pid1=$!
_atomic_cache_copy "$cache_race/two" "$cache_race/shared" & cache_pid2=$!
wait "$cache_pid1" && cache_status1=0 || cache_status1=$?
wait "$cache_pid2" && cache_status2=0 || cache_status2=$?
_assert "eşzamanlı önbellek yazımları başarılı" "$((cache_status1 + cache_status2))" "0"
cache_content=$(cat "$cache_race/shared")
case "$cache_content" in
    "cache payload from writer one"|"cache payload from writer two")
        _assert "önbellek hedefi kısmi değil" "ok" "ok" ;;
    *) _assert "önbellek hedefi kısmi değil" "bad" "ok" ;;
esac
cache_mode=$(stat -c '%a' "$cache_race/shared")
_assert "önbellek dosyası kaynak izinlerini korudu" "$cache_mode" "640"
cache_parts=$(find "$cache_race" -maxdepth 1 -name 'shared.tmp.*' -print | wc -l | tr -d ' ')
_assert "önbellek geçici dosyası kalmadı" "$cache_parts" "0"
rm -rf "$cache_race"

_log "=== _verify_elf ==="
elf_tmp=$(mktemp)
printf '\x7fELF\x00\x00' > "$elf_tmp"
_verify_elf "$elf_tmp" 2>/dev/null \
    && _assert "ELF kabul edildi" "ok" "ok" \
    || _assert "ELF kabul edildi" "fail" "ok"
rm -f "$elf_tmp"

bad_tmp=$(mktemp)
echo "not elf" > "$bad_tmp"
if _verify_elf "$bad_tmp" 2>/dev/null; then
    _assert "ELF olmayan reddedildi" "kabul" "ret"
else
    _assert "ELF olmayan reddedildi" "ret" "ret"
fi
if _elf_arch_matches "$bad_tmp" "$APPIMAGE_ARCH" 2>/dev/null; then
    _assert "mimari predicate ELF olmayan girdiyi reddediyor" "kabul" "ret"
else
    _assert "mimari predicate ELF olmayan girdiyi reddediyor" "ret" "ret"
fi
rm -f "$bad_tmp"

_log "=== _verify_elf_arch ==="
if _verify_elf_arch /bin/bash 2>/dev/null; then
    _assert "doğru ELF mimarisi kabul edildi" "ok" "ok"
else
    _assert "doğru ELF mimarisi kabul edildi" "fail" "ok"
fi
if _elf_arch_matches /bin/bash "$APPIMAGE_ARCH"; then
    _assert "ELF mimarisi predicate doğru mimariyi tanır" "ok" "ok"
else
    _assert "ELF mimarisi predicate doğru mimariyi tanır" "fail" "ok"
fi

invalid_elf=$(mktemp)
printf '\x7fELF' > "$invalid_elf"
if _elf_arch_matches "$invalid_elf" "$APPIMAGE_ARCH" 2>/dev/null; then
    _assert "bozuk ELF başlığı mimari olarak eşleşmiyor" "kabul" "ret"
else
    _assert "bozuk ELF başlığı mimari olarak eşleşmiyor" "ret" "ret"
fi
rm -f "$invalid_elf"

_log "=== verified FFmpeg ZIP member extraction ==="
zip_fixture=$(mktemp --suffix=.zip)
zip_output=$(mktemp)
python3 - "$zip_fixture" <<'PY'
import sys
import zipfile
with zipfile.ZipFile(sys.argv[1], "w") as archive:
    archive.writestr("libffmpeg.so", b"\x7fELF")
PY
if _extract_zip_member "$zip_fixture" libffmpeg.so "$zip_output"; then
    extracted_magic=$(od -An -tx1 -N4 "$zip_output" | tr -d ' \n')
    _assert "ZIP'ten beklenen FFmpeg dosyası çıkarıldı" "$extracted_magic" "7f454c46"
else
    _assert "ZIP'ten beklenen FFmpeg dosyası çıkarıldı" "fail" "7f454c46"
fi
python3 - "$zip_fixture" <<'PY'
import sys
import zipfile
with zipfile.ZipFile(sys.argv[1], "w") as archive:
    archive.writestr("nested/libffmpeg.so", b"\x7fELF")
PY
if _extract_zip_member "$zip_fixture" libffmpeg.so "$zip_output" 2>/dev/null; then
    _assert "ZIP'teki beklenmeyen yol reddedildi" "kabul" "ret"
else
    _assert "ZIP'teki beklenmeyen yol reddedildi" "ret" "ret"
fi
rm -f "$zip_fixture" "$zip_output"

actual_arch="$APPIMAGE_ARCH"
if [ "$APPIMAGE_ARCH" = x86_64 ]; then APPIMAGE_ARCH=aarch64; else APPIMAGE_ARCH=x86_64; fi
if _verify_elf_arch /bin/bash 2>/dev/null; then
    _assert "yanlış ELF mimarisi reddedildi" "kabul" "ret"
else
    _assert "yanlış ELF mimarisi reddedildi" "ret" "ret"
fi
if _elf_arch_matches /bin/bash "$APPIMAGE_ARCH"; then
    _assert "ELF mimarisi predicate yanlış mimariyi reddediyor" "kabul" "ret"
else
    _assert "ELF mimarisi predicate yanlış mimariyi reddediyor" "ret" "ret"
fi
APPIMAGE_ARCH="$actual_arch"

_log "=== SHA-256 ==="
digest_tmp=$(mktemp)
printf 'checksum test payload\n' > "$digest_tmp"
digest=$(sha256sum "$digest_tmp" | awk '{print $1}')
if _sha256_matches "$digest_tmp" "$digest" \
    && _sha256_matches "$digest_tmp" "sha256:${digest^^}"; then
    _assert "doğru SHA-256 özeti kabul edildi" "ok" "ok"
else
    _assert "doğru SHA-256 özeti kabul edildi" "fail" "ok"
fi
if _sha256_matches "$digest_tmp" "$(printf '%064d' 0)"; then
    _assert "yanlış SHA-256 özeti reddedildi" "kabul" "ret"
else
    _assert "yanlış SHA-256 özeti reddedildi" "ret" "ret"
fi
rm -f "$digest_tmp"

_log "=== signed APT metadata parsing ==="
apt_fixture=$(mktemp -d)
index_sha=$(printf 'verified package index\n' | sha256sum | awk '{print $1}')
apt_now=$(date +%s)
apt_release_date=$(date -u -d "@$apt_now" -R)
apt_valid_until=$(date -u -d "@$((apt_now + 120))" -R)
cat > "$apt_fixture/InRelease" <<EOF
Date: $apt_release_date
Valid-Until: $apt_valid_until
SHA256:
 $index_sha 1234 main/binary-amd64/Packages.gz
EOF
index_entry=$(_release_index_entry "$apt_fixture/InRelease" main/binary-amd64/Packages.gz)
_assert "signed Release SHA256 index entry parsed" "$index_entry" "$index_sha"$'\t'1234
if _release_index_entry "$apt_fixture/InRelease" main/binary-arm64/Packages.gz >/dev/null 2>&1; then
    _assert "Release'te olmayan mimari index'i reddedildi" "found" "missing"
else
    _assert "Release'te olmayan mimari index'i reddedildi" "missing" "missing"
fi
if _verify_inrelease_freshness "$apt_fixture/InRelease" "$apt_now"; then
    _assert "güncel InRelease kabul edildi" "fresh" "fresh"
else
    _assert "güncel InRelease kabul edildi" "stale" "fresh"
fi
if _verify_inrelease_freshness "$apt_fixture/InRelease" "$((apt_now + 121))"; then
    _assert "süresi dolmuş InRelease reddedildi" "fresh" "expired"
else
    _assert "süresi dolmuş InRelease reddedildi" "expired" "expired"
fi
cat > "$apt_fixture/Packages" <<'EOF'
Package: example-browser
Architecture: amd64
Version: 1:2.10-1
Filename: pool/main/e/example-browser_amd64.deb
SHA256: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

Package: example-browser
Architecture: amd64
Version: 1:2.9-9
Filename: pool/main/e/example-browser_old_amd64.deb
SHA256: bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

Package: example-browser
Architecture: arm64
Version: 99.0-1
Filename: pool/main/e/example-browser_arm64.deb
SHA256: cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc

Package: google-chrome-stable
Architecture: amd64
Version: 143.0.7499.192-1
Filename: pool/main/g/google-chrome-stable/old-amd64.deb
SHA256: dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd

Package: google-chrome-stable
Architecture: amd64
Version: 144.0.7540.0-1
Filename: pool/main/g/google-chrome-stable/new-amd64.deb
SHA256: eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee

Package: google-chrome-stable
Architecture: arm64
Version: 145.0.7600.0-1
Filename: pool/main/g/google-chrome-stable/new-arm64.deb
SHA256: ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
EOF
latest_apt_package=$(_apt_latest_package "$apt_fixture/Packages" example-browser amd64)
_assert "signed index'ten doğru mimarinin en yeni sürümü seçildi" "$latest_apt_package" $'1:2.10-1\tpool/main/e/example-browser_amd64.deb\t'"$(printf 'a%.0s' {1..64})"
chrome_x86_package=$(_apt_latest_package "$apt_fixture/Packages" google-chrome-stable amd64)
_assert "Chrome APT index'i x86_64 paketini seçiyor" "$chrome_x86_package" $'144.0.7540.0-1\tpool/main/g/google-chrome-stable/new-amd64.deb\t'"$(printf 'e%.0s' {1..64})"
chrome_arm_package=$(_apt_latest_package "$apt_fixture/Packages" google-chrome-stable arm64)
_assert "Chrome APT index'i AArch64 paketini seçiyor" "$chrome_arm_package" $'145.0.7600.0-1\tpool/main/g/google-chrome-stable/new-arm64.deb\t'"$(printf 'f%.0s' {1..64})"
rm -rf "$apt_fixture"

_log "=== Widevine cache TTL ==="
widevine_cache_tmp=$(mktemp)
printf 'cached module placeholder\n' > "$widevine_cache_tmp"
widevine_cache_mtime=$(stat -c '%Y' "$widevine_cache_tmp")
if _cache_is_fresh "$widevine_cache_tmp" 60 "$((widevine_cache_mtime + 30))"; then
    _assert "yeni önbellek geçerli" "fresh" "fresh"
else
    _assert "yeni önbellek geçerli" "stale" "fresh"
fi
if _cache_is_fresh "$widevine_cache_tmp" 60 "$((widevine_cache_mtime + 3600))"; then
    _assert "TTL aşan önbellek eski sayıldı" "fresh" "stale"
else
    _assert "TTL aşan önbellek eski sayıldı" "stale" "stale"
fi
rm -f "$widevine_cache_tmp"

_log "=== Widevine cache provenance binding ==="
cache_chrome_key_fingerprint=EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796
cache_provenance_tmp=$(mktemp)
cache_provenance_sha=$(printf 'cached Widevine bytes\n' | sha256sum | awk '{print $1}')
jq -n --arg sha "$cache_provenance_sha" \
    '{widevine_sha256:$sha,widevine_version:"4.5.6.7",chrome_deb:{url:"https://example.invalid/chrome.deb",release_url:"https://example.invalid/InRelease",key_fingerprint:"EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796",version:"125.0.0.0",sha256:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",sha256_verified:true,repository_signature_verified:true}}' \
    > "$cache_provenance_tmp"
widevine_cache_binary=$(mktemp)
printf 'cached Widevine bytes\n' > "$widevine_cache_binary"
cache_provenance=$(_widevine_cache_provenance "$cache_provenance_tmp" "$cache_provenance_sha")
_assert "cache provenance digest eşleşince okunuyor" "$cache_provenance" $'4.5.6.7\thttps://example.invalid/chrome.deb\thttps://example.invalid/InRelease\tEB4C1BFD4F042F6DDDCCEC917721F63BD38B4796\t125.0.0.0\t'"$(printf 'a%.0s' {1..64})"$'\ttrue'
if _widevine_cache_matches_chrome_package "$cache_provenance_tmp" 125.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "Chrome package version and digest match Widevine cache" "match" "match"
else
    _assert "Chrome package version and digest match Widevine cache" "mismatch" "match"
fi
if _widevine_cache_matches_chrome_package "$cache_provenance_tmp" 126.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "Chrome package update invalidates Widevine cache" "match" "mismatch"
else
    _assert "Chrome package update invalidates Widevine cache" "mismatch" "mismatch"
fi
if _widevine_cache_matches_chrome_package "$cache_provenance_tmp" 125.0.0.0 "$(printf 'b%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "Chrome package digest update invalidates Widevine cache" "match" "mismatch"
else
    _assert "Chrome package digest update invalidates Widevine cache" "mismatch" "mismatch"
fi
if _widevine_cache_matches_chrome_package "$cache_provenance_tmp" 125.0.0.0 \
    "$(printf 'a%.0s' {1..64})" "$(printf 'F%.0s' {1..40})"; then
    _assert "Chrome signing-key rotation invalidates Widevine provenance" "match" "mismatch"
else
    _assert "Chrome signing-key rotation invalidates Widevine provenance" "mismatch" "mismatch"
fi
if _widevine_cache_is_reusable "$widevine_cache_binary" "$cache_provenance_tmp" 3600 125.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "fresh cache with current signed Chrome provenance is reusable" "reusable" "reusable"
else
    _assert "fresh cache with current signed Chrome provenance is reusable" "rejected" "reusable"
fi
widevine_restore_dest=$(mktemp)
rm -f -- "$widevine_restore_dest"
widevine_restore_provenance=$(_widevine_cache_restore "$widevine_cache_binary" "$widevine_restore_dest" \
    "$cache_provenance_tmp" 3600 125.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint")
_assert "restore helper copies only a current signed cache entry" \
    "$(sha256sum "$widevine_restore_dest" | awk '{print $1}')" "$cache_provenance_sha"
_assert "restore helper returns validated provenance" "$widevine_restore_provenance" "$cache_provenance"
restore_temp_count=$(find "$(dirname "$widevine_restore_dest")" -maxdepth 1 \
    -name "$(basename "$widevine_restore_dest").tmp.*" -print | wc -l | tr -d ' ')
_assert "successful restore removes staged temporary file" "$restore_temp_count" 0

# Stub only the validator to prove the destination stays absent until all
# candidate validation has completed; the real validator is exercised above.
widevine_stage_dest=$(mktemp)
rm -f -- "$widevine_stage_dest"
widevine_restore_observation=$(mktemp)
widevine_staging_provenance=$(
    _widevine_cache_validate_candidate() {
        if [ "$1" = "$widevine_stage_dest" ] || [ -e "$widevine_stage_dest" ]; then
            printf 'destination-visible\n' > "$widevine_restore_observation"
            return 1
        fi
        printf 'staged\n' > "$widevine_restore_observation"
        printf '%s\n' "$cache_provenance"
    }
    _widevine_cache_restore "$widevine_cache_binary" "$widevine_stage_dest" \
        "$cache_provenance_tmp" 3600 125.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint"
)
_assert "cache validation runs before destination publication" \
    "$(cat "$widevine_restore_observation")" staged
_assert "staged restore publishes candidate after validation" \
    "$(sha256sum "$widevine_stage_dest" | awk '{print $1}')" "$cache_provenance_sha"
rm -f -- "$widevine_restore_dest" "$widevine_stage_dest" "$widevine_restore_observation"
if _widevine_cache_restore "$widevine_cache_binary" "$widevine_restore_dest" \
    "$cache_provenance_tmp" 3600 125.0.0.0 "$(printf 'a%.0s' {1..64})" \
    "$(printf 'F%.0s' {1..40})" >/dev/null; then
    _assert "restore rejects provenance from a different Chrome signing key" "restored" "rejected"
else
    _assert "restore rejects provenance from a different Chrome signing key" "rejected" "rejected"
fi
_assert "signer mismatch leaves no local Widevine copy" \
    "$(test -e "$widevine_restore_dest" && echo present || echo absent)" absent
if _widevine_cache_restore "$widevine_cache_binary" "$widevine_restore_dest" \
    "$cache_provenance_tmp" 3600 126.0.0.0 "$(printf 'a%.0s' {1..64})" \
    "$cache_chrome_key_fingerprint" >/dev/null; then
    _assert "restore helper refreshes after Chrome version changes" "reused" "rejected"
else
    _assert "restore helper refreshes after Chrome version changes" "rejected" "rejected"
fi
_assert "rejected restore leaves no local Widevine copy" "$(test -e "$widevine_restore_dest" && echo present || echo absent)" absent
if _widevine_cache_is_reusable "$widevine_cache_binary" "$cache_provenance_tmp" 3600 126.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "new Chrome version rejects the entire cached candidate" "reusable" "rejected"
else
    _assert "new Chrome version rejects the entire cached candidate" "rejected" "rejected"
fi
if _widevine_cache_is_reusable "$widevine_cache_binary" "$cache_provenance_tmp" 3600 125.0.0.0 "$(printf 'b%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "new Chrome digest rejects the entire cached candidate" "reusable" "rejected"
else
    _assert "new Chrome digest rejects the entire cached candidate" "rejected" "rejected"
fi
widevine_cache_tampered=$(mktemp)
printf 'tampered Widevine bytes\n' > "$widevine_cache_tampered"
if _widevine_cache_is_reusable "$widevine_cache_tampered" "$cache_provenance_tmp" 3600 125.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "binary/provenance mismatch rejects cached candidate" "reusable" "rejected"
else
    _assert "binary/provenance mismatch rejects cached candidate" "rejected" "rejected"
fi
if _widevine_cache_restore "$widevine_cache_tampered" "$widevine_restore_dest" \
    "$cache_provenance_tmp" 3600 125.0.0.0 "$(printf 'a%.0s' {1..64})" \
    "$cache_chrome_key_fingerprint" >/dev/null; then
    _assert "restore helper rejects tampered cached bytes" "restored" "rejected"
else
    _assert "restore helper rejects tampered cached bytes" "rejected" "rejected"
fi
_assert "tampered restore leaves no local Widevine copy" "$(test -e "$widevine_restore_dest" && echo present || echo absent)" absent
if _widevine_cache_provenance "$cache_provenance_tmp" "$(printf '%064d' 0)" >/dev/null 2>&1; then
    _assert "farklı Widevine digest'ine ait provenance reddediliyor" "accepted" "rejected"
else
    _assert "farklı Widevine digest'ine ait provenance reddediliyor" "rejected" "rejected"
fi
jq '.chrome_deb.repository_signature_verified = false' "$cache_provenance_tmp" > "$cache_provenance_tmp.unverified"
if _widevine_cache_provenance "$cache_provenance_tmp.unverified" "$cache_provenance_sha" >/dev/null 2>&1; then
    _assert "imzasız Chrome provenance cache'te kabul edilmiyor" "accepted" "rejected"
else
    _assert "imzasız Chrome provenance cache'te kabul edilmiyor" "rejected" "rejected"
fi
if _widevine_cache_is_reusable "$widevine_cache_binary" "$cache_provenance_tmp.unverified" 3600 125.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "unverified provenance rejects the entire cached candidate" "reusable" "rejected"
else
    _assert "unverified provenance rejects the entire cached candidate" "rejected" "rejected"
fi
if _widevine_cache_restore "$widevine_cache_binary" "$widevine_restore_dest" \
    "$cache_provenance_tmp.unverified" 3600 125.0.0.0 "$(printf 'a%.0s' {1..64})" \
    "$cache_chrome_key_fingerprint" >/dev/null; then
    _assert "restore helper rejects unverified provenance" "restored" "rejected"
else
    _assert "restore helper rejects unverified provenance" "rejected" "rejected"
fi
_assert "unverified restore leaves no local Widevine copy" "$(test -e "$widevine_restore_dest" && echo present || echo absent)" absent
touch -d "@$(( $(date +%s) - 7200 ))" "$widevine_cache_binary"
if _widevine_cache_is_reusable "$widevine_cache_binary" "$cache_provenance_tmp" 60 125.0.0.0 "$(printf 'a%.0s' {1..64})" "$cache_chrome_key_fingerprint"; then
    _assert "expired cache rejects otherwise matching signed provenance" "reusable" "rejected"
else
    _assert "expired cache rejects otherwise matching signed provenance" "rejected" "rejected"
fi
printf 'pre-existing unverified destination\n' > "$widevine_restore_dest"
if _widevine_cache_restore "$widevine_cache_binary" "$widevine_restore_dest" \
    "$cache_provenance_tmp" 60 125.0.0.0 "$(printf 'a%.0s' {1..64})" \
    "$cache_chrome_key_fingerprint" >/dev/null; then
    _assert "restore helper rejects expired cached bytes" "restored" "rejected"
else
    _assert "restore helper rejects expired cached bytes" "rejected" "rejected"
fi
_assert "expired restore removes pre-existing unverified local copy" \
    "$(test -e "$widevine_restore_dest" && echo present || echo absent)" absent
rm -f "$cache_provenance_tmp" "$cache_provenance_tmp.unverified" "$widevine_cache_binary" "$widevine_cache_tampered" "$widevine_restore_dest"

_log "=== unverified FFmpeg opt-in policy ==="
policy_digest=$(printf 'trusted digest test\n' | sha256sum | awk '{print $1}')
if _require_sha256_or_opt_in "$policy_digest" 0 "test artifact"; then
    _assert "geçerli digest varsayılan olarak kabul edildi" "ok" "ok"
else
    _assert "geçerli digest varsayılan olarak kabul edildi" "fail" "ok"
fi
if _require_sha256_or_opt_in "" 1 "test artifact"; then
    _assert "açık opt-in hash'siz kullanıma izin verdi" "ok" "ok"
else
    _assert "açık opt-in hash'siz kullanıma izin verdi" "fail" "ok"
fi
if _require_sha256_or_opt_in "" 0 "test artifact" >/dev/null 2>&1; then
    _assert "hash'siz varsayılan kullanım reddedildi" "kabul" "ret"
else
    _assert "hash'siz varsayılan kullanım reddedildi" "ret" "ret"
fi

_log "=== Debian package metadata ==="
deb_test_root=$(mktemp -d)
mkdir -p "$deb_test_root/DEBIAN"
cat > "$deb_test_root/DEBIAN/control" <<EOF
Package: opera-stable
Version: 9.8.7.6
Architecture: $DEB_ARCH
Maintainer: Test <test@example.invalid>
Description: Test package for metadata validation
EOF
deb_test_file="$deb_test_root/test.deb"
dpkg-deb --build "$deb_test_root" "$deb_test_file" >/dev/null
validated_version=$(_validate_deb_package "$deb_test_file" opera-stable "$DEB_ARCH" 9.8.7.6)
_assert "paket adı/mimari/sürüm doğrulandı" "$validated_version" "9.8.7.6"
if _validate_deb_package "$deb_test_file" google-chrome-stable "$DEB_ARCH" >/dev/null 2>&1; then
    _assert "beklenmeyen paket adı reddedildi" "kabul" "ret"
else
    _assert "beklenmeyen paket adı reddedildi" "ret" "ret"
fi
if _validate_deb_package "$deb_test_file" opera-stable "$DEB_ARCH" 9.8.7.5 >/dev/null 2>&1; then
    _assert "dosya adıyla uyuşmayan sürüm reddedildi" "kabul" "ret"
else
    _assert "dosya adıyla uyuşmayan sürüm reddedildi" "ret" "ret"
fi
rm -rf "$deb_test_root"

_log "=== manifest generation ==="
manifest_root=$(mktemp -d)
manifest_work=$(mktemp -d)
manifest_cache=$(mktemp -d)
printf 'trusted digest test\n' > "$manifest_work/appimagetool"
for channel in stable beta developer; do
    fname="Opera-Web-Browser-${channel}-9.8.7.6-${APPIMAGE_ARCH}.AppImage"
    printf 'test Debian input for %s\n' "$channel" > "$manifest_work/opera-${channel}.deb"
    package_sha=$(sha256sum "$manifest_work/opera-${channel}.deb" | awk '{print $1}')
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$fname" 9.8.7.6 "$package_sha" \
        "https://example.invalid/${channel}.deb" \
        "https://example.invalid/opera-${channel}/dists/stable/InRelease" \
        6C86BE214648376680CA957B11EE8C00B693A745 > "$manifest_work/result-${channel}.txt"
    printf 'test image for %s\n' "$channel" > "$manifest_root/$fname"
done
printf 'old build\n' > "$manifest_root/Opera-Web-Browser-stable-1.0.0.0-${APPIMAGE_ARCH}.AppImage"
printf '4.5.6.7\n' > "$manifest_cache/widevine_version.txt"
_write_build_manifests "$manifest_root" "$manifest_work" "$APPIMAGE_ARCH" "$manifest_cache" \
    appimagetool-x86_64-linux https://example.invalid/appimagetool "$policy_digest" \
    https://example.invalid/libffmpeg.so "$policy_digest" "$policy_digest" \
    https://example.invalid/chrome.deb 125.0.0.0 "$policy_digest" \
    4.5.6.7 "$policy_digest" \
    https://example.invalid/google-chrome/InRelease EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796 true \
    "$policy_digest"
channel_count=$(jq '.channels | length' "$manifest_root/versions.json")
_assert "yalnızca bu build'in üç kanalı yazıldı" "$channel_count" "3"
stale_in_sums=$(grep -c '1.0.0.0' "$manifest_root/SHA256SUMS" || true)
_assert "eski AppImage SHA256SUMS dışında kaldı" "$stale_in_sums" "0"
stable_sha=$(jq -r '.channels.stable.sha256' "$manifest_root/versions.json")
expected_sha=$(sha256sum "$manifest_root/Opera-Web-Browser-stable-9.8.7.6-${APPIMAGE_ARCH}.AppImage" | awk '{print $1}')
_assert "versions.json özeti dosyayla eşleşti" "$stable_sha" "$expected_sha"
provenance_tool_sha=$(jq -r '.build_inputs.appimagetool.sha256' "$manifest_root/versions.json")
_assert "build girdisi digest'i manifestte saklandı" "$provenance_tool_sha" "$policy_digest"
provenance_tool_verified=$(jq -r '.build_inputs.appimagetool.sha256_verified' "$manifest_root/versions.json")
_assert "appimagetool doğrulama bayrağı actual dosya hash'iyle desteklendi" "$provenance_tool_verified" "true"
provenance_deb_sha=$(jq -r '.channels.stable.deb.sha256' "$manifest_root/versions.json")
expected_deb_sha=$(sha256sum "$manifest_work/opera-stable.deb" | awk '{print $1}')
_assert "Opera .deb digest'i manifestte saklandı" "$provenance_deb_sha" "$expected_deb_sha"
opera_repo_verified=$(jq -r '.channels.stable.deb.repository_signature_verified' "$manifest_root/versions.json")
_assert "Opera signed repository metadata doğrulaması manifestte" "$opera_repo_verified" "true"
chrome_signature_status=$(jq -r '.build_inputs.chrome_deb.signature_verified' "$manifest_root/versions.json")
_assert "imzası doğrulanmayan Chrome girdisi açıkça işaretlendi" "$chrome_signature_status" "false"
chrome_digest_status=$(jq -r '.build_inputs.chrome_deb.sha256_verified' "$manifest_root/versions.json")
_assert "Chrome .deb özeti imzalı Packages index'iyle doğrulandı" "$chrome_digest_status" "true"
chrome_repo_status=$(jq -r '.build_inputs.chrome_deb.repository_signature_verified' "$manifest_root/versions.json")
_assert "Chrome repository imzası manifestte kayıtlı" "$chrome_repo_status" "true"
widevine_digest_status=$(jq -r '.build_inputs.widevine.sha256_verified' "$manifest_root/versions.json")
_assert "Widevine upstream checksum doğrulaması olmadığı belirtildi" "$widevine_digest_status" "false"
ffmpeg_digest_status=$(jq -r '.build_inputs.ffmpeg.sha256_verified' "$manifest_root/versions.json")
_assert "FFmpeg digest doğrulama durumu kaydedildi" "$ffmpeg_digest_status" "true"
ffmpeg_source_digest=$(jq -r '.build_inputs.ffmpeg.source_sha256' "$manifest_root/versions.json")
_assert "FFmpeg kaynak arşivi digest'i manifestte saklandı" "$ffmpeg_source_digest" "$policy_digest"
manifest_partial_root=$(mktemp -d)
manifest_partial_work=$(mktemp -d)
for channel in stable developer; do
    cp "$manifest_root/Opera-Web-Browser-${channel}-9.8.7.6-${APPIMAGE_ARCH}.AppImage" "$manifest_partial_root/"
    cp "$manifest_work/result-${channel}.txt" "$manifest_partial_work/"
done
cp "$manifest_work/appimagetool" "$manifest_partial_work/appimagetool"
_write_build_manifests "$manifest_partial_root" "$manifest_partial_work" "$APPIMAGE_ARCH" "$manifest_cache" \
    appimagetool-x86_64-linux https://example.invalid/appimagetool "$policy_digest" \
    https://example.invalid/libffmpeg.so "$policy_digest" "$policy_digest" \
    https://example.invalid/chrome.deb 125.0.0.0 "$policy_digest" \
    4.5.6.7 "$policy_digest" \
    https://example.invalid/google-chrome/InRelease EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796 true \
    "$policy_digest"
partial_channels=$(jq -r '.channels | keys | join(",")' "$manifest_partial_root/versions.json")
_assert "kısmi manifest yalnızca mevcut kanalları içeriyor" "$partial_channels" "developer,stable"
partial_sums_count=$(wc -l < "$manifest_partial_root/SHA256SUMS" | tr -d ' ')
_assert "kısmi SHA256SUMS yalnızca iki AppImage içeriyor" "$partial_sums_count" "2"
rm -rf "$manifest_partial_root" "$manifest_partial_work"
manifest_bad_root=$(mktemp -d)
manifest_bad_work=$(mktemp -d)
for channel in stable beta developer; do
    cp "$manifest_root/Opera-Web-Browser-${channel}-9.8.7.6-${APPIMAGE_ARCH}.AppImage" "$manifest_bad_root/"
    cp "$manifest_work/result-${channel}.txt" "$manifest_bad_work/"
done
printf 'tampered appimagetool\n' > "$manifest_bad_work/appimagetool"
if (
    _die() { printf '[EXPECTED FAILURE] %s\n' "$*" >&2; exit 1; }
    _write_build_manifests "$manifest_bad_root" "$manifest_bad_work" "$APPIMAGE_ARCH" "$manifest_cache" \
        appimagetool-x86_64-linux https://example.invalid/appimagetool "$policy_digest" \
        https://example.invalid/libffmpeg.so "$policy_digest" "$policy_digest" \
        https://example.invalid/chrome.deb 125.0.0.0 "$policy_digest" \
        4.5.6.7 "$policy_digest" \
        https://example.invalid/google-chrome/InRelease EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796 true
); then
    _assert "appimagetool hash uyuşmazlığı reddedildi" "accepted" "rejected"
else
    _assert "appimagetool hash uyuşmazlığı reddedildi" "rejected" "rejected"
fi
_assert "girdi doğrulaması başarısızken SHA256SUMS üretilmedi" \
    "$([ -e "$manifest_bad_root/SHA256SUMS" ] && echo exists || echo absent)" "absent"
rm -rf "$manifest_bad_root" "$manifest_bad_work"
rm -rf "$manifest_root" "$manifest_work" "$manifest_cache"

# ---- SONUÇ ----
printf '\n%d geçti, %d başarısız\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
