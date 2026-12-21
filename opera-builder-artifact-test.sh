#!/usr/bin/env bash
# Offline tests for release artifact verification.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd)
ARCH="${1:-x86_64}"
case "$ARCH" in
    x86_64|aarch64) ;;
    *) printf 'Unsupported artifact-test architecture: %s\n' "$ARCH" >&2; exit 2 ;;
esac
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
mkdir -p "$fixture/verifier-source"
cp "$SCRIPT_DIR/opera-builder-verify-artifacts.py" "$fixture/verifier-source/"

for channel in stable beta developer; do
    printf 'artifact fixture for %s\n' "$channel" \
        > "$fixture/Opera-Web-Browser-${channel}-1.2.3.4-${ARCH}.AppImage"
done

python3 - "$fixture" "$ARCH" <<'PY'
import hashlib
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
arch = sys.argv[2]
channels = {}
checksums = []
for channel in ("stable", "beta", "developer"):
    filename = f"Opera-Web-Browser-{channel}-1.2.3.4-{arch}.AppImage"
    digest = hashlib.sha256((root / filename).read_bytes()).hexdigest()
    channels[channel] = {"file": filename, "sha256": digest}
    checksums.append(f"{digest}  {filename}")
(root / "versions.json").write_text(
    json.dumps({"arch": arch, "channels": channels}), encoding="utf-8"
)
(root / "SHA256SUMS").write_text("\n".join(checksums) + "\n", encoding="utf-8")
PY
cp "$fixture/SHA256SUMS" "$fixture/valid-SHA256SUMS"
cp "$fixture/versions.json" "$fixture/valid-versions.json"

verify() {
    (cd "$fixture" && python3 verifier-source/opera-builder-verify-artifacts.py "$ARCH")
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
printf '[PASS] valid artifact set accepted\n'

beta_image="$fixture/Opera-Web-Browser-beta-1.2.3.4-${ARCH}.AppImage"
mv "$beta_image" "$fixture/beta.saved"
python3 - "$fixture" "$ARCH" <<'PY'
import hashlib
import json
import sys
from pathlib import Path
root = Path(sys.argv[1])
arch = sys.argv[2]
manifest_path = root / "versions.json"
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
manifest["channels"].pop("beta")
manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
checksums = []
for channel in ("stable", "developer"):
    filename = f"Opera-Web-Browser-{channel}-1.2.3.4-{arch}.AppImage"
    digest = hashlib.sha256((root / filename).read_bytes()).hexdigest()
    checksums.append(f"{digest}  {filename}")
(root / "SHA256SUMS").write_text("\n".join(checksums) + "\n", encoding="utf-8")
PY
verify
printf '[PASS] available-channel subset accepted\n'
mv "$fixture/beta.saved" "$beta_image"
cp "$fixture/valid-SHA256SUMS" "$fixture/SHA256SUMS"
cp "$fixture/valid-versions.json" "$fixture/versions.json"

printf '%064d  %s\n' 0 "Opera-Web-Browser-stable-1.2.3.4-${ARCH}.AppImage" > "$fixture/SHA256SUMS"
expect_rejection 'corrupted or incomplete checksum manifest'
cp "$fixture/valid-SHA256SUMS" "$fixture/SHA256SUMS"
printf '{invalid json\n' > "$fixture/versions.json"
expect_rejection 'malformed versions.json'
cp "$fixture/valid-versions.json" "$fixture/versions.json"

python3 - "$fixture/versions.json" "$ARCH" <<'PY'
import json
import sys
from pathlib import Path
path = Path(sys.argv[1])
arch = sys.argv[2]
data = json.loads(path.read_text(encoding="utf-8"))
data["arch"] = "aarch64" if arch == "x86_64" else "x86_64"
path.write_text(json.dumps(data), encoding="utf-8")
PY
expect_rejection 'architecture mismatch'
cp "$fixture/valid-versions.json" "$fixture/versions.json"

python3 - "$fixture" "$ARCH" <<'PY'
import hashlib
import json
import sys
from pathlib import Path
root = Path(sys.argv[1])
arch = sys.argv[2]
path = root / "versions.json"
data = json.loads(path.read_text(encoding="utf-8"))
data["arch"] = arch
data["channels"]["stable"]["sha256"] = "0" * 64
path.write_text(json.dumps(data), encoding="utf-8")
checksums = []
for channel in ("stable", "beta", "developer"):
    filename = f"Opera-Web-Browser-{channel}-1.2.3.4-{arch}.AppImage"
    digest = hashlib.sha256((root / filename).read_bytes()).hexdigest()
    checksums.append(f"{digest}  {filename}")
(root / "SHA256SUMS").write_text("\n".join(checksums) + "\n", encoding="utf-8")
PY
expect_rejection 'versions.json digest mismatch'
cp "$fixture/valid-versions.json" "$fixture/versions.json"
cp "$fixture/valid-SHA256SUMS" "$fixture/SHA256SUMS"

python3 - "$fixture" "$ARCH" <<'PY'
import hashlib
import sys
from pathlib import Path
root = Path(sys.argv[1])
arch = sys.argv[2]
filename = f"Opera-Web-Browser-extra-1.2.3.4-{arch}.AppImage"
(root / filename).write_bytes(b"unexpected artifact\n")
(root / "SHA256SUMS").write_text(
    (root / "SHA256SUMS").read_text(encoding="utf-8")
    + f"{hashlib.sha256((root / filename).read_bytes()).hexdigest()}  {filename}\n",
    encoding="utf-8",
)
PY
expect_rejection 'unexpected AppImage'

cp "$fixture/valid-versions.json" "$fixture/versions.json"
cp "$fixture/valid-SHA256SUMS" "$fixture/SHA256SUMS"
python3 - "$fixture" <<'PY'
import hashlib
import json
import sys
from pathlib import Path
root = Path(sys.argv[1])
manifest_path = root / "versions.json"
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
stable = root / manifest["channels"]["stable"]["file"]
target = root / "stable-payload"
target.write_bytes(stable.read_bytes())
stable.unlink()
stable.symlink_to(target.name)
checksums = []
for channel in ("stable", "beta", "developer"):
    record = manifest["channels"][channel]
    filename = record["file"]
    digest = hashlib.sha256((root / filename).read_bytes()).hexdigest()
    record["sha256"] = digest
    checksums.append(f"{digest}  {filename}")
manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
(root / "SHA256SUMS").write_text("\n".join(checksums) + "\n", encoding="utf-8")
PY
expect_rejection 'symlinked AppImage'
