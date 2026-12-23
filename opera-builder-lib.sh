#!/usr/bin/env bash
# Shared helper functions for the Opera AppImage builder and its tests.
# Caller supplies _die, _log, and APPIMAGE_ARCH before sourcing this file.

_verify_elf() {
    local file="$1"
    local magic
    magic=$(dd if="$file" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n') || true
    [ "$magic" = "7f454c46" ] || _die "File does not look like a valid ELF binary: $file"
}

_elf_arch_matches() {
    local file="$1"
    local expected_arch="${2:-$APPIMAGE_ARCH}"
    local machine

    [ -s "$file" ] || return 1
    local magic
    magic=$(dd if="$file" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n') || return 1
    [ "$magic" = "7f454c46" ] || return 1
    machine=$(LC_ALL=C readelf -h "$file" 2>/dev/null \
        | sed -n 's/^[[:space:]]*Machine:[[:space:]]*//p' | head -n 1) || return 1
    case "$expected_arch:$machine" in
        x86_64:*X86-64*|aarch64:*AArch64*) return 0 ;;
        *) return 1 ;;
    esac
}

_extract_zip_member() {
    local archive="$1"
    local member="$2"
    local destination="$3"
    python3 - "$archive" "$member" "$destination" <<'PY'
import shutil
import stat
import sys
import zipfile

archive, member, destination = sys.argv[1:]
try:
    with zipfile.ZipFile(archive) as zf:
        matches = [entry for entry in zf.infolist() if entry.filename == member]
        if len(matches) != 1:
            raise ValueError(f"expected exactly one {member!r} entry")
        entry = matches[0]
        mode = entry.external_attr >> 16
        if stat.S_ISLNK(mode) or entry.is_dir() or entry.file_size <= 0 or entry.file_size > 64 * 1024 * 1024:
            raise ValueError("archive member is not a plausible regular file")
        with zf.open(entry) as source, open(destination, "wb") as target:
            shutil.copyfileobj(source, target)
except (OSError, ValueError, zipfile.BadZipFile, RuntimeError) as exc:
    print(f"Could not safely extract {member}: {exc}", file=sys.stderr)
    sys.exit(1)
PY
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

_apt_primary_fingerprints() {
    local armored_key="$1"
    local gpg_home key_data

    # `gpg --show-keys` still initializes its default homedir on some runner
    # images; use a fresh existing directory so verification works on minimal CI.
    gpg_home=$(mktemp -d) || return 1
    chmod 0700 "$gpg_home" || { rm -rf -- "$gpg_home"; return 1; }
    if ! key_data=$(GNUPGHOME="$gpg_home" gpg --batch --no-options --show-keys \
        --with-colons --fingerprint "$armored_key"); then
        rm -rf -- "$gpg_home"
        return 1
    fi
    rm -rf -- "$gpg_home"
    printf '%s\n' "$key_data" \
        | awk -F: '$1 == "pub" { primary = 1; next } $1 == "sub" { primary = 0; next } $1 == "fpr" && primary { print toupper($10) }'
}

_apt_key_fingerprint_matches() {
    local armored_key="$1"
    local expected_fingerprint="${2^^}"
    local fingerprints

    fingerprints=$(_apt_primary_fingerprints "$armored_key") || return 1
    grep -Fxq "$expected_fingerprint" <<< "$fingerprints"
}

_verify_apt_inrelease_signature() {
    local keyring="$1"
    local inrelease="$2"
    local expected_fingerprint="${3^^}"
    local status

    if ! status=$(gpgv --status-fd 1 --keyring "$keyring" "$inrelease" 2>&1); then
        _err "$status"
        _die "APT repository signature verification failed: $inrelease"
        return 1
    fi
    if ! awk -v expected="$expected_fingerprint" '
        $1 == "[GNUPG:]" && $2 == "VALIDSIG" && (toupper($3) == expected || toupper($NF) == expected) { valid = 1 }
        END { exit !valid }
    ' <<< "$status"; then
        _err "$status"
        _die "APT repository was not signed by the pinned key $expected_fingerprint: $inrelease"
        return 1
    fi
    return 0
}

_release_index_entry() {
    local inrelease_file="$1"
    local index_path="$2"
    local entry

    entry=$(awk -v target="$index_path" '
        /^SHA256:/ { in_sha256 = 1; next }
        in_sha256 && /^[[:alnum:]][[:alnum:]-]*:/ { exit }
        in_sha256 && $3 == target { print $1 "\t" $2; exit }
    ' "$inrelease_file") || return 1
    [ -n "$entry" ] || return 1
    local digest="${entry%%$'\t'*}"
    local size="${entry#*$'\t'}"
    [[ "$digest" =~ ^[[:xdigit:]]{64}$ && "$size" =~ ^[0-9]+$ ]] || return 1
    printf '%s\t%s\n' "${digest,,}" "$size"
}

_apt_package_records() {
    local packages_file="$1"
    local expected_package="$2"
    local expected_arch="$3"

    awk -v package="$expected_package" -v arch="$expected_arch" '
        BEGIN { RS = ""; FS = "\n" }
        {
            p = a = v = f = h = ""
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^Package: /) { p = substr($i, 10) }
                else if ($i ~ /^Architecture: /) { a = substr($i, 15) }
                else if ($i ~ /^Version: /) { v = substr($i, 10) }
                else if ($i ~ /^Filename: /) { f = substr($i, 11) }
                else if ($i ~ /^SHA256: /) { h = substr($i, 9) }
            }
            if (p == package && a == arch && v != "" && f != "" && length(h) == 64 && h ~ /^[[:xdigit:]]+$/) {
                printf "%s\t%s\t%s\n", v, f, tolower(h)
            }
        }
    ' "$packages_file"
}

_apt_latest_package() {
    local packages_file="$1"
    local expected_package="$2"
    local expected_arch="$3"
    local records version filename digest best_version="" best_filename="" best_digest=""

    records=$(_apt_package_records "$packages_file" "$expected_package" "$expected_arch") || return 1
    while IFS=$'\t' read -r version filename digest; do
        [ -n "$version" ] || continue
        if [ -z "$best_version" ] || dpkg --compare-versions "$version" gt "$best_version"; then
            best_version="$version"
            best_filename="$filename"
            best_digest="$digest"
        fi
    done <<< "$records"
    [ -n "$best_version" ] || return 1
    printf '%s\t%s\t%s\n' "$best_version" "$best_filename" "$best_digest"
}

_download_file() {
    local url="$1"
    local target="$2"
    local tmp="${target}.part"

    rm -f "$tmp"
    if ! curl -fL --proto '=https' --proto-redir '=https' \
        --retry 5 --retry-delay 2 --retry-all-errors \
        --connect-timeout 15 --max-time 300 -C - -o "$tmp" "$url"; then
        _die "Could not download $url"
    fi

    if [ ! -s "$tmp" ]; then
        _die "Downloaded file is empty: $url"
    fi

    mv "$tmp" "$target" || _die "Could not move $tmp to $target"
}

_prepare_apt_key() {
    local key_url="$1"
    local expected_fingerprint="$2"
    local key_dir="$3"
    local armored_key="$key_dir/signing-key.asc"
    local keyring="$key_dir/signing-key.gpg"
    local actual_fingerprint

    mkdir -p "$key_dir" || _die "Could not create APT key directory: $key_dir"
    _download_file "$key_url" "$armored_key"
    actual_fingerprint=$(_apt_primary_fingerprints "$armored_key") \
        || _die "Could not inspect APT signing key from $key_url"
    _apt_key_fingerprint_matches "$armored_key" "$expected_fingerprint" \
        || _die "Expected APT signing-key fingerprint $expected_fingerprint was not present in $key_url (found: ${actual_fingerprint//$'\n'/, })"
    gpg --batch --no-options --yes --dearmor --output "$keyring" "$armored_key" \
        || _die "Could not prepare APT signing key from $key_url"
    printf '%s\n' "$keyring"
}

_verified_apt_package() {
    local repo_url="$1"
    local suite="$2"
    local component="$3"
    local package="$4"
    local arch="$5"
    local work_dir="$6"
    local keyring="$7"
    local fingerprint="$8"
    local release_url="$repo_url/dists/$suite/InRelease"
    local inrelease="$work_dir/InRelease"
    local index_path="$component/binary-$arch/Packages.gz"
    local index_url="$repo_url/dists/$suite/$index_path"
    local packages_gz="$work_dir/Packages.gz"
    local packages_file="$work_dir/Packages"
    local index_metadata index_sha index_size actual_size record version filename package_sha

    mkdir -p "$work_dir" || _die "Could not create APT metadata directory: $work_dir"
    _download_file "$release_url" "$inrelease"
    _verify_apt_inrelease_signature "$keyring" "$inrelease" "$fingerprint"
    _verify_inrelease_freshness "$inrelease" \
        || _die "APT repository metadata is expired, stale, or has an invalid Date: $release_url"

    index_metadata=$(_release_index_entry "$inrelease" "$index_path") \
        || _die "Signed APT metadata does not list $index_path"
    IFS=$'\t' read -r index_sha index_size <<< "$index_metadata"
    _download_file "$index_url" "$packages_gz"
    actual_size=$(wc -c < "$packages_gz" | tr -d ' ')
    [ "$actual_size" = "$index_size" ] \
        || _die "APT package index size does not match signed metadata: $index_url"
    _verify_sha256 "$packages_gz" "$index_sha"
    gzip -dc -- "$packages_gz" > "$packages_file" \
        || _die "Could not decompress verified APT package index: $index_url"

    if ! record=$(_apt_latest_package "$packages_file" "$package" "$arch"); then
        # Distinct status lets the caller skip a channel only after the Release
        # signature and Packages index have both been fully authenticated.
        return 4
    fi
    IFS=$'\t' read -r version filename package_sha <<< "$record"
    printf '%s\t%s\t%s\t%s\t%s\n' \
        "$version" "$filename" "$package_sha" "$release_url" "$fingerprint"
}


_verify_inrelease_freshness() {
    local inrelease_file="$1"
    local now="${2:-$(date +%s)}"
    local date_text valid_until_text date_epoch valid_until_epoch

    date_text=$(awk -F': ' '$1 == "Date" { print substr($0, 7); exit }' "$inrelease_file")
    valid_until_text=$(awk -F': ' '$1 == "Valid-Until" { print substr($0, 13); exit }' "$inrelease_file")
    [ -n "$date_text" ] || return 1
    date_epoch=$(date -u -d "$date_text" +%s 2>/dev/null) || return 1
    [[ "$now" =~ ^[0-9]+$ ]] || return 1
    (( date_epoch <= now + 900 && date_epoch >= now - 604800 )) || return 1
    if [ -n "$valid_until_text" ]; then
        valid_until_epoch=$(date -u -d "$valid_until_text" +%s 2>/dev/null) || return 1
        (( now <= valid_until_epoch )) || return 1
    fi
    return 0
}

_widevine_cache_provenance() {
    local metadata_file="$1"
    local expected_widevine_sha="$2"
    jq -er --arg sha256 "$expected_widevine_sha" '
        select(.widevine_sha256 == $sha256
            and .chrome_deb.repository_signature_verified == true
            and .chrome_deb.sha256_verified == true
            and (.chrome_deb.url | type == "string" and length > 0)
            and (.chrome_deb.release_url | type == "string" and length > 0)
            and (.chrome_deb.key_fingerprint | type == "string" and test("^[A-Fa-f0-9]{40}$"))
            and (.chrome_deb.version | type == "string" and length > 0)
            and (.chrome_deb.sha256 | type == "string" and test("^[A-Fa-f0-9]{64}$")))
        | [(.widevine_version // "unknown"), .chrome_deb.url, .chrome_deb.release_url, .chrome_deb.key_fingerprint, .chrome_deb.version, .chrome_deb.sha256, (.chrome_deb.repository_signature_verified | tostring)]
        | @tsv
    ' "$metadata_file"
}

_widevine_cache_matches_chrome_package() {
    local metadata_file="$1"
    local chrome_version="$2"
    local chrome_sha256="$3"
    local chrome_key_fingerprint="${4^^}"

    [[ "$chrome_key_fingerprint" =~ ^[[:xdigit:]]{40}$ ]] || return 1
    jq -e --arg version "$chrome_version" --arg sha256 "$chrome_sha256" \
        --arg key_fingerprint "$chrome_key_fingerprint" '
        .chrome_deb.repository_signature_verified == true
        and .chrome_deb.sha256_verified == true
        and .chrome_deb.version == $version
        and .chrome_deb.sha256 == $sha256
        and (.chrome_deb.key_fingerprint | tostring | ascii_upcase) == $key_fingerprint
    ' "$metadata_file" >/dev/null
}

_widevine_cache_validate_candidate() {
    local binary_file="$1"
    local metadata_file="$2"
    local chrome_version="$3"
    local chrome_sha256="$4"
    local chrome_key_fingerprint="$5"
    local binary_sha256 provenance

    [ -s "$binary_file" ] || return 1
    binary_sha256=$(sha256sum -- "$binary_file" | awk '{print $1}') || return 1
    provenance=$(_widevine_cache_provenance "$metadata_file" "$binary_sha256") || return 1
    _widevine_cache_matches_chrome_package "$metadata_file" "$chrome_version" \
        "$chrome_sha256" "$chrome_key_fingerprint" || return 1
    printf '%s\n' "$provenance"
}

_widevine_cache_is_reusable() {
    local binary_file="$1"
    local metadata_file="$2"
    local max_age_seconds="$3"
    local chrome_version="$4"
    local chrome_sha256="$5"
    local chrome_key_fingerprint="$6"

    [ "$max_age_seconds" -gt 0 ] \
        && _cache_is_fresh "$binary_file" "$max_age_seconds" \
        || return 1
    _widevine_cache_validate_candidate "$binary_file" "$metadata_file" \
        "$chrome_version" "$chrome_sha256" "$chrome_key_fingerprint" >/dev/null
}

_widevine_cache_restore() {
    local cache_file="$1"
    local destination="$2"
    local metadata_file="$3"
    local max_age_seconds="$4"
    local chrome_version="$5"
    local chrome_sha256="$6"
    local chrome_key_fingerprint="$7"
    local provenance tmp

    # Keep the build destination clear while the cache candidate is being
    # checked. Publish only by a same-directory rename after every check passes.
    rm -f -- "$destination" || return 1
    [ "$max_age_seconds" -gt 0 ] \
        && _cache_is_fresh "$cache_file" "$max_age_seconds" \
        || return 1
    tmp=$(mktemp "${destination}.tmp.XXXXXX") || return 1
    if ! cp -- "$cache_file" "$tmp" \
        || ! chmod --reference="$cache_file" -- "$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi
    provenance=$(_widevine_cache_validate_candidate "$tmp" "$metadata_file" \
        "$chrome_version" "$chrome_sha256" "$chrome_key_fingerprint") || {
        rm -f -- "$tmp"
        return 1
    }
    if ! mv -f -- "$tmp" "$destination"; then
        rm -f -- "$tmp"
        rm -f -- "$destination"
        return 1
    fi
    printf '%s\n' "$provenance"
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
    local chrome_release_url="${16:-}"
    local chrome_key_fingerprint="${17:-}"
    local chrome_repo_verified="${18:-false}"
    local ffmpeg_source_sha="${19:-}"
    local channel result_file fname appimage version appimage_sha size
    local deb_version deb_sha deb_url deb_release_url deb_key_fingerprint sum_tmp versions_tmp first channel_json channels_json
    local ffmpeg_verified
    local -a appimage_names=()

    for channel in stable beta developer; do
        result_file="$work_dir/result-${channel}.txt"
        [ -s "$result_file" ] || continue
        IFS=$'\t' read -r fname deb_version deb_sha deb_url deb_release_url deb_key_fingerprint < "$result_file" \
            || _die "Could not read build result for Opera $channel"
        [ -n "$fname" ] && [ -n "$deb_version" ] && [ -n "$deb_sha" ] && [ -n "$deb_url" ] \
            && [ -n "$deb_release_url" ] && [ -n "$deb_key_fingerprint" ] \
            || _die "Incomplete package provenance for Opera $channel"
        [[ "$deb_key_fingerprint" =~ ^[[:xdigit:]]{40}$ ]] \
            || _die "Invalid Opera repository signing-key fingerprint for $channel"
        [[ "$deb_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid Opera package SHA-256 for $channel"
        appimage="$script_root/$fname"
        [ -s "$appimage" ] || _die "AppImage output is missing: $fname"
        appimage_names+=("$fname")
    done
    [ "${#appimage_names[@]}" -gt 0 ] || _die "No Opera channel was available for $arch; refusing to create an empty release artifact."

    if [ -n "$ffmpeg_expected_sha" ]; then
        [[ "$ffmpeg_expected_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid expected FFmpeg SHA-256"
        [ "${ffmpeg_actual_sha,,}" = "${ffmpeg_expected_sha,,}" ] \
            || _die "FFmpeg SHA-256 does not match the expected digest"
        ffmpeg_verified=true
    else
        ffmpeg_verified=false
    fi
    if [ -n "$ffmpeg_source_sha" ]; then
        [[ "$ffmpeg_source_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid FFmpeg source archive SHA-256"
    fi
    [[ "$appimagetool_sha" =~ ^[[:xdigit:]]{64}$ ]] \
        || _die "Missing or invalid appimagetool SHA-256"
    [ -s "$work_dir/appimagetool" ] \
        || _die "Verified appimagetool file is missing from the work directory"
    _sha256_matches "$work_dir/appimagetool" "$appimagetool_sha" \
        || _die "appimagetool SHA-256 does not match the expected release digest"
    if [ -n "$widevine_sha" ]; then
        [[ "$widevine_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid Widevine SHA-256"
    fi
    if [ -n "$chrome_sha" ]; then
        [[ "$chrome_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Invalid Chrome package SHA-256"
    fi
    case "$chrome_repo_verified" in
        true|false) ;;
        *) _die "Invalid Chrome repository verification state" ;;
    esac
    if [ "$chrome_repo_verified" = true ]; then
        [ -n "$chrome_release_url" ] && [[ "$chrome_key_fingerprint" =~ ^[[:xdigit:]]{40}$ ]] \
            && [[ "$chrome_sha" =~ ^[[:xdigit:]]{64}$ ]] \
            || _die "Incomplete verified Chrome repository provenance"
    fi

    sum_tmp="$script_root/SHA256SUMS.tmp.$$"
    (
        cd "$script_root" || exit 1
        sha256sum -- "${appimage_names[@]}"
    ) > "$sum_tmp" || {
        rm -f -- "$sum_tmp"
        _die "Could not write SHA256SUMS"
    }
    mv "$sum_tmp" "$script_root/SHA256SUMS" || _die "Could not finalize SHA256SUMS"

    channels_json='{}'
    for channel in stable beta developer; do
        result_file="$work_dir/result-${channel}.txt"
        [ -s "$result_file" ] || continue
        IFS=$'\t' read -r fname deb_version deb_sha deb_url deb_release_url deb_key_fingerprint < "$result_file" \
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
            --arg deb_release_url "$deb_release_url" \
            --arg deb_key_fingerprint "$deb_key_fingerprint" \
            --arg deb_sha256 "$deb_sha" \
            --argjson size "$size" \
            '{version:$version,file:$file,sha256:$sha256,size:$size,deb:{package:$deb_package,architecture:$deb_arch,version:$deb_version,url:$deb_url,sha256:$deb_sha256,sha256_verified:true,signature_verified:false,repository_signature_verified:true,repository_release_url:$deb_release_url,repository_key_fingerprint:$deb_key_fingerprint}}') \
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
        --arg ffmpeg_source_sha256 "$ffmpeg_source_sha" \
        --argjson ffmpeg_verified "$ffmpeg_verified" \
        --arg chrome_url "$chrome_url" \
        --arg chrome_release_url "$chrome_release_url" \
        --arg chrome_key_fingerprint "$chrome_key_fingerprint" \
        --arg chrome_version "$chrome_version" \
        --arg chrome_sha256 "$chrome_sha" \
        --argjson chrome_repo_verified "$chrome_repo_verified" \
        --argjson channels "$channels_json" \
        '{built_at:$built_at,arch:$arch,widevine_version:$widevine_version,channels:$channels,build_inputs:{appimagetool:{asset:$appimagetool_asset,url:$appimagetool_url,sha256:$appimagetool_sha256,sha256_verified:true},ffmpeg:{url:$ffmpeg_url,sha256:$ffmpeg_actual_sha256,expected_sha256:$ffmpeg_expected_sha256,source_sha256:$ffmpeg_source_sha256,sha256_verified:$ffmpeg_verified},chrome_deb:{package:"google-chrome-stable",architecture:(if $arch == "x86_64" then "amd64" else "arm64" end),version:$chrome_version,url:$chrome_url,release_url:$chrome_release_url,key_fingerprint:$chrome_key_fingerprint,sha256:$chrome_sha256,sha256_verified:$chrome_repo_verified,signature_verified:false,repository_signature_verified:$chrome_repo_verified},widevine:{version:$widevine_version,sha256:$widevine_sha256,sha256_verified:false,source_package:"google-chrome-stable",source_package_sha256:$chrome_sha256,source_repository_signature_verified:$chrome_repo_verified}}}' \
        > "$versions_tmp" || {
            rm -f -- "$versions_tmp"
            _die "Could not write versions.json"
        }
    mv "$versions_tmp" "$script_root/versions.json" || _die "Could not finalize versions.json"
}
