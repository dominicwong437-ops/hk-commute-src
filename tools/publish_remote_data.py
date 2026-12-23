#!/usr/bin/env python3
"""Build static remote-data bundle (manifest.json + JSON files) in tools/out/remote_data/."""

from __future__ import annotations

import argparse
import datetime as dt
import gzip
import hashlib
import json
import pathlib
import shutil
import sys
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
    "search_denylist.json",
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
    if name == "search_denylist.json":
        assert isinstance(data, dict)
        pats = data.get("patterns")
        assert isinstance(pats, list) and 0 < len(pats) <= 500
        assert all(isinstance(p, str) and p.strip() for p in pats)
        return len(pats)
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


MANAGED_BIN_FILES = [
    "hk_transit_db.bin",
    "walk_matrix.bin",
    "route_geometries.bin",
]

BASELINE_STOPS = 14885
BASELINE_ROUTES = 3591
BASELINE_MTR_FARES = 13482

ROUTE_GEOM_MIN_KEYS = 2501
ROUTE_GEOM_MAX_KEYS = 4643
HK_MIN_LAT = 22.13
HK_MAX_LAT = 22.58
HK_MIN_LNG = 113.82
HK_MAX_LNG = 114.45


def _validate_route_geometries_bytes(raw_bytes: bytes) -> int:
    if not raw_bytes:
        raise ValueError("route_geometries.bin is empty")
    try:
        decompressed = gzip.decompress(raw_bytes)
    except Exception as exc:
        raise ValueError(f"route_geometries.bin gzip decompress failed: {exc}") from exc
    try:
        decoded = json.loads(decompressed.decode("utf-8"))
    except Exception as exc:
        raise ValueError(f"route_geometries.bin invalid UTF-8 JSON: {exc}") from exc
    if not isinstance(decoded, dict):
        raise ValueError("route_geometries.bin root is not a JSON object")
    if not (ROUTE_GEOM_MIN_KEYS <= len(decoded) <= ROUTE_GEOM_MAX_KEYS):
        raise ValueError(
            f"route_geometries.bin key count {len(decoded)} outside "
            f"{ROUTE_GEOM_MIN_KEYS}..{ROUTE_GEOM_MAX_KEYS}"
        )
    for key, value in decoded.items():
        if not isinstance(value, list) or len(value) < 2:
            raise ValueError(f"route_geometries.bin line {key} has fewer than 2 points")
        valid_pts = 0
        hk_pts = 0
        for pair in value:
            if isinstance(pair, list) and len(pair) >= 2:
                lat_raw, lng_raw = pair[0], pair[1]
                if (
                    isinstance(lat_raw, (int, float))
                    and not isinstance(lat_raw, bool)
                    and isinstance(lng_raw, (int, float))
                    and not isinstance(lng_raw, bool)
                ):
                    lat = float(lat_raw)
                    lng = float(lng_raw)
                    valid_pts += 1
                    if HK_MIN_LAT <= lat <= HK_MAX_LAT and HK_MIN_LNG <= lng <= HK_MAX_LNG:
                        hk_pts += 1
        if valid_pts < 2:
            raise ValueError(f"route_geometries.bin line {key} has fewer than 2 valid points")
        if hk_pts < 2:
            raise ValueError(
                f"route_geometries.bin line {key} has fewer than 2 points inside HK"
            )
    return len(decoded)


def _validate_walk_matrix_bytes(raw_bytes: bytes) -> int:
    import struct

    try:
        decompressed = gzip.decompress(raw_bytes)
    except Exception as exc:
        raise ValueError(f"walk_matrix.bin gzip decompress failed: {exc}") from exc

    if decompressed[:4] == b"WMB2":
        if len(decompressed) < 12:
            raise ValueError(f"walk_matrix.bin WMB2 truncated: len={len(decompressed)}")
        header_len = struct.unpack_from("<I", decompressed, 4)[0]
        if header_len == 0 or 8 + header_len + 4 > len(decompressed):
            raise ValueError(
                f"walk_matrix.bin WMB2 invalid header_len={header_len} for len={len(decompressed)}"
            )
        try:
            header = json.loads(decompressed[8 : 8 + header_len].decode("utf-8"))
        except Exception as exc:
            raise ValueError(f"walk_matrix.bin WMB2 invalid JSON header: {exc}") from exc
        if not isinstance(header, dict) or header.get("v") not in (1, 2):
            raise ValueError(
                f"walk_matrix.bin WMB2 unsupported v={header.get('v') if isinstance(header, dict) else type(header)}"
            )
        stops = header.get("stops")
        places = header.get("places")
        if not isinstance(stops, list) or not stops:
            raise ValueError("walk_matrix.bin WMB2 missing non-empty stops")
        if not isinstance(places, dict) or not places:
            raise ValueError("walk_matrix.bin WMB2 missing non-empty places")
        pos = 8 + header_len
        pair_count = struct.unpack_from("<I", decompressed, pos)[0]
        expected_len = pos + 4 + pair_count * 6
        if len(decompressed) != expected_len:
            raise ValueError(
                f"walk_matrix.bin WMB2 truncated/extra stopPairs: len={len(decompressed)} expected={expected_len} (pair_count={pair_count})"
            )
        return sum(len(v) for v in places.values() if isinstance(v, list))

    try:
        decoded = json.loads(decompressed.decode("utf-8"))
    except Exception as exc:
        raise ValueError(f"walk_matrix.bin invalid JSON: {exc}") from exc
    if not isinstance(decoded, dict) or decoded.get("v") != 1:
        raise ValueError(
            f"walk_matrix.bin unsupported v={decoded.get('v') if isinstance(decoded, dict) else type(decoded)}"
        )
    stops = decoded.get("stops")
    places = decoded.get("places")
    if not isinstance(stops, list) or not stops:
        raise ValueError("walk_matrix.bin missing non-empty stops")
    if not isinstance(places, dict) or not places:
        raise ValueError("walk_matrix.bin missing non-empty places")
    return sum(len(v) for v in places.values() if isinstance(v, list))


def _validate_db_bytes(raw_bytes: bytes) -> dict:
    decoded = json.loads(gzip.decompress(raw_bytes).decode("utf-8"))
    stops = decoded.get("stops")
    routes = decoded.get("routes")
    mtr_fares = decoded.get("mtrFares")
    if not isinstance(stops, list) or not isinstance(routes, list) or not isinstance(mtr_fares, dict):
        raise ValueError("hk_transit_db.bin missing required sections (stops/routes/mtrFares)")
    if not stops or not routes or not mtr_fares:
        raise ValueError("hk_transit_db.bin has empty section")
    if not (int(BASELINE_STOPS * 0.5) <= len(stops) <= int(BASELINE_STOPS * 1.5) + 1):
        raise ValueError(f"stops count out of range: {len(stops)} vs {BASELINE_STOPS}")
    if not (int(BASELINE_ROUTES * 0.5) <= len(routes) <= int(BASELINE_ROUTES * 1.5) + 1):
        raise ValueError(f"routes count out of range: {len(routes)} vs {BASELINE_ROUTES}")
    if not (int(BASELINE_MTR_FARES * 0.5) <= len(mtr_fares) <= int(BASELINE_MTR_FARES * 1.5) + 1):
        raise ValueError(f"mtrFares count out of range: {len(mtr_fares)} vs {BASELINE_MTR_FARES}")

    ops: set[int] = set()
    for r in routes:
        if not isinstance(r, list) or len(r) < 10:
            raise ValueError("malformed route row")
        ops.add(int(r[0]))
        fares = r[8]
        if not isinstance(fares, list):
            raise ValueError("malformed route fares")
        for f in fares:
            v = float(f)
            if v != v or v < 0:
                raise ValueError(f"invalid route fare: {v}")
    for req_op in (0, 1, 2):
        if req_op not in ops:
            raise ValueError(f"missing required operator: {req_op}")
    for vals in mtr_fares.values():
        if not isinstance(vals, list) or len(vals) < 4:
            raise ValueError("malformed mtrFares entry")
        for v_raw in vals[:4]:
            v = float(v_raw)
            if v != v or v < 0:
                raise ValueError(f"invalid mtr fare: {v}")
    return decoded


def _write_db_diff(prev_bytes: bytes | None, new_decoded: dict) -> str:
    new_stops = {s[0] for s in new_decoded.get("stops", [])}
    new_routes = {f"{r[0]}|{r[1]}|{r[2]}|{r[3]}|{r[9]}": r[8] for r in new_decoded.get("routes", [])}
    if prev_bytes is not None:
        prev_decoded = json.loads(gzip.decompress(prev_bytes).decode("utf-8"))
        prev_stops = {s[0] for s in prev_decoded.get("stops", [])}
        prev_routes = {f"{r[0]}|{r[1]}|{r[2]}|{r[3]}|{r[9]}": r[8] for r in prev_decoded.get("routes", [])}
    else:
        prev_stops = set()
        prev_routes = {}

    stops_added = len(new_stops - prev_stops)
    stops_removed = len(prev_stops - new_stops)
    routes_added = len(set(new_routes) - set(prev_routes))
    routes_removed = len(set(prev_routes) - set(new_routes))
    fares_changed = sum(
        1 for k in (set(new_routes) & set(prev_routes)) if new_routes[k] != prev_routes[k]
    )
    summary = (
        f"# hk_transit_db.bin Diff Report\n\n"
        f"- **Stops**: {len(new_stops)} (+{stops_added} / -{stops_removed})\n"
        f"- **Routes**: {len(new_routes)} (+{routes_added} / -{routes_removed})\n"
        f"- **Routes with changed fares**: {fares_changed}\n"
        f"- **MTR fares**: {len(new_decoded.get('mtrFares', {}))}\n"
    )
    diff_path = ROOT / "tools" / "data" / "last_db_diff.md"
    diff_path.parent.mkdir(parents=True, exist_ok=True)
    diff_path.write_text(summary, encoding="utf-8")
    return summary


def _seed_from_dir(seed_dir: pathlib.Path, out_dir: pathlib.Path) -> None:
    seed_manifest_path = seed_dir / "manifest.json"
    if not seed_manifest_path.exists():
        raise FileNotFoundError(f"Seed manifest not found: {seed_manifest_path}")
    out_dir.mkdir(parents=True, exist_ok=True)
    seed_manifest = json.loads(seed_manifest_path.read_text(encoding="utf-8"))
    shutil.copy2(seed_manifest_path, out_dir / "manifest.json")
    for name, entry in seed_manifest.get("files", {}).items():
        rel = entry.get("url", name) if isinstance(entry, dict) else name
        src_file = seed_dir / rel
        if not src_file.exists():
            raise FileNotFoundError(f"Seeded file missing in {seed_dir}: {rel}")
        dst_file = out_dir / rel
        dst_file.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src_file, dst_file)


def main(
    argv: list[str] | None = None,
    *,
    assets_dir: pathlib.Path | None = None,
) -> int:
    parser = argparse.ArgumentParser(
        description="Build static remote-data bundle (manifest.json + data files)."
    )
    parser.add_argument(
        "--seed-from",
        type=pathlib.Path,
        default=None,
        help="Seed out-dir from an existing remote data directory before building",
    )
    parser.add_argument(
        "--only",
        default=None,
        help="Comma-separated list of managed files to recompute from assets/",
    )
    parser.add_argument(
        "--out-dir",
        type=pathlib.Path,
        default=OUT_DIR,
        help="Output directory (default: tools/out/remote_data)",
    )
    parser.add_argument(
        "--min-version",
        action="append",
        default=[],
        metavar="NAME=N",
        help="Repeatable floor version for a file (published version = max(auto, N))",
    )
    parser.add_argument(
        "--allow-stale-remote",
        action="store_true",
        help="Allow remote version <= bundled_data_versions.json without failing",
    )
    parser.add_argument(
        "--route-geometries",
        type=pathlib.Path,
        default=None,
        help="Explicit opt-in path to a route_geometries.bin file to publish (minAppSchema=4)",
    )
    args = parser.parse_args(argv)

    assets = assets_dir or ASSETS
    out_dir = args.out_dir.expanduser().resolve()
    manifest_path = out_dir / "manifest.json"

    min_versions: dict[str, int] = {}
    for spec in args.min_version:
        if "=" not in spec:
            raise ValueError(f"Invalid --min-version {spec!r}; expected NAME=N")
        k, v_str = spec.split("=", 1)
        min_versions[k.strip()] = int(v_str.strip())

    bundled_versions_path = assets / "bundled_data_versions.json"
    bundled_versions: dict[str, int] = (
        json.loads(bundled_versions_path.read_text(encoding="utf-8"))
        if bundled_versions_path.exists()
        else {}
    )

    all_managed = set(MANAGED_FILES) | set(MANAGED_BIN_FILES) | {"holidays.json"}
    only_set: set[str] | None = None
    if args.only is not None:
        only_set = {x.strip() for x in args.only.split(",") if x.strip()}
        unknown = sorted(only_set - all_managed)
        if unknown:
            raise ValueError(f"Unknown --only target(s): {unknown}")

    if args.seed_from is not None:
        _seed_from_dir(args.seed_from.expanduser().resolve(), out_dir)

    prev_manifest: dict = {}
    if manifest_path.exists():
        prev_manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    prev_files: dict = prev_manifest.get("files", {})

    out_dir.mkdir(parents=True, exist_ok=True)
    new_files: dict[str, dict] = {}
    row_counts: dict[str, int] = {}

    for name in MANAGED_FILES:
        if only_set is not None and name not in only_set:
            if name in prev_files:
                new_files[name] = dict(prev_files[name])
            continue
        src = assets / name
        if not src.exists():
            continue
        raw_bytes = src.read_bytes()
        parsed = json.loads(raw_bytes.decode("utf-8"))
        row_counts[name] = _validate_file(name, parsed)
        sha = hashlib.sha256(raw_bytes).hexdigest()
        prev_entry = prev_files.get(name, {})
        prev_ver = int(prev_entry.get("version", 0))
        is_changed = name in prev_files and prev_entry.get("sha256") != sha
        version = prev_ver if prev_entry.get("sha256") == sha and prev_ver > 0 else prev_ver + 1
        version = max(version, min_versions.get(name, 0))
        if is_changed and not args.allow_stale_remote and name in bundled_versions:
            version = max(version, int(bundled_versions[name]) + 1)
        shutil.copy2(src, out_dir / name)
        new_files[name] = {
            "url": name,
            "sha256": sha,
            "version": version,
            "minAppSchema": SCHEMA_VERSION,
        }

    for name in MANAGED_BIN_FILES:
        if name == "route_geometries.bin":
            if args.route_geometries is None:
                if name in prev_files:
                    new_files[name] = dict(prev_files[name])
                continue
            src = args.route_geometries.expanduser().resolve()
            if not src.exists():
                raise FileNotFoundError(f"route_geometries.bin not found: {src}")
        else:
            if only_set is not None and name not in only_set:
                if name in prev_files:
                    new_files[name] = dict(prev_files[name])
                continue
            src = assets / name
            if not src.exists():
                continue
        raw_bytes = src.read_bytes()
        prev_bin_path = out_dir / name
        if name == "walk_matrix.bin":
            pair_count = _validate_walk_matrix_bytes(raw_bytes)
            row_counts[name] = pair_count
            min_schema = 3
        elif name == "route_geometries.bin":
            route_count = _validate_route_geometries_bytes(raw_bytes)
            row_counts[name] = route_count
            min_schema = 4
        else:
            decoded_db = _validate_db_bytes(raw_bytes)
            prev_bytes = prev_bin_path.read_bytes() if prev_bin_path.exists() else None
            db_diff = _write_db_diff(prev_bytes, decoded_db)
            print(db_diff)
            row_counts[name] = len(decoded_db.get("routes", []))
            min_schema = 2
        sha = hashlib.sha256(raw_bytes).hexdigest()
        prev_entry = prev_files.get(name, {})
        prev_ver = int(prev_entry.get("version", 0))
        is_changed = name in prev_files and prev_entry.get("sha256") != sha
        version = prev_ver if prev_entry.get("sha256") == sha and prev_ver > 0 else prev_ver + 1
        version = max(version, min_versions.get(name, 0))
        if (
            not args.allow_stale_remote
            and name in bundled_versions
            and (is_changed or name == "route_geometries.bin")
        ):
            version = max(version, int(bundled_versions[name]) + 1)
        shutil.copy2(src, prev_bin_path)
        new_files[name] = {
            "url": name,
            "sha256": sha,
            "size": len(raw_bytes),
            "version": version,
            "minAppSchema": min_schema,
            "minAppVersion": "1.0.0",
        }

    if only_set is None or "holidays.json" in only_set:
        holidays = _extract_holidays()
        if holidays is not None:
            h_bytes = json.dumps(holidays, ensure_ascii=False, indent=2).encode("utf-8")
            row_counts["holidays.json"] = _validate_file("holidays.json", holidays)
            sha = hashlib.sha256(h_bytes).hexdigest()
            prev_entry = prev_files.get("holidays.json", {})
            prev_ver = int(prev_entry.get("version", 0))
            is_changed = "holidays.json" in prev_files and prev_entry.get("sha256") != sha
            version = prev_ver if prev_entry.get("sha256") == sha and prev_ver > 0 else prev_ver + 1
            version = max(version, min_versions.get("holidays.json", 0))
            if is_changed and not args.allow_stale_remote and "holidays.json" in bundled_versions:
                version = max(version, int(bundled_versions["holidays.json"]) + 1)
            (out_dir / "holidays.json").write_bytes(h_bytes)
            new_files["holidays.json"] = {
                "url": "holidays.json",
                "sha256": sha,
                "version": version,
                "minAppSchema": SCHEMA_VERSION,
            }
    elif "holidays.json" in prev_files:
        new_files["holidays.json"] = dict(prev_files["holidays.json"])

    # Always carry over prev entries not produced by this run (e.g. unmanaged files like hk_places.json)
    for name, entry in prev_files.items():
        if name not in new_files:
            new_files[name] = dict(entry)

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
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    added = sorted(set(new_files) - set(prev_files))
    removed = sorted(set(prev_files) - set(new_files))
    changed = sorted(
        k for k in set(new_files) & set(prev_files) if new_files[k]["sha256"] != prev_files[k].get("sha256")
    )
    print(f"Wrote {out_dir} (dataVersion={prev_data_ver}->{data_version}, files={len(new_files)})")
    print(f"Added: {added or 'none'}")
    print(f"Removed: {removed or 'none'}")
    print(f"Changed: {changed or 'none'}")
    print("Row counts:", json.dumps(row_counts))
    if not args.allow_stale_remote:
        check_targets = only_set if only_set is not None else set(new_files)
        stale: list[str] = []
        for name in sorted(check_targets):
            if name in bundled_versions and name in new_files:
                rem_v = int(new_files[name].get("version", 0))
                bnd_v = int(bundled_versions[name])
                if rem_v <= bnd_v:
                    stale.append(f"{name}: remote={rem_v} <= bundled={bnd_v}")
        if stale:
            print(
                f"ERROR: Stale remote version(s) ignored by app ({', '.join(stale)}). "
                "Use --min-version NAME=N or --allow-stale-remote.",
                file=sys.stderr,
            )
            return 1
    if removed:
        print(f"ERROR: Removed entries detected: {removed}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
