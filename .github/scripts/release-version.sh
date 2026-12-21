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

# Extract the newest Chrome .deb version from Google's package-pool listing.
# The builder later verifies the selected package against signed APT metadata.
chrome_version_from_listing() {
    local listing="$1" deb_arch="$2"
    printf '%s\n' "$listing" \
        | grep -Eo "href=\"google-chrome-stable_[^\"]+_${deb_arch}\\.deb\"" \
        | sed -E "s/^href=\"google-chrome-stable_(.*)_${deb_arch}\\.deb\"$/\1/" \
        | sort -V | tail -1 || true
}

# Print true when the signed Chrome package version changed since a build.
# An empty previous value means this input has never been recorded.
chrome_package_changed() {
    local current="$1" previous="$2"
    if [ -z "$current" ] || [ "$current" != "$previous" ]; then
        printf 'true\n'
    else
        printf 'false\n'
    fi
}

# Emit only the selected architecture's cache-version outputs for manual
# no-publish builds, which don't need the full release comparison.
cache_version_outputs_for_arch() {
    local arch="$1" stable="$2" chrome="$3"
    case "$arch" in
        x86_64)
            printf 'x86_stable=%s\nx86_chrome=%s\n' "$stable" "$chrome"
            ;;
        aarch64)
            printf 'arm_stable=%s\narm_chrome=%s\n' "$stable" "$chrome"
            ;;
        *)
            return 1
            ;;
    esac
}

# Print true when an available channel version or the trusted FFmpeg source
# digest differs from the last published build for this architecture.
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
