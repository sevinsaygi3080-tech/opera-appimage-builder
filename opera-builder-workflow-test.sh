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
assert_equal 'x86_64 Chrome change triggers only its architecture decision' \
    "$(architecture_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 144.0.7540.0-1 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old" 143.0.7499.192-1)" true
assert_equal 'unchanged AArch64 Chrome input does not trigger its architecture decision' \
    "$(architecture_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 145.0.7600.0-1 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old" 145.0.7600.0-1)" false
assert_equal 'AArch64 Chrome change triggers only its architecture decision' \
    "$(architecture_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 146.0.1.0-1 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old" 145.0.7600.0-1)" true
assert_equal 'unchanged x86_64 Chrome input does not trigger its architecture decision' \
    "$(architecture_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 144.0.7540.0-1 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old" 144.0.7540.0-1)" false
assert_equal 'x86_64-only decision maps to x86_64 matrix entry' \
    "$(build_arches_json true false)" '["x86_64"]'
assert_equal 'AArch64-only decision maps to aarch64 matrix entry' \
    "$(build_arches_json false true)" '["aarch64"]'
assert_equal 'both architecture decisions map to both matrix entries' \
    "$(build_arches_json true true)" '["x86_64","aarch64"]'
assert_equal 'no changed architectures produce an empty matrix' \
    "$(build_arches_json false false)" '[]'
if build_arches_json true maybe >/dev/null 2>&1; then
    printf '[FAIL] invalid architecture decision rejected\n' >&2
    exit 1
fi
printf '[PASS] invalid architecture decision rejected\n'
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
grep -Fq 'source opera-builder-lib.sh' "$workflow_file" \
    || { printf '[FAIL] workflow does not load signed APT verification helpers\n' >&2; exit 1; }
grep -Fq '_verified_apt_package "$CHROME_DEB_REPO_URL" stable main' "$workflow_file" \
    || { printf '[FAIL] Chrome version discovery does not use verified APT metadata\n' >&2; exit 1; }
grep -Fq '_prepare_apt_key "$GOOGLE_KEY_URL" "$GOOGLE_KEY_FINGERPRINT"' "$workflow_file" \
    || { printf '[FAIL] workflow does not pin the Google APT signing key\n' >&2; exit 1; }
printf '[PASS] Chrome version discovery uses pinned, signed APT metadata\n'
grep -Fq 'architecture_inputs_changed "$stable" "$beta" "$developer" "$ffmpeg_sha" "$chrome_version"' "$workflow_file" \
    || { printf '[FAIL] workflow does not use architecture-isolated input decisions\n' >&2; exit 1; }
grep -Fq 'BUILD_ARCHES_JSON=$(build_arches_json "$X86_SHOULD_BUILD" "$ARM_SHOULD_BUILD")' "$workflow_file" \
    || { printf '[FAIL] workflow matrix does not use tested architecture routing\n' >&2; exit 1; }
printf '[PASS] scheduled build decisions route through tested architecture mapping\n'
assert_equal 'available channel version change triggers a build' \
    "$(release_inputs_changed 123.4.5.7 '' 125.6.7.8 "$ffmpeg_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" true
assert_equal 'missing channel is ignored when other channels are unchanged' \
    "$(release_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" false
assert_equal 'no available channels never schedules an empty build' \
    "$(release_inputs_changed '' '' '' "$ffmpeg_new" '' '' '' "$ffmpeg_old")" false
