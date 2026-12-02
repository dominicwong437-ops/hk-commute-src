#!/usr/bin/env python3
"""
Reads assets/hk_transit_db.bin, assets/hk_island_polygon.json, and
assets/restricted_zones.json to classify bus routes into:
  - h: cross-harbour (0/1) derived from consecutive stops changing between zone A and zone B
  - ha: harbourCrossAfterStopPos (index of first stop whose zone differs from previous stop's zone, or -1)
  - ap: airport (0/1)
  - bd: border (0/1)
Writes assets/route_flags.json and tools/route_flags_review.csv.
"""

import csv
import json
import math
import re
import gzip
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DB_PATH = ROOT / "assets" / "hk_transit_db.bin"
POLY_PATH = ROOT / "assets" / "hk_island_polygon.json"
ZONES_PATH = ROOT / "assets" / "restricted_zones.json"
OUT_JSON = ROOT / "assets" / "route_flags.json"
OUT_CSV = ROOT / "tools" / "route_flags_review.csv"

# Bus opCodes in TransitDatabase: kmb(0), ctb(1), lwb(3), kmbCtb(5), mtrBus(7), nlb(8)
BUS_OP_CODES = {0, 1, 3, 5, 7, 8}
KEPT_SUN_FERRY_GTFS_IDS = {
    "7005",
    "7006",
    "7015",
    "7019",
    "7020",
    "7000008",
    "7000009",
    "7000010",
}

AIRPORT_RE = re.compile(r"^(?:N?A\d+[A-Z]?|NA\d+[A-Z]?|E\d+[A-Z]?|N\d+[A-Z]?)$", re.IGNORECASE)
BORDER_RE = re.compile(r"^N?B\d+[A-Z]?$", re.IGNORECASE)


def point_in_polygon(lat: float, lng: float, poly: list[list[float]]) -> bool:
    inside = False
    n = len(poly)
    j = n - 1
    for i in range(n):
        yi, xi = poly[i]
        yj, xj = poly[j]
        if ((yi > lat) != (yj > lat)) and (
            lng < (xj - xi) * (lat - yi) / ((yj - yi) if (yj - yi) != 0 else 1e-12) + xi
        ):
            inside = not inside
        j = i
    return inside


def haversine_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    r = 6371000.0
    p1 = math.radians(lat1)
    p2 = math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lng2 - lng1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a))


def in_area(lat: float, lng: float, name_zh: str, name_en: str, area_cfg: dict) -> bool:
    for c in area_cfg.get("circles", []):
        if haversine_m(lat, lng, c["lat"], c["lng"]) <= c["radiusMeters"]:
            return True
    return False


def main() -> None:
    with open(POLY_PATH, "r", encoding="utf-8") as f:
        poly = json.load(f)["polygon"]
    with open(ZONES_PATH, "r", encoding="utf-8") as f:
        zones_cfg = json.load(f)

    airport_cfg = zones_cfg["airportArea"]
    border_cfg = zones_cfg["borderArea"]

    with open(DB_PATH, "rb") as f:
        db = json.loads(gzip.decompress(f.read()).decode("utf-8"))

    stops = db["stops"]
    routes = db["routes"]

    stop_zones = ["B" if point_in_polygon(s[3], s[4], poly) else "A" for s in stops]
    stop_in_ap = [in_area(s[3], s[4], s[1], s[2], airport_cfg) for s in stops]
    stop_in_bd = [in_area(s[3], s[4], s[1], s[2], border_cfg) for s in stops]

    flags = {}
    review_rows = []
    counts = {"total_bus": 0, "h": 0, "ap": 0, "bd": 0}

    for idx, r in enumerate(routes):
        op_code = int(r[0])
        if op_code == 10:
            gtfs_id = str(r[9] or "").strip() if len(r) > 9 else ""
            if gtfs_id not in KEPT_SUN_FERRY_GTFS_IDS:
                flags[str(idx)] = {"h": 0, "ap": 0, "bd": 0, "hd": 1}
            continue
        if op_code not in BUS_OP_CODES:
            continue
        counts["total_bus"] += 1
        route_no = str(r[1]).strip()
        orig_zh = str(r[3])
        dest_zh = str(r[5])
        stop_indices = [int(x) for x in r[7]]

        # Cross-harbour detection from stop coordinates
        h = 0
        ha = -1
        if len(stop_indices) >= 2:
            prev_z = stop_zones[stop_indices[0]]
            for pos in range(1, len(stop_indices)):
                z = stop_zones[stop_indices[pos]]
                if z != prev_z:
                    h = 1
                    ha = pos
                    break
                prev_z = z

        has_ap_stop = any(stop_in_ap[si] for si in stop_indices)
        has_bd_stop = any(stop_in_bd[si] for si in stop_indices)

        ap_num_match = bool(AIRPORT_RE.match(route_no))
        bd_num_match = bool(BORDER_RE.match(route_no))

        ap = 1 if (ap_num_match and has_ap_stop) else 0
        bd = 1 if (bd_num_match and has_bd_stop) else 0

        if h:
            counts["h"] += 1
        if ap:
            counts["ap"] += 1
        if bd:
            counts["bd"] += 1

        if h or ap or bd:
            entry = {"h": h, "ap": ap, "bd": bd}
            if ha != -1:
                entry["ha"] = ha
            flags[str(idx)] = entry

        # Disagreement check for review CSV
        if ap_num_match != has_ap_stop:
            reason = (
                "airport_num_no_stop" if ap_num_match else "airport_stop_no_num"
            )
            review_rows.append([idx, route_no, orig_zh, dest_zh, reason])
        if bd_num_match != has_bd_stop:
            reason = (
                "border_num_no_stop" if bd_num_match else "border_stop_no_num"
            )
            review_rows.append([idx, route_no, orig_zh, dest_zh, reason])

    with open(OUT_JSON, "w", encoding="utf-8") as f:
        json.dump({"version": 1, "flags": flags}, f, separators=(",", ":"))

    with open(OUT_CSV, "w", encoding="utf-8", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["route_idx", "route_no", "origin", "destination", "reason"])
        writer.writerows(review_rows)

    print(f"Total bus routes: {counts['total_bus']}")
    print(f"Cross-harbour (h=1): {counts['h']}")
    print(f"Airport (ap=1): {counts['ap']}")
    print(f"Border (bd=1): {counts['bd']}")
    print(f"Review disagreements: {len(review_rows)} -> {OUT_CSV}")


if __name__ == "__main__":
    main()
