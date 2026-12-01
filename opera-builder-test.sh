#!/usr/bin/env bash
# opera-builder-test.sh — opera-builder.sh yardımcı fonksiyonlarını test eder.
# İndirme yapmaz, appimagetool gerektirmez.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)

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

# --- _ver_sort (kaynak koddan kopyalandı) ---
_ver_sort() {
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

# --- _safe_move (kaynak koddan kopyalandı) ---
_safe_move() {
    local src="$1" dst_dir="$2"
    local dst="${dst_dir}/$(basename "$src")"
    local tmp="${dst}.part"
    cp -a "$src" "$tmp" || _die "Could not copy $(basename "$src")"
    [ -s "$tmp" ] || _die "Copied file is empty"
    mv "$tmp" "$dst"    || _die "Could not finalize move"
    rm -f "$src"
}

# --- _verify_elf (kaynak koddan kopyalandı) ---
_verify_elf() {
    local file="$1"
    local magic
    magic=$(dd if="$file" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n') || true
    [ "$magic" = "7f454c46" ] || _die "Not a valid ELF binary: $file"
}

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
rm -rf "$t_dst"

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
rm -f "$bad_tmp"

# ---- SONUÇ ----
printf '\n%d geçti, %d başarısız\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
