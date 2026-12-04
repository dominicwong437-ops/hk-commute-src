#!/usr/bin/env python3
"""Build assets/elevation.bin from HK Lands Department 5 m DTM (.asc or .zip).

For each bus/MTR stop in assets/hk_transit_db.bin and each entry in
assets/hk_places.json, takes the minimum valid elevation over the 3x3 grid
cells around the point. Writes a compact gzip-compressed JSON binary keyed by
stop/place id with uint16 metres (stored with a fixed +50 m offset).
"""

from __future__ import annotations

import argparse
import collections
import gzip
import io
import json
import math
import pathlib
import zipfile
from typing import Iterable, TextIO

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_DB = ROOT / "assets" / "hk_transit_db.bin"
DEFAULT_PLACES = ROOT / "assets" / "hk_places.json"
DEFAULT_OUT = ROOT / "assets" / "elevation.bin"
DEFAULT_EXITS = ROOT / "assets" / "mtr_exits_official.json"
DEFAULT_ELEVATED = pathlib.Path(__file__).resolve().parent / "elevated_mtr_stations.json"
ELEVATED_STOP_RADIUS_M = 60.0
ELEV_OFFSET_M = 50


def wgs84_to_hk1980(lat_deg: float, lng_deg: float) -> tuple[float, float]:
    """Convert WGS84 (lat, lng) to HK1980 Grid (Easting, Northing) in metres.

    Uses the HK Lands Department standard datum shift from WGS84 to HK80
    followed by Transverse Mercator (origin 22°18'43.68"N, 114°10'42.80"E,
    FE=836694.05, FN=819069.80, k0=1.0, International 1924 ellipsoid).
    """
    # Approximate WGS84 -> HK80 datum shift (accurate to < 1 m in HK)
    lat_hk = math.radians(lat_deg + 5.5 / 3600.0)
    lng_hk = math.radians(lng_deg - 8.8 / 3600.0)

    a = 6378388.0
    f = 1.0 / 297.0
    e2 = 2 * f - f * f
    ep2 = e2 / (1.0 - e2)

    lat0 = math.radians(22.0 + 18.0 / 60.0 + 43.68 / 3600.0)
    lng0 = math.radians(114.0 + 10.0 / 60.0 + 42.80 / 3600.0)
    n0 = 819069.80
    e0 = 836694.05

    def meridian_arc(phi: float) -> float:
        a0 = 1.0 - e2 / 4.0 - 3.0 * e2 * e2 / 64.0 - 5.0 * (e2**3) / 256.0
        a2 = 3.0 / 8.0 * (e2 + e2 * e2 / 4.0 + 15.0 * (e2**3) / 128.0)
        a4 = 15.0 / 256.0 * (e2 * e2 + 3.0 * (e2**3) / 4.0)
        a6 = 35.0 * (e2**3) / 3072.0
        return a * (
            a0 * phi - a2 * math.sin(2 * phi) + a4 * math.sin(4 * phi) - a6 * math.sin(6 * phi)
        )

    m = meridian_arc(lat_hk)
    m0 = meridian_arc(lat0)

    sin_p = math.sin(lat_hk)
    cos_p = math.cos(lat_hk)
    tan_p = math.tan(lat_hk)
    nu = a / math.sqrt(1.0 - e2 * sin_p * sin_p)
    rho = a * (1.0 - e2) / ((1.0 - e2 * sin_p * sin_p) ** 1.5)
    psi = nu / rho
    t2 = tan_p * tan_p
    dl = lng_hk - lng0
    c2 = cos_p * cos_p

    easting = e0 + nu * (
        dl * cos_p
        + (dl**3) * (cos_p**3) / 6.0 * (psi - t2)
        + (dl**5) * (cos_p**5) / 120.0 * (4.0 * (psi**3) * (1.0 - 6.0 * t2) + psi * psi * (1.0 + 8.0 * t2) - psi * 2.0 * t2 + t2 * t2)
    )
    northing = n0 + (m - m0) + nu * sin_p * (
        dl * dl * cos_p / 2.0
        + (dl**4) * (cos_p**3) / 24.0 * (4.0 * psi * psi + psi - t2)
    )
    return easting, northing


def sample_asc_min_3x3(
    asc_stream: TextIO,
    points: Iterable[tuple[str, float, float]],
    *,
    is_hk1980: bool = False,
) -> dict[str, int]:
    """Stream an ESRI ASCII Grid and return min elevation (int m) over 3x3 cells."""
    header: dict[str, float] = {}
    for _ in range(6):
        line = asc_stream.readline()
        if not line:
            raise ValueError("Unexpected EOF in ASC header")
        parts = line.strip().split()
        if len(parts) < 2:
            raise ValueError(f"Invalid ASC header line: {line!r}")
        header[parts[0].lower()] = float(parts[1])

    ncols = int(header["ncols"])
    nrows = int(header["nrows"])
    xll = header["xllcorner"]
    yll = header["yllcorner"]
    cell = header["cellsize"]
    nodata = header.get("nodata_value", -9999.0)

    # Map row -> list of (col, id) for all 3x3 cells around each point
    row_queries: dict[int, list[tuple[int, str]]] = collections.defaultdict(list)
    for pid, lat_or_n, lng_or_e in points:
        if is_hk1980:
            e, n = lng_or_e, lat_or_n
        else:
            e, n = wgs84_to_hk1980(lat_or_n, lng_or_e)
        col_c = int(math.floor((e - xll) / cell))
        row_c = nrows - 1 - int(math.floor((n - yll) / cell))
        if col_c < -1 or col_c > ncols or row_c < -1 or row_c > nrows:
            continue
        for dr in (-1, 0, 1):
            rr = row_c + dr
            if 0 <= rr < nrows:
                for dc in (-1, 0, 1):
                    cc = col_c + dc
                    if 0 <= cc < ncols:
                        row_queries[rr].append((cc, pid))

    best: dict[str, float] = {}
    max_row = max(row_queries.keys(), default=-1)
    for r_idx in range(nrows):
        line = asc_stream.readline()
        if not line:
            break
        if r_idx not in row_queries:
            if r_idx > max_row:
                break
            continue
        vals = line.split()
        for cc, pid in row_queries[r_idx]:
            if cc >= len(vals):
                continue
            v = float(vals[cc])
            if v == nodata or v <= -9000.0:
                continue
            prev = best.get(pid)
            if prev is None or v < prev:
                best[pid] = v

    return {pid: int(round(v)) for pid, v in best.items()}


def haversine_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lng2 - lng1)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(h))


def load_station_exit_points(exits_path: pathlib.Path, stations: dict[str, tuple[float, float]]):
    """Return (station_points, exit_points, exits_by_station).

    Keys: ``mtr:<code>`` (one per station) and ``exit:MTR_EXIT_<sta>_<code>``.
    """
    exits_raw = json.loads(exits_path.read_text(encoding="utf-8")).get("exits", {})
    pts: list[tuple[str, float, float]] = []
    exits_by_station: dict[str, list[str]] = {}
    for code, (lat, lng) in stations.items():
        pts.append((f"mtr:{code}", lat, lng))
    for sta in sorted(exits_raw):
        for ex in exits_raw[sta]:
            c = str(ex.get("code", "")).strip()
            if not c or ex.get("lat") is None or ex.get("lng") is None:
                continue
            key = f"exit:MTR_EXIT_{sta}_{c}"
            pts.append((key, float(ex["lat"]), float(ex["lng"])))
            exits_by_station.setdefault(sta, []).append(key)
    return pts, exits_by_station


def apply_elevated_station_rule(
    elev: dict[str, int],
    elevated: Iterable[str],
    station_xy: dict[str, tuple[float, float]],
    exits_by_station: dict[str, list[str]],
    stop_xy: dict[str, tuple[float, float]],
    radius_m: float = ELEVATED_STOP_RADIUS_M,
) -> int:
    """For elevated stations: mtr:<code> = min(station, exits, bus stops <= radius_m)."""
    changed = 0
    for code in elevated:
        key = f"mtr:{code}"
        if key not in elev or code not in station_xy:
            continue
        cands = [elev[key]]
        cands += [elev[k] for k in exits_by_station.get(code, []) if k in elev]
        slat, slng = station_xy[code]
        for sid, (lat, lng) in stop_xy.items():
            if sid in elev and sid != code and haversine_m(slat, slng, lat, lng) <= radius_m:
                cands.append(elev[sid])
        new = min(cands)
        if new != elev[key]:
            elev[key] = new
            changed += 1
    return changed


def build_elevation_payload(elev_by_id: dict[str, int]) -> dict:
    ids = sorted(elev_by_id.keys())
    vals = [max(0, min(65535, elev_by_id[k] + ELEV_OFFSET_M)) for k in ids]
    return {
        "v": 1,
        "offset": ELEV_OFFSET_M,
        "ids": ids,
        "elev": vals,
    }


def encode_elevation_bytes(payload: dict) -> bytes:
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return gzip.compress(raw, compresslevel=9, mtime=0)


def main() -> None:
    parser = argparse.ArgumentParser(description="Build assets/elevation.bin from HK LandsD 5m DTM.")
    parser.add_argument("--dtm", type=pathlib.Path, required=True, help="Path to Whole_HK_DTM_5m.zip or .asc")
    parser.add_argument("--db", type=pathlib.Path, default=DEFAULT_DB)
    parser.add_argument("--places", type=pathlib.Path, default=DEFAULT_PLACES)
    parser.add_argument("--out", type=pathlib.Path, default=DEFAULT_OUT)
    parser.add_argument("--exits", type=pathlib.Path, default=DEFAULT_EXITS)
    parser.add_argument("--elevated", type=pathlib.Path, default=DEFAULT_ELEVATED)
    args = parser.parse_args()

    with gzip.open(args.db, "rt", encoding="utf-8") as fh:
        db = json.load(fh)
    places_raw = json.loads(args.places.read_text(encoding="utf-8"))
    places = places_raw.get("places", places_raw) if isinstance(places_raw, dict) else places_raw

    points: list[tuple[str, float, float]] = []
    for s in db.get("stops", []):
        if len(s) >= 5 and s[3] is not None and s[4] is not None:
            points.append((str(s[0]).strip(), float(s[3]), float(s[4])))
    for p in places:
        pid = str(p.get("id", "")).strip()
        if pid and p.get("lat") is not None and p.get("lng") is not None:
            points.append((pid, float(p["lat"]), float(p["lng"])))

    # MTR stations (mtr:<code>) and official exits (exit:<id>) as extra origins.
    rail = {str(c) for c in json.loads(args.exits.read_text(encoding="utf-8")).get("exits", {})}
    stop_xy = {
        str(s[0]).strip(): (float(s[3]), float(s[4]))
        for s in db.get("stops", [])
        if len(s) >= 5 and s[3] is not None and s[4] is not None
    }
    station_xy = {c: stop_xy[c] for c in sorted(rail) if c in stop_xy}
    extra_pts, exits_by_station = load_station_exit_points(args.exits, station_xy)
    points.extend(
        (k, lat, lng) for k, lat, lng in extra_pts
    )
    elevated = json.loads(args.elevated.read_text(encoding="utf-8")).get("stations", [])

    if args.dtm.suffix.lower() == ".zip":
        with zipfile.ZipFile(args.dtm, "r") as zf:
            asc_names = [n for n in zf.namelist() if n.lower().endswith(".asc")]
            if not asc_names:
                raise RuntimeError("No .asc file found in DTM zip")
            with zf.open(asc_names[0], "r") as raw_fh:
                elev_by_id = sample_asc_min_3x3(io.TextIOWrapper(raw_fh, encoding="utf-8"), points)
    else:
        with open(args.dtm, "r", encoding="utf-8") as fh:
            elev_by_id = sample_asc_min_3x3(fh, points)

    n_adj = apply_elevated_station_rule(elev_by_id, elevated, station_xy, exits_by_station, stop_xy)
    print(f"elevated-station rule lowered {n_adj} of {len(elevated)} stations")
    payload = build_elevation_payload(elev_by_id)
    out_bytes = encode_elevation_bytes(payload)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_bytes(out_bytes)

    vals_m = [elev_by_id[k] for k in payload["ids"]]
    print(
        f"Wrote {args.out} ({len(out_bytes)} bytes / {len(out_bytes)/1024:.1f} KB, "
        f"count={len(vals_m)}, min={min(vals_m)}m, max={max(vals_m)}m)"
    )


if __name__ == "__main__":
    main()
