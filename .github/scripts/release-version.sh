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
