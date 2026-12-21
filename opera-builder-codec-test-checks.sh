#!/usr/bin/env bash
# Offline control-flow checks for the browser-based codec test.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/app"

cat > "$fixture/bin/ffmpeg-fixture" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [[ " $* " == *" -encoders "* ]]; then
    printf ' V....D libx264 H.264 encoder\n A..... aac AAC encoder\n'
    exit 0
fi
for output do :; done
: > "$output"
SH
cat > "$fixture/app/Opera-Web-Browser-codec-fixture-x86_64.AppImage" <<'SH'
#!/usr/bin/env bash
printf '<html><body><p id="status">%s</p></body></html>\n' "${FAKE_CODEC_STATUS:-PASS}"
SH
chmod +x "$fixture/bin/ffmpeg-fixture" "$fixture/app/Opera-Web-Browser-codec-fixture-x86_64.AppImage"

(
    cd "$fixture/app"
    PATH="$fixture/bin:$PATH" FFMPEG_BIN=ffmpeg-fixture ARCH=x86_64 \
        FAKE_CODEC_STATUS=PASS bash "$SCRIPT_DIR/opera-builder-codec-test.sh"
)
printf '[PASS] rendered H.264/AAC playback result accepted\n'

if (
    cd "$fixture/app"
    PATH="$fixture/bin:$PATH" FFMPEG_BIN=ffmpeg-fixture ARCH=x86_64 \
        FAKE_CODEC_STATUS=FAIL bash "$SCRIPT_DIR/opera-builder-codec-test.sh" >/dev/null 2>&1
); then
    printf '[FAIL] unsuccessful codec playback result was accepted\n' >&2
    exit 1
fi
printf '[PASS] rendered codec playback failure rejected\n'
