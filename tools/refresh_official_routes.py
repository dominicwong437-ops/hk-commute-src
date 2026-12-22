#!/usr/bin/env python3
"""Refresh fullFare and lastUpdateDate in tools/official/official_routes.csv from TD open data.

Verified Transport Department GeoJSON sources (static.data.gov.hk):
  - bus:   https://static.data.gov.hk/td/routes-fares-geojson/JSON_BUS.json
  - gmb:   https://static.data.gov.hk/td/routes-fares-geojson/JSON_GMB.json
  - ferry: https://static.data.gov.hk/td/routes-fares-geojson/JSON_FERRY.json
  - tram:  https://static.data.gov.hk/td/routes-fares-geojson/JSON_TRAM.json

Updates ONLY fullFare and lastUpdateDate for rows matched unambiguously by
(routeId, routeSeq, specialType). Preserves row order, encoding (UTF-8 BOM if
present), and line endings (CRLF if present). Never adds or removes rows.
Aborts without writing on failed or implausibly small downloads.
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import sys
import urllib.request
from collections import defaultdict
from pathlib import Path
from typing import Any

DEFAULT_CSV = Path(__file__).resolve().parent / "official" / "official_routes.csv"

# (url, minimum plausible byte size)
SOURCES: dict[str, tuple[str, int]] = {
    "gmb": (
        "https://static.data.gov.hk/td/routes-fares-geojson/JSON_GMB.json",
        1_000_000,
    ),
    "bus": (
        "https://static.data.gov.hk/td/routes-fares-geojson/JSON_BUS.json",
        5_000_000,
    ),
    "ferry": (
        "https://static.data.gov.hk/td/routes-fares-geojson/JSON_FERRY.json",
        50_000,
    ),
    "tram": (
        "https://static.data.gov.hk/td/routes-fares-geojson/JSON_TRAM.json",
        50_000,
    ),
}

COMPANY_TO_SOURCE: dict[str, str] = {
    "GMB": "gmb",
    "CTB": "bus",
    "DB": "bus",
    "KMB": "bus",
    "KMB+CTB": "bus",
    "LRTFeeder": "bus",
    "LWB": "bus",
    "LWB+CTB": "bus",
    "NLB": "bus",
    "PI": "bus",
    "XB": "bus",
    "FERRY": "ferry",
    "TRAM": "tram",
}


def download_json(url: str, min_bytes: int, timeout: int = 120) -> dict[str, Any]:
    """Download JSON from url and validate size >= min_bytes."""
    req = urllib.request.Request(url, headers={"User-Agent": "hk-commute-refresh/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
    if len(raw) < min_bytes:
        raise RuntimeError(
            f"Downloaded payload from {url} is too small: {len(raw)} bytes < {min_bytes} bytes"
        )
    data = json.loads(raw.decode("utf-8-sig"))
    if not isinstance(data, dict) or "features" not in data:
        raise RuntimeError(f"Unexpected GeoJSON structure from {url}")
    return data


def _norm_str(val: Any) -> str:
    if val is None:
        return ""
    return str(val).strip()


def extract_fares(geojson: dict[str, Any]) -> dict[tuple[str, str, str], list[tuple[str, str]]]:
    """Map (routeId, routeSeq, specialType) -> sorted unique (fullFare, lastUpdateDate) pairs."""
    grouped: dict[tuple[str, str, str], set[tuple[str, str]]] = defaultdict(set)
    for feat in geojson.get("features") or []:
        props = feat.get("properties") or {}
        route_id = _norm_str(props.get("routeId"))
        route_seq = _norm_str(props.get("routeSeq"))
        special_type = _norm_str(props.get("specialType"))
        if not route_id or not route_seq:
            continue
        fare = _norm_str(props.get("fullFare"))
        updated = _norm_str(props.get("lastUpdateDate"))
        grouped[(route_id, route_seq, special_type)].add((fare, updated))
    return {k: sorted(v) for k, v in grouped.items()}


def refresh_csv(
    csv_path: Path,
    source_data: dict[str, dict[str, Any]],
    *,
    dry_run: bool = False,
) -> dict[str, Any]:
    """Update fullFare and lastUpdateDate in csv_path from source_data."""
    raw = csv_path.read_bytes()
    has_bom = raw.startswith(b"\xef\xbb\xbf")
    has_crlf = b"\r\n" in raw
    encoding = "utf-8-sig" if has_bom else "utf-8"
    lineterminator = "\r\n" if has_crlf else "\n"

    text = raw.decode(encoding)
    reader = csv.DictReader(io.StringIO(text, newline=""))
    fieldnames = reader.fieldnames
    if not fieldnames:
        raise RuntimeError(f"Empty CSV header in {csv_path}")
    rows = list(reader)

    fares_by_source: dict[str, dict[tuple[str, str, str], list[tuple[str, str]]]] = {
        name: extract_fares(payload) for name, payload in source_data.items()
    }

    csv_keys_by_source: dict[str, set[tuple[str, str, str]]] = defaultdict(set)
    updated_count = 0
    unchanged_count = 0
    unmatched_keys: list[tuple[str, str, str]] = []
    ambiguous_keys: list[tuple[str, str, str]] = []

    for row in rows:
        company = _norm_str(row.get("companyCode"))
        src = COMPANY_TO_SOURCE.get(company)
        if src not in fares_by_source:
            continue
        key = (
            _norm_str(row.get("routeId")),
            _norm_str(row.get("routeSeq")),
            _norm_str(row.get("specialType")),
        )
        csv_keys_by_source[src].add(key)
        candidates = fares_by_source[src].get(key)
        if not candidates:
            unmatched_keys.append(key)
            continue
        if len(candidates) > 1:
            ambiguous_keys.append(key)
            continue
        new_fare, new_updated = candidates[0]
        old_fare = _norm_str(row.get("fullFare"))
        old_updated = _norm_str(row.get("lastUpdateDate"))
        if old_fare != new_fare or old_updated != new_updated:
            row["fullFare"] = new_fare
            row["lastUpdateDate"] = new_updated
            updated_count += 1
        else:
            unchanged_count += 1

    new_keys: list[tuple[str, tuple[str, str, str]]] = []
    for src, fare_map in fares_by_source.items():
        seen = csv_keys_by_source.get(src, set())
        for key in sorted(fare_map):
            if key not in seen:
                new_keys.append((src, key))

    if not dry_run:
        buf = io.StringIO()
        writer = csv.DictWriter(buf, fieldnames=fieldnames, lineterminator=lineterminator)
        writer.writeheader()
        for row in rows:
            writer.writerow(row)
        out_bytes = buf.getvalue().encode(encoding)
        tmp_path = csv_path.with_suffix(csv_path.suffix + ".tmp")
        tmp_path.write_bytes(out_bytes)
        tmp_path.replace(csv_path)

    return {
        "updated": updated_count,
        "unchanged": unchanged_count,
        "unmatched": len(unmatched_keys),
        "ambiguous": len(ambiguous_keys),
        "new": len(new_keys),
        "unmatched_sample": unmatched_keys[:10],
        "ambiguous_sample": ambiguous_keys[:10],
        "new_sample": new_keys[:10],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Refresh fullFare and lastUpdateDate in tools/official/official_routes.csv"
    )
    parser.add_argument("--csv", type=Path, default=DEFAULT_CSV, help="Path to official_routes.csv")
    parser.add_argument(
        "--sources",
        default="gmb,bus,ferry,tram",
        help="Comma-separated list of sources to refresh (default: gmb,bus,ferry,tram)",
    )
    parser.add_argument("--dry-run", action="store_true", help="Report changes without writing CSV")
    args = parser.parse_args(argv)

    source_names = [s.strip() for s in args.sources.split(",") if s.strip()]
    unknown = [s for s in source_names if s not in SOURCES]
    if unknown:
        print(f"ERROR: unknown sources: {unknown}", file=sys.stderr)
        return 2

    source_data: dict[str, dict[str, Any]] = {}
    for name in source_names:
        url, min_bytes = SOURCES[name]
        try:
            print(f"Downloading {name}: {url} ...")
            source_data[name] = download_json(url, min_bytes=min_bytes)
        except Exception as exc:
            print(f"ERROR: failed to download {name} from {url}: {exc}", file=sys.stderr)
            return 1

    report = refresh_csv(args.csv, source_data, dry_run=args.dry_run)
    print(
        f"Done ({'dry-run' if args.dry_run else 'wrote'}): "
        f"updated={report['updated']} unchanged={report['unchanged']} "
        f"unmatched={report['unmatched']} ambiguous={report['ambiguous']} new={report['new']}"
    )
    if report["unmatched_sample"]:
        print(f"  unmatched sample: {report['unmatched_sample']}")
    if report["ambiguous_sample"]:
        print(f"  ambiguous sample: {report['ambiguous_sample']}")
    if report["new_sample"]:
        print(f"  new sample: {report['new_sample']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
