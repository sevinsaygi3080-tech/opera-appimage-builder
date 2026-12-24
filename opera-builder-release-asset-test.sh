#!/usr/bin/env bash
# Offline tests for post-upload GitHub release asset verification.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
mkdir -p "$fixture/workspace"

printf 'appimage fixture bytes\n' > "$fixture/workspace/Opera-Web-Browser-stable-1.2.3.4-x86_64.AppImage"
printf 'zsync fixture bytes\n' > "$fixture/workspace/Opera-Web-Browser-stable-1.2.3.4-x86_64.AppImage.zsync"
printf 'checksum fixture bytes\n' > "$fixture/workspace/SHA256SUMS"
printf '{"arch":"x86_64"}\n' > "$fixture/workspace/versions.json"

python3 - "$fixture/workspace" "$fixture/release.json" <<'PY'
import hashlib
import json
import sys
from pathlib import Path
workspace = Path(sys.argv[1])
release_json = Path(sys.argv[2])
assets = []
for path in sorted(workspace.iterdir()):
    assets.append({
        "name": path.name,
        "state": "uploaded",
        "size": path.stat().st_size,
        "digest": "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest(),
    })
release_json.write_text(json.dumps({"tag_name": "continuous", "assets": assets}), encoding="utf-8")
PY

verify() {
    (cd "$fixture/workspace" && python3 "$SCRIPT_DIR/opera-builder-verify-release-assets.py" continuous < "$fixture/release.json")
}
expect_rejection() {
    local description="$1"
    if verify >/dev/null 2>&1; then
        printf '[FAIL] %s was accepted\n' "$description" >&2
        exit 1
    fi
    printf '[PASS] %s rejected\n' "$description"
}

verify
printf '[PASS] matching remote digests, sizes, and release tag accepted\n'

python3 - "$fixture/release.json" <<'PY'
import json
import sys
from pathlib import Path
path = Path(sys.argv[1])
data = json.loads(path.read_text(encoding="utf-8"))
data["assets"][0]["digest"] = "sha256:" + "0" * 64
path.write_text(json.dumps(data), encoding="utf-8")
PY
expect_rejection 'remote asset digest mismatch'

python3 - "$fixture/workspace" "$fixture/release.json" <<'PY'
import hashlib
import json
import sys
from pathlib import Path
workspace, path = Path(sys.argv[1]), Path(sys.argv[2])
data = json.loads(path.read_text(encoding="utf-8"))
asset = next(a for a in data["assets"] if a["name"].endswith(".zsync"))
asset["size"] += 1
path.write_text(json.dumps(data), encoding="utf-8")
PY
expect_rejection 'remote asset size mismatch'

python3 - "$fixture/workspace" "$fixture/release.json" <<'PY'
import hashlib
import json
import sys
from pathlib import Path
workspace, path = Path(sys.argv[1]), Path(sys.argv[2])
data = json.loads(path.read_text(encoding="utf-8"))
image = workspace / "Opera-Web-Browser-stable-1.2.3.4-x86_64.AppImage"
image.write_bytes(b"altered after upload\n")
image_asset = next(a for a in data["assets"] if a["name"] == image.name)
image_asset["digest"] = "sha256:" + hashlib.sha256(image.read_bytes()).hexdigest()
path.write_text(json.dumps(data), encoding="utf-8")
PY
expect_rejection 'changed local bytes after upload'

python3 - "$fixture/workspace" "$fixture/release.json" <<'PY'
import json
import sys
from pathlib import Path
workspace, path = Path(sys.argv[1]), Path(sys.argv[2])
image = workspace / "Opera-Web-Browser-stable-1.2.3.4-x86_64.AppImage"
image.write_bytes(b"appimage fixture bytes\n")
data = json.loads(path.read_text(encoding="utf-8"))
data["tag_name"] = "unexpected-tag"
path.write_text(json.dumps(data), encoding="utf-8")
PY
expect_rejection 'unexpected release tag'

python3 - "$fixture/workspace" "$fixture/release.json" <<'PY'
import json
import sys
from pathlib import Path
workspace, path = Path(sys.argv[1]), Path(sys.argv[2])
data = json.loads(path.read_text(encoding="utf-8"))
data["tag_name"] = "continuous"
data["assets"] = [a for a in data["assets"] if not a["name"].endswith(".zsync")]
path.write_text(json.dumps(data), encoding="utf-8")
PY
expect_rejection 'missing uploaded zsync asset'

printf '[PASS] all release-asset verification fixtures completed\n'
