"""Build bbi_rules_v2.bin (deterministic gzipped JSON) from blueprint and transit DB.

Reuses compile_blueprint() and build_alignment_report().
All gates use explicit raises so `python -O` cannot skip them.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import shutil
import sys
import tempfile
from collections import Counter
from pathlib import Path
from typing import Any

try:
    from tools.bbi.align_directions import (
        DEFAULT_DB,
        OP_TO_CODES,
        build_alignment_report,
        load_db_with_stops,
        norm_dest,
        route_id,
        split_leg,
        strip_stop_code,
    )
    from tools.bbi.compile_rules import compile_blueprint
    from tools.bbi.lookup import BLUEPRINT_DIR, rule_leg_set
except ImportError:
    from align_directions import (
        DEFAULT_DB,
        OP_TO_CODES,
        build_alignment_report,
        load_db_with_stops,
        norm_dest,
        route_id,
        split_leg,
        strip_stop_code,
    )
    from compile_rules import compile_blueprint
    from lookup import BLUEPRINT_DIR, rule_leg_set

DEFAULT_OUT = Path("bbi_rules_v2.bin")
JOINT_ROUTE_OP_FALLBACK: dict[tuple[str, str], int] = {
    ("CTB", "R8"): 5,
    ("LWB", "R8"): 5,
}
MANUAL_R8_BINDINGS: dict[tuple[str, str], list[str]] = {
    ("CTB", "R8@青嶼幹線巴士轉乘站"): ["5|R8|O|1|1453", "5|R8|O|2|8769"],
    ("CTB", "R8@青嶼幹線轉乘站"): ["5|R8|O|1|1453", "5|R8|O|2|8769"],
    ("LWB", "R8@往青嶼幹線轉車站"): ["5|R8|O|1|1453", "5|R8|O|2|8769"],
}
MANUAL_GMB_GTFS_OVERRIDES: dict[tuple[str, str], str] = {
    ("GMB", "26@土瓜灣(浙江街)方向班次"): "2002815",
    ("GMB", "31@往港島"): "2006738",
    ("GMB", "4A@往港島"): "2004095",
    ("GMB", "4A@往銅鑼灣/灣仔方向，只限石排灣至香港仔"): "2004095",
    ("GMB", "69A@往港島"): "2000819",
}
GENERAL_MTR_GMB_RULES = frozenset({"R0039", "R8722"})
VALID_UNTIL_MAP: dict[str, str] = {
    "R0039": "2028-06-30",
    "R8722": "2028-06-30",
}
MTR_OPS = frozenset({"MTR", "MTR/LRT"})
# Explicit table of all 36 MTR and MTR/LRT blueprint legs.
# Values: (heavy_rail_names_or_star, lrt_station_names)
#   "*" = any heavy-rail station, Airport Express (AEL) excluded.
MTR_LEG_TABLE: dict[tuple[str, str], tuple[str | tuple[str, ...], tuple[str, ...]]] = {
    ("MTR", "MTR"): ("*", ()),
    ("MTR", "MTR@不限"): ("*", ()),
    ("MTR", "ANY@所有港鐵站（輕鐵及機場快綫除外）出閘"): ("*", ()),
    ("MTR", "ANY@上水站出閘"): (("上水",), ()),
    ("MTR", "ANY@何文田站出閘"): (("何文田",), ()),
    ("MTR", "ANY@利東站出閘"): (("利東",), ()),
    ("MTR", "ANY@啟德 / 宋皇臺站出閘"): (("啟德", "宋皇臺"), ()),
    ("MTR", "ANY@大埔墟站入閘"): (("大埔墟",), ()),
    ("MTR", "ANY@大埔墟站出閘"): (("大埔墟",), ()),
    ("MTR", "ANY@太和站出閘"): (("太和",), ()),
    ("MTR", "ANY@會展站出閘"): (("會展",), ()),
    ("MTR", "ANY@東涌站入閘"): (("東涌",), ()),
    ("MTR", "ANY@東涌站出閘"): (("東涌",), ()),
    ("MTR", "ANY@海洋公園站出閘"): (("海洋公園",), ()),
    ("MTR", "ANY@調景嶺 / 將軍澳站出閘"): (("調景嶺", "將軍澳"), ()),
    ("MTR", "ANY@鑽石山站出閘"): (("鑽石山",), ()),
    ("MTR", "ANY@馬鞍山 / 烏溪沙站出閘"): (("馬鞍山", "烏溪沙"), ()),
    ("MTR", "ANY@黃竹坑站出閘"): (("黃竹坑",), ()),
    ("MTR", "TML@兆康站入閘"): (("兆康",), ()),
    ("MTR", "TML@兆康站出閘"): (("兆康",), ()),
    ("MTR", "TML@元朗站入閘"): (("元朗",), ()),
    ("MTR", "TML@元朗站出閘"): (("元朗",), ()),
    ("MTR", "TML@天水圍站入閘"): (("天水圍",), ()),
    ("MTR", "TML@天水圍站出閘"): (("天水圍",), ()),
    ("MTR", "TML@屯門站入閘"): (("屯門",), ()),
    ("MTR", "TML@屯門站出閘"): (("屯門",), ()),
    ("MTR/LRT", "ANY@兆康站入閘/入站"): (("兆康",), ("兆康",)),
    ("MTR/LRT", "ANY@兆康站出閘/出站"): (("兆康",), ("兆康",)),
    ("MTR/LRT", "ANY@元朗站入閘/入站"): (("元朗",), ("元朗",)),
    ("MTR/LRT", "ANY@元朗站出閘/出站"): (("元朗",), ("元朗",)),
    ("MTR/LRT", "ANY@天水圍站入閘/入站"): (("天水圍",), ("天水圍",)),
    ("MTR/LRT", "ANY@天水圍站出閘/出站"): (("天水圍",), ("天水圍",)),
    ("MTR/LRT", "ANY@屯門站入閘/入站"): (("屯門",), ("屯門",)),
    ("MTR/LRT", "ANY@屯門站出閘/出站"): (("屯門",), ("屯門",)),
    # Long Ping is heavy-rail only (no opCode 6 Light Rail stop in DB).
    ("MTR/LRT", "ANY@朗屏站入閘/入站"): (("朗屏",), ()),
    ("MTR/LRT", "ANY@朗屏站出閘/出站"): (("朗屏",), ()),
}
RESOLVED_CLASSES = frozenset(
    {"EXACT", "NORMALIZED", "MULTI_VARIANT", "LOOP", "LAST_STOP", "MTR_STATION_SET"}
)
UNRESOLVED_CLASSES = frozenset(
    {
        "GMB_AMBIGUOUS_ROUTE",
        "AMBIGUOUS",
        "DIRECTION_UNMATCHED",
        "ROUTE_NOT_FOUND",
        "OPERATOR_NOT_IN_DB",
    }
)
BLUEPRINT_FILES = (
    "rules.json.gz",
    "route_sets.json.gz",
    "direction_aliases.json.gz",
    "test_cases.json.gz",
)


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def write_deterministic_gzip_json(path: Path, data: Any) -> None:
    payload = json.dumps(
        data,
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    ).encode("utf-8")
    with open(path, "wb") as raw_f:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw_f, mtime=0) as gz:
            gz.write(payload)


def build_bin_payload(
    db_path: Path = DEFAULT_DB,
    blueprint_dir: Path = BLUEPRINT_DIR,
) -> dict[str, Any]:
    compiled = compile_blueprint(blueprint_dir=blueprint_dir)
    alignment = build_alignment_report(db_path=db_path, blueprint_dir=blueprint_dir)
    by_op_route, db_stops = load_db_with_stops(db_path)

    source_db_sha256 = _sha256_file(db_path)
    blueprint_hashes = {
        name: _sha256_file(blueprint_dir / name) for name in BLUEPRINT_FILES
    }

    raw_rules: list[dict[str, Any]] = compiled["rules"]
    route_sets: dict[str, dict[str, Any]] = compiled["route_sets"]

    # Build leg -> route_id table and unresolved legs list
    non_exact_map: dict[tuple[str, str], dict[str, Any]] = {
        (e["operator"], e["leg"]): e for e in alignment["non_exact"]
    }

    distinct_legs: set[tuple[str, str]] = set()
    expanded_pairs: set[tuple[str, str, str, str, str]] = set()
    for r in raw_rules:
        rid = r["rule_id"]
        op1 = r["first_operator"]
        op2 = r["second_operator"]
        excl = r["exclude_self"]
        flegs = rule_leg_set(r, "from", route_sets)
        tlegs = rule_leg_set(r, "to", route_sets)
        for l1 in flegs:
            distinct_legs.add((op1, l1))
        for l2 in tlegs:
            distinct_legs.add((op2, l2))
        for l1 in flegs:
            for l2 in tlegs:
                if excl and op1 == op2 and l1 == l2:
                    continue
                expanded_pairs.add((rid, op1, l1, op2, l2))

    leg_to_route_ids: dict[str, list[str]] = {}
    mtr_legs: dict[str, dict[str, Any]] = {}
    unresolved_legs: list[dict[str, Any]] = []
    leg_status: dict[tuple[str, str], str] = {}

    # Fail if any manual R8 binding or GMB gtfsId override leg no longer exists
    missing_manual_r8 = set(MANUAL_R8_BINDINGS.keys()) - distinct_legs
    if missing_manual_r8:
        raise ValueError(f"Manual R8 binding leg(s) not found in blueprint: {sorted(missing_manual_r8)}")
    missing_manual_gmb = set(MANUAL_GMB_GTFS_OVERRIDES.keys()) - distinct_legs
    if missing_manual_gmb:
        raise ValueError(f"Manual GMB override leg(s) not found in blueprint: {sorted(missing_manual_gmb)}")

    # Validate MTR_LEG_TABLE covers every MTR and MTR/LRT leg in blueprint exactly
    blueprint_mtr_legs = {(op, leg) for op, leg in distinct_legs if op in MTR_OPS}
    uncovered_mtr = blueprint_mtr_legs - set(MTR_LEG_TABLE.keys())
    if uncovered_mtr:
        raise ValueError(f"Uncovered MTR/MTR/LRT blueprint leg(s): {sorted(uncovered_mtr)}")
    stale_mtr = set(MTR_LEG_TABLE.keys()) - blueprint_mtr_legs
    if stale_mtr:
        raise ValueError(f"Stale MTR_LEG_TABLE leg(s) not in blueprint: {sorted(stale_mtr)}")

    # Index exact stop codes by Chinese name for heavy-rail MTR (opCode 2) and Light Rail (opCode 6)
    mtr_name_to_codes: dict[str, set[str]] = {}
    lrt_name_to_codes: dict[str, set[str]] = {}
    for (op_code, _), routes in by_op_route.items():
        if op_code == 2:
            for r in routes:
                for sid in r[7]:
                    s = db_stops[sid]
                    mtr_name_to_codes.setdefault(str(s[1]), set()).add(str(s[0]))
        elif op_code == 6:
            for r in routes:
                for sid in r[7]:
                    s = db_stops[sid]
                    lrt_name_to_codes.setdefault(str(s[1]), set()).add(str(s[0]))

    def _resolve_exact_code(name: str, mapping: dict[str, set[str]], label: str) -> str:
        hits = sorted(mapping.get(name, set()))
        if len(hits) != 1:
            raise ValueError(f"{label} station {name!r}: expected 1 exact code, got {hits}")
        return hits[0]

    # Pre-index GMB DB route IDs by gtfsId and validate all manual override gtfsIds exist
    gmb_routes_by_gtfs: dict[str, list[str]] = {}
    for (op_code, _), routes in by_op_route.items():
        if op_code != 4:
            continue
        for r in routes:
            gid = str(r[9])
            gmb_routes_by_gtfs.setdefault(gid, []).append(route_id(r))
    for gid in gmb_routes_by_gtfs:
        gmb_routes_by_gtfs[gid].sort()
    for key, target_gid in MANUAL_GMB_GTFS_OVERRIDES.items():
        if not gmb_routes_by_gtfs.get(target_gid):
            raise ValueError(f"Manual GMB override {key}: gtfsId {target_gid!r} not found in DB")

    for op, leg in sorted(distinct_legs):
        key_str = f"{op}|{leg}"
        route_no, direction = split_leg(leg)

        # MTR and MTR/LRT legs encoded as station-code sets (not in leg_to_route_ids)
        if (op, leg) in MTR_LEG_TABLE:
            hr_spec, lrt_names = MTR_LEG_TABLE[(op, leg)]
            codes: str | list[str]
            if hr_spec == "*":
                codes = "*"
            else:
                codes = sorted(_resolve_exact_code(n, mtr_name_to_codes, "MTR") for n in hr_spec)
            lrt_codes = sorted(_resolve_exact_code(n, lrt_name_to_codes, "LRT") for n in lrt_names)
            mtr_legs[key_str] = {"codes": codes, "lrt_codes": lrt_codes}
            leg_status[(op, leg)] = "MTR_STATION_SET"
            continue

        # Manual R8 interchange leg bindings (exact match)
        if (op, leg) in MANUAL_R8_BINDINGS:
            leg_to_route_ids[key_str] = sorted(MANUAL_R8_BINDINGS[(op, leg)])
            leg_status[(op, leg)] = "MANUAL"
            continue

        # Manual GMB single-gtfsId overrides (exact match, no strip/normalization)
        if (op, leg) in MANUAL_GMB_GTFS_OVERRIDES:
            target_gid = MANUAL_GMB_GTFS_OVERRIDES[(op, leg)]
            leg_to_route_ids[key_str] = list(gmb_routes_by_gtfs[target_gid])
            leg_status[(op, leg)] = "MANUAL"
            continue

        # Operator-wide wildcard ANY_GMB resolves to all GMB routes (explicit marker)
        if op == "GMB" and (route_no == "ANY_GMB"):
            leg_to_route_ids[key_str] = ["OPERATOR_WILDCARD:GMB"]
            leg_status[(op, leg)] = "WILDCARD"
            continue

        entry = non_exact_map.get((op, leg))
        if entry is None:
            # EXACT: look up exact route_id from DB
            cids = sorted(
                route_id(r)
                for code in OP_TO_CODES[op]
                for r in by_op_route.get((code, route_no), [])
                if str(r[5]) == direction
            )
            if len(cids) != 1:
                raise ValueError(
                    f"EXACT leg {op} {leg!r}: expected 1 DB route_id, got {cids}"
                )
            leg_to_route_ids[key_str] = cids
            leg_status[(op, leg)] = "EXACT"
            continue

        cls = entry["class"]
        if (
            cls == "WILDCARD"
            and op == "GMB"
            and route_no != "ANY_GMB"
            and len({c.split("|")[4] for c in entry["candidates"]}) > 1
        ):
            leg_status[(op, leg)] = "GMB_AMBIGUOUS_ROUTE"
            rules_used = list(entry["rules_used"])
            if "gmb_multi_gtfs_id" not in rules_used:
                rules_used.append("gmb_multi_gtfs_id")
            unresolved_legs.append(
                {
                    "operator": op,
                    "leg": leg,
                    "reason": "GMB_AMBIGUOUS_ROUTE",
                    "rules_used": rules_used,
                    "affected_pairs": entry["affected_pairs"],
                }
            )
            continue

        # Explicit per-route joint-operator fallback (e.g. CTB/LWB R8 -> opCode 5)
        # Direction must match the last stop; otherwise leave unresolved.
        if cls == "ROUTE_NOT_FOUND" and (op, route_no) in JOINT_ROUTE_OP_FALLBACK:
            fb_code = JOINT_ROUTE_OP_FALLBACK[(op, route_no)]
            norm_leg_dir, _ = norm_dest(direction)
            fb_hits: list[str] = []
            for r in by_op_route.get((fb_code, route_no), []):
                stop_indices = r[7]
                if not stop_indices:
                    continue
                raw_last = str(db_stops[stop_indices[-1]][1])
                stripped_last, _ = strip_stop_code(raw_last)
                norm_last, _ = norm_dest(stripped_last)
                if norm_last == norm_leg_dir:
                    fb_hits.append(route_id(r))
            if fb_hits:
                leg_to_route_ids[key_str] = sorted(fb_hits)
                leg_status[(op, leg)] = "LAST_STOP"
                continue

        leg_status[(op, leg)] = cls
        if cls in RESOLVED_CLASSES or cls == "WILDCARD":
            leg_to_route_ids[key_str] = list(entry["candidates"])
        else:
            unresolved_legs.append(
                {
                    "operator": op,
                    "leg": leg,
                    "reason": cls,
                    "rules_used": list(entry["rules_used"]),
                    "affected_pairs": entry["affected_pairs"],
                }
            )

    # Build output rules (preserve all rules per pair, no de-duplication; exclude unverified)
    out_rules: list[dict[str, Any]] = []
    for r in raw_rules:
        if r["status"] == "unverified":
            raise ValueError(f"Unverified rule leaked into compiled rules: {r['rule_id']}")
        rid = r["rule_id"]
        op1 = r["first_operator"]
        op2 = r["second_operator"]
        is_mtr_gmb = {op1, op2} == {"MTR", "GMB"}
        priority = 1 if (is_mtr_gmb and rid not in GENERAL_MTR_GMB_RULES) else 0
        valid_until = VALID_UNTIL_MAP.get(rid)

        out_rules.append(
            {
                "rule_id": rid,
                "first_operator": op1,
                "second_operator": op2,
                "from_set_id": r["from_set_id"],
                "to_set_id": r["to_set_id"],
                "from_legs": list(r["from_legs"]),
                "to_legs": list(r["to_legs"]),
                "exclude_self": r["exclude_self"],
                "covered_pairs": r["covered_pairs"],
                "mode": r["mode"],
                "mode_params": dict(r["mode_params"]),
                "discount_type": r["discount_type"],
                "adult_hkd": r["adult_hkd"],
                "child_hkd": r["child_hkd"],
                "elderly_hkd": r["elderly_hkd"],
                "student_hkd": r["student_hkd"],
                "other_hkd": r["other_hkd"],
                "formula": r["formula"],
                "formula_zh": r["formula_zh"],
                "formula_semantics": r["formula_semantics"],
                "second_leg_payable_formula": r["second_leg_payable_formula"],
                "second_leg_payable_hkd": r["second_leg_payable_hkd"],
                "total_adult_hkd": r["total_adult_hkd"],
                "stop_restriction": r["stop_restriction_enum"],
                "time_limit_minutes": r["time_limit_minutes"],
                "max_consecutive_interchanges": r["max_consecutive_interchanges"],
                "payment": r["payment"],
                "conditions": r["conditions"],
                "group_id": r["group_id"],
                "joint_route": r["joint_route"],
                "status": r["status"],
                "priority": priority,
                "valid_until": valid_until,
            }
        )

    out_rules.sort(key=lambda x: x["rule_id"])

    # Compute pair coverage summary
    pair_counts: Counter[str] = Counter()
    for _, op1, l1, op2, l2 in expanded_pairs:
        c1 = leg_status[(op1, l1)]
        c2 = leg_status[(op2, l2)]
        if c1 in UNRESOLVED_CLASSES or c2 in UNRESOLVED_CLASSES:
            pair_counts["HAS_UNRESOLVED"] += 1
        elif c1 == "WILDCARD" or c2 == "WILDCARD":
            pair_counts["HAS_WILDCARD"] += 1
        else:
            pair_counts["BOTH_RESOLVED"] += 1

    # Explicit gates
    if len(out_rules) != 8728:
        raise ValueError(f"Expected 8728 rules, got {len(out_rules)}")
    if len(expanded_pairs) != 128396:
        raise ValueError(f"Expected 128396 expanded pairs, got {len(expanded_pairs)}")
    if sum(pair_counts.values()) != 128396:
        raise ValueError(
            f"Pair class sum != 128396: {dict(pair_counts)}"
        )

    print(
        f"GATE bbi_rules_v2: rules={len(out_rules)}, pairs={len(expanded_pairs)}, "
        f"bound_legs={len(leg_to_route_ids)}, unresolved_legs={len(unresolved_legs)}"
    )
    print(
        f"GATE coverage: BOTH_RESOLVED={pair_counts['BOTH_RESOLVED']}, "
        f"HAS_WILDCARD={pair_counts['HAS_WILDCARD']}, "
        f"HAS_UNRESOLVED={pair_counts['HAS_UNRESOLVED']}"
    )

    return {
        "formatVersion": 2,
        "sourceDbSha256": source_db_sha256,
        "blueprintHashes": blueprint_hashes,
        "exclusions": {
            "light_rail_and_airport_express": True,
            "description": "Light Rail and Airport Express excluded from general MTR interchange rules",
        },
        "rules": out_rules,
        "route_sets": route_sets,
        "leg_to_route_ids": leg_to_route_ids,
        "mtr_legs": mtr_legs,
        "unresolved_legs": unresolved_legs,
        "stats": {
            "rule_count": len(out_rules),
            "expanded_pair_count": len(expanded_pairs),
            "bound_leg_count": len(leg_to_route_ids),
            "unresolved_leg_count": len(unresolved_legs),
            "pair_coverage": dict(pair_counts),
        },
    }


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Build bbi_rules_v2.bin from blueprint JSON and hk_transit_db.bin."
    )
    parser.add_argument("--db", type=Path, default=DEFAULT_DB)
    parser.add_argument("--blueprint-dir", type=Path, default=BLUEPRINT_DIR)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = parser.parse_args()

    payload = build_bin_payload(db_path=args.db, blueprint_dir=args.blueprint_dir)

    out_path: Path = args.out
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out_path.parent) as tmp_dir_str:
        tmp_file = Path(tmp_dir_str) / out_path.name
        write_deterministic_gzip_json(tmp_file, payload)
        shutil.move(str(tmp_file), str(out_path))

    print(f"Wrote {out_path} ({out_path.stat().st_size} bytes, sha256={_sha256_file(out_path)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
