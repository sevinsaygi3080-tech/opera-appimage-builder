#!/usr/bin/env bash
# Extract a channel version from the release notes table.
release_version() {
    local body="$1"
    local channel="$2"

    awk -F'|' -v channel="$channel" '
        {
            key = $2
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
            if (key == channel) {
                value = $3
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
                print value
                exit
            }
        }
    ' <<< "$body"
}

# Build a stable identifier for one authenticated Chrome package.
chrome_package_identity() {
    local version="$1"
    local sha256="${2,,}"
    local key_fingerprint="${3^^}"

    [ -n "$version" ] \
        && [[ "$sha256" =~ ^[[:xdigit:]]{64}$ && "$key_fingerprint" =~ ^[[:xdigit:]]{40}$ ]] \
        || return 1
    printf '%s|%s|%s\n' "$version" "$sha256" "$key_fingerprint"
}

# Print true when the signed Chrome package identity changed since a build.
# The identity binds its version, SHA-256 and APT signing-key fingerprint.
chrome_package_changed() {
    local current_identity="$1" previous_identity="$2"
    if [ -z "$current_identity" ] || [ "$current_identity" != "$previous_identity" ]; then
        printf 'true\n'
    else
        printf 'false\n'
    fi
}

# Emit only the selected architecture's cache inputs for manual no-publish
# builds, which don't need the full release comparison.
cache_version_outputs_for_arch() {
    local arch="$1" stable="$2" chrome_identity="$3"
    case "$arch" in
        x86_64)
            printf 'x86_stable=%s\nx86_chrome_identity=%s\n' "$stable" "$chrome_identity"
            ;;
        aarch64)
            printf 'arm_stable=%s\narm_chrome_identity=%s\n' "$stable" "$chrome_identity"
            ;;
        *)
            return 1
            ;;
    esac
}

# Print true when an available channel version, trusted FFmpeg source digest,
# or signed Chrome package identity differs from the last build for this architecture.
release_inputs_changed() {
    local stable="$1" beta="$2" developer="$3" ffmpeg_sha="$4"
    local previous_stable="$5" previous_beta="$6" previous_developer="$7"
    local previous_ffmpeg_sha="$8"

    if [ -z "$stable" ] && [ -z "$beta" ] && [ -z "$developer" ]; then
        printf 'false\n'
        return 0
    fi
    [ -z "$stable" ] || [ "$stable" = "$previous_stable" ] || { printf 'true\n'; return 0; }
    [ -z "$beta" ] || [ "$beta" = "$previous_beta" ] || { printf 'true\n'; return 0; }
    [ -z "$developer" ] || [ "$developer" = "$previous_developer" ] || { printf 'true\n'; return 0; }
    [ -z "$ffmpeg_sha" ] || [ "$ffmpeg_sha" = "$previous_ffmpeg_sha" ] || { printf 'true\n'; return 0; }
    printf 'false\n'
}

# Decide whether one architecture's release inputs require a build. Call once
# per architecture with that architecture's current and previously published inputs.
architecture_inputs_changed() {
    local stable="$1" beta="$2" developer="$3" ffmpeg_sha="$4" chrome_identity="$5"
    local previous_stable="$6" previous_beta="$7" previous_developer="$8"
    local previous_ffmpeg_sha="$9" previous_chrome_identity="${10}"

    if [ -z "$stable" ] && [ -z "$beta" ] && [ -z "$developer" ]; then
        printf 'false\n'
        return 0
    fi
    if [ "$(chrome_package_changed "$chrome_identity" "$previous_chrome_identity")" = true ]; then
        printf 'true\n'
        return 0
    fi
    release_inputs_changed "$stable" "$beta" "$developer" "$ffmpeg_sha" \
        "$previous_stable" "$previous_beta" "$previous_developer" "$previous_ffmpeg_sha"
}

# Produce the exact matrix JSON from independent per-architecture decisions.
build_arches_json() {
    case "$1:$2" in
        true:true) printf '["x86_64","aarch64"]\n' ;;
        true:false) printf '["x86_64"]\n' ;;
        false:true) printf '["aarch64"]\n' ;;
        false:false) printf '[]\n' ;;
        *) return 1 ;;
    esac
}
