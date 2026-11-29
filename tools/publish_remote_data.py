#!/usr/bin/env python3
"""Build static remote-data bundle (manifest.json + JSON files) in tools/out/remote_data/."""

from __future__ import annotations

import datetime as dt
import gzip
import hashlib
import json
import pathlib
import shutil
import zlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets"
OUT_DIR = ROOT / "tools" / "out" / "remote_data"
MANIFEST_PATH = OUT_DIR / "manifest.json"
SCHEMA_VERSION = 1

MANAGED_FILES = [
    "ferry_fares.json",
    "bbi_rules_config.json",
    "elderly_concession_exclusions.json",
    "mtr_first_last_train.json",
    "hk_island_polygon.json",
]


def _validate_file(name: str, data: object) -> int:
    if name == "ferry_fares.json":
        if isinstance(data, list):
            assert len(data) > 0 and "effectiveFrom" in data[0] and "data" in data[0]
            return len(data)
        assert isinstance(data, dict) and "routes" in data
        return len(data["routes"])
    if name == "bbi_rules_config.json":
        assert isinstance(data, dict) and "rules" in data
        return len(data["rules"])
    if name == "elderly_concession_exclusions.json":
        assert isinstance(data, dict)
        return len(data.get("excludedRoutes", data.get("routes", [])))
    if name == "mtr_first_last_train.json":
        assert isinstance(data, dict) and "lines" in data
        return len(data["lines"])
    if name == "hk_island_polygon.json":
        assert isinstance(data, dict) and "polygon" in data
        return len(data["polygon"])
    if name == "holidays.json":
        assert isinstance(data, list)
        return len(data)
    return 0


def _extract_holidays() -> list[str] | None:
    bin_path = ASSETS / "hk_transit_db.bin"
    if not bin_path.exists():
        return None
    raw = gzip.decompress(bin_path.read_bytes())
    decoded = json.loads(raw.decode("utf-8"))
    holidays = decoded.get("holidays")
    if isinstance(holidays, list):
        return [str(h) for h in holidays]
    return None


def main() -> None:
    prev_manifest: dict = {}
    if MANIFEST_PATH.exists():
        prev_manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    prev_files: dict = prev_manifest.get("files", {})

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    new_files: dict[str, dict] = {}
    row_counts: dict[str, int] = {}

    for name in MANAGED_FILES:
        src = ASSETS / name
        if not src.exists():
            continue
        raw_bytes = src.read_bytes()
        parsed = json.loads(raw_bytes.decode("utf-8"))
        row_counts[name] = _validate_file(name, parsed)
        sha = hashlib.sha256(raw_bytes).hexdigest()
        prev_entry = prev_files.get(name, {})
        prev_ver = int(prev_entry.get("version", 0))
        version = prev_ver if prev_entry.get("sha256") == sha and prev_ver > 0 else prev_ver + 1
        shutil.copy2(src, OUT_DIR / name)
        new_files[name] = {
            "url": name,
            "sha256": sha,
            "version": version,
            "minAppSchema": SCHEMA_VERSION,
        }

    holidays = _extract_holidays()
    if holidays is not None:
        h_bytes = json.dumps(holidays, ensure_ascii=False, indent=2).encode("utf-8")
        row_counts["holidays.json"] = _validate_file("holidays.json", holidays)
        sha = hashlib.sha256(h_bytes).hexdigest()
        prev_entry = prev_files.get("holidays.json", {})
        prev_ver = int(prev_entry.get("version", 0))
        version = prev_ver if prev_entry.get("sha256") == sha and prev_ver > 0 else prev_ver + 1
        (OUT_DIR / "holidays.json").write_bytes(h_bytes)
        new_files["holidays.json"] = {
            "url": "holidays.json",
            "sha256": sha,
            "version": version,
            "minAppSchema": SCHEMA_VERSION,
        }

    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    prev_data_ver = int(prev_manifest.get("dataVersion", 0))
    any_changed = set(new_files) != set(prev_files) or any(
        new_files[k]["sha256"] != prev_files.get(k, {}).get("sha256") for k in new_files
    )
    data_version = prev_data_ver + 1 if any_changed or prev_data_ver == 0 else prev_data_ver

    manifest = {
        "schemaVersion": SCHEMA_VERSION,
        "dataVersion": data_version,
        "generatedAt": now_iso,
        "files": new_files,
    }
    MANIFEST_PATH.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    added = sorted(set(new_files) - set(prev_files))
    removed = sorted(set(prev_files) - set(new_files))
    changed = sorted(
        k for k in set(new_files) & set(prev_files) if new_files[k]["sha256"] != prev_files[k].get("sha256")
    )
    print(f"Wrote {OUT_DIR} (dataVersion={data_version}, files={len(new_files)})")
    print(f"Added: {added or 'none'}")
    print(f"Removed: {removed or 'none'}")
    print(f"Changed: {changed or 'none'}")
    print("Row counts:", json.dumps(row_counts))


if __name__ == "__main__":
    main()
