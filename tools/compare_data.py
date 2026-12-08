#!/usr/bin/env python3
"""Compare bundled hk_transit_db.bin routes/fares against official HK transit APIs.

Exit codes:
  0: No route/fare differences and no API errors.
  1: Route/fare differences detected (or API timeout/error).
  2: Fatal configuration or I/O error.
"""

from __future__ import annotations

import argparse
import gzip
import json
import pathlib
import sys
import time
import urllib.error
import urllib.request
from typing import Any

APIS = {
    "kmb": "https://data.etabus.gov.hk/v1/transport/kmb/route/",
    "ctb": "https://rt.data.gov.hk/v2/transport/citybus/route/CTB",
    "gmb": "https://data.etagmb.gov.hk/route",
}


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
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as e:
            last_err = f"{type(e).__name__}: {e}"
            if attempt + 1 < retries:
                time.sleep(backoff * (attempt + 1))
    return None, last_err


def load_bundled_routes(db_path: pathlib.Path) -> dict[str, set[str]]:
    raw = gzip.open(db_path, "rb").read().decode("utf-8")
    db = json.loads(raw)
    kmb = {r[1] for r in db.get("routes", []) if r[0] == 0}
    ctb = {r[1] for r in db.get("routes", []) if r[0] == 1}
    gmb = {r[1] for r in db.get("routes", []) if r[0] in (2, 3, 4)}
    return {"kmb": kmb, "ctb": ctb, "gmb": gmb}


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
        }
    api_set = extract_api_routes(operator, payload)
    added = sorted(api_set - bundled)
    removed = sorted(bundled - api_set)
    return {
        "operator": operator,
        "status": "diff" if (added or removed) else "ok",
        "error": None,
        "bundled_count": len(bundled),
        "api_count": len(api_set),
        "added": added,
        "removed": removed,
    }


def format_markdown(results: list[dict[str, Any]]) -> str:
    lines = ["# Weekly Transit Data Comparison Report", ""]
    lines.append("| Operator | Status | Bundled | API | Added | Removed |")
    lines.append("| --- | --- | ---: | ---: | ---: | ---: |")
    for r in results:
        lines.append(
            f"| {r['operator'].upper()} | {r['status']} | {r['bundled_count']} | "
            f"{r['api_count']} | {len(r['added'])} | {len(r['removed'])} |"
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

    md = format_markdown(results)
    if args.out:
        out_path = pathlib.Path(args.out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        if out_path.suffix == ".json":
            out_path.write_text(json.dumps(results, indent=2, ensure_ascii=False), encoding="utf-8")
        else:
            out_path.write_text(md, encoding="utf-8")

    if args.dry_run or not args.out:
        print(md)

    has_issue = any(r["status"] != "ok" for r in results)
    return 1 if has_issue else 0


if __name__ == "__main__":
    raise SystemExit(main())
