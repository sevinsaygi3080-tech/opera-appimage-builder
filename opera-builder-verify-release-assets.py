#!/usr/bin/env python3
"""Check GitHub's release asset digests against the files just published."""
from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

DIGEST_RE = re.compile(r"^sha256:([a-fA-F0-9]{64})$")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def expected_release_files(root: Path) -> list[Path]:
    images = sorted(root.glob("*.AppImage"))
    if not images:
        raise ValueError("No AppImages found in the release workspace")

    expected = [*images, *(Path(f"{image.name}.zsync") for image in images)]
    expected.extend((Path("SHA256SUMS"), Path("versions.json")))
    for relative_path in expected:
        path = root / relative_path
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Expected release asset is missing or not a regular file: {relative_path}")
    return expected


def verify_release_assets(root: Path, release: Any, expected_tag: str) -> None:
    if not isinstance(release, dict) or release.get("tag_name") != expected_tag:
        actual_tag = release.get("tag_name") if isinstance(release, dict) else None
        raise ValueError(f"Release tag mismatch: expected {expected_tag!r}, found {actual_tag!r}")
    assets = release.get("assets")
    if not isinstance(assets, list):
        raise ValueError("GitHub release response has no asset list")

    assets_by_name: dict[str, dict[str, Any]] = {}
    for asset in assets:
        if not isinstance(asset, dict) or not isinstance(asset.get("name"), str):
            raise ValueError("GitHub release response contains a malformed asset record")
        name = asset["name"]
        if name in assets_by_name:
            raise ValueError(f"GitHub release contains duplicate asset names: {name}")
        assets_by_name[name] = asset

    for relative_path in expected_release_files(root):
        name = relative_path.name
        local_path = root / relative_path
        asset = assets_by_name.get(name)
        if asset is None:
            raise ValueError(f"Published release is missing asset: {name}")
        if asset.get("state") != "uploaded":
            raise ValueError(f"Published release asset is not fully uploaded: {name}")
        if asset.get("size") != local_path.stat().st_size:
            raise ValueError(f"Published release asset size mismatch: {name}")
        match = DIGEST_RE.fullmatch(str(asset.get("digest", "")))
        if not match:
            raise ValueError(f"GitHub did not provide a SHA-256 digest for release asset: {name}")
        if match.group(1).lower() != sha256_file(local_path):
            raise ValueError(f"Published release asset digest mismatch: {name}")


def main() -> int:
    if len(sys.argv) != 2 or not sys.argv[1]:
        print(f"Usage: {Path(sys.argv[0]).name} <release-tag>", file=sys.stderr)
        return 2
    try:
        release = json.load(sys.stdin)
        verify_release_assets(Path.cwd(), release, sys.argv[1])
    except (OSError, json.JSONDecodeError, ValueError) as error:
        print(f"Release asset verification failed: {error}", file=sys.stderr)
        return 1
    print("GitHub release assets match local SHA-256 digests and sizes")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
