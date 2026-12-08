#!/usr/bin/env python3
"""Offline shortest-path reconstruction on /tmp/ped_net/PedestrianRoute.geojson."""

from __future__ import annotations

import argparse
import heapq
import json
import math
import pathlib


def hav(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = math.radians(lat2 - lat1), math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--geojson", default="/tmp/ped_net/PedestrianRoute.geojson")
    ap.add_argument("--from-lat", type=float, required=True)
    ap.add_argument("--from-lng", type=float, required=True)
    ap.add_argument("--to-lat", type=float, required=True)
    ap.add_argument("--to-lng", type=float, required=True)
    args = ap.parse_args()

    gj = json.loads(pathlib.Path(args.geojson).read_text(encoding="utf-8"))
    adj: dict[tuple[float, float], list[tuple[tuple[float, float], float, str]]] = {}
    nodes: list[tuple[float, float]] = []
    seen: set[tuple[float, float]] = set()

    # Bounding box filter around endpoints (+-0.015 deg ~1.5km) for fast query
    min_lat = min(args.from_lat, args.to_lat) - 0.015
    max_lat = max(args.from_lat, args.to_lat) + 0.015
    min_lng = min(args.from_lng, args.to_lng) - 0.015
    max_lng = max(args.from_lng, args.to_lng) + 0.015

    for feat in gj["features"]:
        geom = feat["geometry"]
        coords = geom["coordinates"][0] if geom["type"] == "MultiLineString" else geom["coordinates"]
        if len(coords) < 2:
            continue
        p0, p1 = coords[0], coords[-1]
        if not (min_lat <= p0[1] <= max_lat and min_lng <= p0[0] <= max_lng):
            continue
        u = (round(p0[1], 6), round(p0[0], 6))
        v = (round(p1[1], 6), round(p1[0], 6))
        w = sum(hav(coords[i][1], coords[i][0], coords[i + 1][1], coords[i + 1][0]) for i in range(len(coords) - 1))
        ftype = str(feat["properties"].get("FeatureType", ""))
        adj.setdefault(u, []).append((v, w, ftype))
        adj.setdefault(v, []).append((u, w, ftype))
        for pt in (u, v):
            if pt not in seen:
                seen.add(pt)
                nodes.append(pt)

    src = min(nodes, key=lambda n: hav(args.from_lat, args.from_lng, n[0], n[1]))
    dst = min(nodes, key=lambda n: hav(args.to_lat, args.to_lng, n[0], n[1]))

    dist = {src: 0.0}
    prev: dict[tuple[float, float], tuple[tuple[float, float], str]] = {}
    pq = [(0.0, src)]
    while pq:
        d, u = heapq.heappop(pq)
        if u == dst:
            break
        if d > dist.get(u, 1e18):
            continue
        for v, w, ftype in adj.get(u, []):
            nd = d + w
            if nd < dist.get(v, 1e18):
                dist[v] = nd
                prev[v] = (u, ftype)
                heapq.heappush(pq, (nd, v))

    if dst not in dist:
        print("NO_PATH")
        return 1

    ftypes: dict[str, int] = {}
    cur = dst
    edges = 0
    while cur in prev:
        p, ft = prev[cur]
        ftypes[ft] = ftypes.get(ft, 0) + 1
        edges += 1
        cur = p
    print(f"offline_len={dist[dst]:.1f}m edges={edges} src_snap={hav(args.from_lat, args.from_lng, src[0], src[1]):.1f}m dst_snap={hav(args.to_lat, args.to_lng, dst[0], dst[1]):.1f}m ftypes={ftypes}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
