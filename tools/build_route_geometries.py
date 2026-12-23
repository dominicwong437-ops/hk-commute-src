#!/usr/bin/env python3
"""Build deterministic route_geometries.bin by overlaying upstream GeoJSON onto base."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
import math
import pathlib
from typing import Sequence

import numpy as np

HK_LAT_MIN, HK_LAT_MAX = 22.13, 22.58
HK_LNG_MIN, HK_LNG_MAX = 113.82, 114.45
METERS_PER_DEG_LAT = 111320.0
DEFAULT_SIMPLIFY_TOLERANCE_M = 5.0
DEFAULT_ENDPOINT_GUARD_M = 500.0


def haversine_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    p1 = math.radians(lat1)
    p2 = math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lng2 - lng1)
    a = math.sin(dp / 2.0) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2.0) ** 2
    return 2.0 * 6371000.0 * math.asin(math.sqrt(min(1.0, a)))


def parse_route_key(key: str) -> tuple[str, str, str, str]:
    """Return (opCode, bound, serviceType, gtfsId), tolerating '|' inside routeNo."""
    parts = key.split("|")
    if len(parts) < 5:
        raise ValueError(f"Invalid route key (expected >=5 '|' parts): {key!r}")
    return parts[0], parts[-3], parts[-2], parts[-1]


def _perp_distance_m(
    p: tuple[float, float],
    a: tuple[float, float],
    b: tuple[float, float],
    cos_lat: float,
) -> float:
    m_per_deg_lng = METERS_PER_DEG_LAT * cos_lat
    px = (p[1] - a[1]) * m_per_deg_lng
    py = (p[0] - a[0]) * METERS_PER_DEG_LAT
    bx = (b[1] - a[1]) * m_per_deg_lng
    by = (b[0] - a[0]) * METERS_PER_DEG_LAT
    len_sq = bx * bx + by * by
    if len_sq <= 1e-9:
        return math.hypot(px, py)
    t = max(0.0, min(1.0, (px * bx + py * by) / len_sq))
    return math.hypot(px - t * bx, py - t * by)


def simplify_douglas_peucker(
    points: Sequence[Sequence[float]],
    tolerance_m: float = DEFAULT_SIMPLIFY_TOLERANCE_M,
) -> list[list[float]]:
    """Iterative Douglas-Peucker simplification keeping exact start/end and >=2 points."""
    n = len(points)
    if n <= 2 or tolerance_m <= 0.0:
        return [[round(float(p[0]), 5), round(float(p[1]), 5)] for p in points]

    pts = np.asarray(points, dtype=np.float64)[:, :2]
    cos_lat = math.cos(math.radians(float(pts[0, 0])))
    m_per_deg_lng = METERS_PER_DEG_LAT * cos_lat
    # Project once to local meters relative to start point
    xs = (pts[:, 1] - pts[0, 1]) * m_per_deg_lng
    ys = (pts[:, 0] - pts[0, 0]) * METERS_PER_DEG_LAT

    keep = np.zeros(n, dtype=bool)
    keep[0] = True
    keep[n - 1] = True

    tol_sq = tolerance_m * tolerance_m
    stack = [(0, n - 1)]
    while stack:
        start, end = stack.pop()
        if end - start <= 1:
            continue
        ax, ay = xs[start], ys[start]
        bx, by = xs[end] - ax, ys[end] - ay
        px = xs[start + 1 : end] - ax
        py = ys[start + 1 : end] - ay
        len_sq = bx * bx + by * by
        if len_sq <= 1e-9:
            d_sq = px * px + py * py
        else:
            t = np.clip((px * bx + py * by) / len_sq, 0.0, 1.0)
            dx = px - t * bx
            dy = py - t * by
            d_sq = dx * dx + dy * dy
        rel_idx = int(np.argmax(d_sq))
        if d_sq[rel_idx] > tol_sq:
            max_idx = start + 1 + rel_idx
            keep[max_idx] = True
            stack.append((start, max_idx))
            stack.append((max_idx, end))

    kept = pts[keep]
    result = [[round(float(lat), 5), round(float(lng), 5)] for lat, lng in kept]
    if len(result) < 2:
        return [
            [round(float(pts[0, 0]), 5), round(float(pts[0, 1]), 5)],
            [round(float(pts[-1, 0]), 5), round(float(pts[-1, 1]), 5)],
        ]
    return result


def extract_geojson_coords(path: pathlib.Path) -> list[list[float]]:
    """Extract [lat, lng] coordinates from a GeoJSON FeatureCollection file."""
    data = json.loads(path.read_text(encoding="utf-8"))
    pts: list[list[float]] = []
    for feat in data.get("features", []):
        geom = feat.get("geometry") or {}
        gtype = geom.get("type")
        coords = geom.get("coordinates") or []
        if gtype == "LineString":
            for c in coords:
                if len(c) >= 2:
                    pts.append([float(c[1]), float(c[0])])
        elif gtype == "MultiLineString":
            for line in coords:
                for c in line:
                    if len(c) >= 2:
                        pts.append([float(c[1]), float(c[0])])
    return pts


def in_hk_bounds(lat: float, lng: float) -> bool:
    return HK_LAT_MIN <= lat <= HK_LAT_MAX and HK_LNG_MIN <= lng <= HK_LNG_MAX


def load_gzip_json(path: pathlib.Path) -> object:
    return json.loads(gzip.decompress(path.read_bytes()).decode("utf-8"))


def write_deterministic_gzip_json(path: pathlib.Path, obj: object) -> bytes:
    payload = json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=buf, mtime=0) as gz:
        gz.write(payload)
    out_bytes = buf.getvalue()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(out_bytes)
    return out_bytes


def build_route_geometries(
    upstream_dir: pathlib.Path,
    base_data: dict[str, list[list[float]]],
    db_data: dict | None = None,
    simplify_tolerance_m: float = DEFAULT_SIMPLIFY_TOLERANCE_M,
    endpoint_guard_m: float = DEFAULT_ENDPOINT_GUARD_M,
) -> tuple[dict[str, list[list[float]]], dict]:
    """Overlay upstream GeoJSON onto base geometries, returning (result, stats)."""
    result: dict[str, list[list[float]]] = {}
    overlaid: list[str] = []
    kept_base: list[str] = []
    endpoint_guarded: list[str] = []
    added_keys: list[str] = []

    raw_cache: dict[str, list[list[float]]] = {}

    def get_upstream(gtfs_id: str, bound: str) -> list[list[float]] | None:
        fname = f"{gtfs_id}-{bound}.json"
        if fname in raw_cache:
            return raw_cache[fname]
        fpath = upstream_dir / fname
        if not fpath.is_file():
            return None
        pts = extract_geojson_coords(fpath)
        if len(pts) < 2:
            return None
        raw_cache[fname] = pts
        return pts

    for key, base_pts in base_data.items():
        _, bound, _, gtfs_id = parse_route_key(key)
        up_pts = get_upstream(gtfs_id, bound)
        if up_pts is None:
            result[key] = base_pts
            kept_base.append(key)
            continue

        start_d = haversine_m(base_pts[0][0], base_pts[0][1], up_pts[0][0], up_pts[0][1])
        end_d = haversine_m(base_pts[-1][0], base_pts[-1][1], up_pts[-1][0], up_pts[-1][1])
        if start_d > endpoint_guard_m or end_d > endpoint_guard_m:
            result[key] = base_pts
            endpoint_guarded.append(key)
            continue

        result[key] = simplify_douglas_peucker(up_pts, simplify_tolerance_m)
        overlaid.append(key)

    if db_data is not None:
        for r in db_data.get("routes", []):
            if not isinstance(r, list) or len(r) < 10:
                continue
            key = f"{r[0]}|{r[1]}|{r[2]}|{r[3]}|{r[9]}"
            if key in result:
                continue
            up_pts = get_upstream(str(r[9]), str(r[2]))
            if up_pts is None:
                continue
            result[key] = simplify_douglas_peucker(up_pts, simplify_tolerance_m)
            added_keys.append(key)

    sorted_result = {k: result[k] for k in sorted(result.keys())}
    stats = {
        "base_count": len(base_data),
        "output_count": len(sorted_result),
        "overlaid_count": len(overlaid),
        "kept_base_count": len(kept_base),
        "endpoint_guarded": sorted(endpoint_guarded),
        "added_keys": sorted(added_keys),
    }
    return sorted_result, stats


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build deterministic route_geometries.bin")
    parser.add_argument("--upstream-dir", required=True, type=pathlib.Path)
    parser.add_argument("--base", required=True, type=pathlib.Path)
    parser.add_argument("--db", required=False, type=pathlib.Path, default=None)
    parser.add_argument("--out", required=True, type=pathlib.Path)
    args = parser.parse_args(argv)

    base_data = load_gzip_json(args.base)
    assert isinstance(base_data, dict), "base must be a JSON object"
    db_data = load_gzip_json(args.db) if args.db is not None else None

    result, stats = build_route_geometries(args.upstream_dir, base_data, db_data)
    out_bytes = write_deterministic_gzip_json(args.out, result)
    sha = hashlib.sha256(out_bytes).hexdigest()

    print(
        json.dumps(
            {
                "out": str(args.out),
                "bytes": len(out_bytes),
                "sha256": sha,
                "base_count": stats["base_count"],
                "output_count": stats["output_count"],
                "overlaid_count": stats["overlaid_count"],
                "kept_base_count": stats["kept_base_count"],
                "endpoint_guarded_count": len(stats["endpoint_guarded"]),
                "endpoint_guarded": stats["endpoint_guarded"],
                "added_keys_count": len(stats["added_keys"]),
                "added_keys": stats["added_keys"],
            },
            ensure_ascii=False,
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
