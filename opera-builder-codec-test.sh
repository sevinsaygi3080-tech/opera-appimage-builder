#!/usr/bin/env bash
# Exercise H.264 video and AAC audio decoding inside each built Opera AppImage.
set -Eeuo pipefail
shopt -s nullglob

ARCH="${ARCH:-$(uname -m)}"
case "$ARCH" in
    x86_64) APPIMAGE_ARCH=x86_64 ;;
    aarch64|arm64) APPIMAGE_ARCH=aarch64 ;;
    *) printf 'Unsupported codec-test architecture: %s\n' "$ARCH" >&2; exit 1 ;;
esac

FFMPEG_BIN="${FFMPEG_BIN:-ffmpeg}"
command -v "$FFMPEG_BIN" >/dev/null 2>&1 || {
    printf 'ffmpeg is required to generate the local codec-test fixture.\n' >&2
    exit 1
}
encoders=$("$FFMPEG_BIN" -hide_banner -encoders 2>&1)
grep -Eq '(^|[[:space:]])libx264([[:space:]]|$)' <<< "$encoders" || {
    printf 'The installed ffmpeg does not provide the libx264 encoder.\n' >&2
    exit 1
}
grep -Eq '(^|[[:space:]])aac([[:space:]]|$)' <<< "$encoders" || {
    printf 'The installed ffmpeg does not provide the AAC encoder.\n' >&2
    exit 1
}

appimages=(./*-${APPIMAGE_ARCH}.AppImage)
if [ "${#appimages[@]}" -eq 0 ]; then
    printf 'No %s AppImages found for codec playback testing.\n' "$APPIMAGE_ARCH" >&2
    exit 1
fi

fixture_dir=$(mktemp -d)
trap 'rm -rf -- "$fixture_dir"' EXIT
fixture="$fixture_dir/codec-fixture.mp4"
"$FFMPEG_BIN" -hide_banner -loglevel error -y \
    -f lavfi -i 'testsrc2=size=128x96:rate=12:duration=2' \
    -f lavfi -i 'sine=frequency=1000:sample_rate=44100:duration=2' \
    -c:v libx264 -preset ultrafast -profile:v baseline -pix_fmt yuv420p \
    -c:a aac -b:a 96k -shortest -movflags +faststart "$fixture"

cat > "$fixture_dir/player.html" <<'HTML'
<!doctype html>
<meta charset="utf-8">
<title>Codec playback check</title>
<p id="status">PENDING</p>
<script>
(async () => {
  const status = document.getElementById('status');
  const source = new URL('codec-fixture.mp4', location.href).href;
  const playUntilReady = (element, label) => new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(label + ' timed out'), 20000);
    element.onerror = () => {
      clearTimeout(timer);
      reject(label + ' media error ' + (element.error && element.error.code));
    };
    element.onplaying = () => {
      if (element.readyState >= HTMLMediaElement.HAVE_CURRENT_DATA) {
        clearTimeout(timer);
        element.pause();
        resolve();
      }
    };
    element.src = source;
    element.play().catch(error => {
      clearTimeout(timer);
      reject(label + ' play() failed: ' + error);
    });
  });
  try {
    const video = document.createElement('video');
    const audio = document.createElement('audio');
    document.body.append(video, audio);
    video.muted = true;
    audio.muted = true;
    await Promise.all([
      playUntilReady(video, 'H.264 video'),
      playUntilReady(audio, 'AAC audio')
    ]);
    status.textContent = 'PASS';
  } catch (error) {
    status.textContent = 'FAIL: ' + error;
  }
})();
</script>
HTML

# Read the rendered DOM, not the source text: a PASS string in an unexecuted
# script must never make this test succeed.
read_status() {
    python3 -c '
import sys
from html.parser import HTMLParser
class Status(HTMLParser):
    active = False
    text = []
    def handle_starttag(self, tag, attrs):
        if tag == "p" and dict(attrs).get("id") == "status": self.active = True
    def handle_endtag(self, tag):
        if tag == "p": self.active = False
    def handle_data(self, data):
        if self.active: self.text.append(data)
p = Status(); p.feed(sys.stdin.read()); print("".join(p.text).strip())
'
}

for appimage in "${appimages[@]}"; do
    printf 'Testing H.264/AAC playback with %s...\n' "$appimage"
    test_home=$(mktemp -d)
    if ! output=$(APPIMAGE_EXTRACT_AND_RUN=1 HOME="$test_home" \
        timeout --signal=TERM --kill-after=10s "${CODEC_TEST_TIMEOUT:-60}s" \
        "$appimage" --headless --no-sandbox --disable-gpu \
        --disable-dev-shm-usage --allow-file-access-from-files \
        --autoplay-policy=no-user-gesture-required --virtual-time-budget=30000 \
        --dump-dom "file://$fixture_dir/player.html" 2>&1); then
        printf 'Codec playback browser invocation failed: %s\n%s\n' "$appimage" "$output" >&2
        error_message="Browser process failed for $appimage"
        error_message=${error_message//'%'/'%25'}
        error_message=${error_message//$'\r'/'%0D'}
        error_message=${error_message//$'\n'/'%0A'}
        echo "::error title=H.264/AAC codec test::$error_message"
        rm -rf -- "$test_home"
        exit 1
    fi
    status=$(printf '%s' "$output" | read_status)
    rm -rf -- "$test_home"
    if [ "$status" != PASS ]; then
        printf 'H.264/AAC playback failed for %s (DOM status: %s). Browser output:\n%s\n' \
            "$appimage" "${status:-missing}" "$output" >&2
        snippet=${output:0:5000}
        error_message="$appimage: ${status:-missing}; output=$snippet"
        error_message=${error_message//'%'/'%25'}
        error_message=${error_message//$'\r'/'%0D'}
        error_message=${error_message//$'\n'/'%0A'}
        echo "::error title=H.264/AAC codec test::$error_message"
        exit 1
    fi
    printf '[PASS] H.264 video and AAC audio decoded by %s\n' "$appimage"
done

printf 'All %s H.264/AAC playback checks passed.\n' "$APPIMAGE_ARCH"
