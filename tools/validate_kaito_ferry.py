#!/usr/bin/env python3
"""Schema and sanity validator for tools/kaito_ferry.json."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

TIME_RE = re.compile(r"^(?:[01]\d|2[0-3]):[0-5]\d$")
ISO_UTC_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")

HK_LAT_MIN, HK_LAT_MAX = 22.10, 22.60
HK_LNG_MIN, HK_LNG_MAX = 113.80, 114.50


def validate_kaito_data(data: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    if not isinstance(data, dict):
        return ["Top-level JSON must be an object"]

    routes = data.get("routes")
    if not isinstance(routes, list) or not routes:
        return ["'routes' must be a non-empty list"]

    seen_ids: set[str] = set()
    for ri, route in enumerate(routes):
        prefix = f"routes[{ri}]"
        if not isinstance(route, dict):
            errors.append(f"{prefix}: must be object")
            continue

        rid = route.get("id")
        if not isinstance(rid, str) or not rid.strip():
            errors.append(f"{prefix}: missing/empty 'id'")
        elif rid in seen_ids:
            errors.append(f"{prefix}: duplicate route id '{rid}'")
        else:
            seen_ids.add(rid)
            prefix = f"route '{rid}'"

        for field in ("routeName", "operator"):
            val = route.get(field)
            if not isinstance(val, str) or not val.strip():
                errors.append(f"{prefix}: missing/empty '{field}'")

        # Piers validation
        piers = route.get("piers")
        pier_ids: set[str] = set()
        if not isinstance(piers, list) or len(piers) < 2:
            errors.append(f"{prefix}: 'piers' must have >=2 entries")
        else:
            for pi, p in enumerate(piers):
                pp = f"{prefix}.piers[{pi}]"
                if not isinstance(p, dict):
                    errors.append(f"{pp}: must be object")
                    continue
                pid = p.get("id")
                if not isinstance(pid, str) or not pid.strip():
                    errors.append(f"{pp}: missing/empty 'id'")
                else:
                    pier_ids.add(pid)
                for field in ("nameZh", "nameEn", "coordSource"):
                    if not isinstance(p.get(field), str) or not p[field].strip():
                        errors.append(f"{pp}: missing/empty '{field}'")
                lat, lng = p.get("lat"), p.get("lng")
                if (lat is None) != (lng is None):
                    errors.append(f"{pp}: lat and lng must both be set or both null")
                elif lat is not None:
                    if not isinstance(lat, (int, float)) or not isinstance(lng, (int, float)):
                        errors.append(f"{pp}: lat/lng must be numbers")
                    elif not (HK_LAT_MIN <= lat <= HK_LAT_MAX and HK_LNG_MIN <= lng <= HK_LNG_MAX):
                        errors.append(f"{pp}: coordinates ({lat}, {lng}) outside HK bbox")

        # Bounds validation (must contain O/I pair)
        bounds = route.get("bounds")
        seen_bounds: set[str] = set()
        if not isinstance(bounds, list) or not bounds:
            errors.append(f"{prefix}: 'bounds' must be non-empty list")
        else:
            for bi, b in enumerate(bounds):
                bp = f"{prefix}.bounds[{bi}]"
                if not isinstance(b, dict):
                    errors.append(f"{bp}: must be object")
                    continue
                bcode = b.get("bound")
                if bcode not in ("O", "I"):
                    errors.append(f"{bp}: 'bound' must be 'O' or 'I', got {bcode!r}")
                elif bcode in seen_bounds:
                    errors.append(f"{bp}: duplicate bound '{bcode}'")
                else:
                    seen_bounds.add(bcode)

                for pf in ("fromPier", "toPier"):
                    pv = b.get(pf)
                    if not isinstance(pv, str) or pv not in pier_ids:
                        errors.append(f"{bp}: '{pf}'={pv!r} missing from route piers")
                if b.get("fromPier") == b.get("toPier"):
                    errors.append(f"{bp}: fromPier and toPier must differ")

                dur = b.get("durationMin")
                if not isinstance(dur, int) or isinstance(dur, bool) or dur <= 0:
                    errors.append(f"{bp}: 'durationMin' must be positive int")

                deps = b.get("departures")
                if not isinstance(deps, list) or not deps:
                    errors.append(f"{bp}: 'departures' must be non-empty list")
                else:
                    for di, d in enumerate(deps):
                        dp = f"{bp}.departures[{di}]"
                        if not isinstance(d, dict):
                            errors.append(f"{dp}: must be object")
                            continue
                        if not isinstance(d.get("dayType"), str) or not d["dayType"].strip():
                            errors.append(f"{dp}: missing/empty 'dayType'")
                        if not isinstance(d.get("remark"), str):
                            errors.append(f"{dp}: 'remark' must be string")
                        times = d.get("times")
                        if not isinstance(times, list) or not times:
                            errors.append(f"{dp}: 'times' must be non-empty list")
                        else:
                            for ti, tm in enumerate(times):
                                if not isinstance(tm, str) or not TIME_RE.match(tm):
                                    errors.append(f"{dp}.times[{ti}]: invalid HH:MM {tm!r}")

                fares = b.get("fares")
                if not isinstance(fares, list) or not fares:
                    errors.append(f"{bp}: 'fares' must be non-empty list")
                else:
                    for fi, f in enumerate(fares):
                        fp = f"{bp}.fares[{fi}]"
                        if not isinstance(f, dict):
                            errors.append(f"{fp}: must be object")
                            continue
                        if not isinstance(f.get("class"), str) or not f["class"].strip():
                            errors.append(f"{fp}: missing/empty 'class'")
                        for k in ("adult", "child"):
                            v = f.get(k)
                            if not isinstance(v, (int, float)) or isinstance(v, bool) or v <= 0:
                                errors.append(f"{fp}: '{k}' must be positive number, got {v!r}")
                        if "elderly" in f and f["elderly"] is not None:
                            v = f["elderly"]
                            if not isinstance(v, (int, float)) or isinstance(v, bool) or v <= 0:
                                errors.append(f"{fp}: 'elderly' must be positive number, got {v!r}")

            if seen_bounds != {"O", "I"}:
                errors.append(f"{prefix}: expected bounds pair O & I, got {sorted(seen_bounds)}")

        # Source metadata validation
        src = route.get("source")
        if not isinstance(src, dict):
            errors.append(f"{prefix}: missing 'source' object")
        else:
            url = src.get("url")
            if not isinstance(url, str) or not url.startswith("https://hkferry.fandom.com/zh/wiki/"):
                errors.append(f"{prefix}.source: invalid url {url!r}")
            rev = src.get("revisionId")
            if not isinstance(rev, int) or isinstance(rev, bool) or rev <= 0:
                errors.append(f"{prefix}.source: invalid revisionId {rev!r}")
            ret = src.get("retrievedAt")
            if not isinstance(ret, str) or not ISO_UTC_RE.match(ret):
                errors.append(f"{prefix}.source: invalid retrievedAt {ret!r}")
            if src.get("license") != "CC-BY-SA 3.0 (Fandom)":
                errors.append(f"{prefix}.source: unexpected license {src.get('license')!r}")
            if src.get("attribution") != "香港渡輪大典 (hkferry.fandom.com)":
                errors.append(f"{prefix}.source: unexpected attribution {src.get('attribution')!r}")

    return errors


def main(argv: list[str] | None = None) -> int:
    path = Path(argv[0]) if argv else Path(__file__).resolve().parent / "kaito_ferry.json"
    data = json.loads(path.read_text(encoding="utf-8"))
    errors = validate_kaito_data(data)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1
    total_routes = len(data["routes"])
    total_piers = sum(len(r["piers"]) for r in data["routes"])
    with_coords = sum(1 for r in data["routes"] for p in r["piers"] if p["lat"] is not None)
    print(f"OK: validated {total_routes} kaito routes ({with_coords}/{total_piers} piers with HK coords)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
