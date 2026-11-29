#!/usr/bin/env python3
"""Build bundled assets/hk_places.json from local open/bundled datasets.

Sources:
- assets/hk_landmarks.json (curated HK landmarks & estates)
- assets/mtr_exits_official.json (MTR official exits)
- assets/place_display_names.json (curated bilingual place display names)
- Optional local overrides/additions:
  - tools/data/datagovhk_places.json (DATA.GOV.HK open datasets, CC-BY-4.0 / OGL)
  - tools/data/osm_hk_places.json (OpenStreetMap extract, ODbL)

Note: External network datasets (DATA.GOV.HK / OSM) are NOT fetched
automatically here; place any downloaded extracts at the paths above if
available.
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets"
OUT_PATH = ASSETS / "hk_places.json"

# Hong Kong bounding box
LAT_MIN, LAT_MAX = 22.13, 22.58
LNG_MIN, LNG_MAX = 113.82, 114.45

SCHEMA_VERSION = 1
MIN_APP_VERSION = "1.0.0"


def in_hk_bbox(lat: float, lng: float) -> bool:
    return LAT_MIN <= lat <= LAT_MAX and LNG_MIN <= lng <= LNG_MAX


def load_json(path: Path):
    if not path.exists():
        return None
    with path.open("r", encoding="utf-8") as f:
        return json.load(f)


def add_record(
    records: dict[str, dict],
    *,
    pid: str,
    zh: str,
    en: str,
    lat: float,
    lng: float,
    ptype: str,
    aliases: list[str] | None = None,
) -> None:
    zh = (zh or "").strip()
    en = (en or "").strip()
    if not zh and not en:
        return
    if not in_hk_bbox(lat, lng):
        return
    if pid in records:
        return
    rec: dict = {
        "id": pid,
        "zh": zh,
        "en": en,
        "lat": round(lat, 6),
        "lng": round(lng, 6),
        "type": ptype,
    }
    if aliases:
        clean_aliases = [a.strip() for a in aliases if a and a.strip()]
        if clean_aliases:
            rec["aliases"] = clean_aliases
    records[pid] = rec


def main() -> int:
    old_data = load_json(OUT_PATH)
    old_ids = (
        {p["id"] for p in old_data.get("places", []) if "id" in p}
        if isinstance(old_data, dict)
        else set()
    )

    records: dict[str, dict] = {}

    # 1. hk_landmarks.json
    landmarks = load_json(ASSETS / "hk_landmarks.json") or []
    if isinstance(landmarks, dict):
        landmarks = landmarks.get("landmarks", [])
    for i, item in enumerate(landmarks):
        if not isinstance(item, dict):
            continue
        lat = item.get("lat")
        lng = item.get("lng")
        if not isinstance(lat, (int, float)) or not isinstance(lng, (int, float)):
            continue
        add_record(
            records,
            pid=str(item.get("id") or f"lm_{i}"),
            zh=str(item.get("zh") or item.get("nameZh") or ""),
            en=str(item.get("en") or item.get("nameEn") or ""),
            lat=float(lat),
            lng=float(lng),
            ptype=str(item.get("type") or item.get("category") or "landmark"),
            aliases=item.get("aliases") if isinstance(item.get("aliases"), list) else None,
        )

    # 2. mtr_exits_official.json
    mtr_exits = load_json(ASSETS / "mtr_exits_official.json") or []
    if isinstance(mtr_exits, dict):
        mtr_exits = mtr_exits.get("exits", [])
    for i, item in enumerate(mtr_exits):
        if not isinstance(item, dict):
            continue
        lat = item.get("lat")
        lng = item.get("lng")
        if not isinstance(lat, (int, float)) or not isinstance(lng, (int, float)):
            continue
        station_zh = str(item.get("stationZh") or item.get("station_zh") or "")
        station_en = str(item.get("stationEn") or item.get("station_en") or "")
        exit_code = str(item.get("exit") or item.get("code") or "")
        zh = f"{station_zh}站 {exit_code}出口".strip() if station_zh else str(item.get("zh") or "")
        en = f"{station_en} Station Exit {exit_code}".strip() if station_en else str(item.get("en") or "")
        add_record(
            records,
            pid=str(item.get("id") or f"mtr_exit_{i}"),
            zh=zh,
            en=en,
            lat=float(lat),
            lng=float(lng),
            ptype="mtr_exit",
        )

    # 3. place_display_names.json
    display_names = load_json(ASSETS / "place_display_names.json") or {}
    if isinstance(display_names, list):
        for i, item in enumerate(display_names):
            if not isinstance(item, dict):
                continue
            lat = item.get("lat")
            lng = item.get("lng")
            if not isinstance(lat, (int, float)) or not isinstance(lng, (int, float)):
                continue
            add_record(
                records,
                pid=str(item.get("id") or f"pdn_{i}"),
                zh=str(item.get("zh") or item.get("nameZh") or ""),
                en=str(item.get("en") or item.get("nameEn") or ""),
                lat=float(lat),
                lng=float(lng),
                ptype=str(item.get("type") or "landmark"),
            )

    # 4. Optional external open-data extracts (stubbed paths)
    for ext_name, default_type in [
        ("datagovhk_places.json", "facility"),
        ("osm_hk_places.json", "landmark"),
    ]:
        ext_path = ROOT / "tools" / "data" / ext_name
        ext_data = load_json(ext_path)
        if isinstance(ext_data, dict) and isinstance(ext_data.get("elements"), list):
            for el in ext_data["elements"]:
                if not isinstance(el, dict):
                    continue
                tags = el.get("tags")
                if not isinstance(tags, dict):
                    continue
                lat = el.get("lat") or (el.get("center") or {}).get("lat")
                lng = el.get("lon") or (el.get("center") or {}).get("lon")
                if not isinstance(lat, (int, float)) or not isinstance(lng, (int, float)):
                    continue
                zh = str(tags.get("name:zh") or tags.get("name:zh-Hant") or tags.get("name") or "").strip()
                en = str(tags.get("name:en") or "").strip()
                ptype = str(
                    tags.get("amenity")
                    or tags.get("shop")
                    or tags.get("tourism")
                    or tags.get("leisure")
                    or tags.get("landuse")
                    or default_type
                )
                add_record(
                    records,
                    pid=f"osm_{el.get('type', 'n')}_{el.get('id')}",
                    zh=zh,
                    en=en,
                    lat=float(lat),
                    lng=float(lng),
                    ptype=ptype,
                )
        elif isinstance(ext_data, list):
            for i, item in enumerate(ext_data):
                if not isinstance(item, dict):
                    continue
                lat = item.get("lat")
                lng = item.get("lng")
                if not isinstance(lat, (int, float)) or not isinstance(lng, (int, float)):
                    continue
                add_record(
                    records,
                    pid=str(item.get("id") or f"{ext_name}_{i}"),
                    zh=str(item.get("zh") or ""),
                    en=str(item.get("en") or ""),
                    lat=float(lat),
                    lng=float(lng),
                    ptype=str(item.get("type") or default_type),
                    aliases=item.get("aliases") if isinstance(item.get("aliases"), list) else None,
                )

    places = list(records.values())
    payload = {
        "schemaVersion": SCHEMA_VERSION,
        "minAppVersion": MIN_APP_VERSION,
        "places": places,
    }

    with OUT_PATH.open("w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, separators=(",", ":"))

    old_map = (
        {p["id"]: p for p in old_data.get("places", []) if "id" in p}
        if isinstance(old_data, dict)
        else {}
    )
    new_ids = set(records.keys())
    added = len(new_ids - old_ids)
    removed = len(old_ids - new_ids)
    changed = sum(
        1 for pid in (new_ids & old_ids) if records[pid] != old_map.get(pid)
    )

    type_counts: dict[str, int] = {}
    for p in places:
        t = p.get("type", "unknown")
        type_counts[t] = type_counts.get(t, 0) + 1

    diff_path = ROOT / "tools" / "data" / "last_diff.md"
    diff_path.parent.mkdir(parents=True, exist_ok=True)
    with diff_path.open("w", encoding="utf-8") as df:
        df.write("# hk_places.json Build Diff Report\n\n")
        df.write(f"- **Total places**: {len(places)}\n")
        df.write(f"- **Added**: +{added}\n")
        df.write(f"- **Removed**: -{removed}\n")
        df.write(f"- **Changed**: ~{changed}\n\n")
        df.write("## Per-Type Counts\n\n")
        for t, c in sorted(type_counts.items()):
            df.write(f"- `{t}`: {c}\n")

    size_bytes = OUT_PATH.stat().st_size
    print(
        f"Wrote {OUT_PATH.relative_to(ROOT)}: {len(places)} places, "
        f"{size_bytes} bytes ({size_bytes / 1024:.1f} KB). "
        f"Diff: +{added} / -{removed} / ~{changed}. Types: {type_counts}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
