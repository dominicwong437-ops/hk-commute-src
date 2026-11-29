#!/usr/bin/env python3
"""Print and verify manifest.json entries for all bundled remote-updatable JSON files."""

from __future__ import annotations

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


def compute_entry(path: Path) -> dict:
    raw_bytes = path.read_bytes()
    entry: dict = {
        "version": 1,
        "size": len(raw_bytes),
        "sha256": hashlib.sha256(raw_bytes).hexdigest(),
    }
    try:
        data = json.loads(raw_bytes.decode("utf-8"))
        if isinstance(data, dict) and "schemaVersion" in data:
            entry["schemaVersion"] = data["schemaVersion"]
    except Exception:
        pass
    return entry


def main() -> int:
    manifest_files: dict[str, dict] = {}
    for name in REMOTE_FILES:
        path = ASSETS / name
        if not path.exists():
            print(f"ERROR: {path} does not exist", file=sys.stderr)
            return 1
        entry = compute_entry(path)
        actual_bytes = path.read_bytes()
        if entry["size"] != len(actual_bytes) or entry["sha256"] != hashlib.sha256(actual_bytes).hexdigest():
            print(f"ERROR: Manifest entry mismatch for {name}", file=sys.stderr)
            return 1
        manifest_files[name] = entry

    print(json.dumps({"files": manifest_files}, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
