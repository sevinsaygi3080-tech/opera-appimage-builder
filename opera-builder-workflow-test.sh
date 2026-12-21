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
