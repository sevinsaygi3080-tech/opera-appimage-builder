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
chrome_key=EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796
chrome_key_rotated=FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF
chrome_identity_old="144.0.7540.0-1|$ffmpeg_old|$chrome_key"
chrome_identity_new="145.0.7600.0-1|$ffmpeg_old|$chrome_key"
x86_chrome_identity_previous="143.0.7499.192-1|$ffmpeg_old|$chrome_key"
arm_chrome_identity_new="146.0.1.0-1|$ffmpeg_old|$chrome_key"
assert_equal 'Chrome package identity normalizes digest and signer fingerprint' \
    "$(chrome_package_identity 144.0.7540.0-1 "$ffmpeg_old" "${chrome_key,,}")" "$chrome_identity_old"
if chrome_package_identity 144.0.7540.0-1 invalid "$chrome_key" >/dev/null 2>&1; then
    printf '[FAIL] invalid Chrome identity fields are rejected\n' >&2
    exit 1
fi
printf '[PASS] invalid Chrome identity fields are rejected\n'
assert_equal 'unchanged published channels and FFmpeg do not trigger a build' \
    "$(release_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" false
assert_equal 'FFmpeg digest change triggers a security refresh build' \
    "$(release_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_new" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" true
assert_equal 'unchanged Chrome package identity does not trigger a Widevine refresh build' \
    "$(chrome_package_changed "$chrome_identity_old" "$chrome_identity_old")" false
assert_equal 'Chrome package version change triggers a build' \
    "$(chrome_package_changed "$chrome_identity_new" "$chrome_identity_old")" true
assert_equal 'missing prior Chrome identity triggers a build' \
    "$(chrome_package_changed "$chrome_identity_old" '')" true
assert_equal 'Chrome digest replacement at the same version triggers a build' \
    "$(chrome_package_changed "144.0.7540.0-1|$ffmpeg_new|$chrome_key" "144.0.7540.0-1|$ffmpeg_old|$chrome_key")" true
assert_equal 'Chrome signing-key change at the same version triggers a build' \
    "$(chrome_package_changed "144.0.7540.0-1|$ffmpeg_old|$chrome_key_rotated" "144.0.7540.0-1|$ffmpeg_old|$chrome_key")" true
assert_equal 'x86_64 Chrome identity change triggers only its architecture decision' \
    "$(architecture_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" "$chrome_identity_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old" "$x86_chrome_identity_previous")" true
assert_equal 'unchanged AArch64 Chrome identity does not trigger its architecture decision' \
    "$(architecture_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" "$chrome_identity_new" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old" "$chrome_identity_new")" false
assert_equal 'AArch64 Chrome identity change triggers only its architecture decision' \
    "$(architecture_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" "$arm_chrome_identity_new" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old" "$chrome_identity_new")" true
assert_equal 'unchanged x86_64 Chrome identity does not trigger its architecture decision' \
    "$(architecture_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" "$chrome_identity_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old" "$chrome_identity_old")" false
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
x86_cache_identity="144.0.7540.0-1|$ffmpeg_old|$chrome_key"
arm_cache_identity="145.0.7600.0-1|$ffmpeg_new|$chrome_key"
expected_x86_cache_outputs=$'x86_stable=123.4.5.6\nx86_chrome_identity='"$x86_cache_identity"
expected_arm_cache_outputs=$'arm_stable=123.4.5.6\narm_chrome_identity='"$arm_cache_identity"
assert_equal 'manual x86_64 cache inputs map to x86 outputs' \
    "$(cache_version_outputs_for_arch x86_64 123.4.5.6 "$x86_cache_identity")" "$expected_x86_cache_outputs"
assert_equal 'manual AArch64 cache inputs map to ARM outputs' \
    "$(cache_version_outputs_for_arch aarch64 123.4.5.6 "$arm_cache_identity")" "$expected_arm_cache_outputs"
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
grep -Fq 'cache_version_outputs_for_arch "$DISPATCH_ARCH" "$cache_stable" "$cache_chrome_identity"' "$workflow_file" \
    || { printf '[FAIL] no-publish cache identity outputs are not mapped by architecture\n' >&2; exit 1; }
printf '[PASS] no-publish cache discovery uses architecture-specific package identities\n'
grep -Fq 'source opera-builder-lib.sh' "$workflow_file" \
    || { printf '[FAIL] workflow does not load signed APT verification helpers\n' >&2; exit 1; }
grep -Fq '_verified_apt_package "$CHROME_DEB_REPO_URL" stable main' "$workflow_file" \
    || { printf '[FAIL] Chrome version discovery does not use verified APT metadata\n' >&2; exit 1; }
grep -Fq '_prepare_apt_key "$GOOGLE_KEY_URL" "$GOOGLE_KEY_FINGERPRINT"' "$workflow_file" \
    || { printf '[FAIL] workflow does not pin the Google APT signing key\n' >&2; exit 1; }
printf '[PASS] Chrome version discovery uses pinned, signed APT metadata\n'
grep -Fq 'architecture_inputs_changed "$stable" "$beta" "$developer" "$ffmpeg_sha" "$chrome_identity"' "$workflow_file" \
    || { printf '[FAIL] workflow does not use architecture-isolated package identity decisions\n' >&2; exit 1; }
grep -Fq 'x86_chrome_identity' "$workflow_file" && grep -Fq 'arm_chrome_identity' "$workflow_file" \
    || { printf '[FAIL] workflow cache namespaces omit signed Chrome package identity\n' >&2; exit 1; }
grep -Fq 'chrome_package_identity "$version" "$package_sha" "$key_fingerprint"' "$workflow_file" \
    || { printf '[FAIL] current package identity is not derived from signed Chrome metadata\n' >&2; exit 1; }
grep -Fq 'outputs.arm_chrome_identity || needs.check-version.outputs.x86_chrome_identity' "$workflow_file" \
    || { printf '[FAIL] cache key does not include the signed Chrome package identity\n' >&2; exit 1; }
grep -Fq 'BUILD_ARCHES_JSON=$(build_arches_json "$X86_SHOULD_BUILD" "$ARM_SHOULD_BUILD")' "$workflow_file" \
    || { printf '[FAIL] workflow matrix does not use tested architecture routing\n' >&2; exit 1; }
printf '[PASS] scheduled build decisions route through tested architecture mapping\n'
assert_equal 'available channel version change triggers a build' \
    "$(release_inputs_changed 123.4.5.7 '' 125.6.7.8 "$ffmpeg_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" true
assert_equal 'missing channel is ignored when other channels are unchanged' \
    "$(release_inputs_changed 123.4.5.6 '' 125.6.7.8 "$ffmpeg_old" 123.4.5.6 124.5.6.7 125.6.7.8 "$ffmpeg_old")" false
assert_equal 'no available channels never schedules an empty build' \
    "$(release_inputs_changed '' '' '' "$ffmpeg_new" '' '' '' "$ffmpeg_old")" false

# Publishing from a dispatch branch other than the repository default must fail
# before release inputs are resolved, and the release job repeats the branch gate.
grep -Fq "if: github.event_name == 'workflow_dispatch' && inputs.publish" "$workflow_file" \
    || { printf '[FAIL] publish branch guard is not limited to manual publish runs\n' >&2; exit 1; }
grep -Fq 'expected_ref="refs/heads/${DEFAULT_BRANCH}"' "$workflow_file" \
    || { printf '[FAIL] publish branch guard does not derive the default branch ref\n' >&2; exit 1; }
grep -Fq '[ "$GITHUB_REF" != "$expected_ref" ]' "$workflow_file" \
    || { printf '[FAIL] publish branch guard does not reject non-default refs\n' >&2; exit 1; }
grep -Fq "github.ref == format('refs/heads/{0}', github.event.repository.default_branch)" "$workflow_file" \
    || { printf '[FAIL] release job is not independently restricted to the default branch\n' >&2; exit 1; }
grep -Fq 'name: appimage-release' "$workflow_file" \
    || { printf '[FAIL] release job does not use the protected publishing environment\n' >&2; exit 1; }
grep -Fq 'python3 opera-builder-verify-release-assets.py "$TAG"' "$workflow_file" \
    || { printf '[FAIL] uploaded release assets are not checked against GitHub asset digests\n' >&2; exit 1; }
grep -Fq 'repos/${GITHUB_REPOSITORY}/releases/tags/${TAG}' "$workflow_file" \
    || { printf '[FAIL] release asset verification does not query the published GitHub release\n' >&2; exit 1; }
printf '[PASS] manual publishing is guarded to the repository default branch and protected environment\n'
