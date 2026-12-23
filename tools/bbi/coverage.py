"""Measure BBI alignment coverage by expanded pair and wildcard cross-route risk.

Report only; reuses build_alignment_report() and compile_blueprint().
"""

from __future__ import annotations

import argparse
import gzip
import json
import shutil
import sys
import tempfile
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

try:
    from tools.bbi.align_directions import (
        DEFAULT_DB,
        build_alignment_report,
        route_id,
    )
    from tools.bbi.compile_rules import compile_blueprint
    from tools.bbi.lookup import BLUEPRINT_DIR, rule_leg_set
except ImportError:
    from align_directions import DEFAULT_DB, build_alignment_report, route_id
    from compile_rules import compile_blueprint
    from lookup import BLUEPRINT_DIR, rule_leg_set

RESOLVED_CLASSES = frozenset(
    {"EXACT", "NORMALIZED", "MULTI_VARIANT", "LOOP", "LAST_STOP"}
)
UNRESOLVED_CLASSES = frozenset(
    {"AMBIGUOUS", "DIRECTION_UNMATCHED", "ROUTE_NOT_FOUND", "OPERATOR_NOT_IN_DB"}
)


def _load_route_info(db_path: Path) -> dict[str, dict[str, str]]:
    with gzip.open(db_path, "rb") as f:
        db = json.loads(f.read().decode("utf-8"))
    info: dict[str, dict[str, str]] = {}
    for r in db["routes"]:
        cid = route_id(r)
        info[cid] = {
            "gtfsId": str(r[9]),
            "origZh": str(r[4]),
            "destZh": str(r[5]),
        }
    return info


def build_coverage_report(
    db_path: Path = DEFAULT_DB,
    blueprint_dir: Path = BLUEPRINT_DIR,
) -> dict[str, Any]:
    alignment = build_alignment_report(db_path=db_path, blueprint_dir=blueprint_dir)
    compiled = compile_blueprint(blueprint_dir=blueprint_dir)
    rules = compiled["rules"]
    route_sets = compiled["route_sets"]

    totals = alignment["totals_by_class"]
    resolved_legs = sum(totals[c] for c in RESOLVED_CLASSES)
    wildcard_legs = totals["WILDCARD"]
    unresolved_legs = sum(totals[c] for c in UNRESOLVED_CLASSES)

    if resolved_legs != 2636:
        raise ValueError(f"Expected 2636 resolved legs, got {resolved_legs}")
    if wildcard_legs != 1320:
        raise ValueError(f"Expected 1320 WILDCARD legs, got {wildcard_legs}")
    if unresolved_legs != 839:
        raise ValueError(f"Expected 839 unresolved legs, got {unresolved_legs}")

    leg_entry: dict[tuple[str, str], dict[str, Any]] = {
        (e["operator"], e["leg"]): e for e in alignment["non_exact"]
    }

    def leg_class(op: str, leg: str) -> str:
        e = leg_entry.get((op, leg))
        return "EXACT" if e is None else e["class"]

    expanded: set[tuple[str, str, str, str, str]] = set()
    pair_totals: Counter[str] = Counter()
    by_op_pair: dict[str, dict[str, int]] = defaultdict(
        lambda: {"BOTH_RESOLVED": 0, "HAS_WILDCARD": 0, "HAS_UNRESOLVED": 0}
    )
    unresolved_by_class: Counter[str] = Counter()
    unresolved_by_op: Counter[str] = Counter()

    for r in rules:
        rid = r["rule_id"]
        op1 = r["first_operator"]
        op2 = r["second_operator"]
        excl = r["exclude_self"]
        flegs = rule_leg_set(r, "from", route_sets)
        tlegs = rule_leg_set(r, "to", route_sets)
        for l1 in flegs:
            for l2 in tlegs:
                if excl and op1 == op2 and l1 == l2:
                    continue
                tup = (rid, op1, l1, op2, l2)
                if tup in expanded:
                    continue
                expanded.add(tup)

                c1 = leg_class(op1, l1)
                c2 = leg_class(op2, l2)
                op_pair_key = f"{op1}->{op2}"

                if c1 in UNRESOLVED_CLASSES or c2 in UNRESOLVED_CLASSES:
                    pcls = "HAS_UNRESOLVED"
                    seen_cls: set[str] = set()
                    seen_op: set[str] = set()
                    if c1 in UNRESOLVED_CLASSES:
                        seen_cls.add(c1)
                        seen_op.add(op1)
                    if c2 in UNRESOLVED_CLASSES:
                        seen_cls.add(c2)
                        seen_op.add(op2)
                    for uc in seen_cls:
                        unresolved_by_class[uc] += 1
                    for uo in seen_op:
                        unresolved_by_op[uo] += 1
                elif c1 == "WILDCARD" or c2 == "WILDCARD":
                    pcls = "HAS_WILDCARD"
                else:
                    pcls = "BOTH_RESOLVED"

                pair_totals[pcls] += 1
                by_op_pair[op_pair_key][pcls] += 1

    total_pairs = len(expanded)
    sum_classes = sum(pair_totals.values())
    if total_pairs != 128396:
        raise ValueError(f"Expected 128396 unique expanded pairs, got {total_pairs}")
    if sum_classes != 128396:
        raise ValueError(f"Expected pair classes to sum to 128396, got {sum_classes}")

    # Wildcard cross-route risk: WILDCARD legs whose candidates have >1 distinct gtfsId
    route_info = _load_route_info(db_path)
    wc_risk_legs_by_op: Counter[str] = Counter()
    wc_risk_pairs_by_op: Counter[str] = Counter()
    gmb_wc_examples: list[dict[str, Any]] = []

    for e in alignment["non_exact"]:
        if e["class"] != "WILDCARD":
            continue
        gtfs_ids = {c.split("|")[4] for c in e["candidates"]}
        if len(gtfs_ids) <= 1:
            continue
        op = e["operator"]
        wc_risk_legs_by_op[op] += 1
        wc_risk_pairs_by_op[op] += e["affected_pairs"]
        if op == "GMB":
            cands_detail = [
                {
                    "id": cid,
                    "gtfsId": route_info[cid]["gtfsId"],
                    "origZh": route_info[cid]["origZh"],
                    "destZh": route_info[cid]["destZh"],
                }
                for cid in e["candidates"]
            ]
            gmb_wc_examples.append(
                {
                    "operator": op,
                    "leg": e["leg"],
                    "affected_pairs": e["affected_pairs"],
                    "distinct_gtfs_ids": len(gtfs_ids),
                    "candidates": cands_detail,
                }
            )

    gmb_wc_examples.sort(key=lambda x: x["leg"])
    gmb_wc_examples_30 = gmb_wc_examples[:30]

    # Top 50 unresolved legs by affected pairs
    unresolved_entries = [
        {
            "operator": e["operator"],
            "leg": e["leg"],
            "class": e["class"],
            "affected_pairs": e["affected_pairs"],
            "candidate_count": len(e["candidates"]),
        }
        for e in alignment["non_exact"]
        if e["class"] in UNRESOLVED_CLASSES
    ]
    unresolved_entries.sort(
        key=lambda x: (-x["affected_pairs"], x["operator"], x["leg"])
    )
    top_50_unresolved = unresolved_entries[:50]

    print(
        f"GATE leg classes: resolved={resolved_legs}, WILDCARD={wildcard_legs}, "
        f"unresolved={unresolved_legs}"
    )
    print(
        f"GATE expanded pairs: {total_pairs} "
        f"(BOTH_RESOLVED={pair_totals['BOTH_RESOLVED']}, "
        f"HAS_WILDCARD={pair_totals['HAS_WILDCARD']}, "
        f"HAS_UNRESOLVED={pair_totals['HAS_UNRESOLVED']}, sum={sum_classes})"
    )

    return {
        "leg_class_summary": {
            "resolved": resolved_legs,
            "WILDCARD": wildcard_legs,
            "unresolved": unresolved_legs,
        },
        "total_expanded_pairs": total_pairs,
        "pair_totals": {
            "BOTH_RESOLVED": pair_totals["BOTH_RESOLVED"],
            "HAS_WILDCARD": pair_totals["HAS_WILDCARD"],
            "HAS_UNRESOLVED": pair_totals["HAS_UNRESOLVED"],
        },
        "by_operator_pair": {k: by_op_pair[k] for k in sorted(by_op_pair)},
        "unresolved_by_class": {
            k: unresolved_by_class[k] for k in sorted(unresolved_by_class)
        },
        "unresolved_by_operator": {
            k: unresolved_by_op[k] for k in sorted(unresolved_by_op)
        },
        "wildcard_cross_route_risk": {
            "by_operator": {
                op: {
                    "legs": wc_risk_legs_by_op[op],
                    "affected_pairs": wc_risk_pairs_by_op[op],
                }
                for op in sorted(wc_risk_legs_by_op)
            },
            "gmb_examples": gmb_wc_examples_30,
        },
        "top_50_unresolved_legs": top_50_unresolved,
    }


def write_deterministic_json(path: Path, data: Any) -> None:
    payload = json.dumps(
        data,
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    ).encode("utf-8")
    path.write_bytes(payload)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Measure BBI alignment coverage by expanded pair and wildcard risk."
    )
    parser.add_argument("--db", type=Path, default=DEFAULT_DB)
    parser.add_argument("--blueprint-dir", type=Path, default=BLUEPRINT_DIR)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    report = build_coverage_report(args.db, args.blueprint_dir)

    out_path: Path = args.out
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out_path.parent) as tmp_dir_str:
        tmp_file = Path(tmp_dir_str) / out_path.name
        write_deterministic_json(tmp_file, report)
        shutil.move(str(tmp_file), str(out_path))

    return 0


if __name__ == "__main__":
    sys.exit(main())
