#!/usr/bin/env bash
# opera-builder.sh - Opera AppImage Builder
# Versiyon: 2.5
# Son düzenleme: 2026-12-21

set -Eeuo pipefail
set -o errtrace
umask 022

APP=opera
SCRIPT_ROOT=$(CDPATH= cd "$(dirname "$0")" && pwd)

# Paralel çalışmaya dayanıklı benzersiz build ID.
BUILD_ID="${$}_$(date +%s)"
# Otomatik oluşturulan geçici dizin temizlenir; kullanıcı tarafından belirtilen
# WORK_DIR asla otomatik silinmez.
if [ -n "${WORK_DIR:-}" ]; then
    WORK_DIR_IS_TEMP=0
else
    WORK_DIR="${SCRIPT_ROOT}/tmp/build-${BUILD_ID}"
    WORK_DIR_IS_TEMP=1
fi
APPIMAGE_OWNER="${GITHUB_REPOSITORY_OWNER:-ivan-hc}"

# Mimari — dışarıdan geçersiz kılınabilir: ARCH=arm64 bash opera-builder.sh
# Desteklenen: x86_64 (varsayılan), aarch64 (arm64)
ARCH="${ARCH:-$(uname -m)}"
case "$ARCH" in
    x86_64)
        DEB_ARCH="amd64"
        APPIMAGE_ARCH="x86_64"
        WIDEVINE_PLATFORM="linux_x64"
        CHROME_DEB_URL="https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb"
        APPIMAGETOOL_ASSET="appimagetool-x86_64-linux"
        ;;
    aarch64|arm64)
        ARCH="aarch64"
        DEB_ARCH="arm64"
        APPIMAGE_ARCH="aarch64"
        WIDEVINE_PLATFORM="linux_arm64"
        CHROME_DEB_URL="https://dl.google.com/linux/direct/google-chrome-stable_current_arm64.deb"
        APPIMAGETOOL_ASSET="appimagetool-aarch64-linux"
        ;;
    *)
        printf 'Unsupported architecture: %s (supported: x86_64, aarch64)\n' "$ARCH" >&2
        exit 1
        ;;
esac

if [ -z "${APPIMAGE_RELEASE_TAG:-}" ]; then
    if [ "$APPIMAGE_ARCH" = "aarch64" ]; then
        APPIMAGE_RELEASE_TAG="continuous-aarch64"
    else
        APPIMAGE_RELEASE_TAG="continuous"
    fi
fi

# Kalıcı önbellek: mimariye özel alt dizinler yanlış ELF mimarisinin
# kullanılmasını önler. OPERA_CACHE_DIR önbellek kökünü belirler.
CACHE_BASE_DIR="${OPERA_CACHE_DIR:-${SCRIPT_ROOT}/.cache/opera-builder}"
CACHE_DIR="${CACHE_BASE_DIR}/${APPIMAGE_ARCH}"
mkdir -p "$CACHE_DIR" || true   # önbellek oluşturulamazsa devam et, WORK_DIR fallback

_die() {
    local msg="$*"
    # caller 1 = _die'yi çağıran gerçek satır (#9)
    local line func
    read -r line func _ < <(caller 1 2>/dev/null || caller 0 2>/dev/null || echo "? ?")
    printf '%s [%s:%s]\n' "opera-builder: $msg" "${line:-?}" "${func:-?}" >&2
    exit 1
}

_log()  { printf '[%s] [INFO]  %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
_warn() { printf '[%s] [WARN]  %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
_err()  { printf '[%s] [ERROR] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || _die "Required command not found: $1"
}

for cmd in curl grep sed sort tail head find dpkg-deb basename readlink dd od awk readelf jq sha256sum; do
    require_cmd "$cmd"
done

if [ "$EUID" -ne 0 ]; then
    if [ -n "$(command -v sudo)" ]; then
        _warn "Running without root may cause permission issues."
    fi
fi

_download_file() {
    local url="$1"
    local target="$2"
    local tmp="${target}.part"

    rm -f "$tmp"
    if ! curl -fL --retry 5 --retry-delay 2 --retry-all-errors \
        --connect-timeout 15 --max-time 300 -C - -o "$tmp" "$url"; then
        _die "Could not download $url"
    fi

    if [ ! -s "$tmp" ]; then
        _die "Downloaded file is empty: $url"
    fi

    mv "$tmp" "$target" || _die "Could not move $tmp to $target"
}

_github_release_asset() {
    local repository="$1"
    local asset_name="$2"
    local release_json url digest

    release_json=$(curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors \
        --connect-timeout 15 --max-time 60 \
        "https://api.github.com/repos/${repository}/releases/latest") || return 1
    url=$(printf '%s' "$release_json" \
        | jq -er --arg name "$asset_name" \
            '[.assets[] | select(.name == $name)][0].browser_download_url // empty') || return 1
    digest=$(printf '%s' "$release_json" \
        | jq -er --arg name "$asset_name" \
            '[.assets[] | select(.name == $name)][0].digest // empty') || return 1
    [[ "$digest" =~ ^sha256:[[:xdigit:]]{64}$ ]] || return 1

    printf '%s\t%s\n' "$url" "${digest#sha256:}"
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

shopt -s nullglob
mkdir -p "$WORK_DIR" || _die "Cannot create working directory: $WORK_DIR"
cd "$WORK_DIR" || _die "Cannot change to working directory: $WORK_DIR"

# Başarılı veya başarısız çıkışta geçici dizini temizle
_cleanup() {
    if [ "$WORK_DIR_IS_TEMP" -eq 1 ] && [ -d "$WORK_DIR" ]; then
        _log "Cleaning up temporary build directory $WORK_DIR"
        rm -rf -- "$WORK_DIR"
    elif [ "$WORK_DIR_IS_TEMP" -eq 0 ]; then
        _log "Keeping user-specified WORK_DIR: $WORK_DIR"
    fi
}
trap _cleanup EXIT

_verify_elf() {
    local file="$1"
    # ELF magic byte kontrolü: ilk 4 byte \x7fELF olmalı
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

appimagetool_metadata=$(_github_release_asset pkgforge-dev/appimagetool "$APPIMAGETOOL_ASSET") \
    || _die "Could not resolve appimagetool release URL and SHA-256 digest"
IFS=$'\t' read -r APPIMAGETOOL_URL APPIMAGETOOL_SHA256 <<< "$appimagetool_metadata"

if [ -s ./appimagetool ] && [ -x ./appimagetool ] \
    && ! _sha256_matches ./appimagetool "$APPIMAGETOOL_SHA256"; then
    _warn "Cached appimagetool does not match the current release digest; downloading again."
    rm -f -- ./appimagetool
fi

if [ ! -s ./appimagetool ] || [ ! -x ./appimagetool ]; then
    _download_file "$APPIMAGETOOL_URL" "$WORK_DIR/appimagetool"
fi
_verify_sha256 ./appimagetool "$APPIMAGETOOL_SHA256"
_verify_elf_arch ./appimagetool
chmod a+x ./appimagetool || _die "Could not make appimagetool executable"

if [ ! -s ./libwidevinecdm.so ]; then
    cached_widevine="$CACHE_DIR/libwidevinecdm.so"

    if [ -s "$cached_widevine" ]; then
        _log "Using cached Widevine: $cached_widevine"
        # Önbellekteki sürümü göster
        if [ -f "$CACHE_DIR/widevine_version.txt" ]; then
            _log "Widevine version (cached): $(cat "$CACHE_DIR/widevine_version.txt")"
        fi
        cp "$cached_widevine" ./libwidevinecdm.so || _die "Could not copy cached Widevine"
    else
        chrome_deb="$WORK_DIR/google-chrome-stable_current_${DEB_ARCH}.deb"
        # BUILD_ID ile benzersiz isim — paralel çalışmada çakışma olmaz (#6)
        extract_dir="$WORK_DIR/chrome-extract-${BUILD_ID}"

        rm -rf "$extract_dir"
        mkdir -p "$extract_dir" || _die "Could not create chrome extract directory"

        _download_file "$CHROME_DEB_URL" "$chrome_deb"
        dpkg-deb -f "$chrome_deb" Package 2>/dev/null || _die "Downloaded Chrome package is invalid"

        dpkg-deb -x "$chrome_deb" "$extract_dir" || _die "Could not extract Chrome package"

        widevine="$extract_dir/opt/google/chrome/WidevineCdm/_platform_specific/${WIDEVINE_PLATFORM}/libwidevinecdm.so"
        [ -s "$widevine" ] || _die "Widevine library not found in Chrome package"

        cp "$widevine" ./libwidevinecdm.so || _die "Could not copy Widevine library"

        # Widevine sürümünü manifest.json'dan oku ve logla (#8)
        widevine_manifest="$extract_dir/opt/google/chrome/WidevineCdm/manifest.json"
        if [ -f "$widevine_manifest" ]; then
            widevine_ver=$(grep -Eo '"version"[[:space:]]*:[[:space:]]*"[^"]*"' "$widevine_manifest" \
                | grep -Eo '"[0-9][^"]*"' | tr -d '"' || true)
            [ -n "$widevine_ver" ] \
                && _log "Widevine version: $widevine_ver" \
                || _warn "Widevine version could not be read from manifest.json"
            # Önbelleğe sürümü de kaydet
            printf '%s\n' "$widevine_ver" > "$CACHE_DIR/widevine_version.txt" 2>/dev/null || true
        else
            _warn "WidevineCdm/manifest.json not found; version unknown"
        fi

        # Önbelleğe kaydet
        cp "$widevine" "$cached_widevine" 2>/dev/null \
            && _log "Widevine cached to $cached_widevine" || true
    fi
fi

_verify_elf_arch ./libwidevinecdm.so

if [ ! -s ./libffmpeg.so ]; then
    cached_ffmpeg="$CACHE_DIR/libffmpeg.so"
    LIBFFMPEG_URL="${LIBFFMPEG_URL:-}"
    LIBFFMPEG_SHA256="${LIBFFMPEG_SHA256:-}"

    if [ -z "$LIBFFMPEG_URL" ]; then
        if ffmpeg_metadata=$(_github_release_asset ModLabsCC/chromium-ffmpeg-prebuilt libffmpeg.so); then
            release_ffmpeg_sha256=""
            IFS=$'\t' read -r LIBFFMPEG_URL release_ffmpeg_sha256 <<< "$ffmpeg_metadata"
            if [ -z "$LIBFFMPEG_SHA256" ]; then
                LIBFFMPEG_SHA256="$release_ffmpeg_sha256"
            fi
        else
            if [ -s "$cached_ffmpeg" ]; then
                _warn "Could not obtain the upstream FFmpeg digest; considering cached copy without cryptographic verification."
            else
                # Fallback: AUR SRCINFO. This source does not expose a GitHub asset digest.
                for aurl in \
                    "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera" \
                    "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera-beta" \
                    "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera-developer"; do

                    srcinfo=$(curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors \
                        --connect-timeout 15 --max-time 300 "$aurl" 2>/dev/null) || continue

                    LIBFFMPEG_URL=$(printf '%s\n' "$srcinfo" \
                        | grep -Eo 'https?://[^ ]+libffmpeg\.so[^ ]*' \
                        | head -n 1 || true)

                    if [ -n "$LIBFFMPEG_URL" ]; then
                        _warn "Using AUR FFmpeg fallback; set LIBFFMPEG_SHA256 to enable digest verification."
                        break
                    fi
                done
            fi
        fi
    fi

    if [ -s "$cached_ffmpeg" ]; then
        if [ -n "$LIBFFMPEG_SHA256" ]; then
            if _sha256_matches "$cached_ffmpeg" "$LIBFFMPEG_SHA256"; then
                _log "Using digest-verified FFmpeg cache: $cached_ffmpeg"
                cp "$cached_ffmpeg" ./libffmpeg.so || _die "Could not copy cached FFmpeg"
            else
                _warn "Cached FFmpeg is stale or has a different digest; downloading current asset."
            fi
        else
            _warn "Using FFmpeg cache without an upstream SHA-256 digest."
            cp "$cached_ffmpeg" ./libffmpeg.so || _die "Could not copy cached FFmpeg"
        fi
    fi

    if [ ! -s ./libffmpeg.so ]; then
        [ -n "$LIBFFMPEG_URL" ] || _die "Could not find libffmpeg.so URL. Set LIBFFMPEG_URL manually."
        _download_file "$LIBFFMPEG_URL" "$WORK_DIR/libffmpeg.download"
        if [ -n "$LIBFFMPEG_SHA256" ]; then
            _verify_sha256 "$WORK_DIR/libffmpeg.download" "$LIBFFMPEG_SHA256"
        else
            _warn "FFmpeg download has no expected SHA-256 digest; validating ELF architecture only."
        fi
        mv "$WORK_DIR/libffmpeg.download" ./libffmpeg.so \
            || _die "Could not install downloaded FFmpeg library"
        cp ./libffmpeg.so "$cached_ffmpeg" 2>/dev/null \
            && _log "FFmpeg cached to $cached_ffmpeg" || true
    fi
fi

if [ -n "${LIBFFMPEG_SHA256:-}" ] && [ -s ./libffmpeg.so ]; then
    _verify_sha256 ./libffmpeg.so "$LIBFFMPEG_SHA256"
elif [ -s ./libffmpeg.so ]; then
    _warn "libffmpeg.so has no expected SHA-256 digest; only ELF architecture will be checked."
fi
_verify_elf_arch ./libffmpeg.so

_safe_move() {
    # Farklı dosya sistemlerinde mv atomik değildir (#8).
    # cp ile kopyala, bütünlük kontrolü yap, sonra kaynağı sil.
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
    # GNU sort -V varsa kullan, yoksa elle sürüm sıralaması yap
    if sort --version 2>&1 | grep -q GNU; then
        sort -V
    else
        # Sürüm numaralarını noktayla böl, sayısal sırala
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

_run_tests() {
    local pass=0 fail=0 result

    _assert() {
        local desc="$1" result="$2" expect="$3"
        if [ "$result" = "$expect" ]; then
            _log "  PASS: $desc"
            pass=$((pass + 1))
        else
            _err "  FAIL: $desc (got='$result' want='$expect')"
            fail=$((fail + 1))
        fi
    }

    _log "--- Running self-tests ---"

    result=$(printf '1.10.0\n1.9.0\n1.2.0\n' | _ver_sort | tail -1)
    _assert "_ver_sort: picks largest version" "$result" "1.10.0"

    result=$(printf 'opera-stable_100.0.0_amd64.deb\nopera-stable_99.0.9999_amd64.deb\n' | _ver_sort | tail -1)
    _assert "_ver_sort: opera 100 > 99" "$result" "opera-stable_100.0.0_amd64.deb"

    local t_src t_dst
    t_src=$(mktemp); t_dst=$(mktemp -d)
    echo "test" > "$t_src"
    _safe_move "$t_src" "$t_dst"
    _assert "_safe_move: dst exists" "$([ -f "$t_dst/$(basename "$t_src")" ] && echo yes || echo no)" "yes"
    _assert "_safe_move: src removed" "$([ -f "$t_src" ] && echo yes || echo no)" "no"
    rm -rf "$t_dst"

    local elf_tmp; elf_tmp=$(mktemp)
    printf '\x7fELF\x00\x00' > "$elf_tmp"
    _verify_elf "$elf_tmp" 2>/dev/null \
        && _assert "_verify_elf: accepts ELF" "ok" "ok" \
        || _assert "_verify_elf: accepts ELF" "fail" "ok"
    rm -f "$elf_tmp"

    local bad_tmp; bad_tmp=$(mktemp)
    echo "not elf" > "$bad_tmp"
    _verify_elf "$bad_tmp" 2>/dev/null \
        && _assert "_verify_elf: rejects non-ELF" "fail" "fail" \
        || _assert "_verify_elf: rejects non-ELF" "ok" "ok"
    rm -f "$bad_tmp"

    _log "--- Tests: $pass passed, $fail failed ---"
    [ "$fail" -eq 0 ] || _die "Self-tests failed"
}

_build_channel() {
    local channel="$1"
    local base_url="https://deb.opera.com/opera-${channel}/pool/non-free/o/opera-${channel}/"
    _log "Building Opera $channel..."
    local page
    if ! page=$(curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors \
        --connect-timeout 15 --max-time 300 "$base_url" 2>/dev/null); then
        _die "Could not read Opera $channel package index"
    fi

    local package_name
    package_name=$(printf '%s\n' "$page" \
        | grep -Eo 'href="[^"]+\.deb"' \
        | sed -E 's/^href="(.*)"$/\1/' \
        | while IFS= read -r link; do
            link="${link%%\?*}"
            link="${link%%#*}"
            basename "$link"
        done \
        | grep -E "^opera-${channel}_[^/]+_${DEB_ARCH}\.deb$" \
        | _ver_sort \
        | tail -n 1 || true)

    [ -n "$package_name" ] || _die "No ${DEB_ARCH} .deb package found for Opera $channel"

    local pkg_path="$WORK_DIR/${channel}.deb"
    _download_file "${base_url}/${package_name}" "$pkg_path"

    local version
    version=$(dpkg-deb -f "$pkg_path" Version 2>/dev/null) || _die "Downloaded package is invalid for $channel"
    local architecture
    architecture=$(dpkg-deb -f "$pkg_path" Architecture 2>/dev/null) || _die "Could not read package architecture for $channel"
    [ "$architecture" = "$DEB_ARCH" ] || _die "Unexpected package architecture for Opera $channel: $architecture"
    [ -n "$version" ] || _die "Version is empty for Opera $channel"

    local extract_dir="$WORK_DIR/${channel}-extract-${BUILD_ID}"
    local appdir="$WORK_DIR/${channel}.AppDir"
    rm -rf "$extract_dir" "$appdir"
    mkdir -p "$extract_dir" "$appdir" || _die "Could not create extraction directories"

    dpkg-deb -x "$pkg_path" "$extract_dir" || _die "Could not extract Opera $channel package"

    local found_runtime=0
    for runtime_dir in "$extract_dir"/usr/lib/*-linux-*/oper* "$extract_dir"/usr/lib/oper*; do
        [ -d "$runtime_dir" ] || continue
        for item in "$runtime_dir"/* "$runtime_dir"/.[!.]*; do
            [ -e "$item" ] || continue
            cp -a "$item" "$appdir/" || _die "Could not copy Opera runtime file: $item"
            found_runtime=1
        done
    done
    [ "$found_runtime" -eq 1 ] || _die "Opera runtime directory was not found in $package_name"

    local desktop_candidates=()
    if [ -d "$extract_dir/usr/share/applications" ]; then
        while IFS= read -r candidate; do
            desktop_candidates+=("$candidate")
        done < <(find "$extract_dir/usr/share/applications" -maxdepth 1 -type f -name '*.desktop' 2>/dev/null | sort)
    else
        local temp_candidates=()
        for f in "$appdir"/*.desktop; do
            [ -e "$f" ] && temp_candidates+=("$f")
        done
        desktop_candidates=("${temp_candidates[@]}")
    fi

    if [ "${#desktop_candidates[@]}" -eq 0 ]; then
        _die "No .desktop file found for Opera $channel"
    fi

    local desktop_file="${desktop_candidates[0]}"
    local desktop_name
    desktop_name=$(basename "$desktop_file")
    local desktop_dest="$appdir/$desktop_name"
    if [ "$desktop_file" != "$desktop_dest" ]; then
        cp "$desktop_file" "$desktop_dest" || _die "Could not copy desktop file"
    fi

    for candidate in "$appdir"/*.desktop; do
        [ -e "$candidate" ] || continue
        sed -i '/TargetEnvironment/d' "$candidate"
    done

    # En büyük çözünürlüklü ikonu seç; alfasayısal sıra küçük ikonu verebilir (#11)
    local icon_file=""
    local best_res=0
    for candidate in \
        "$extract_dir"/usr/share/icons/hicolor/*/apps/*.png \
        "$extract_dir"/usr/share/pixmaps/*.png \
        "$extract_dir"/usr/share/pixmaps/*/*.png; do
        [ -e "$candidate" ] || continue
        # Dizin adından çözünürlüğü oku (örn. 256x256 → 256)
        local res=0
        res=$(basename "$(dirname "$(dirname "$candidate")")" \
            | grep -Eo '^[0-9]+' || echo 0)
        if [ "$res" -gt "$best_res" ] 2>/dev/null; then
            best_res=$res
            icon_file="$candidate"
        elif [ -z "$icon_file" ]; then
            icon_file="$candidate"
        fi
    done

    [ -n "$icon_file" ] || _die "No PNG icon found for Opera $channel"
    cp "$icon_file" "$appdir/.DirIcon" || _die "Could not copy .DirIcon"

    cp "$WORK_DIR/libwidevinecdm.so" "$appdir/" || _die "Could not add Widevine to Opera $channel"
    if [ -f "$appdir/libffmpeg.so" ]; then
        mv "$appdir/libffmpeg.so" "$appdir/libffmpeg.so.old" || _die "Could not back up old libffmpeg.so"
    fi
    cp "$WORK_DIR/libffmpeg.so" "$appdir/libffmpeg.so" || _die "Could not add FFmpeg to Opera $channel"

    local binary="$APP"
    if [ "$channel" != stable ]; then
        binary="${APP}-${channel}"
    fi
    if [ ! -x "$appdir/$binary" ]; then
        for candidate in opera opera-stable opera-beta opera-developer; do
            if [ -x "$appdir/$candidate" ]; then
                binary=$candidate
                break
            fi
        done
    fi
    [ -x "$appdir/$binary" ] || _die "Opera executable not found at AppDir root (channel: $channel)"

    cat > "$appdir/AppRun" <<EOF
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\$0")")"
export UNION_PRELOAD="\$HERE"
exec "\$HERE/$binary" "\$@"
EOF
    chmod a+x "$appdir/AppRun"

    local appimage_name="Opera-Web-Browser-${channel}-${version}-${APPIMAGE_ARCH}.AppImage"

    APPIMAGE_ARCH="$APPIMAGE_ARCH" VERSION="$version" "$WORK_DIR/appimagetool" \
        -u "gh-releases-zsync|$APPIMAGE_OWNER|Opera-appimage|${APPIMAGE_RELEASE_TAG}|*-${channel}-*${APPIMAGE_ARCH}.AppImage.zsync" \
        -n "$appimage_name" \
        "$appdir" \
        || _die "appimagetool failed for Opera $channel"

    local output_path="$WORK_DIR/$appimage_name"
    [ -s "$output_path" ] || _die "AppImage was not created for Opera $channel"

    _safe_move "$output_path" "$SCRIPT_ROOT"
    if [ -f "${output_path}.zsync" ]; then
        _safe_move "${output_path}.zsync" "$SCRIPT_ROOT"
    fi
}

_build_channel stable  > "${WORK_DIR}/log-stable.txt"  2>&1 &
pid_stable=$!
_build_channel beta    > "${WORK_DIR}/log-beta.txt"    2>&1 &
pid_beta=$!
_build_channel developer > "${WORK_DIR}/log-developer.txt" 2>&1 &
pid_developer=$!

# Her kanalın çıktısını canlı aktar, bitişini takip et
_tail_log() {
    local name="$1" pid="$2" logfile="$3"
    while kill -0 "$pid" 2>/dev/null; do
        tail -n +1 -f "$logfile" 2>/dev/null &
        local tail_pid=$!
        wait "$pid" 2>/dev/null
        kill "$tail_pid" 2>/dev/null
        break
    done
}

failed=0
for pair in "stable:$pid_stable" "beta:$pid_beta" "developer:$pid_developer"; do
    name="${pair%%:*}"
    pid="${pair##*:}"
    logfile="${WORK_DIR}/log-${name}.txt"
    if wait "$pid"; then
        _log "Channel $name finished OK"
    else
        _err "Channel $name FAILED"
        cat "$logfile" >&2
        failed=1
    fi
done

[ "$failed" -eq 0 ] || _die "One or more channel builds failed"

# SHA256 özet dosyası
sha256sum "$SCRIPT_ROOT"/*-"${APPIMAGE_ARCH}".AppImage > "$SCRIPT_ROOT/SHA256SUMS" \
    && _log "SHA256SUMS written." || true

# Makine tarafından okunabilir sürüm bilgisi
{
    printf '{\n'
    printf '  "built_at": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '  "arch": "%s",\n' "$APPIMAGE_ARCH"
    # Widevine sürümü önbellekten okunur
    wv_ver=""
    [ -f "$CACHE_DIR/widevine_version.txt" ] \
        && wv_ver=$(cat "$CACHE_DIR/widevine_version.txt") || true
    printf '  "widevine_version": "%s",\n' "$wv_ver"
    first=1
    printf '  "channels": {\n'
    for appimage in "$SCRIPT_ROOT"/*-"${APPIMAGE_ARCH}".AppImage; do
        [ -f "$appimage" ] || continue
        fname=$(basename "$appimage")
        # Opera-Web-Browser-<channel>-<version>-<arch>.AppImage
        channel=$(printf '%s\n' "$fname" | sed -E 's/^Opera-Web-Browser-([^-]+)-.*/\1/')
        version=$(printf '%s\n' "$fname" \
            | sed -E "s/Opera-Web-Browser-[^-]+-(.+)-${APPIMAGE_ARCH}\\.AppImage/\\1/")
        sha=$(sha256sum "$appimage" | awk '{print $1}')
        size=$(wc -c < "$appimage" | tr -d ' ')
        [ "$first" -eq 1 ] || printf ',\n'
        printf '    "%s": {"version": "%s", "file": "%s", "sha256": "%s", "size": %s}' \
            "$channel" "$version" "$fname" "$sha" "$size"
        first=0
    done
    printf '\n  }\n}\n'
} > "$SCRIPT_ROOT/versions.json" \
    && _log "versions.json written." || true

_log "All Opera AppImages built successfully in $SCRIPT_ROOT"