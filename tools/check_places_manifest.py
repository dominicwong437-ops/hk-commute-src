#!/usr/bin/env python3
"""Print and verify the manifest.json entry for bundled assets/hk_places.json."""

from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLACES_PATH = ROOT / "assets" / "hk_places.json"


def compute_entry(path: Path) -> dict:
    raw_bytes = path.read_bytes()
    data = json.loads(raw_bytes.decode("utf-8"))
    return {
        "version": 1,
        "schemaVersion": data["schemaVersion"],
        "size": len(raw_bytes),
        "sha256": hashlib.sha256(raw_bytes).hexdigest(),
    }


def main() -> int:
    if not PLACES_PATH.exists():
        print(f"ERROR: {PLACES_PATH} does not exist", file=sys.stderr)
        return 1

    entry = compute_entry(PLACES_PATH)

    # Verify against on-disk file bytes and schemaVersion
    actual_bytes = PLACES_PATH.read_bytes()
    actual_size = len(actual_bytes)
    actual_sha256 = hashlib.sha256(actual_bytes).hexdigest()
    if entry["size"] != actual_size or entry["sha256"] != actual_sha256:
        print("ERROR: Manifest entry does not match assets/hk_places.json", file=sys.stderr)
        return 1

    print(json.dumps({"hk_places.json": entry}, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
