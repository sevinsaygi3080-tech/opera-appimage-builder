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
