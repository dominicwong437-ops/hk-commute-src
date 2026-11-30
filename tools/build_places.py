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


import math
import re

CJK_RE = re.compile(r"[\u4e00-\u9fff]")


def haversine_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    r = 6371000.0
    dlat = math.radians(lat2 - lat1)
    dlng = math.radians(lng2 - lng1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1))
        * math.cos(math.radians(lat2))
        * math.sin(dlng / 2) ** 2
    )
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a))


def map_osm_type(tags: dict) -> str:
    amenity = tags.get("amenity", "")
    shop = tags.get("shop", "")
    tourism = tags.get("tourism", "")
    leisure = tags.get("leisure", "")
    landuse = tags.get("landuse", "")
    place = tags.get("place", "")
    natural = tags.get("natural", "")
    historic = tags.get("historic", "")

    if natural == "peak":
        return "peak"
    if natural == "hill":
        return "hill"
    if natural == "beach":
        return "beach"
    if place in ("island", "islet"):
        return "island"
    if place == "village":
        return "village"
    if tourism == "viewpoint":
        return "viewpoint"
    if historic:
        return "historic"
    if amenity == "bank":
        return "bank"
    if amenity == "post_office":
        return "post_office"
    if amenity == "police":
        return "police"
    if amenity == "cinema":
        return "cinema"
    if amenity == "theatre":
        return "theatre"
    if amenity in ("restaurant", "fast_food", "food_court"):
        return "restaurant"
    if amenity == "cafe":
        return "cafe"
    if amenity == "place_of_worship":
        return "worship"
    if shop in ("mall", "department_store") or tags.get("building") == "commercial":
        return "mall"
    if amenity in ("school", "college", "university", "kindergarten") or "school" in amenity:
        return "school"
    if amenity in ("hospital", "clinic", "doctors"):
        return "hospital"
    if amenity == "library":
        return "library"
    if amenity == "marketplace" or shop == "supermarket":
        return "market"
    if amenity in ("community_centre", "social_centre", "social_facility"):
        return "community"
    if leisure in ("park", "garden", "playground", "dog_park"):
        return "park"
    if leisure in ("sports_centre", "stadium", "swimming_pool", "pitch", "fitness_centre"):
        return "sports"
    if tourism in ("attraction", "museum", "theme_park", "gallery"):
        return "attraction"
    if landuse == "residential" or tags.get("building") == "apartments":
        return "estate"
    if place in ("suburb", "neighbourhood", "quarter", "town", "city", "district"):
        return "area"
    return "poi"


def add_record(
    records: dict[str, dict],
    norm_index: dict[str, list[tuple[float, float]]],
    *,
    pid: str,
    zh: str,
    en: str,
    lat: float,
    lng: float,
    ptype: str,
    aliases: list[str] | None = None,
    require_zh: bool = False,
) -> None:
    zh = (zh or "").strip()
    en = (en or "").strip()
    if require_zh and not zh:
        return
    if not zh and not en:
        return
    if not in_hk_bbox(lat, lng):
        return
    if pid in records:
        return

    norm_zh = re.sub(r"\s+", "", zh).lower()
    if norm_zh:
        for ex_lat, ex_lng in norm_index.get(norm_zh, ()):
            if haversine_m(lat, lng, ex_lat, ex_lng) <= 50.0:
                return

    rec: dict = {
        "id": pid,
        "zh": zh,
        "lat": round(lat, 5),
        "lng": round(lng, 5),
        "type": ptype,
    }
    if en:
        rec["en"] = en
    alias_list = [a.strip() for a in (aliases or []) if a and a.strip()]
    if zh == "筆架山" and en == "Beacon Hill":
        if "畢架山" not in alias_list:
            alias_list.append("畢架山")
    if alias_list:
        rec["aliases"] = alias_list
    records[pid] = rec
    if norm_zh:
        norm_index.setdefault(norm_zh, []).append((lat, lng))


def main() -> int:
    old_data = load_json(OUT_PATH)
    old_ids = (
        {p["id"] for p in old_data.get("places", []) if "id" in p}
        if isinstance(old_data, dict)
        else set()
    )

    records: dict[str, dict] = {}
    norm_index: dict[str, list[tuple[float, float]]] = {}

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
            norm_index,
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
            norm_index,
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
                norm_index,
                pid=str(item.get("id") or f"pdn_{i}"),
                zh=str(item.get("zh") or item.get("nameZh") or ""),
                en=str(item.get("en") or item.get("nameEn") or ""),
                lat=float(lat),
                lng=float(lng),
                ptype=str(item.get("type") or "landmark"),
            )

    # 4. Optional external open-data extracts
    for ext_name, default_type in [
        ("datagovhk_places.json", "facility"),
        ("osm_hk_places.json", "area"),
        ("osm_hk_extra.json", "attraction"),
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
                raw_name = str(tags.get("name") or "").strip()
                zh = str(tags.get("name:zh") or tags.get("name:zh-Hant") or "").strip()
                if not zh and CJK_RE.search(raw_name):
                    zh = raw_name
                en = str(tags.get("name:en") or "").strip()
                ptype = map_osm_type(tags)
                if ptype == "estate" and not tags.get("place"):
                    combined = f"{zh} {en}"
                    if not re.search(
                        r"(苑|邨|花園|村|大廈|廣場|閣|居|園|軒|臺|台|樓|城|中心|豪庭|灣|峰|"
                        r"Court|Estate|Garden|Heights|Tower|Mansion|Villa|Plaza|House|Terrace|Lodge|Place|Park|Bay)\b",
                        combined,
                        re.IGNORECASE,
                    ):
                        continue
                add_record(
                    records,
                    norm_index,
                    pid=f"osm_{el.get('type', 'n')}_{el.get('id')}",
                    zh=zh,
                    en=en,
                    lat=float(lat),
                    lng=float(lng),
                    ptype=ptype,
                    require_zh=True,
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
                    norm_index,
                    pid=str(item.get("id") or f"{ext_name}_{i}"),
                    zh=str(item.get("zh") or ""),
                    en=str(item.get("en") or ""),
                    lat=float(lat),
                    lng=float(lng),
                    ptype=str(item.get("type") or default_type),
                    aliases=item.get("aliases") if isinstance(item.get("aliases"), list) else None,
                )

    # Optional manual extras (explicit lat/lng provided by user; never invented)
    extras_path = ROOT / "tools" / "data" / "place_extras.json"
    extras_data = load_json(extras_path)
    if isinstance(extras_data, list):
        for item in extras_data:
            if not isinstance(item, dict):
                continue
            lat = item.get("lat")
            lng = item.get("lng")
            zh = str(item.get("zh", "")).strip()
            pid = str(item.get("id", "")).strip()
            if not pid or not zh or lat is None or lng is None:
                continue
            add_record(
                records,
                norm_index,
                pid=pid,
                zh=zh,
                en=str(item.get("en", "")).strip(),
                lat=float(lat),
                lng=float(lng),
                ptype=str(item.get("type", "landmark")).strip() or "landmark",
                aliases=item.get("aliases") if isinstance(item.get("aliases"), list) else None,
            )

    # Apply curated aliases from tools/data/place_aliases.json
    aliases_path = ROOT / "tools" / "data" / "place_aliases.json"
    aliases_data = load_json(aliases_path)
    aliases_applied = 0
    aliases_missing: list[dict] = []
    if isinstance(aliases_data, list):
        for entry in aliases_data:
            if not isinstance(entry, dict):
                continue
            match = entry.get("match") or {}
            new_aliases = [str(a).strip() for a in (entry.get("aliases") or []) if str(a).strip()]
            if not isinstance(match, dict) or not new_aliases:
                continue
            m_id = match.get("id")
            m_zh = match.get("zh")
            m_en = match.get("en")
            matched_recs: list[dict] = []
            for rec in records.values():
                if m_id and rec.get("id") == m_id:
                    matched_recs.append(rec)
                elif m_zh and rec.get("zh") == m_zh:
                    matched_recs.append(rec)
                elif m_en and rec.get("en", "").lower() == str(m_en).lower():
                    matched_recs.append(rec)
            if not matched_recs:
                aliases_missing.append(match)
                continue
            for rec in matched_recs:
                existing = list(rec.get("aliases", []))
                for a in new_aliases:
                    if a not in existing:
                        existing.append(a)
                if existing:
                    rec["aliases"] = existing
            aliases_applied += 1
        print(f"Curated aliases applied: {aliases_applied} entries; missing base records ({len(aliases_missing)}): {aliases_missing}")

    places = list(records.values())
    payload = {
        "schemaVersion": SCHEMA_VERSION,
        "minAppVersion": MIN_APP_VERSION,
        "version": 6,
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
