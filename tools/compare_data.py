#!/usr/bin/env python3
"""Compare bundled hk_transit_db.bin routes/fares against official HK transit APIs.

Exit codes:
  0: No non-allowlisted route/fare differences and no API errors.
  1: Non-allowlisted route/fare differences detected (or API timeout/error).
  2: Fatal configuration or I/O error.
"""

from __future__ import annotations

import argparse
import gzip
import json
import pathlib
import re
import sys
import time
import urllib.error
import urllib.request
from typing import Any

TOOLS_DIR = pathlib.Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import compare_fares  # noqa: E402

APIS = {
    "kmb": "https://data.etabus.gov.hk/v1/transport/kmb/route/",
    "ctb": "https://rt.data.gov.hk/v2/transport/citybus/route/CTB",
    "gmb": "https://data.etagmb.gov.hk/route",
}

# Special event / racecourse / cemetery / non-daily shuttle routes excluded from regular DB builds.
SPECIAL_EVENT_RE = re.compile(r"^(?:SP\d+[A-Z]?|PB\d+|X\d+[A-Z]?|\d+R|\d+S|848|868|869|872X?|887|888|889|891|893|9C|H0|H20|NT3|ONPA|TCD4)$")


def fetch_json_with_retry(
    url: str,
    retries: int = 3,
    timeout: float = 15.0,
    backoff: float = 1.5,
) -> tuple[dict[str, Any] | None, str | None]:
    last_err: str | None = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "hk-commute-compare/1.0"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8")), None
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError) as e:
            last_err = f"{type(e).__name__}: {e}"
            if attempt + 1 < retries:
                time.sleep(backoff * (attempt + 1))
    return None, last_err


def load_bundled_routes(db_path: pathlib.Path) -> dict[str, set[str]]:
    raw = gzip.open(db_path, "rb").read().decode("utf-8")
    db = json.loads(raw)
    routes = db.get("routes", [])
    # Matches build_transit_db.py _map_co_to_opcode:
    # 0=KMB, 1=CTB, 2=MTR, 3=LWB, 4=GMB, 5=KMB+CTB joint
    kmb = {str(r[1]) for r in routes if r[0] in (0, 3, 5)}
    ctb = {str(r[1]) for r in routes if r[0] in (1, 5)}
    gmb = {str(r[1]) for r in routes if r[0] == 4}
    mtr = {str(r[1]) for r in routes if r[0] == 2}
    return {"kmb": kmb, "ctb": ctb, "gmb": gmb, "mtr": mtr}


def extract_api_routes(operator: str, payload: dict[str, Any]) -> set[str]:
    if operator in ("kmb", "ctb"):
        return {str(x["route"]) for x in payload.get("data", []) if "route" in x}
    if operator == "gmb":
        out: set[str] = set()
        for lst in payload.get("data", {}).get("routes", {}).values():
            out.update(str(r) for r in lst)
        return out
    return set()


def compare_operator(
    operator: str,
    bundled: set[str],
    payload: dict[str, Any] | None,
    error: str | None,
    *,
    allowlist_routes: set[str] | None = None,
) -> dict[str, Any]:
    if error is not None or payload is None:
        return {
            "operator": operator,
            "status": "error",
            "error": error or "empty payload",
            "bundled_count": len(bundled),
            "api_count": 0,
            "added": [],
            "removed": [],
            "allowlisted_added": [],
        }
    api_set = extract_api_routes(operator, payload)
    raw_added = sorted(api_set - bundled)
    allow_set = allowlist_routes or set()
    added = [r for r in raw_added if not SPECIAL_EVENT_RE.match(r) and r not in allow_set]
    allowlisted_added = [r for r in raw_added if r not in added]
    removed = sorted(bundled - api_set)
    status = "diff" if (added or removed) else ("allowlisted" if allowlisted_added else "ok")
    return {
        "operator": operator,
        "status": status,
        "error": None,
        "bundled_count": len(bundled),
        "api_count": len(api_set),
        "added": added,
        "removed": removed,
        "allowlisted_added": allowlisted_added,
    }


def check_bundled_fares(official_csv: pathlib.Path) -> dict[str, Any]:
    if not official_csv.exists():
        return {"status": "skipped", "non_allowlisted": 0, "summary": "official_routes.csv missing"}
    import contextlib
    import io
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        try:
            compare_fares.main()
            rc = 0
        except SystemExit as e:
            rc = int(e.code) if isinstance(e.code, int) else 1
    out_lines = [l.strip() for l in buf.getvalue().splitlines() if l.strip()]
    summary = next((l for l in out_lines if l.startswith("Summary:")), "ok")
    return {
        "status": "diff" if rc != 0 else "ok",
        "non_allowlisted": 1 if rc != 0 else 0,
        "summary": summary,
    }


def check_mtr_stations(db_path: pathlib.Path, mtr_csv: pathlib.Path) -> dict[str, Any]:
    if not mtr_csv.exists():
        return {"status": "skipped", "missing_lines": [], "missing_stations": []}
    import csv
    db = json.loads(gzip.open(db_path, "rb").read().decode("utf-8"))
    bundled_lines = {str(r[1]) for r in db.get("routes", []) if r[0] == 2}
    bundled_stops = {str(s[0]) for s in db.get("stops", [])}
    off_lines: set[str] = set()
    off_stations: set[str] = set()
    with open(mtr_csv, "r", encoding="utf-8-sig") as f:
        for row in csv.DictReader(f):
            lc = str(row.get("Line Code", "")).strip()
            sc = str(row.get("Station Code", "")).strip()
            if lc:
                off_lines.add(lc)
            if sc:
                off_stations.add(sc)
    missing_lines = sorted(off_lines - bundled_lines)
    missing_stations = sorted(off_stations - bundled_stops)
    return {
        "status": "diff" if (missing_lines or missing_stations) else "ok",
        "official_lines": len(off_lines),
        "official_stations": len(off_stations),
        "missing_lines": missing_lines,
        "missing_stations": missing_stations,
    }


def format_markdown(
    results: list[dict[str, Any]],
    fare_summary: dict[str, Any] | None = None,
    mtr_summary: dict[str, Any] | None = None,
) -> str:
    lines = ["# Weekly Transit Data Comparison Report", ""]
    lines.append("| Operator | Status | Bundled | API | Added | Allowlisted | Removed |")
    lines.append("| --- | --- | ---: | ---: | ---: | ---: | ---: |")
    for r in results:
        lines.append(
            f"| {r['operator'].upper()} | {r['status']} | {r['bundled_count']} | "
            f"{r['api_count']} | {len(r['added'])} | {len(r['allowlisted_added'])} | {len(r['removed'])} |"
        )
    if fare_summary is not None:
        lines.append("")
        lines.append(f"**Official CSV Fare Check**: status=`{fare_summary['status']}`, {fare_summary['summary']}")
    if mtr_summary is not None:
        lines.append(
            f"**Official MTR Rail Check**: status=`{mtr_summary['status']}`, "
            f"lines={mtr_summary.get('official_lines', 0)}, stations={mtr_summary.get('official_stations', 0)}, "
            f"missing_lines={mtr_summary['missing_lines']}, missing_stations={mtr_summary['missing_stations']}"
        )
    lines.append("")
    for r in results:
        if r["error"]:
            lines.append(f"## {r['operator'].upper()} Error\n`{r['error']}`\n")
        elif r["added"] or r["removed"]:
            lines.append(f"## {r['operator'].upper()} Diff")
            if r["added"]:
                lines.append(f"- Added ({len(r['added'])}): {', '.join(r['added'][:30])}")
            if r["removed"]:
                lines.append(f"- Removed ({len(r['removed'])}): {', '.join(r['removed'][:30])}")
            lines.append("")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Compare bundled transit DB against official APIs.")
    parser.add_argument("--db", default="assets/hk_transit_db.bin", help="Path to bundled hk_transit_db.bin")
    parser.add_argument("--offline", type=str, default=None, help="Directory with kmb.json, ctb.json, gmb.json fixtures")
    parser.add_argument("--out", type=str, default=None, help="Output report path (.md or .json)")
    parser.add_argument("--dry-run", action="store_true", help="Print report to stdout without network writes")
    args = parser.parse_args(argv)

    db_path = pathlib.Path(args.db)
    if not db_path.exists():
        print(f"ERROR: DB not found: {db_path}", file=sys.stderr)
        return 2

    bundled = load_bundled_routes(db_path)
    results: list[dict[str, Any]] = []

    for op in ("kmb", "ctb", "gmb"):
        if args.offline:
            fx = pathlib.Path(args.offline) / f"{op}.json"
            if not fx.exists():
                results.append(compare_operator(op, bundled[op], None, f"missing fixture {fx}"))
                continue
            payload = json.loads(fx.read_text(encoding="utf-8"))
            results.append(compare_operator(op, bundled[op], payload, None))
        else:
            payload, err = fetch_json_with_retry(APIS[op])
            results.append(compare_operator(op, bundled[op], payload, err))
            time.sleep(0.5)

    fare_summary = check_bundled_fares(TOOLS_DIR / "official" / "official_routes.csv")
    mtr_summary = check_mtr_stations(db_path, TOOLS_DIR / "official" / "mtr_rail_station_sequence.csv")
    md = format_markdown(results, fare_summary=fare_summary, mtr_summary=mtr_summary)
    if args.out:
        out_path = pathlib.Path(args.out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        if out_path.suffix == ".json":
            out_path.write_text(
                json.dumps(
                    {"operators": results, "fares": fare_summary, "mtr": mtr_summary},
                    indent=2,
                    ensure_ascii=False,
                ),
                encoding="utf-8",
            )
        else:
            out_path.write_text(md, encoding="utf-8")

    if args.dry_run or not args.out:
        print(md)

    has_issue = (
        any(r["status"] in ("diff", "error") for r in results)
        or fare_summary["non_allowlisted"] > 0
        or mtr_summary["status"] == "diff"
    )
    return 1 if has_issue else 0


if __name__ == "__main__":
    raise SystemExit(main())
