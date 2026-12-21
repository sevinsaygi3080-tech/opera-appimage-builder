#!/usr/bin/env bash
# Offline tests for helpers used by the GitHub Actions workflows.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
source "$SCRIPT_DIR/.github/scripts/release-version.sh"

body=$(cat <<'EOF'
## Opera AppImages

| Channel | Version |
|---|---|
| stable | 123.4.5.6 |
| beta | 124.5.6.7 |
| developer | 125.6.7.8 |
EOF
)

assert_equal() {
    local description="$1" actual="$2" expected="$3"
    if [ "$actual" != "$expected" ]; then
        printf '[FAIL] %s (got=%q expected=%q)\n' "$description" "$actual" "$expected" >&2
        exit 1
    fi
    printf '[PASS] %s\n' "$description"
}

assert_equal 'stable release version parsed' "$(release_version "$body" stable)" '123.4.5.6'
assert_equal 'beta release version parsed' "$(release_version "$body" beta)" '124.5.6.7'
assert_equal 'developer release version parsed' "$(release_version "$body" developer)" '125.6.7.8'
assert_equal 'missing release channel yields empty result' "$(release_version "$body" unknown)" ''

large_body="$body"
for _ in {1..3000}; do
    large_body+=$'\n| unrelated | filler |'
done
assert_equal 'large release notes parse safely with pipefail enabled' \
    "$(release_version "$large_body" stable)" '123.4.5.6'

chrome_listing=$(cat <<'EOF'
<a href="google-chrome-stable_143.0.7499.192-1_amd64.deb">old</a>
<a href="google-chrome-stable_144.0.7540.0-1_amd64.deb">new</a>
<a href="google-chrome-stable_145.0.7600.0-1_arm64.deb">arm</a>
EOF
)
assert_equal 'latest x86_64 Chrome package parsed from listing' \
    "$(chrome_version_from_listing "$chrome_listing" amd64)" '144.0.7540.0-1'
assert_equal 'latest AArch64 Chrome package parsed from listing' \
    "$(chrome_version_from_listing "$chrome_listing" arm64)" '145.0.7600.0-1'
assert_equal 'no Chrome package for architecture yields empty parse result' \
    "$(chrome_version_from_listing "$chrome_listing" s390x)" ''

ffmpeg_old=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
ffmpeg_new=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
assert_equal 'unchanged published channels and FFmpeg do not trigger a build' \
    "$(release_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" false
assert_equal 'FFmpeg digest change triggers a security refresh build' \
    "$(release_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_new" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" true
assert_equal 'unchanged Chrome package does not trigger a Widevine refresh build' \
    "$(chrome_package_changed 144.0.7540.0-1 144.0.7540.0-1)" false
assert_equal 'Chrome security package version change triggers a build' \
    "$(chrome_package_changed 145.0.7600.0-1 144.0.7540.0-1)" true
assert_equal 'missing prior Chrome version triggers a build' \
    "$(chrome_package_changed 144.0.7540.0-1 '')" true
assert_equal 'manual x86_64 cache inputs map to x86 outputs' \
    "$(cache_version_outputs_for_arch x86_64 123.4.5.6 144.0.7540.0-1)" $'x86_stable=123.4.5.6\nx86_chrome=144.0.7540.0-1'
assert_equal 'manual AArch64 cache inputs map to ARM outputs' \
    "$(cache_version_outputs_for_arch aarch64 123.4.5.6 145.0.7600.0-1)" $'arm_stable=123.4.5.6\narm_chrome=145.0.7600.0-1'
if cache_version_outputs_for_arch s390x 123.4.5.6 144.0.7540.0-1 >/dev/null 2>&1; then
    printf '[FAIL] unsupported manual cache architecture rejected\n' >&2
    exit 1
fi
printf '[PASS] unsupported manual cache architecture rejected\n'
workflow_file="$SCRIPT_DIR/.github/workflows/build.yml"
if grep -Fq 'if: github.event_name != '\''workflow_dispatch'\'' || inputs.publish' "$workflow_file"; then
    printf '[FAIL] no-publish cache version discovery remains skipped\n' >&2
    exit 1
fi
printf '[PASS] no-publish version discovery is not skipped\n'
grep -Fq 'if [ "$GITHUB_EVENT_NAME" = workflow_dispatch ] && [ "$DISPATCH_PUBLISH" = false ]; then' "$workflow_file" \
    || { printf '[FAIL] no-publish cache discovery branch is missing\n' >&2; exit 1; }
grep -Fq 'cache_version_outputs_for_arch "$DISPATCH_ARCH" "$cache_stable" "$cache_chrome"' "$workflow_file" \
    || { printf '[FAIL] no-publish cache version outputs are not mapped by architecture\n' >&2; exit 1; }
printf '[PASS] no-publish cache discovery uses architecture-specific versions\n'
assert_equal 'available channel version change triggers a build' \
    "$(release_inputs_changed 123.4.5.7 '' 125.6.7.8 "$ffmpeg_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" true
assert_equal 'missing channel is ignored when other channels are unchanged' \
    "$(release_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" false
assert_equal 'no available channels never schedules an empty build' \
    "$(release_inputs_changed '' '' '' "$ffmpeg_new" '' '' '' "$ffmpeg_old")" false
