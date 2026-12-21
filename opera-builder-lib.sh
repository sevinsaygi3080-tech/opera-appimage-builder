#!/usr/bin/env bash
# Shared helper functions for the Opera AppImage builder and its tests.
# Caller supplies _die, _log, and APPIMAGE_ARCH before sourcing this file.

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

_cache_is_fresh() {
    local file="$1"
    local max_age_seconds="$2"
    local now="${3:-$(date +%s)}"
    local mtime

    [[ "$max_age_seconds" =~ ^[0-9]+$ && "$now" =~ ^[0-9]+$ ]] || return 2
    [ -s "$file" ] || return 1
    mtime=$(stat -c '%Y' -- "$file") || return 2
    [[ "$mtime" =~ ^[0-9]+$ ]] || return 2
    (( now >= mtime && now - mtime <= max_age_seconds ))
}

_require_sha256_or_opt_in() {
    local expected="${1:-}"
    local allow_unverified="${2:-0}"
    local subject="${3:-artifact}"

    if [ -n "$expected" ]; then
        local normalized="${expected#sha256:}"
        normalized="${normalized,,}"
        [[ "$normalized" =~ ^[[:xdigit:]]{64}$ ]] \
            || { _die "Invalid expected SHA-256 digest for $subject"; return 1; }
        return 0
    fi

    case "${allow_unverified,,}" in
        1|true|yes) return 0 ;;
        *)
            _die "$subject has no trusted SHA-256 digest; provide LIBFFMPEG_SHA256 or explicitly set ALLOW_UNVERIFIED_LIBFFMPEG=1"
            return 1
            ;;
    esac
}

_widevine_cache_provenance() {
    local metadata_file="$1"
    local expected_widevine_sha="$2"
    jq -er --arg sha256 "$expected_widevine_sha" '
        select(.widevine_sha256 == $sha256)
        | [(.widevine_version // ""), (.chrome_deb.url // ""), (.chrome_deb.version // ""), (.chrome_deb.sha256 // "")]
        | @tsv
    ' "$metadata_file"
}

_atomic_cache_copy() {
    # Publish a complete cache entry with same-filesystem rename so readers never
    # observe a partially copied shared cache file.
    local src="$1"
    local dst="$2"
    local tmp

    mkdir -p "$(dirname "$dst")" || return 1
    tmp=$(mktemp "${dst}.tmp.XXXXXX") || return 1
    if ! cp -- "$src" "$tmp" || [ ! -s "$tmp" ] \
        || ! chmod --reference="$src" -- "$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi
    if ! mv -f -- "$tmp" "$dst"; then
        rm -f -- "$tmp"
        return 1
    fi
}

_safe_move() {
    # Cross-filesystem mv is not guaranteed to be atomic: copy, finalize, then remove.
    local src="$1"
    local dst_dir="$2"
    local dst="${dst_dir}/$(basename "$src")"
    local tmp

    tmp=$(mktemp "${dst}.part.XXXXXX") \
        || { _die "Could not create a temporary destination for $dst"; return 1; }
    if ! cp -a "$src" "$tmp"; then
        rm -f -- "$tmp"
        _die "Could not copy $(basename "$src") to $dst_dir"
        return 1
    fi
    if [ ! -s "$tmp" ]; then
        rm -f -- "$tmp"
        _die "Copied file is empty: $tmp"
        return 1
    fi
    if ! mv -f -- "$tmp" "$dst"; then
        rm -f -- "$tmp"
        _die "Could not finalize move to $dst"
        return 1
    fi
    rm -f -- "$src"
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

_validate_deb_package() {
    local file="$1"
    local expected_package="$2"
    local expected_arch="$3"
    local expected_version="${4:-}"
    local package architecture version

    [ -s "$file" ] || { _die "Debian package is missing or empty: $file"; return 1; }
    package=$(dpkg-deb -f "$file" Package 2>/dev/null) \
        || { _die "Could not read package name from $file"; return 1; }
    architecture=$(dpkg-deb -f "$file" Architecture 2>/dev/null) \
        || { _die "Could not read package architecture from $file"; return 1; }
    version=$(dpkg-deb -f "$file" Version 2>/dev/null) \
        || { _die "Could not read package version from $file"; return 1; }

    [ "$package" = "$expected_package" ] \
        || { _die "Unexpected package name '$package' in $file (expected $expected_package)"; return 1; }
    [ "$architecture" = "$expected_arch" ] \
        || { _die "Unexpected package architecture '$architecture' in $file (expected $expected_arch)"; return 1; }
    [ -n "$version" ] \
        || { _die "Package version is empty in $file"; return 1; }
    if [ -n "$expected_version" ] && [ "$version" != "$expected_version" ]; then
        _die "Package version '$version' does not match filename version '$expected_version'"
        return 1
    fi

    printf '%s\n' "$version"
}

_write_build_manifests() {
    local script_root="$1"
    local work_dir="$2"
    local arch="$3"
    local cache_dir="$4"
    local appimagetool_asset="${5:-}"
    local appimagetool_url="${6:-}"
    local appimagetool_sha="${7:-}"
    local ffmpeg_url="${8:-}"
    local ffmpeg_actual_sha="${9:-}"
    local ffmpeg_expected_sha="${10:-}"
    local chrome_url="${11:-}"
    local chrome_version="${12:-}"
    local chrome_sha="${13:-}"
    local widevine_version="${14:-}"
    local widevine_sha="${15:-}"
    local channel result_file fname appimage version appimage_sha size
    local deb_version deb_sha deb_url sum_tmp versions_tmp first channel_json channels_json
    local ffmpeg_verified
    local -a appimage_names=()

    for channel in stable beta developer; do
        result_file="$work_dir/result-${channel}.txt"
        [ -s "$result_file" ] || _die "Build result is missing for Opera $channel"
        IFS=$'\t' read -r fname deb_version deb_sha deb_url < "$result_file" \
            || _die "Could not read build result for Opera $channel"
        [ -n "$fname" ] && [ -n "$deb_version" ] && [ -n "$deb_sha" ] && [ -n "$deb_url" ] \
            || _die "Incomplete package provenance for Opera $channel"
        [[ "$deb_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid Opera package SHA-256 for $channel"
        appimage="$script_root/$fname"
        [ -s "$appimage" ] || _die "AppImage output is missing: $fname"
        appimage_names+=("$fname")
    done

    sum_tmp="$script_root/SHA256SUMS.tmp.$$"
    (
        cd "$script_root" || exit 1
        sha256sum -- "${appimage_names[@]}"
    ) > "$sum_tmp" || {
        rm -f -- "$sum_tmp"
        _die "Could not write SHA256SUMS"
    }
    mv "$sum_tmp" "$script_root/SHA256SUMS" || _die "Could not finalize SHA256SUMS"

    if [ -n "$ffmpeg_expected_sha" ]; then
        [[ "$ffmpeg_expected_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid expected FFmpeg SHA-256"
        [ "${ffmpeg_actual_sha,,}" = "${ffmpeg_expected_sha,,}" ] \
            || _die "FFmpeg SHA-256 does not match the expected digest"
        ffmpeg_verified=true
    else
        ffmpeg_verified=false
    fi
    if [ -n "$appimagetool_sha" ]; then
        [[ "$appimagetool_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid appimagetool SHA-256"
    fi
    if [ -n "$widevine_sha" ]; then
        [[ "$widevine_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid Widevine SHA-256"
    fi
    if [ -n "$chrome_sha" ]; then
        [[ "$chrome_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid Chrome package SHA-256"
    fi

    channels_json='{}'
    for channel in stable beta developer; do
        result_file="$work_dir/result-${channel}.txt"
        IFS=$'\t' read -r fname deb_version deb_sha deb_url < "$result_file" \
            || _die "Could not read build result for Opera $channel"
        appimage="$script_root/$fname"
        case "$fname" in
            "Opera-Web-Browser-${channel}-"*"-${arch}.AppImage") ;;
            *) _die "Unexpected AppImage filename for $channel: $fname" ;;
        esac
        version="${fname#"Opera-Web-Browser-${channel}-"}"
        version="${version%"-${arch}.AppImage"}"
        [ -n "$version" ] || _die "Could not parse version from $fname"
        appimage_sha=$(sha256sum -- "$appimage" | awk '{print $1}')
        size=$(wc -c < "$appimage" | tr -d ' ')
        channel_json=$(jq -n \
            --arg version "$version" \
            --arg file "$fname" \
            --arg sha256 "$appimage_sha" \
            --arg deb_package "opera-${channel}" \
            --arg deb_arch "$([ "$arch" = x86_64 ] && echo amd64 || echo arm64)" \
            --arg deb_version "$deb_version" \
            --arg deb_url "$deb_url" \
            --arg deb_sha256 "$deb_sha" \
            --argjson size "$size" \
            '{version:$version,file:$file,sha256:$sha256,size:$size,deb:{package:$deb_package,architecture:$deb_arch,version:$deb_version,url:$deb_url,sha256:$deb_sha256,sha256_verified:false,signature_verified:false}}') \
            || _die "Could not encode Opera $channel metadata"
        channels_json=$(jq -n \
            --arg channel "$channel" \
            --argjson item "$channel_json" \
            --argjson channels "$channels_json" \
            '$channels + {($channel):$item}') || _die "Could not combine channel metadata"
    done

    versions_tmp="$script_root/versions.json.tmp.$$"
    jq -n \
        --arg built_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg arch "$arch" \
        --arg widevine_version "$widevine_version" \
        --arg widevine_sha256 "$widevine_sha" \
        --arg appimagetool_asset "$appimagetool_asset" \
        --arg appimagetool_url "$appimagetool_url" \
        --arg appimagetool_sha256 "$appimagetool_sha" \
        --arg ffmpeg_url "$ffmpeg_url" \
        --arg ffmpeg_actual_sha256 "$ffmpeg_actual_sha" \
        --arg ffmpeg_expected_sha256 "$ffmpeg_expected_sha" \
        --argjson ffmpeg_verified "$ffmpeg_verified" \
        --arg chrome_url "$chrome_url" \
        --arg chrome_version "$chrome_version" \
        --arg chrome_sha256 "$chrome_sha" \
        --argjson channels "$channels_json" \
        '{built_at:$built_at,arch:$arch,widevine_version:$widevine_version,channels:$channels,build_inputs:{appimagetool:{asset:$appimagetool_asset,url:$appimagetool_url,sha256:$appimagetool_sha256,sha256_verified:true},ffmpeg:{url:$ffmpeg_url,sha256:$ffmpeg_actual_sha256,expected_sha256:$ffmpeg_expected_sha256,sha256_verified:$ffmpeg_verified},chrome_deb:{package:"google-chrome-stable",architecture:(if $arch == "x86_64" then "amd64" else "arm64" end),version:$chrome_version,url:$chrome_url,sha256:$chrome_sha256,sha256_verified:false,signature_verified:false},widevine:{version:$widevine_version,sha256:$widevine_sha256,sha256_verified:false}}}' \
        > "$versions_tmp" || {
            rm -f -- "$versions_tmp"
            _die "Could not write versions.json"
        }
    mv "$versions_tmp" "$script_root/versions.json" || _die "Could not finalize versions.json"
}
