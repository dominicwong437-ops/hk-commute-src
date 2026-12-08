#!/usr/bin/env python3
"""Deterministic sampler comparing walk_matrix.bin vs LandsD PedRoute (tm=1 & tm=3).

Usage:
  python3 tools/walk_sample_compare.py --out /tmp/walk_sample_60_30.csv
"""

from __future__ import annotations

import argparse
import csv
import gzip
import json
import math
import pathlib
import random
import struct
import time
import urllib.request
from typing import Any


def hav(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = math.radians(lat2 - lat1), math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a))


def ped(lat1: float, lng1: float, lat2: float, lng2: float, tm: int) -> float | None:
    url = (
        f"https://mapapi.hkmapservice.gov.hk/PedRoute/NAServer/route/solve"
        f"?stops={lng1},{lat1};{lng2},{lat2}&f=json&travelMode={tm}&returnZ=true&outSR=4326"
    )
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "hk-commute-sample/1.0"})
        j = json.loads(urllib.request.urlopen(req, timeout=10).read().decode("utf-8"))
        if "routes" in j and j["routes"].get("features"):
            return float(j["routes"]["features"][0]["attributes"]["Total_Length"])
    except Exception:
        pass
    return None


def load_pools(matrix_path: pathlib.Path, db_path: pathlib.Path) -> dict[str, list[tuple[Any, ...]]]:
    raw = gzip.decompress(matrix_path.read_bytes())
    hl = struct.unpack_from("<I", raw, 4)[0]
    h = json.loads(raw[8 : 8 + hl])
    stops, origins = h["stops"], h["origins"]
    pos = 8 + hl
    pc = struct.unpack_from("<I", raw, pos)[0]
    pos += 4
    # WMB2 stopPairs key encoding: (lo << 15) | hi (walk_matrix.dart:574)
    sp = dict(struct.unpack_from("<IH", raw, pos + i * 6) for i in range(pc))
    db = json.loads(gzip.open(db_path, "rb").read().decode("utf-8"))
    sc = {s[0]: (s[3], s[4]) for s in db["stops"]}

    bus_bus, exit_stop, pier_mtr, mtr_stop = [], [], [], []
    for pk, dests in h["places"].items():
        if pk not in origins:
            continue
        plat, plng = origins[pk]
        for si, m in dests:
            sid = stops[si]
            if sid not in sc:
                continue
            st = hav(plat, plng, *sc[sid])
            if not (150 <= st <= 1200):
                continue
            if pk.startswith("exit:"):
                exit_stop.append(("exit->stop", pk, sid, plat, plng, *sc[sid], st, m))
            elif pk.startswith("mtr:"):
                if sid.startswith("FERRY_"):
                    pier_mtr.append(("pier->MTR", pk, sid, plat, plng, *sc[sid], st, m))
                else:
                    mtr_stop.append(("mtr->stop", pk, sid, plat, plng, *sc[sid], st, m))

    for k, m in sorted(sp.items()):
        a, b = k >> 15, k & 0x7FFF
        if a >= len(stops) or b >= len(stops):
            continue
        s1, s2 = stops[a], stops[b]
        if s1 in sc and s2 in sc:
            st = hav(*sc[s1], *sc[s2])
            if 150 <= st <= 1200:
                bus_bus.append(("bus->bus", s1, s2, *sc[s1], *sc[s2], st, m))

    return {
        "bus->bus": bus_bus,
        "exit->stop": sorted(exit_stop),
        "pier->MTR": sorted(pier_mtr),
        "mtr->stop": sorted(mtr_stop),
    }


def draw_sample(pools: dict[str, list[tuple[Any, ...]]], seed: int, counts: tuple[int, int, int, int], exclude: set[tuple[str, str]]) -> list[tuple[Any, ...]]:
    rng = random.Random(seed)
    keys = ("bus->bus", "exit->stop", "pier->MTR", "mtr->stop")
    out: list[tuple[Any, ...]] = []
    for k, cnt in zip(keys, counts):
        avail = [x for x in pools[k] if (x[1], x[2]) not in exclude]
        out.extend(rng.sample(avail, min(cnt, len(avail))))
    return out


def classify_cause(kind: str, st: float, mat: int, tm1: float) -> str:
    if mat == max(1, round(st * 1.3)):
        return "guard_1.3x"
    if kind == "bus->bus":
        return "stopPairs_vs_api"
    if kind in ("pier->MTR", "mtr->stop"):
        return "footbridge_vs_street_or_exit"
    return "network_or_snap"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--matrix", default="assets/walk_matrix.bin")
    ap.add_argument("--db", default="assets/hk_transit_db.bin")
    ap.add_argument("--out", default="/tmp/walk_sample_60_30.csv")
    ap.add_argument("--sleep", type=float, default=0.5)
    args = ap.parse_args()

    pools = load_pools(pathlib.Path(args.matrix), pathlib.Path(args.db))
    s60 = draw_sample(pools, seed=77, counts=(15, 15, 15, 15), exclude=set())
    s60_keys = {(x[1], x[2]) for x in s60}
    h30 = draw_sample(pools, seed=2026, counts=(8, 8, 6, 8), exclude=s60_keys)

    rows = []
    for set_name, ds in [("sample_60", s60), ("holdout_30", h30)]:
        r1_list, r3_list = [], []
        out1, out3, implausible = 0, 0, 0
        for kind, a, b, la1, ln1, la2, ln2, st, mat in ds:
            v1 = ped(la1, ln1, la2, ln2, 1)
            time.sleep(args.sleep)
            v3 = ped(la1, ln1, la2, ln2, 3)
            time.sleep(args.sleep)
            if v1 and v3 and mat > 0:
                rt1 = max(mat / v1, v1 / mat)
                rt3 = max(mat / v3, v3 / mat)
                r1_list.append(rt1)
                r3_list.append(rt3)
                if rt1 > 1.5:
                    out1 += 1
                if rt3 > 1.5:
                    out3 += 1
                if v1 < st * 0.99:
                    implausible += 1
                direction = "matrix_longer" if mat > v1 else ("api_longer" if v1 > mat else "equal")
                cause = classify_cause(kind, st, mat, v1) if rt1 > 1.5 else "ok"
                rows.append({
                    "set": set_name,
                    "kind": kind,
                    "from_id": a,
                    "to_id": b,
                    "straight_m": f"{st:.1f}",
                    "matrix_m": mat,
                    "tm1_m": f"{v1:.1f}",
                    "tm3_m": f"{v3:.1f}",
                    "ratio_tm1": f"{rt1:.2f}",
                    "ratio_tm3": f"{rt3:.2f}",
                    "direction": direction,
                    "cause": cause,
                })
        r1_list.sort()
        r3_list.sort()
        n = len(r1_list)
        print(
            f"{set_name} (n={n}): tm=3 median={r3_list[n//2]:.2f}x p90={r3_list[int(n*0.9)]:.2f}x >1.5x={out3} | "
            f"tm=1 median={r1_list[n//2]:.2f}x p90={r1_list[int(n*0.9)]:.2f}x >1.5x={out1} | implausible={implausible}"
        )

    out_p = pathlib.Path(args.out)
    out_p.parent.mkdir(parents=True, exist_ok=True)
    with open(out_p, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)
    print(f"Wrote {len(rows)} rows to {out_p}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
