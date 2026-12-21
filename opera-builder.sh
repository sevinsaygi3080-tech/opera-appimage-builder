#!/usr/bin/env bash
# opera-builder.sh - Opera AppImage Builder
# Versiyon: 2.7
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
        CHROME_DEB_REPO_URL="https://dl.google.com/linux/chrome/deb"
        APPIMAGETOOL_ASSET="appimagetool-x86_64-linux"
        ;;
    aarch64|arm64)
        ARCH="aarch64"
        DEB_ARCH="arm64"
        APPIMAGE_ARCH="aarch64"
        WIDEVINE_PLATFORM="linux_arm64"
        CHROME_DEB_REPO_URL="https://dl.google.com/linux/chrome/deb"
        APPIMAGETOOL_ASSET="appimagetool-aarch64-linux"
        ;;
    *)
        printf 'Unsupported architecture: %s (supported: x86_64, aarch64)\n' "$ARCH" >&2
        exit 1
        ;;
esac

OPERA_KEY_URL="https://deb.opera.com/archive.key"
OPERA_KEY_FINGERPRINT="6C86BE214648376680CA957B11EE8C00B693A745"
GOOGLE_KEY_URL="https://dl.google.com/linux/linux_signing_key.pub"
GOOGLE_KEY_FINGERPRINT="EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796"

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

source "${SCRIPT_ROOT}/opera-builder-lib.sh"

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || _die "Required command not found: $1"
}

for cmd in curl grep sed sort tail head find dpkg dpkg-deb basename readlink dd od awk readelf jq sha256sum stat mktemp gpg gpgv gzip; do
    require_cmd "$cmd"
done

WIDEVINE_CACHE_MAX_AGE_DAYS="${WIDEVINE_CACHE_MAX_AGE_DAYS:-30}"
[[ "$WIDEVINE_CACHE_MAX_AGE_DAYS" =~ ^(0|[1-9][0-9]{0,3})$ ]] \
    && [ "$WIDEVINE_CACHE_MAX_AGE_DAYS" -le 3650 ] \
    || _die "WIDEVINE_CACHE_MAX_AGE_DAYS must be an integer between 0 and 3650"
WIDEVINE_CACHE_MAX_AGE_SECONDS=$((WIDEVINE_CACHE_MAX_AGE_DAYS * 86400))
ALLOW_UNVERIFIED_WIDEVINE="${ALLOW_UNVERIFIED_WIDEVINE:-0}"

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

_github_release_asset() {
    local repository="$1"
    local asset_name="$2"
    local release_tag="${3:-}"
    local release_json url digest endpoint

    if [ -n "$release_tag" ]; then
        [[ "$release_tag" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
        endpoint="tags/$release_tag"
    else
        endpoint="latest"
    fi
    release_json=$(curl -fsSL --proto '=https' --proto-redir '=https' \
        --retry 3 --retry-delay 2 --retry-all-errors \
        --connect-timeout 15 --max-time 60 \
        "https://api.github.com/repos/${repository}/releases/${endpoint}") || return 1
    url=$(printf '%s' "$release_json" \
        | jq -er --arg name "$asset_name" \
            '[.assets[] | select(.name == $name)][0].browser_download_url // empty') || return 1
    digest=$(printf '%s' "$release_json" \
        | jq -er --arg name "$asset_name" \
            '[.assets[] | select(.name == $name)][0].digest // empty') || return 1
    [[ "$digest" =~ ^sha256:[[:xdigit:]]{64}$ ]] || return 1

    printf '%s\t%s\n' "$url" "${digest#sha256:}"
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

CHROME_DEB_URL=""
CHROME_DEB_RELEASE_URL=""
CHROME_DEB_KEY_FINGERPRINT=""
CHROME_DEB_REPO_VERIFIED=false
CHROME_DEB_VERSION=""
CHROME_DEB_SHA256=""
WIDEVINE_VERSION=""
cached_widevine="$CACHE_DIR/libwidevinecdm.so"
cache_provenance_file="$CACHE_DIR/widevine-provenance.json"

# Always compare the candidate Widevine binary with the newest Chrome package
# from authenticated Google APT metadata; the cache TTL must not delay security
# fixes delivered in a new signed Chrome package.
google_keyring=$(_prepare_apt_key "$GOOGLE_KEY_URL" "$GOOGLE_KEY_FINGERPRINT" "$WORK_DIR/google-apt-key")
chrome_metadata=$(_verified_apt_package "$CHROME_DEB_REPO_URL" stable main \
    google-chrome-stable "$DEB_ARCH" "$WORK_DIR/google-apt-metadata" \
    "$google_keyring" "$GOOGLE_KEY_FINGERPRINT")
IFS=$'\t' read -r chrome_expected_version chrome_filename chrome_expected_sha \
    CHROME_DEB_RELEASE_URL CHROME_DEB_KEY_FINGERPRINT <<< "$chrome_metadata"
case "$chrome_filename" in
    "pool/main/g/google-chrome-stable/google-chrome-stable_${chrome_expected_version}_${DEB_ARCH}.deb") ;;
    *) _die "Unexpected Chrome package path in signed metadata: $chrome_filename" ;;
esac
CHROME_DEB_URL="$CHROME_DEB_REPO_URL/$chrome_filename"
CHROME_DEB_VERSION="$chrome_expected_version"
CHROME_DEB_SHA256="$chrome_expected_sha"
CHROME_DEB_REPO_VERIFIED=true
_log "Latest signed Chrome package: $CHROME_DEB_VERSION ($CHROME_DEB_SHA256)"

# A previously supplied file is reusable only when its authenticated source
# package still matches the latest signed version and digest.
if [ -s ./libwidevinecdm.so ]; then
    local_widevine_sha=$(sha256sum -- ./libwidevinecdm.so | awk '{print $1}')
    if [ -s "$cache_provenance_file" ] \
        && cache_provenance=$(_widevine_cache_provenance "$cache_provenance_file" "$local_widevine_sha"); then
        IFS=$'\t' read -r WIDEVINE_VERSION cached_chrome_url cached_chrome_release_url \
            cached_chrome_key_fingerprint cached_chrome_version cached_chrome_sha256 \
            cached_chrome_repo_verified <<< "$cache_provenance"
        if [ "$cached_chrome_repo_verified" = true ] \
            && _widevine_cache_matches_chrome_package "$cache_provenance_file" \
                "$CHROME_DEB_VERSION" "$CHROME_DEB_SHA256"; then
            CHROME_DEB_URL="$cached_chrome_url"
            CHROME_DEB_RELEASE_URL="$cached_chrome_release_url"
            CHROME_DEB_KEY_FINGERPRINT="$cached_chrome_key_fingerprint"
            _log "Existing Widevine matches the latest signed Chrome package."
        else
            _warn "Existing Widevine is not from the latest signed Chrome package; replacing it."
            rm -f -- ./libwidevinecdm.so
        fi
    else
        case "${ALLOW_UNVERIFIED_WIDEVINE,,}" in
            1|true|yes)
                _warn "Using pre-existing Widevine without verified Chrome repository provenance by explicit opt-in."
                CHROME_DEB_REPO_VERIFIED=false
                CHROME_DEB_VERSION=""
                CHROME_DEB_SHA256=""
                CHROME_DEB_URL=""
                CHROME_DEB_RELEASE_URL=""
                CHROME_DEB_KEY_FINGERPRINT=""
                ;;
            *)
                _die "Pre-existing libwidevinecdm.so lacks verified or current Chrome provenance; remove it or explicitly set ALLOW_UNVERIFIED_WIDEVINE=1"
                ;;
        esac
    fi
elif [ -s "$cached_widevine" ] \
    && [ "$WIDEVINE_CACHE_MAX_AGE_DAYS" -gt 0 ] \
    && _cache_is_fresh "$cached_widevine" "$WIDEVINE_CACHE_MAX_AGE_SECONDS"; then
    cp "$cached_widevine" ./libwidevinecdm.so || _die "Could not copy cached Widevine"
    if _widevine_cache_is_reusable ./libwidevinecdm.so "$cache_provenance_file" \
        "$WIDEVINE_CACHE_MAX_AGE_SECONDS" "$CHROME_DEB_VERSION" "$CHROME_DEB_SHA256"; then
        cached_widevine_sha=$(sha256sum -- ./libwidevinecdm.so | awk '{print $1}')
        cache_provenance=$(_widevine_cache_provenance "$cache_provenance_file" "$cached_widevine_sha") || true
        if [ -n "$cache_provenance" ]; then
            IFS=$'\t' read -r WIDEVINE_VERSION cached_chrome_url cached_chrome_release_url \
                cached_chrome_key_fingerprint cached_chrome_version cached_chrome_sha256 \
                cached_chrome_repo_verified <<< "$cache_provenance"
            if [ "$cached_chrome_repo_verified" = true ] \
                && [ "$cached_chrome_version" = "$CHROME_DEB_VERSION" ] \
                && [ "$cached_chrome_sha256" = "$CHROME_DEB_SHA256" ]; then
                CHROME_DEB_URL="$cached_chrome_url"
                CHROME_DEB_RELEASE_URL="$cached_chrome_release_url"
                CHROME_DEB_KEY_FINGERPRINT="$cached_chrome_key_fingerprint"
                _log "Using fresh Widevine cache matching the latest signed Chrome package: $cached_widevine"
                _log "Widevine version (cached): ${WIDEVINE_VERSION:-unknown}"
            else
                _warn "Widevine cache provenance changed during validation; refreshing it."
                rm -f -- ./libwidevinecdm.so
            fi
        else
            _warn "Widevine cache provenance changed during validation; refreshing it."
            rm -f -- ./libwidevinecdm.so
        fi
    else
        _warn "Widevine cache does not match the latest signed Chrome package; refreshing it."
        rm -f -- ./libwidevinecdm.so
    fi
fi

if [ ! -s ./libwidevinecdm.so ]; then
    if [ -s "$cached_widevine" ]; then
        _warn "Cached Widevine is stale or lacks matching verified provenance; refreshing it."
    fi
    chrome_deb="$WORK_DIR/google-chrome-stable_current_${DEB_ARCH}.deb"
    # BUILD_ID ile benzersiz isim — paralel çalışmada çakışma olmaz (#6)
    extract_dir="$WORK_DIR/chrome-extract-${BUILD_ID}"
    rm -rf "$extract_dir"
    mkdir -p "$extract_dir" || _die "Could not create chrome extract directory"

    _download_file "$CHROME_DEB_URL" "$chrome_deb"
    _verify_sha256 "$chrome_deb" "$chrome_expected_sha"
    chrome_version=$(_validate_deb_package "$chrome_deb" google-chrome-stable "$DEB_ARCH" \
        "$chrome_expected_version") || _die "Chrome package metadata validation failed"
    chrome_deb_sha256=$(sha256sum -- "$chrome_deb" | awk '{print $1}')
    CHROME_DEB_VERSION="$chrome_version"
    CHROME_DEB_SHA256="$chrome_deb_sha256"
    CHROME_DEB_REPO_VERIFIED=true
    _log "Verified Chrome $chrome_version package against signed repository metadata (SHA-256: $chrome_deb_sha256)"

    dpkg-deb -x "$chrome_deb" "$extract_dir" || _die "Could not extract Chrome package"
    widevine="$extract_dir/opt/google/chrome/WidevineCdm/_platform_specific/${WIDEVINE_PLATFORM}/libwidevinecdm.so"
    [ -s "$widevine" ] || _die "Widevine library not found in Chrome package"
    cp "$widevine" ./libwidevinecdm.so || _die "Could not copy Widevine library"

    widevine_manifest="$extract_dir/opt/google/chrome/WidevineCdm/manifest.json"
    if [ -f "$widevine_manifest" ]; then
        widevine_ver=$(grep -Eo '"version"[[:space:]]*:[[:space:]]*"[^"]*"' "$widevine_manifest" \
            | grep -Eo '"[0-9][^"]*"' | tr -d '"' || true)
        WIDEVINE_VERSION="$widevine_ver"
        [ -n "$widevine_ver" ] \
            && _log "Widevine version: $widevine_ver" \
            || _warn "Widevine version could not be read from manifest.json"
    else
        _warn "WidevineCdm/manifest.json not found; version unknown"
    fi

    source_widevine_sha=$(sha256sum -- "$widevine" | awk '{print $1}')
    if _atomic_cache_copy "$widevine" "$cached_widevine"; then
        cached_widevine_sha="$source_widevine_sha"
        cache_provenance_tmp=$(mktemp "$CACHE_DIR/widevine-provenance.json.tmp.XXXXXX") || true
        if [ -n "${cache_provenance_tmp:-}" ] \
            && jq -n \
                --arg widevine_sha256 "$cached_widevine_sha" \
                --arg widevine_version "${WIDEVINE_VERSION:-unknown}" \
                --arg chrome_url "$CHROME_DEB_URL" \
                --arg chrome_release_url "$CHROME_DEB_RELEASE_URL" \
                --arg chrome_key_fingerprint "$CHROME_DEB_KEY_FINGERPRINT" \
                --arg chrome_version "$CHROME_DEB_VERSION" \
                --arg chrome_sha256 "$CHROME_DEB_SHA256" \
                --argjson chrome_repo_verified "$CHROME_DEB_REPO_VERIFIED" \
                '{widevine_sha256:$widevine_sha256,widevine_version:$widevine_version,chrome_deb:{url:$chrome_url,release_url:$chrome_release_url,key_fingerprint:$chrome_key_fingerprint,version:$chrome_version,sha256:$chrome_sha256,sha256_verified:$chrome_repo_verified,repository_signature_verified:$chrome_repo_verified}}' \
                > "$cache_provenance_tmp" \
            && mv -f -- "$cache_provenance_tmp" "$CACHE_DIR/widevine-provenance.json"; then
            _log "Widevine cached with matching provenance at $cached_widevine"
        else
            [ -z "${cache_provenance_tmp:-}" ] || rm -f -- "$cache_provenance_tmp"
            _warn "Widevine cached, but its provenance record could not be updated."
        fi
    else
        _warn "Could not update Widevine cache at $cached_widevine"
    fi
fi

_verify_elf_arch ./libwidevinecdm.so
WIDEVINE_SHA256=$(sha256sum -- ./libwidevinecdm.so | awk '{print $1}')

LIBFFMPEG_URL="${LIBFFMPEG_URL:-}"
LIBFFMPEG_SHA256="${LIBFFMPEG_SHA256#sha256:}"
LIBFFMPEG_SHA256="${LIBFFMPEG_SHA256,,}"
FFMPEG_SOURCE_SHA256="$LIBFFMPEG_SHA256"
FFMPEG_DOWNLOAD_FORMAT=raw
ALLOW_UNVERIFIED_LIBFFMPEG="${ALLOW_UNVERIFIED_LIBFFMPEG:-0}"

if [ ! -s ./libffmpeg.so ]; then
    cached_ffmpeg="$CACHE_DIR/libffmpeg.so"
    if [ -z "$LIBFFMPEG_URL" ]; then
        if [ "$APPIMAGE_ARCH" = aarch64 ]; then
            nwjs_release_json=$(curl -fsSL --proto '=https' --proto-redir '=https' \
                --retry 3 --retry-delay 2 --retry-all-errors \
                --connect-timeout 15 --max-time 60 \
                https://api.github.com/repos/nwjs-ffmpeg-prebuilt/nwjs-ffmpeg-prebuilt/releases/latest) \
                || _die "Could not fetch the latest ARM64 FFmpeg metadata from the NW.js prebuilt releases."
            nwjs_release_tag=$(printf '%s' "$nwjs_release_json" | jq -er '.tag_name') \
                || _die "NW.js FFmpeg release is missing its tag."
            [[ "$nwjs_release_tag" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
                || _die "Unexpected NW.js FFmpeg release tag: $nwjs_release_tag"
            nwjs_chromium_version=$(printf '%s' "$nwjs_release_json" | jq -er '.body // ""' \
                | sed -n 's/^Chromium \([0-9][0-9.]*\)$/\1/p' | head -n 1) \
                || _die "NW.js FFmpeg release does not declare its Chromium version."
            chrome_engine_version="${CHROME_DEB_VERSION%%-*}"
            [[ "$chrome_engine_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ \
                && "$nwjs_chromium_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] \
                || _die "Could not compare Chrome and NW.js Chromium versions."
            if [ "${chrome_engine_version%.*}" != "${nwjs_chromium_version%.*}" ]; then
                _die "NW.js FFmpeg Chromium branch $nwjs_chromium_version does not match Google Chrome $chrome_engine_version."
            fi
            ffmpeg_asset="${nwjs_release_tag}-linux-arm64.zip"
            ffmpeg_metadata=$(_github_release_asset nwjs-ffmpeg-prebuilt/nwjs-ffmpeg-prebuilt \
                "$ffmpeg_asset" "$nwjs_release_tag") \
                || _die "NW.js FFmpeg release has no verified ARM64 asset: $ffmpeg_asset"
            IFS=$'\t' read -r LIBFFMPEG_URL FFMPEG_SOURCE_SHA256 <<< "$ffmpeg_metadata"
            LIBFFMPEG_SHA256=""
            FFMPEG_DOWNLOAD_FORMAT=zip
            _log "Using NW.js FFmpeg $nwjs_release_tag (Chromium $nwjs_chromium_version) with release digest verification."
        else
            if ffmpeg_metadata=$(_github_release_asset ModLabsCC/chromium-ffmpeg-prebuilt libffmpeg.so); then
                release_ffmpeg_sha256=""
                IFS=$'\t' read -r LIBFFMPEG_URL release_ffmpeg_sha256 <<< "$ffmpeg_metadata"
                if [ -z "$LIBFFMPEG_SHA256" ]; then
                    LIBFFMPEG_SHA256="$release_ffmpeg_sha256"
                fi
                FFMPEG_SOURCE_SHA256="$LIBFFMPEG_SHA256"
            else
                if [ -s "$cached_ffmpeg" ]; then
                    _warn "Could not obtain the upstream FFmpeg digest; considering cached copy without cryptographic verification."
                else
                    # Fallback: AUR SRCINFO. This source does not expose a GitHub asset digest.
                    for aurl in \
                        "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera" \
                        "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera-beta" \
                        "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera-developer"; do

                        srcinfo=$(curl -fsSL --proto '=https' --proto-redir '=https' \
                            --retry 5 --retry-delay 2 --retry-all-errors \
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
    fi

    if [ "$FFMPEG_DOWNLOAD_FORMAT" != zip ]; then
        _require_sha256_or_opt_in "$LIBFFMPEG_SHA256" "$ALLOW_UNVERIFIED_LIBFFMPEG" "libffmpeg.so"
    fi

    if [ -s "$cached_ffmpeg" ] && [ "$FFMPEG_DOWNLOAD_FORMAT" != zip ]; then
        if [ -n "$LIBFFMPEG_SHA256" ]; then
            if _sha256_matches "$cached_ffmpeg" "$LIBFFMPEG_SHA256" \
                && _elf_arch_matches "$cached_ffmpeg" "$APPIMAGE_ARCH"; then
                _log "Using digest- and architecture-verified FFmpeg cache: $cached_ffmpeg"
                cp "$cached_ffmpeg" ./libffmpeg.so || _die "Could not copy cached FFmpeg"
            else
                _warn "Cached FFmpeg digest or architecture is invalid; discarding it and downloading current asset."
                rm -f -- "$cached_ffmpeg"
            fi
        elif _elf_arch_matches "$cached_ffmpeg" "$APPIMAGE_ARCH"; then
            _log "Using explicitly permitted unverified FFmpeg cache with matching architecture."
            cp "$cached_ffmpeg" ./libffmpeg.so || _die "Could not copy cached FFmpeg"
        else
            _warn "Unverified FFmpeg cache has the wrong architecture; discarding it."
            rm -f -- "$cached_ffmpeg"
        fi
    fi

    if [ ! -s ./libffmpeg.so ]; then
        [ -n "$LIBFFMPEG_URL" ] || _die "Could not find libffmpeg.so URL. Set LIBFFMPEG_URL manually."
        if [ "$FFMPEG_DOWNLOAD_FORMAT" = zip ]; then
            _download_file "$LIBFFMPEG_URL" "$WORK_DIR/libffmpeg.archive.zip"
            _verify_sha256 "$WORK_DIR/libffmpeg.archive.zip" "$FFMPEG_SOURCE_SHA256"
            _extract_zip_member "$WORK_DIR/libffmpeg.archive.zip" libffmpeg.so "$WORK_DIR/libffmpeg.download" \
                || _die "NW.js FFmpeg archive did not contain a safe libffmpeg.so"
            _verify_elf_arch "$WORK_DIR/libffmpeg.download"
            LIBFFMPEG_SHA256=$(sha256sum -- "$WORK_DIR/libffmpeg.download" | awk '{print $1}')
        else
            _download_file "$LIBFFMPEG_URL" "$WORK_DIR/libffmpeg.download"
            if [ -n "$LIBFFMPEG_SHA256" ]; then
                _verify_sha256 "$WORK_DIR/libffmpeg.download" "$LIBFFMPEG_SHA256"
            fi
            _verify_elf_arch "$WORK_DIR/libffmpeg.download"
        fi
        mv "$WORK_DIR/libffmpeg.download" ./libffmpeg.so \
            || _die "Could not install downloaded FFmpeg library"
        _atomic_cache_copy ./libffmpeg.so "$cached_ffmpeg" \
            && _log "FFmpeg cached to $cached_ffmpeg" \
            || _warn "Could not update FFmpeg cache at $cached_ffmpeg"
    fi
fi

_require_sha256_or_opt_in "$LIBFFMPEG_SHA256" "$ALLOW_UNVERIFIED_LIBFFMPEG" "libffmpeg.so"
if [ -n "$LIBFFMPEG_SHA256" ] && [ -s ./libffmpeg.so ]; then
    _verify_sha256 ./libffmpeg.so "$LIBFFMPEG_SHA256"
else
    _warn "Proceeding with unverified libffmpeg.so by explicit opt-in; ELF architecture is still checked."
fi
_verify_elf_arch ./libffmpeg.so
FFMPEG_ACTUAL_SHA256=$(sha256sum -- ./libffmpeg.so | awk '{print $1}')

OPERA_KEYRING=$(_prepare_apt_key "$OPERA_KEY_URL" "$OPERA_KEY_FINGERPRINT" "$WORK_DIR/opera-apt-key")

_build_channel() {
    local channel="$1"
    local repo_url="https://deb.opera.com/opera-${channel}"
    _log "Building Opera $channel..."
    local repo_metadata version filename expected_sha release_url key_fingerprint metadata_status
    if repo_metadata=$(_verified_apt_package "$repo_url" stable non-free "opera-${channel}" \
        "$DEB_ARCH" "$WORK_DIR/apt-opera-${channel}" "$OPERA_KEYRING" "$OPERA_KEY_FINGERPRINT"); then
        :
    else
        metadata_status=$?
        if [ "$metadata_status" -eq 4 ]; then
            _warn "Skipping Opera $channel for $DEB_ARCH: no package exists in the authenticated repository index."
            printf '%s\n' "No signed package metadata for opera-${channel} ($DEB_ARCH)" \
                > "$WORK_DIR/skipped-${channel}.txt"
            return 0
        fi
        _die "Could not verify Opera $channel package metadata for $DEB_ARCH"
    fi
    IFS=$'\t' read -r version filename expected_sha release_url key_fingerprint <<< "$repo_metadata"
    case "$filename" in
        "pool/non-free/o/opera-${channel}/opera-${channel}_${version}_${DEB_ARCH}.deb") ;;
        *) _die "Unexpected Opera package path in signed metadata: $filename" ;;
    esac

    local package_url="$repo_url/$filename"
    local pkg_path="$WORK_DIR/${channel}.deb"
    _download_file "$package_url" "$pkg_path"
    _verify_sha256 "$pkg_path" "$expected_sha"
    version=$(_validate_deb_package "$pkg_path" "opera-${channel}" "$DEB_ARCH" "$version") \
        || _die "Opera $channel package metadata validation failed"
    local package_sha256
    package_sha256=$(sha256sum -- "$pkg_path" | awk '{print $1}')
    [ "$package_sha256" = "$expected_sha" ] \
        || _die "Opera $channel package digest differs from signed repository metadata"
    _log "Verified Opera $channel $version package against signed repository metadata (SHA-256: $package_sha256)"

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
    [ "$found_runtime" -eq 1 ] || _die "Opera runtime directory was not found in $filename"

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
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$appimage_name" "$version" "$package_sha256" "$package_url" "$release_url" "$key_fingerprint" \
        > "$WORK_DIR/result-${channel}.txt" \
        || _die "Could not record output for Opera $channel"
}

_build_channel stable  > "${WORK_DIR}/log-stable.txt"  2>&1 &
pid_stable=$!
_build_channel beta    > "${WORK_DIR}/log-beta.txt"    2>&1 &
pid_beta=$!
_build_channel developer > "${WORK_DIR}/log-developer.txt" 2>&1 &
pid_developer=$!

failed=0
for pair in "stable:$pid_stable" "beta:$pid_beta" "developer:$pid_developer"; do
    name="${pair%%:*}"
    pid="${pair##*:}"
    logfile="${WORK_DIR}/log-${name}.txt"
    if wait "$pid"; then
        if [ -s "$WORK_DIR/skipped-${name}.txt" ]; then
            _warn "Channel $name skipped: $(cat "$WORK_DIR/skipped-${name}.txt")"
        else
            _log "Channel $name finished OK"
        fi
    else
        _err "Channel $name FAILED"
        cat "$logfile" >&2
        failed=1
    fi
done

[ "$failed" -eq 0 ] || _die "One or more channel builds failed"

# Generate manifests from this run's exact outputs, excluding stale artifacts.
_write_build_manifests "$SCRIPT_ROOT" "$WORK_DIR" "$APPIMAGE_ARCH" "$CACHE_DIR" \
    "$APPIMAGETOOL_ASSET" "$APPIMAGETOOL_URL" "$APPIMAGETOOL_SHA256" \
        "$LIBFFMPEG_URL" "$FFMPEG_ACTUAL_SHA256" "$LIBFFMPEG_SHA256" \
    "$CHROME_DEB_URL" "$CHROME_DEB_VERSION" "$CHROME_DEB_SHA256" \
    "$WIDEVINE_VERSION" "$WIDEVINE_SHA256" \
    "$CHROME_DEB_RELEASE_URL" "$CHROME_DEB_KEY_FINGERPRINT" "$CHROME_DEB_REPO_VERIFIED" \
    "$FFMPEG_SOURCE_SHA256"
_log "SHA256SUMS and versions.json written."
_log "All Opera AppImages built successfully in $SCRIPT_ROOT"
