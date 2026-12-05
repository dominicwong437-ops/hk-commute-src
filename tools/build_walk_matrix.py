#!/usr/bin/env python3
"""Precompute real OSM walking distances (hk_places -> nearest stops/MTR exits) via OSRM.

Usage (runs on a PC with Docker):
  python3 tools/build_walk_matrix.py --workdir /tmp/walk_matrix_work
"""

from __future__ import annotations

import argparse
import collections
import datetime as dt
import gzip
import hashlib
import http.client
import json
import math
import pathlib
import re
import subprocess
import time
import urllib.request
from typing import Callable, Iterable, Sequence

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_PLACES = ROOT / "assets" / "hk_places.json"
DEFAULT_DB = ROOT / "assets" / "hk_transit_db.bin"
DEFAULT_EXITS = ROOT / "assets" / "mtr_exits_official.json"
DEFAULT_WIDE_ACCESS = ROOT / "assets" / "dest_wide_access.json"
DEFAULT_OUT = ROOT / "assets" / "walk_matrix.bin"
GEOFABRIK_HK_URL = "https://download.geofabrik.de/asia/china/hong-kong-latest.osm.pbf"
DEFAULT_OSRM_IMAGES = (
    "ghcr.io/project-osrm/osrm-backend:latest",
    "osrm/osrm-backend:latest",
)

CELL_DEG = 0.015  # ~1.6 km spatial grid cell
MAX_STRAIGHT_M = 1500.0
MAX_CANDIDATES_PER_PLACE = 8
MAX_MTR_STRAIGHT_M = 1200.0
MAX_MTR_STATIONS_PER_PLACE = 2
MAX_ROAD_TO_STRAIGHT_RATIO = 6.0
# MTR station / exit origins (keys "mtr:<code>", "exit:<id>"): ALL stops within
# 1000 m straight-line, kept when the real foot distance is <= 3000 m.
STATION_ORIGIN_STRAIGHT_M = 1000.0
STATION_ORIGIN_MAX_ROAD_M = 3000.0
CUHK_ORIGIN_STRAIGHT_M = 3000.0
CUHK_ORIGIN_MAX_ROAD_M = 5000.0
DEFAULT_CUHK_ENTRANCES = ROOT / "assets" / "cuhk_entrances.json"
STATION_ORIGIN_KINDS = ("station", "exit")
WIDE_ACCESS_PROXIMITY_M = 300.0


def haversine_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    r = 6371000.0
    p1 = math.radians(lat1)
    p2 = math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lng2 - lng1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2.0 * r * math.atan2(math.sqrt(a), math.sqrt(1.0 - a))


def load_places(path: pathlib.Path) -> list[dict]:
    data = json.loads(path.read_text(encoding="utf-8"))
    raw = data.get("places", data) if isinstance(data, dict) else data
    out: list[dict] = []
    seen: set[str] = set()
    for p in raw:
        pid = str(p.get("id", "")).strip()
        lat = p.get("lat")
        lng = p.get("lng")
        if not pid or pid in seen or lat is None or lng is None:
            continue
        seen.add(pid)
        out.append(
            {
                "id": pid,
                "lat": float(lat),
                "lng": float(lng),
                "zh": str(p.get("zh", "")).strip(),
                "type": str(p.get("type", "")).strip(),
            }
        )
    out.sort(key=lambda x: x["id"])
    return out


def load_wide_access_zh(path: pathlib.Path) -> list[str]:
    if not path.exists():
        return []
    data = json.loads(path.read_text(encoding="utf-8"))
    entries = data.get("entries", []) if isinstance(data, dict) else []
    out = [str(e.get("zh", "")).strip() for e in entries if isinstance(e, dict) and str(e.get("zh", "")).strip()]
    return out


def _matches_wide_access_name(name_zh: str, wide_zh_list: Sequence[str]) -> bool:
    norm = name_zh.strip()
    if not norm:
        return False
    for entry_zh in wide_zh_list:
        if (
            norm == entry_zh
            or norm.startswith(f"{entry_zh} ")
            or norm.startswith(f"{entry_zh}(")
            or norm.startswith(f"{entry_zh}（")
        ):
            return True
    return False


def find_wide_access_place_ids(
    places: Sequence[dict],
    wide_zh_list: Sequence[str],
    *,
    proximity_m: float = WIDE_ACCESS_PROXIMITY_M,
) -> set[str]:
    """Return place IDs within [proximity_m] of any curated wide-access destination pin."""
    if not wide_zh_list:
        return set()
    pins = [
        p
        for p in places
        if p.get("type", "") not in ("mtr", "mtr_exit", "station", "bus_stop", "ferry")
        and _matches_wide_access_name(str(p.get("zh", "")), wide_zh_list)
    ]
    if not pins:
        return set()
    matched: set[str] = set()
    for p in places:
        plat, plng = float(p["lat"]), float(p["lng"])
        for pin in pins:
            if haversine_m(plat, plng, float(pin["lat"]), float(pin["lng"])) <= proximity_m:
                matched.add(str(p["id"]))
                break
    return matched


def load_stops_and_exits(
    db_path: pathlib.Path,
    exits_path: pathlib.Path,
) -> list[dict]:
    """Load DB transit stops and official MTR exits, deduped by rounded coordinate."""
    with gzip.open(db_path, "rt", encoding="utf-8") as fh:
        db = json.load(fh)
    exits_raw = json.loads(exits_path.read_text(encoding="utf-8")).get("exits", {})

    db_stops = db.get("stops", [])
    mtr_rail_stop_ids = _mtr_rail_stop_ids(db)

    raw_stops: list[dict] = []
    # Official MTR exits first so coordinate ties prefer exact surveyed exits
    for sta in sorted(exits_raw.keys()):
        for ex in exits_raw[sta]:
            code = str(ex.get("code", "")).strip()
            lat = ex.get("lat")
            lng = ex.get("lng")
            if not code or lat is None or lng is None:
                continue
            raw_stops.append(
                {
                    "id": f"MTR_EXIT_{sta}_{code}",
                    "lat": float(lat),
                    "lng": float(lng),
                    "priority": 0,
                    "mtr_station": sta,
                }
            )
    for s in db_stops:
        if len(s) < 5:
            continue
        sid = str(s[0]).strip()
        lat = s[3]
        lng = s[4]
        if not sid or lat is None or lng is None:
            continue
        raw_stops.append(
            {
                "id": sid,
                "lat": float(lat),
                "lng": float(lng),
                "priority": 1,
                "mtr_station": sid if sid in mtr_rail_stop_ids else None,
            }
        )

    return dedupe_stops_by_coord(raw_stops)


def _mtr_op_code_and_mask() -> tuple[int, int]:
    """Derive MTR opCode and stop-mask bit from lib/models/transit_models.dart."""
    models_src = (ROOT / "lib" / "models" / "transit_models.dart").read_text(encoding="utf-8")
    op_m = re.search(r"case\s+(\d+):\s*return\s+TransportMode\.mtr;", models_src)
    mask_m = re.search(r"bool\s+get\s+isMtr\s*=>\s*\(mask\s*&\s*(\d+)\)\s*!=\s*0;", models_src)
    if not op_m or not mask_m:
        raise RuntimeError("Could not derive TransportMode.mtr opCode/mask from transit_models.dart")
    return int(op_m.group(1)), int(mask_m.group(1))


def _mtr_rail_stop_ids(db: dict) -> set[str]:
    mtr_op, mtr_mask = _mtr_op_code_and_mask()
    out: set[str] = set()
    db_stops = db.get("stops", [])
    for s in db_stops:
        if len(s) >= 6 and isinstance(s[5], int) and (s[5] & mtr_mask) != 0:
            out.add(str(s[0]).strip())
    for r in db.get("routes", []):
        if len(r) >= 8 and r[0] == mtr_op:
            for si in r[7]:
                if 0 <= si < len(db_stops) and len(db_stops[si]) >= 1:
                    out.add(str(db_stops[si][0]).strip())
    return out


def load_station_origins(
    db_path: pathlib.Path,
    exits_path: pathlib.Path,
) -> list[dict]:
    """MTR stations (one point each, DB coordinate) and official exits as origins.

    Keys: ``mtr:<code>`` and ``exit:MTR_EXIT_<sta>_<code>``; ``kind`` marks them
    so candidate selection / road-distance limits differ from hk_places.
    """
    with gzip.open(db_path, "rt", encoding="utf-8") as fh:
        db = json.load(fh)
    rail_ids = _mtr_rail_stop_ids(db)
    out: list[dict] = []
    for s in db.get("stops", []):
        if len(s) < 5:
            continue
        sid = str(s[0]).strip()
        if sid in rail_ids and s[3] is not None and s[4] is not None:
            out.append({"id": f"mtr:{sid}", "lat": float(s[3]), "lng": float(s[4]), "kind": "station"})
    exits_raw = json.loads(exits_path.read_text(encoding="utf-8")).get("exits", {})
    for sta in sorted(exits_raw.keys()):
        for ex in exits_raw[sta]:
            code = str(ex.get("code", "")).strip()
            lat, lng = ex.get("lat"), ex.get("lng")
            if not code or lat is None or lng is None:
                continue
            out.append(
                {"id": f"exit:MTR_EXIT_{sta}_{code}", "lat": float(lat), "lng": float(lng), "kind": "exit"}
            )
    out.sort(key=lambda o: o["id"])
    return out


def load_cuhk_origins(cuhk_path: pathlib.Path = DEFAULT_CUHK_ENTRANCES) -> list[dict]:
    if not cuhk_path.exists():
        return []
    raw = json.loads(cuhk_path.read_text(encoding="utf-8"))
    return [
        {"id": str(e["id"]), "lat": float(e["lat"]), "lng": float(e["lng"]), "kind": "cuhk"}
        for e in raw
    ]


def is_station_origin(origin: dict) -> bool:
    return origin.get("kind") in STATION_ORIGIN_KINDS


def candidates_for_origin(
    origin: dict,
    stops: Sequence[dict],
    grid: dict[tuple[int, int], list[int]],
    *,
    limit: int | None,
    max_straight_m: float = MAX_STRAIGHT_M,
) -> list[tuple[int, float]]:
    """Single candidate-selection entry point for places and station/exit origins."""
    if origin.get("kind") == "cuhk":
        return nearest_candidates_for_place(
            origin,
            stops,
            grid,
            max_straight_m=CUHK_ORIGIN_STRAIGHT_M,
            limit=None,
        )
    if is_station_origin(origin):
        return nearest_candidates_for_place(
            origin,
            stops,
            grid,
            max_straight_m=STATION_ORIGIN_STRAIGHT_M,
            limit=None,
            mtr_limit=0,
        )
    return nearest_candidates_for_place(
        origin, stops, grid, max_straight_m=max_straight_m, limit=limit
    )


def dedupe_stops_by_coord(stops: Iterable[dict]) -> list[dict]:
    by_coord: dict[tuple[float, float], dict] = {}
    ordered = sorted(
        stops,
        key=lambda s: (int(s.get("priority", 1)), s["id"]),
    )
    for s in ordered:
        key = (round(float(s["lat"]), 5), round(float(s["lng"]), 5))
        if key not in by_coord:
            mtr_sta = s.get("mtr_station")
            if mtr_sta is None and str(s["id"]).startswith("MTR_EXIT_"):
                parts = str(s["id"]).split("_")
                if len(parts) >= 4:
                    mtr_sta = parts[2]
            by_coord[key] = {
                "id": str(s["id"]),
                "lat": float(s["lat"]),
                "lng": float(s["lng"]),
                "mtr_station": mtr_sta,
            }
    out = list(by_coord.values())
    out.sort(key=lambda s: s["id"])
    return out


def build_stop_grid(stops: Sequence[dict]) -> dict[tuple[int, int], list[int]]:
    grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    for idx, s in enumerate(stops):
        gx = math.floor(s["lat"] / CELL_DEG)
        gy = math.floor(s["lng"] / CELL_DEG)
        grid[(gx, gy)].append(idx)
    return grid


def nearest_candidates_for_place(
    place: dict,
    stops: Sequence[dict],
    grid: dict[tuple[int, int], list[int]],
    *,
    max_straight_m: float = MAX_STRAIGHT_M,
    limit: int | None = MAX_CANDIDATES_PER_PLACE,
    max_mtr_m: float = MAX_MTR_STRAIGHT_M,
    mtr_limit: int = MAX_MTR_STATIONS_PER_PLACE,
) -> list[tuple[int, float]]:
    plat = place["lat"]
    plng = place["lng"]
    gx = math.floor(plat / CELL_DEG)
    gy = math.floor(plng / CELL_DEG)
    hits: list[tuple[float, str, int]] = []
    best_by_mtr_sta: dict[str, tuple[float, str, int]] = {}
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for s_idx in grid.get((gx + dx, gy + dy), ()):
                s = stops[s_idx]
                d = haversine_m(plat, plng, s["lat"], s["lng"])
                if d <= max_straight_m:
                    hits.append((d, s["id"], s_idx))
                mtr_sta = s.get("mtr_station")
                if mtr_sta and d <= max_mtr_m:
                    cand = (d, s["id"], s_idx)
                    prev = best_by_mtr_sta.get(mtr_sta)
                    if prev is None or cand < prev:
                        best_by_mtr_sta[mtr_sta] = cand
    hits.sort(key=lambda item: (item[0], item[1]))
    top_hits = hits if limit is None else hits[:limit]
    chosen: dict[int, tuple[float, str, int]] = {
        s_idx: (d, sid, s_idx) for d, sid, s_idx in top_hits
    }
    mtr_sorted = sorted(best_by_mtr_sta.values(), key=lambda item: (item[0], item[1]))
    for d, sid, s_idx in mtr_sorted[:mtr_limit]:
        chosen.setdefault(s_idx, (d, sid, s_idx))
    out = sorted(chosen.values(), key=lambda item: (item[0], item[1]))
    return [(s_idx, d) for d, _, s_idx in out]


def _download_pbf_if_needed(pbf_path: pathlib.Path) -> str:
    pbf_path.parent.mkdir(parents=True, exist_ok=True)
    if pbf_path.exists() and pbf_path.stat().st_size > 0:
        mtime = dt.datetime.fromtimestamp(pbf_path.stat().st_mtime, tz=dt.timezone.utc)
        return mtime.strftime("%Y-%m-%d")

    print(f"Downloading {GEOFABRIK_HK_URL} -> {pbf_path} ...")
    req = urllib.request.Request(GEOFABRIK_HK_URL, headers={"User-Agent": "hk-commute-walk-matrix/1.0"})
    osm_date = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")
    with urllib.request.urlopen(req, timeout=120) as resp:
        lm = resp.headers.get("Last-Modified")
        if lm:
            try:
                parsed = dt.datetime.strptime(lm, "%a, %d %b %Y %H:%M:%S %Z")
                osm_date = parsed.strftime("%Y-%m-%d")
            except ValueError:
                pass
        tmp = pbf_path.with_suffix(".pbf.tmp")
        with tmp.open("wb") as out_f:
            while True:
                chunk = resp.read(1024 * 1024)
                if not chunk:
                    break
                out_f.write(chunk)
        tmp.replace(pbf_path)
    return osm_date


def _resolve_osrm_image(explicit_image: str | None) -> str:
    candidates = (explicit_image,) if explicit_image else DEFAULT_OSRM_IMAGES
    last_err = ""
    for img in candidates:
        inspect = subprocess.run(["docker", "image", "inspect", img], capture_output=True, text=True)
        if inspect.returncode == 0:
            return img
        pull = subprocess.run(["docker", "pull", img], capture_output=True, text=True)
        if pull.returncode == 0:
            return img
        last_err = pull.stderr or pull.stdout
    raise RuntimeError(f"Failed to pull OSRM docker image ({candidates}): {last_err}")


def _prepare_osrm_graph(workdir: pathlib.Path, pbf_name: str, image: str) -> str:
    base = pbf_name
    for ext in (".osm.pbf", ".pbf"):
        if base.endswith(ext):
            base = base[: -len(ext)]
            break
    osrm_file = workdir / f"{base}.osrm"
    cells_file = workdir / f"{base}.osrm.cells"
    if osrm_file.exists() and cells_file.exists():
        return base

    mount = f"{workdir.resolve()}:/data"
    for cmd in (
        ["osrm-extract", "-p", "/opt/foot.lua", f"/data/{pbf_name}"],
        ["osrm-partition", f"/data/{base}.osrm"],
        ["osrm-customize", f"/data/{base}.osrm"],
    ):
        print("Running in Docker:", " ".join(cmd))
        res = subprocess.run(
            ["docker", "run", "--rm", "-t", "-v", mount, image, *cmd],
            capture_output=False,
        )
        if res.returncode != 0:
            raise RuntimeError(f"OSRM command failed: {' '.join(cmd)}")
    return base


class _OsrmTableClient:
    def __init__(self, host: str = "127.0.0.1", port: int = 5000):
        self.host = host
        self.port = port
        self._conn: http.client.HTTPConnection | None = None

    def _ensure_conn(self) -> http.client.HTTPConnection:
        if self._conn is None:
            self._conn = http.client.HTTPConnection(self.host, self.port, timeout=30)
        return self._conn

    def close(self) -> None:
        if self._conn is not None:
            self._conn.close()
            self._conn = None

    def query_table(
        self,
        sources: Sequence[tuple[float, float]],
        dests: Sequence[tuple[float, float]],
    ) -> list[list[float | None]]:
        coords = ";".join(f"{lng:.6f},{lat:.6f}" for lat, lng in [*sources, *dests])
        src_idx = ";".join(str(i) for i in range(len(sources)))
        dst_idx = ";".join(str(len(sources) + j) for j in range(len(dests)))
        path = f"/table/v1/foot/{coords}?sources={src_idx}&destinations={dst_idx}&annotations=distance"
        for attempt in range(2):
            conn = self._ensure_conn()
            try:
                conn.request("GET", path)
                resp = conn.getresponse()
                body = resp.read()
                if resp.status != 200:
                    raise RuntimeError(f"OSRM HTTP {resp.status}: {body[:200]!r}")
                payload = json.loads(body)
                if payload.get("code") != "Ok":
                    raise RuntimeError(f"OSRM error: {payload.get('code')} {payload.get('message')}")
                return payload["distances"]
            except (http.client.HTTPException, OSError):
                self.close()
                if attempt == 1:
                    raise
        raise RuntimeError("Unreachable")


def compute_osrm_cell_distances(
    places: Sequence[dict],
    stops: Sequence[dict],
    place_candidates: Sequence[list[tuple[int, float]]],
    client_factory: Callable[[], _OsrmTableClient],
) -> dict[tuple[int, int], float | None]:
    """Batch places by spatial grid cell and query OSRM /table once per cell."""
    cells: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    for p_idx, p in enumerate(places):
        if place_candidates[p_idx]:
            cells[(math.floor(p["lat"] / CELL_DEG), math.floor(p["lng"] / CELL_DEG))].append(p_idx)

    client = client_factory()
    results: dict[tuple[int, int], float | None] = {}
    cand_sets = [{s_idx for s_idx, _ in cands} for cands in place_candidates]
    try:
        for cell_key in sorted(cells.keys()):
            p_indices = cells[cell_key]
            # Keep sources * dests well below --max-table-size (100000)
            for start in range(0, len(p_indices), 40):
                p_chunk = p_indices[start : start + 40]
                stop_set: list[int] = sorted(
                    {s_idx for p_idx in p_chunk for s_idx, _ in place_candidates[p_idx]}
                )
                for d_start in range(0, len(stop_set), 200):
                    s_chunk = stop_set[d_start : d_start + 200]
                    src_coords = [(places[p_idx]["lat"], places[p_idx]["lng"]) for p_idx in p_chunk]
                    dst_coords = [(stops[s_idx]["lat"], stops[s_idx]["lng"]) for s_idx in s_chunk]
                    mat = client.query_table(src_coords, dst_coords)
                    for row_i, p_idx in enumerate(p_chunk):
                        row = mat[row_i]
                        allowed = cand_sets[p_idx]
                        for col_j, s_idx in enumerate(s_chunk):
                            if s_idx in allowed:
                                results[(p_idx, s_idx)] = row[col_j]
    finally:
        client.close()
    return results


def build_walk_matrix(
    places: Sequence[dict],
    stops: Sequence[dict],
    osm_date: str,
    distance_fn: Callable[[dict, Sequence[dict], Sequence[float]], Sequence[float | None]] | None = None,
    batch_distances: dict[tuple[int, int], float | None] | None = None,
    *,
    max_straight_m: float = MAX_STRAIGHT_M,
    limit: int = MAX_CANDIDATES_PER_PLACE,
    max_ratio: float = MAX_ROAD_TO_STRAIGHT_RATIO,
    wide_access_place_ids: set[str] | None = None,
) -> tuple[dict, int]:
    """Construct deterministic walk_matrix payload and return (payload, pair_count)."""
    grid = build_stop_grid(stops)
    wide_ids = wide_access_place_ids or set()
    place_candidates = [
        candidates_for_origin(
            p,
            stops,
            grid,
            max_straight_m=max_straight_m,
            limit=None if p["id"] in wide_ids else limit,
        )
        for p in places
    ]

    raw_pairs: dict[str, list[tuple[str, int]]] = {}
    referenced_stop_ids: set[str] = set()

    for p_idx, p in enumerate(places):
        cands = place_candidates[p_idx]
        if not cands:
            continue
        if batch_distances is not None:
            dists = [batch_distances.get((p_idx, s_idx)) for s_idx, _ in cands]
        elif distance_fn is not None:
            cand_stops = [stops[s_idx] for s_idx, _ in cands]
            cand_straight = [straight_m for _, straight_m in cands]
            dists = list(distance_fn(p, cand_stops, cand_straight))
        else:
            raise ValueError("Either distance_fn or batch_distances must be provided")

        kept: list[tuple[str, int]] = []
        for (s_idx, straight_m), road_m in zip(cands, dists):
            if road_m is None or road_m < 0:
                continue
            if straight_m > 0 and (road_m / straight_m) > max_ratio:
                continue
            if is_station_origin(p) and road_m > STATION_ORIGIN_MAX_ROAD_M:
                continue
            if p.get("kind") == "cuhk" and road_m > CUHK_ORIGIN_MAX_ROAD_M:
                continue
            sid = stops[s_idx]["id"]
            kept.append((sid, int(round(road_m))))
            referenced_stop_ids.add(sid)

        if kept:
            raw_pairs[p["id"]] = kept

    sorted_stops = sorted(referenced_stop_ids)
    stop_to_ref = {sid: idx for idx, sid in enumerate(sorted_stops)}

    places_out: dict[str, list[list[int]]] = {}
    pair_count = 0
    for pid in sorted(raw_pairs.keys()):
        entries = sorted(
            ([stop_to_ref[sid], meters] for sid, meters in raw_pairs[pid]),
            key=lambda pair: (pair[0], pair[1]),
        )
        places_out[pid] = entries
        pair_count += len(entries)

    payload = {
        "v": 1,
        "osm": osm_date,
        "stops": sorted_stops,
        "places": places_out,
    }
    # Additive: coordinates of station/exit origins (their ids are not in
    # hk_places). Readers that only know v1 places/stops ignore this key.
    origin_coords = {
        p["id"]: [round(float(p["lat"]), 6), round(float(p["lng"]), 6)]
        for p in places
        if is_station_origin(p) and p["id"] in places_out
    }
    if origin_coords:
        payload["origins"] = origin_coords
    return payload, pair_count


def encode_walk_matrix_bytes(payload: dict) -> bytes:
    raw_json = json.dumps(
        payload,
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    ).encode("utf-8")
    return gzip.compress(raw_json, compresslevel=9, mtime=0)


def run_build(
    places_path: pathlib.Path,
    db_path: pathlib.Path,
    exits_path: pathlib.Path,
    out_path: pathlib.Path,
    workdir: pathlib.Path,
    pbf_path: pathlib.Path | None,
    osrm_image: str | None,
    port: int,
    wide_access_path: pathlib.Path = DEFAULT_WIDE_ACCESS,
) -> tuple[int, int]:
    places = load_places(places_path)
    wide_zh_list = load_wide_access_zh(wide_access_path)
    wide_ids = find_wide_access_place_ids(places, wide_zh_list)
    stops = load_stops_and_exits(db_path, exits_path)
    places = [*places, *load_station_origins(db_path, exits_path), *load_cuhk_origins()]
    grid = build_stop_grid(stops)
    place_candidates = [
        candidates_for_origin(
            p,
            stops,
            grid,
            limit=None if p["id"] in wide_ids else MAX_CANDIDATES_PER_PLACE,
        )
        for p in places
    ]

    actual_pbf = pbf_path or (workdir / "hong-kong-latest.osm.pbf")
    osm_date = _download_pbf_if_needed(actual_pbf)
    image = _resolve_osrm_image(osrm_image)
    base = _prepare_osrm_graph(workdir, actual_pbf.name, image)

    container_name = f"hk_osrm_walk_{int(time.time())}"
    mount = f"{workdir.resolve()}:/data"
    subprocess.run(
        [
            "docker",
            "run",
            "-d",
            "--rm",
            "--name",
            container_name,
            "-p",
            f"127.0.0.1:{port}:5000",
            "-v",
            mount,
            image,
            "osrm-routed",
            "--algorithm",
            "mld",
            "--max-table-size",
            "100000",
            f"/data/{base}.osrm",
        ],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    try:
        ready = False
        for _ in range(60):
            try:
                conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
                conn.request("GET", "/nearest/v1/foot/114.1694,22.3193")
                r = conn.getresponse()
                r.read()
                conn.close()
                if r.status == 200:
                    ready = True
                    break
            except Exception:
                time.sleep(0.5)
        if not ready:
            raise RuntimeError("Timed out waiting for osrm-routed HTTP readiness")

        batch_dists = compute_osrm_cell_distances(
            places,
            stops,
            place_candidates,
            lambda: _OsrmTableClient("127.0.0.1", port),
        )
    finally:
        subprocess.run(["docker", "stop", container_name], capture_output=True)

    payload, pair_count = build_walk_matrix(
        places,
        stops,
        osm_date,
        batch_distances=batch_dists,
        wide_access_place_ids=wide_ids,
    )
    out_bytes = encode_walk_matrix_bytes(payload)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(out_bytes)
    sha = hashlib.sha256(out_bytes).hexdigest()[:12]
    print(
        f"Wrote {out_path} ({len(out_bytes)} bytes / {len(out_bytes)/1024:.1f} KB, "
        f"places={len(payload['places'])}, stops={len(payload['stops'])}, "
        f"wide_places={len(wide_ids)}, pairs={pair_count}, osm={osm_date}, sha256={sha})"
    )
    return len(out_bytes), pair_count


def main() -> None:
    parser = argparse.ArgumentParser(description="Build assets/walk_matrix.bin via OSRM foot routing.")
    parser.add_argument("--places", type=pathlib.Path, default=DEFAULT_PLACES)
    parser.add_argument("--db", type=pathlib.Path, default=DEFAULT_DB)
    parser.add_argument("--exits", type=pathlib.Path, default=DEFAULT_EXITS)
    parser.add_argument("--wide-access", type=pathlib.Path, default=DEFAULT_WIDE_ACCESS)
    parser.add_argument("--out", type=pathlib.Path, default=DEFAULT_OUT)
    parser.add_argument("--pbf", type=pathlib.Path, default=None)
    parser.add_argument("--workdir", type=pathlib.Path, default=pathlib.Path("/tmp/hk_osrm_walk"))
    parser.add_argument("--image", type=str, default=None)
    parser.add_argument("--port", type=int, default=15000)
    args = parser.parse_args()
    run_build(
        args.places,
        args.db,
        args.exits,
        args.out,
        args.workdir,
        args.pbf,
        args.image,
        args.port,
        args.wide_access,
    )


if __name__ == "__main__":
    main()
