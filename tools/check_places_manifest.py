#!/usr/bin/env python3
"""Print and verify manifest.json entries in docs/manifest.json format."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets"

REMOTE_FILES = [
    "hk_places.json",
    "holidays.json",
    "elderly_concession_exclusions.json",
    "mtr_first_last_train.json",
    "hk_island_polygon.json",
    "bbi_rules_config.json",
    "ferry_fares.json",
]


def compute_entry(name: str, path: Path) -> dict:
    raw_bytes = path.read_bytes()
    return {
        "url": name,
        "sha256": hashlib.sha256(raw_bytes).hexdigest(),
        "version": 1,
        "minAppSchema": 1,
    }


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Print/verify docs/manifest.json entries for bundled assets",
    )
    parser.add_argument(
        "manifest",
        nargs="?",
        help="Optional path to docs/manifest.json to verify against",
    )
    args = parser.parse_args()

    entries: dict[str, dict] = {}
    for name in REMOTE_FILES:
        path = ASSETS / name
        if path.exists():
            entries[name] = compute_entry(name, path)

    if args.manifest:
        manifest_path = Path(args.manifest)
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        files = manifest.get("files", {})
        mismatches = 0
        for name, expected in entries.items():
            actual = files.get(name)
            if not isinstance(actual, dict):
                print(f"MISSING in {manifest_path}: {name}", file=sys.stderr)
                mismatches += 1
            elif actual.get("sha256", "").lower() != expected["sha256"]:
                print(
                    f"SHA256 MISMATCH for {name}: manifest={actual.get('sha256')} != asset={expected['sha256']}",
                    file=sys.stderr,
                )
                mismatches += 1
        if mismatches:
            return 1
        print(f"OK: {len(entries)} bundled assets match {manifest_path}")
        return 0

    print(json.dumps({"files": entries}, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
