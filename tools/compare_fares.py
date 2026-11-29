#!/usr/bin/env python3
"""
Compare official TD route/fare data (tools/official/official_routes.csv)
against app transit DB (assets/hk_transit_db.bin).
Outputs tools/out/fare_diff.xlsx with sheets:
  Mismatch, OfficialOnly, AppOnly, Variants
Exits non-zero if any non-allowlisted full-route mismatch (> $0.05) exists.
"""
import csv
import gzip
import json
import os
import sys
from collections import defaultdict

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB_PATH = os.path.join(ROOT, "assets", "hk_transit_db.bin")
OFFICIAL_CSV = os.path.join(ROOT, "tools", "official", "official_routes.csv")
ALLOWLIST_PATH = os.path.join(ROOT, "tools", "fare_allowlist.json")
OUT_XLSX = os.path.join(ROOT, "tools", "out", "fare_diff.xlsx")


def load_db():
    with gzip.open(DB_PATH, "rb") as f:
        return json.loads(f.read().decode("utf-8"))


def load_official():
    rows = []
    with open(OFFICIAL_CSV, "r", encoding="utf-8-sig") as f:
        reader = csv.DictReader(f)
        for r in reader:
            rows.append(r)
    return rows


def load_allowlist():
    if not os.path.exists(ALLOWLIST_PATH):
        return {}
    with open(ALLOWLIST_PATH, "r", encoding="utf-8") as f:
        data = json.load(f)
    entries = data.get("allowlist", data) if isinstance(data, dict) else data
    out = {}
    if isinstance(entries, dict):
        for k, v in entries.items():
            out[k] = v if isinstance(v, str) else v.get("reason", "")
    elif isinstance(entries, list):
        for item in entries:
            key = f"{item.get('routeId','')}|{item.get('bound','')}"
            out[key] = item.get("reason", "")
    return out


def seq_to_bound(seq):
    s = str(seq).strip()
    if s == "1":
        return "O"
    if s == "2":
        return "I"
    return s


def main():
    os.makedirs(os.path.dirname(OUT_XLSX), exist_ok=True)
    db = load_db()
    official_rows = load_official()
    allowlist = load_allowlist()

    app_routes = db["routes"]
    # Index app routes by (gtfsId, bound)
    app_by_key = defaultdict(list)
    app_tram_by_name = defaultdict(list)
    for idx, r in enumerate(app_routes):
        mode = r[0]
        route_no = str(r[1])
        bound = str(r[2])
        orig_zh = r[3]
        dest_zh = r[4]
        stop_indices = r[7]
        fares = r[8] if len(r) > 8 and r[8] else []
        gtfs_id = str(r[9]) if len(r) > 9 and r[9] is not None else ""
        max_fare = max(fares) if fares else 0.0
        entry = {
            "idx": idx,
            "mode": mode,
            "routeNo": route_no,
            "bound": bound,
            "origZh": orig_zh,
            "destZh": dest_zh,
            "stopCount": len(stop_indices),
            "maxFare": float(max_fare),
            "gtfsId": gtfs_id,
        }
        if gtfs_id:
            app_by_key[(gtfs_id, bound)].append(entry)
        if mode == "tram":
            app_tram_by_name[(route_no, bound)].append(entry)

    # Index official rows by (routeId, bound)
    off_by_key = defaultdict(list)
    for r in official_rows:
        rid = str(r["routeId"]).strip()
        b = seq_to_bound(r["routeSeq"])
        off_by_key[(rid, b)].append(r)

    mismatches = []
    variants = []
    official_only = []
    app_only = []

    matched_app_indices = set()

    for (rid, bound), off_list in sorted(off_by_key.items()):
        # Pick primary official row (or iterate all if multiple specialTypes)
        app_list = app_by_key.get((rid, bound), [])
        # Tram fallback by routeNameC if companyCode == TRAM
        if not app_list and off_list[0].get("companyCode") == "TRAM":
            rname = off_list[0].get("routeNameC", "").strip()
            app_list = app_tram_by_name.get((rname, bound), [])

        if not app_list:
            for o in off_list:
                official_only.append(
                    [
                        rid,
                        o.get("companyCode", ""),
                        o.get("routeNameC", ""),
                        bound,
                        o.get("specialType", ""),
                        o.get("serviceMode", ""),
                        o.get("locStartNameC", ""),
                        o.get("locEndNameC", ""),
                        o.get("fullFare", ""),
                        o.get("stopCount", ""),
                    ]
                )
            continue

        for a in app_list:
            matched_app_indices.add(a["idx"])
            # Compare against official rows for this (rid, bound)
            # If multiple official rows exist (e.g. specialType), check if any matches within 0.05
            # and stopCount within 2
            best_off = off_list[0]
            try:
                off_stops = int(best_off.get("stopCount") or 0)
            except ValueError:
                off_stops = 0
            try:
                off_fare = float(best_off.get("fullFare") or 0.0)
            except ValueError:
                off_fare = 0.0

            # Check if any official row matches stopCount within 2
            full_match_off = None
            for o in off_list:
                try:
                    os_cnt = int(o.get("stopCount") or 0)
                except ValueError:
                    os_cnt = 0
                if abs(a["stopCount"] - os_cnt) <= 2:
                    full_match_off = o
                    break

            if full_match_off is None and off_stops > 0 and abs(a["stopCount"] - off_stops) > 2:
                variants.append(
                    [
                        rid,
                        best_off.get("companyCode", ""),
                        a["routeNo"],
                        bound,
                        a["mode"],
                        a["origZh"],
                        a["destZh"],
                        a["stopCount"],
                        off_stops,
                        a["maxFare"],
                        off_fare,
                    ]
                )
                continue

            ref_o = full_match_off or best_off
            try:
                ref_fare = float(ref_o.get("fullFare") or 0.0)
                ref_stops = int(ref_o.get("stopCount") or 0)
            except ValueError:
                ref_fare = 0.0
                ref_stops = 0

            diff = round(a["maxFare"] - ref_fare, 2)
            if abs(diff) > 0.05:
                allow_key = f"{rid}|{bound}"
                reason = allowlist.get(allow_key, "")
                mismatches.append(
                    [
                        rid,
                        ref_o.get("companyCode", ""),
                        a["routeNo"],
                        bound,
                        a["mode"],
                        a["origZh"],
                        a["destZh"],
                        a["stopCount"],
                        ref_stops,
                        a["maxFare"],
                        ref_fare,
                        diff,
                        "ALLOWLISTED" if reason else "MISMATCH",
                        reason,
                    ]
                )

    for idx, r in enumerate(app_routes):
        if idx not in matched_app_indices:
            fares = r[8] if len(r) > 8 and r[8] else []
            gtfs_id = str(r[9]) if len(r) > 9 and r[9] is not None else ""
            app_only.append(
                [
                    idx,
                    gtfs_id,
                    r[0],
                    str(r[1]),
                    str(r[2]),
                    r[3],
                    r[4],
                    len(r[7]),
                    float(max(fares)) if fares else 0.0,
                ]
            )

    try:
        from openpyxl import Workbook
    except ImportError:
        Workbook = None  # type: ignore[assignment]

    if Workbook is not None:
        wb = Workbook()
        ws_m = wb.active
        ws_m.title = "Mismatch"
        ws_m.append(
            [
                "routeId",
                "companyCode",
                "routeNo",
                "bound",
                "appMode",
                "origZh",
                "destZh",
                "appStopCount",
                "offStopCount",
                "appMaxFare",
                "offFullFare",
                "diff",
                "status",
                "allowlistReason",
            ]
        )
        for row in mismatches:
            ws_m.append(row)

        ws_o = wb.create_sheet("OfficialOnly")
        ws_o.append(
            [
                "routeId",
                "companyCode",
                "routeNameC",
                "bound",
                "specialType",
                "serviceMode",
                "locStartNameC",
                "locEndNameC",
                "fullFare",
                "stopCount",
            ]
        )
        for row in official_only:
            ws_o.append(row)

        ws_a = wb.create_sheet("AppOnly")
        ws_a.append(
            [
                "appIdx",
                "gtfsId",
                "mode",
                "routeNo",
                "bound",
                "origZh",
                "destZh",
                "stopCount",
                "maxFare",
            ]
        )
        for row in app_only:
            ws_a.append(row)

        ws_v = wb.create_sheet("Variants")
        ws_v.append(
            [
                "routeId",
                "companyCode",
                "routeNo",
                "bound",
                "appMode",
                "origZh",
                "destZh",
                "appStopCount",
                "offStopCount",
                "appMaxFare",
                "offFullFare",
            ]
        )
        for row in variants:
            ws_v.append(row)

        wb.save(OUT_XLSX)
        print(f"Wrote {OUT_XLSX}")
    else:
        print("Skipped xlsx report (openpyxl not installed)")

    non_allowlisted = [m for m in mismatches if m[12] != "ALLOWLISTED"]
    print(
        f"Summary: Mismatch={len(mismatches)} (non-allowlisted={len(non_allowlisted)}), "
        f"OfficialOnly={len(official_only)}, AppOnly={len(app_only)}, Variants={len(variants)}"
    )
    if non_allowlisted:
        sys.exit(1)


if __name__ == "__main__":
    main()
