#!/usr/bin/env python3
"""Verify downloaded build artifacts against SHA256SUMS and versions.json."""
from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path

CHANNELS = {"stable", "beta", "developer"}
DIGEST_RE = re.compile(r"^[a-fA-F0-9]{64}$")


def verify_artifacts(root: Path, arch: str) -> None:
    sums_path = root / "SHA256SUMS"
    versions_path = root / "versions.json"
    if not sums_path.is_file() or not versions_path.is_file():
        raise ValueError("SHA256SUMS and versions.json are required")

    checksums: dict[str, str] = {}
    for line_number, line in enumerate(sums_path.read_text(encoding="utf-8").splitlines(), 1):
        match = re.fullmatch(r"([a-fA-F0-9]{64})  ([^\r\n]+)", line)
        if not match:
            raise ValueError(f"Invalid SHA256SUMS entry on line {line_number}")
        digest, filename = match.groups()
        if Path(filename).name != filename or filename in checksums:
            raise ValueError(f"Invalid or duplicate checksum filename: {filename}")
        checksums[filename] = digest.lower()

    manifest = json.loads(versions_path.read_text(encoding="utf-8"))
    if manifest.get("arch") != arch:
        raise ValueError(f"Manifest architecture mismatch: {manifest.get('arch')} != {arch}")
    channels = manifest.get("channels")
    if not isinstance(channels, dict) or set(channels) != CHANNELS:
        raise ValueError("Manifest must contain exactly stable, beta, and developer channels")

    expected_files: set[str] = set()
    for channel in sorted(CHANNELS):
        record = channels[channel]
        if not isinstance(record, dict):
            raise ValueError(f"Invalid {channel} channel record")
        filename = record.get("file")
        expected_hash = record.get("sha256")
        if not isinstance(filename, str) or Path(filename).name != filename:
            raise ValueError(f"Invalid filename in {channel} manifest record")
        if not re.fullmatch(
            rf"Opera-Web-Browser-{channel}-.+-{re.escape(arch)}\.AppImage", filename
        ):
            raise ValueError(f"Unexpected {channel} AppImage filename: {filename}")
        if not isinstance(expected_hash, str) or not DIGEST_RE.fullmatch(expected_hash):
            raise ValueError(f"Invalid {channel} AppImage digest in manifest")
        if checksums.get(filename) != expected_hash.lower():
            raise ValueError(f"SHA256SUMS and versions.json disagree for {filename}")

        image_path = root / filename
        if not image_path.is_file():
            raise ValueError(f"AppImage is missing: {filename}")
        actual_hash = hashlib.sha256(image_path.read_bytes()).hexdigest()
        if actual_hash != expected_hash.lower():
            raise ValueError(f"AppImage content does not match versions.json: {filename}")
        expected_files.add(filename)

    actual_files = {path.name for path in root.glob("*.AppImage") if path.is_file()}
    if actual_files != expected_files:
        raise ValueError(
            f"AppImage set mismatch: expected {sorted(expected_files)}, found {sorted(actual_files)}"
        )
    if set(checksums) != expected_files:
        raise ValueError("SHA256SUMS must contain exactly the three manifest AppImages")


def main() -> int:
    if len(sys.argv) != 2 or sys.argv[1] not in {"x86_64", "aarch64"}:
        print(f"Usage: {Path(sys.argv[0]).name} <x86_64|aarch64>", file=sys.stderr)
        return 2
    try:
        verify_artifacts(Path.cwd(), sys.argv[1])
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"Artifact verification failed: {error}", file=sys.stderr)
        return 1
    print("Downloaded AppImages match SHA256SUMS and versions.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
