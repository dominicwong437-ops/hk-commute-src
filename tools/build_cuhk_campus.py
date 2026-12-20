#!/usr/bin/env python3
"""RETIRED: Extract the CUHK campus boundary polygon from an HK OSM PBF into assets/cuhk_campus.json.

RETIRED: This script's output schema (v/osm_id/name/area_km2/buffer_m/"polygon") is
out of sync with assets/cuhk_campus.json (which contains only "polygons" with 6 rings).
The shipped asset's provenance is unverified, this generator cannot reproduce it, and
the HK OSM PBF is not in the repo. Do not run this CLI; it fails closed with exit code 2.
Helper functions remain importable for existing tests.

Original behavior:
Finds the main OSM area (way/relation) named 香港中文大學 / The Chinese University
of Hong Kong with landuse=university or amenity=university, picks the largest
outer ring, simplifies closed-ring vertices with Douglas-Peucker if > MAX_VERTICES,
and writes `[lat, lng]` pairs to `assets/cuhk_campus.json`.
"""

from __future__ import annotations

import argparse
import json
import math
import pathlib
import sys
from typing import Sequence

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_PBF = pathlib.Path("/tmp/hong-kong-latest.osm.pbf")
DEFAULT_OUT = ROOT / "assets" / "cuhk_campus.json"
MAX_VERTICES = 200


def polygon_area_km2(ring: Sequence[tuple[float, float]]) -> float:
    if len(ring) < 3:
        return 0.0
    lat0 = sum(p[0] for p in ring) / len(ring)
    coslat = math.cos(math.radians(lat0))
    pts = [(p[1] * 111320.0 * coslat, p[0] * 111320.0) for p in ring]
    s = 0.0
    for i in range(len(pts)):
        x1, y1 = pts[i]
        x2, y2 = pts[(i + 1) % len(pts)]
        s += x1 * y2 - x2 * y1
    return abs(s) / 2.0 / 1e6


def _perp_dist_deg(
    pt: tuple[float, float],
    a: tuple[float, float],
    b: tuple[float, float],
) -> float:
    dx, dy = b[0] - a[0], b[1] - a[1]
    if dx == 0.0 and dy == 0.0:
        return math.hypot(pt[0] - a[0], pt[1] - a[1])
    t = max(0.0, min(1.0, ((pt[0] - a[0]) * dx + (pt[1] - a[1]) * dy) / (dx * dx + dy * dy)))
    return math.hypot(pt[0] - (a[0] + t * dx), pt[1] - (a[1] + t * dy))


def _rdp(pts: Sequence[tuple[float, float]], eps: float) -> list[tuple[float, float]]:
    if len(pts) <= 2:
        return list(pts)
    a, b = pts[0], pts[-1]
    best_i, best_d = 0, -1.0
    for i in range(1, len(pts) - 1):
        d = _perp_dist_deg(pts[i], a, b)
        if d > best_d:
            best_i, best_d = i, d
    if best_d > eps:
        left = _rdp(pts[: best_i + 1], eps)
        right = _rdp(pts[best_i:], eps)
        return left[:-1] + right
    return [a, b]


def simplify_ring(
    ring: Sequence[tuple[float, float]],
    max_vertices: int = MAX_VERTICES,
) -> list[tuple[float, float]]:
    pts = list(ring)
    if pts and pts[0] == pts[-1]:
        pts = pts[:-1]
    if len(pts) <= max_vertices:
        return pts
    closed = pts + [pts[0]]
    lo, hi = 0.0, 0.01
    for _ in range(30):
        mid = (lo + hi) / 2.0
        cand = _rdp(closed, mid)[:-1]
        if len(cand) <= max_vertices:
            hi = mid
        else:
            lo = mid
    res = _rdp(closed, hi)[:-1]
    if len(res) > max_vertices:
        step = len(res) / max_vertices
        res = [res[int(i * step)] for i in range(max_vertices)]
    return res


def extract_cuhk_outer_ring(pbf_path: pathlib.Path) -> tuple[int, str, list[tuple[float, float]]]:
    import osmium

    candidates: list[tuple[float, int, str, list[tuple[float, float]]]] = []

    class Handler(osmium.SimpleHandler):
        def area(self, a):
            name = a.tags.get("name", "") or a.tags.get("name:zh", "") or a.tags.get("name:en", "")
            lu = a.tags.get("landuse", "")
            am = a.tags.get("amenity", "")
            if ("中文大學" in name or "Chinese University" in name) and (
                "university" in lu or "university" in am
            ):
                for outer in a.outer_rings():
                    pts = [(round(n.lat, 6), round(n.lon, 6)) for n in outer]
                    if pts and pts[0] == pts[-1]:
                        pts = pts[:-1]
                    if len(pts) >= 3:
                        candidates.append((polygon_area_km2(pts), a.orig_id(), name, pts))

    Handler().apply_file(str(pbf_path), locations=True)
    if not candidates:
        raise RuntimeError(f"No CUHK university polygon found in {pbf_path}")
    candidates.sort(key=lambda x: x[0], reverse=True)
    _, oid, name, best_ring = candidates[0]
    return oid, name, simplify_ring(best_ring)


def build_cuhk_campus_json(pbf_path: pathlib.Path, out_path: pathlib.Path) -> dict:
    oid, name, ring = extract_cuhk_outer_ring(pbf_path)
    area_km2 = polygon_area_km2(ring)
    payload = {
        "v": 1,
        "osm_id": oid,
        "name": name,
        "area_km2": round(area_km2, 4),
        "buffer_m": 30.0,
        "polygon": [[lat, lng] for lat, lng in ring],
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return payload


def main() -> None:
    print(
        "RETIRED: tools/build_cuhk_campus.py is retired because its output schema "
        "(v/osm_id/name/area_km2/buffer_m/\"polygon\") is out of sync with "
        "assets/cuhk_campus.json (\"polygons\", 6 rings), the asset's provenance is "
        "unverified, this generator cannot reproduce it, and the PBF is not in the repo.",
        file=sys.stderr,
    )
    sys.exit(2)


if __name__ == "__main__":
    main()
