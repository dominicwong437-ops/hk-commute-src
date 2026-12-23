"""Measure how BBI blueprint legs align to route/direction IDs in assets/hk_transit_db.bin.

Report only; no fuzzy guessing, no substring/similarity matching.
"""

from __future__ import annotations

import argparse
import gzip
import json
import re
import shutil
import sys
import tempfile
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

try:
    from tools.bbi.compile_rules import compile_blueprint
    from tools.bbi.lookup import BLUEPRINT_DIR, rule_leg_set
except ImportError:
    from compile_rules import compile_blueprint
    from lookup import BLUEPRINT_DIR, rule_leg_set

DEFAULT_DB = Path("assets/hk_transit_db.bin")

OP_TO_CODES: dict[str, tuple[int, ...]] = {
    "KMB": (0,),
    "CTB": (1,),
    "MTR": (2,),
    "LWB": (3,),
    "GMB": (4,),
    "KMB/CTB": (5,),
    "LRT": (6,),
    "MTRBUS": (7,),
    "NLB": (8,),
    "FERRY": (9, 10),
    "TRAM": (11,),
}

EXPECTED_OPERATOR_LEG_COUNTS: dict[str, int] = {
    "KMB": 2090,
    "CTB": 1094,
    "GMB": 815,
    "KMB/CTB": 334,
    "LWB": 230,
    "MTRBUS": 98,
    "NLB": 57,
    "LRT": 36,
    "MTR": 26,
    "MTR/LRT": 10,
    "TRAM": 2,
    "FERRY": 1,
    "LOKMA_CHAU_SHUTTLE": 1,
    "PARKISLAND": 1,
}

VALID_CLASSES = (
    "EXACT",
    "NORMALIZED",
    "MULTI_VARIANT",
    "LOOP",
    "LAST_STOP",
    "WILDCARD",
    "AMBIGUOUS",
    "DIRECTION_UNMATCHED",
    "ROUTE_NOT_FOUND",
    "OPERATOR_NOT_IN_DB",
)

NON_DIRECTION_EXACT = frozenset({"不限", "任何方向", "指定轉車站轉乘", "指定轉車站方向"})
NON_DIRECTION_RE = re.compile(r"^.+站(轉乘輕鐵|入閘|出閘|入閘/入站|出閘/出站)$")
TRAILING_SUFFIXES = ("(循環線)", "方向", "巴士總站")
_STOP_CODE_RE = re.compile(r"\s*[\(（][A-Z0-9]{2,10}[\)）]\s*$")


def strip_stop_code(text: str) -> tuple[str, bool]:
    """Strip a trailing stop code such as ' (TM123)' from a stop name."""
    s = _STOP_CODE_RE.sub("", text)
    return s, s != text


def is_non_direction_wildcard(direction: str) -> bool:
    return direction in NON_DIRECTION_EXACT or bool(NON_DIRECTION_RE.match(direction))


def shares_op_bound(routes: list[list[Any]]) -> bool:
    return len({(int(r[0]), str(r[2])) for r in routes}) == 1


def shares_op_route_bound(routes: list[list[Any]]) -> bool:
    return len({(int(r[0]), str(r[1]), str(r[2])) for r in routes}) == 1


def split_leg(leg: str) -> tuple[str, str]:
    """Split 'route@direction' into (route, direction). Empty direction if no '@'."""
    if "@" in leg:
        route, direction = leg.split("@", 1)
        return route, direction
    return leg, ""


def norm_dest(text: str) -> tuple[str, list[str]]:
    """Apply allowed normalization rules only, returning (normalized, rules_used)."""
    rules: list[str] = []
    s = text

    t = s.strip()
    if t != s:
        rules.append("trim")
        s = t

    if s.startswith("往"):
        rules.append("strip_wang")
        s = s[1:]
        t2 = s.strip()
        if t2 != s:
            rules.append("trim")
            s = t2

    fw = s.replace("（", "(").replace("）", ")").replace("\u3000", " ")
    fw = re.sub(r"\s*\(\s*", "(", fw)
    fw = re.sub(r"\s*\)\s*", ")", fw)
    fw = re.sub(r"\s+", " ", fw).strip()
    if fw != s:
        rules.append("fullwidth_brackets_spaces")
        s = fw

    sym = s.replace("／", "/").replace("‧", "·").replace("•", "·")
    sym = re.sub(r"\s*/\s*", "/", sym)
    sym = re.sub(r"\s*·\s*", "·", sym)
    if sym != s:
        rules.append("symbol_unify")
        s = sym

    suf = s
    changed_suf = True
    while changed_suf:
        changed_suf = False
        suf = suf.strip()
        for suffix in TRAILING_SUFFIXES:
            if suf.endswith(suffix):
                suf = suf[: -len(suffix)].strip()
                changed_suf = True
    if suf != s:
        rules.append("strip_suffix")
        s = suf

    return s, rules


def route_id(r: list[Any]) -> str:
    return f"{r[0]}|{r[1]}|{r[2]}|{r[3]}|{r[9]}"


def load_db_with_stops(db_path: Path) -> tuple[dict[tuple[int, str], list[list[Any]]], list[list[Any]]]:
    with gzip.open(db_path, "rb") as f:
        db = json.loads(f.read().decode("utf-8"))
    by_op_route: dict[tuple[int, str], list[list[Any]]] = defaultdict(list)
    for r in db["routes"]:
        by_op_route[(int(r[0]), str(r[1]))].append(r)
    return by_op_route, db["stops"]


def load_db_routes(db_path: Path) -> dict[tuple[int, str], list[list[Any]]]:
    by_op_route, _ = load_db_with_stops(db_path)
    return by_op_route


def build_alignment_report(
    db_path: Path = DEFAULT_DB,
    blueprint_dir: Path = BLUEPRINT_DIR,
) -> dict[str, Any]:
    compiled = compile_blueprint(blueprint_dir)
    rules = compiled["rules"]
    route_sets = compiled["route_sets"]
    direction_aliases: dict[str, list[str]] = compiled["direction_aliases"]

    # Collect distinct (operator, leg) and count affected expanded pairs per (operator, leg)
    distinct_legs: set[tuple[str, str]] = set()
    affected_pairs: Counter[tuple[str, str]] = Counter()

    for r in rules:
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
                affected_pairs[(op1, l1)] += 1
                if (op2, l2) != (op1, l1):
                    affected_pairs[(op2, l2)] += 1

    # --- Gates on distinct (operator, leg) ---
    if len(distinct_legs) != 4795:
        raise ValueError(f"Expected 4795 distinct (operator, leg), got {len(distinct_legs)}")

    op_counts = Counter(op for op, _ in distinct_legs)
    for op, expected_n in EXPECTED_OPERATOR_LEG_COUNTS.items():
        actual_n = op_counts.get(op, 0)
        if actual_n != expected_n:
            raise ValueError(f"Operator {op}: expected {expected_n} legs, got {actual_n}")
    extra_ops = set(op_counts.keys()) - set(EXPECTED_OPERATOR_LEG_COUNTS.keys())
    if extra_ops:
        raise ValueError(f"Unexpected operators: {sorted(extra_ops)}")

    by_op_route, db_stops = load_db_with_stops(db_path)

    # First pass: find raw directions belonging to >1 std_direction per (op, route)
    raw_to_stds: dict[tuple[str, str, str], set[str]] = defaultdict(set)
    parsed_alias_entries: list[tuple[str, str, str, list[str]]] = []
    for key, raw_keys in direction_aliases.items():
        parts = key.split("|", 2)
        if len(parts) != 3:
            continue
        a_op, a_route, std_dir = parts
        raw_dirs: list[str] = []
        for ak in raw_keys:
            _, ad = split_leg(ak)
            if ad:
                raw_dirs.append(ad)
                if std_dir and std_dir != "(無方向)":
                    raw_to_stds[(a_op, a_route, ad)].add(std_dir)
        parsed_alias_entries.append((a_op, a_route, std_dir, raw_dirs))

    multi_dir_set: set[tuple[str, str, str]] = {
        k for k, stds in raw_to_stds.items() if len(stds) > 1
    }

    # Build reverse index excluding multi-direction strings from both keys and siblings
    reverse_aliases: dict[tuple[str, str, str], set[str]] = defaultdict(set)
    for a_op, a_route, std_dir, raw_dirs in parsed_alias_entries:
        filtered_raw = [rd for rd in raw_dirs if (a_op, a_route, rd) not in multi_dir_set]
        group = set(filtered_raw)
        if std_dir and std_dir != "(無方向)":
            group.add(std_dir)
        for rd in filtered_raw:
            reverse_aliases[(a_op, a_route, rd)].update(group)
        if std_dir and std_dir != "(無方向)":
            reverse_aliases[(a_op, a_route, std_dir)].update(group)

    op_class_counts: dict[str, dict[str, int]] = defaultdict(lambda: {c: 0 for c in VALID_CLASSES})
    non_exact: list[dict[str, Any]] = []

    for op, leg in sorted(distinct_legs):
        route_no, direction = split_leg(leg)
        pair_count = affected_pairs[(op, leg)]

        if op not in OP_TO_CODES:
            cls = "OPERATOR_NOT_IN_DB"
            op_class_counts[op][cls] += 1
            non_exact.append(
                {
                    "operator": op,
                    "leg": leg,
                    "class": cls,
                    "rules_used": [],
                    "candidates": [],
                    "affected_pairs": pair_count,
                }
            )
            continue

        db_candidates: list[list[Any]] = []
        for code in OP_TO_CODES[op]:
            db_candidates.extend(by_op_route.get((code, route_no), []))

        if not db_candidates:
            cls = "ROUTE_NOT_FOUND"
            op_class_counts[op][cls] += 1
            non_exact.append(
                {
                    "operator": op,
                    "leg": leg,
                    "class": cls,
                    "rules_used": [],
                    "candidates": [],
                    "affected_pairs": pair_count,
                }
            )
            continue

        if direction == "" or is_non_direction_wildcard(direction):
            cls = "WILDCARD"
            cids = sorted(route_id(r) for r in db_candidates)
            op_class_counts[op][cls] += 1
            non_exact.append(
                {
                    "operator": op,
                    "leg": leg,
                    "class": cls,
                    "rules_used": [] if direction == "" else ["non_direction_wildcard"],
                    "candidates": cids,
                    "affected_pairs": pair_count,
                }
            )
            continue

        # 1. Exact destination match (no normalization)
        exact_hits = [r for r in db_candidates if str(r[5]) == direction]
        if exact_hits:
            cids = sorted(route_id(r) for r in exact_hits)
            if len(cids) == 1:
                cls = "EXACT"
            elif shares_op_route_bound(exact_hits):
                cls = "MULTI_VARIANT"
            else:
                cls = "AMBIGUOUS"
            op_class_counts[op][cls] += 1
            if cls != "EXACT":
                non_exact.append(
                    {
                        "operator": op,
                        "leg": leg,
                        "class": cls,
                        "rules_used": [],
                        "candidates": cids,
                        "affected_pairs": pair_count,
                    }
                )
            continue

        # 2. Normalized destination match (allowed rules only)
        norm_leg_dir, leg_rules = norm_dest(direction)
        norm_hits: list[list[Any]] = []
        used_rules: set[str] = set(leg_rules)

        # Reverse index lookup: std directions + sibling raw directions (excluding self)
        alias_dirs: set[str] = set()
        for ad in reverse_aliases.get((op, route_no, direction), ()):
            nad, _ = norm_dest(ad)
            if nad != norm_leg_dir:
                alias_dirs.add(nad)

        for r in db_candidates:
            db_dest = str(r[5])
            norm_db_dest, db_rules = norm_dest(db_dest)
            direct_hit = norm_db_dest == norm_leg_dir
            alias_hit = (not direct_hit) and (norm_db_dest in alias_dirs)
            if direct_hit or alias_hit:
                norm_hits.append(r)
                used_rules.update(db_rules)
                if alias_hit:
                    used_rules.add("direction_aliases")

        if norm_hits:
            cids = sorted(route_id(r) for r in norm_hits)
            if len(cids) == 1:
                cls = "NORMALIZED"
            elif shares_op_route_bound(norm_hits):
                cls = "MULTI_VARIANT"
            else:
                cls = "AMBIGUOUS"
            op_class_counts[op][cls] += 1
            non_exact.append(
                {
                    "operator": op,
                    "leg": leg,
                    "class": cls,
                    "rules_used": sorted(used_rules),
                    "candidates": cids,
                    "affected_pairs": pair_count,
                }
            )
            continue

        # 3. LOOP fallback: every DB candidate shares one (opCode, bound) and ends with "(循環線)"
        if shares_op_bound(db_candidates) and all(
            str(r[5]).strip().endswith("(循環線)") for r in db_candidates
        ):
            cls = "LOOP"
            cids = sorted(route_id(r) for r in db_candidates)
            op_class_counts[op][cls] += 1
            non_exact.append(
                {
                    "operator": op,
                    "leg": leg,
                    "class": cls,
                    "rules_used": [],
                    "candidates": cids,
                    "affected_pairs": pair_count,
                }
            )
            continue

        # 4. LAST_STOP fallback: only for legs that would otherwise be DIRECTION_UNMATCHED
        last_hits: list[list[Any]] = []
        last_stop_names: set[str] = set()
        last_rules: set[str] = set(leg_rules)
        for r in db_candidates:
            stop_indices = r[7]
            if not stop_indices:
                continue
            raw_last_name = str(db_stops[stop_indices[-1]][1])
            stripped_last, did_strip_code = strip_stop_code(raw_last_name)
            norm_last_name, last_norm_rules = norm_dest(stripped_last)
            direct_last = norm_last_name == norm_leg_dir
            alias_last = (not direct_last) and (norm_last_name in alias_dirs)
            if direct_last or alias_last:
                last_hits.append(r)
                last_stop_names.add(raw_last_name)
                last_rules.update(last_norm_rules)
                if did_strip_code:
                    last_rules.add("strip_stop_code")
                if alias_last:
                    last_rules.add("direction_aliases")

        if last_hits:
            cids = sorted(route_id(r) for r in last_hits)
            cls = "LAST_STOP" if shares_op_route_bound(last_hits) else "AMBIGUOUS"
            op_class_counts[op][cls] += 1
            entry_last: dict[str, Any] = {
                "operator": op,
                "leg": leg,
                "class": cls,
                "rules_used": sorted(last_rules),
                "candidates": cids,
                "affected_pairs": pair_count,
            }
            if cls == "LAST_STOP":
                entry_last["matched_stop_names"] = sorted(last_stop_names)
            non_exact.append(entry_last)
            continue

        # 5. Multi-direction alias strings that did not match on their own string -> WILDCARD
        if (op, route_no, direction) in multi_dir_set:
            cls = "WILDCARD"
            cids = sorted(route_id(r) for r in db_candidates)
            op_class_counts[op][cls] += 1
            non_exact.append(
                {
                    "operator": op,
                    "leg": leg,
                    "class": cls,
                    "rules_used": ["alias_multi_direction"],
                    "candidates": cids,
                    "affected_pairs": pair_count,
                }
            )
            continue

        cls = "DIRECTION_UNMATCHED"
        op_class_counts[op][cls] += 1
        non_exact.append(
            {
                "operator": op,
                "leg": leg,
                "class": cls,
                "rules_used": sorted(used_rules),
                "candidates": sorted(route_id(r) for r in db_candidates),
                "affected_pairs": pair_count,
            }
        )

    total_classified = sum(
        sum(counts.values()) for counts in op_class_counts.values()
    )
    if total_classified != 4795:
        raise ValueError(f"Expected total classified 4795, got {total_classified}")

    totals_by_class = {
        c: sum(op_class_counts[op][c] for op in op_class_counts)
        for c in VALID_CLASSES
    }

    print(f"GATE distinct (operator, leg): {len(distinct_legs)}, classified: {total_classified}")
    print(
        "GATE classes: "
        + ", ".join(f"{c} {totals_by_class[c]}" for c in VALID_CLASSES)
    )

    return {
        "distinct_operator_legs": len(distinct_legs),
        "totals_by_class": totals_by_class,
        "by_operator": {op: op_class_counts[op] for op in sorted(op_class_counts)},
        "non_exact": non_exact,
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
        description="Measure alignment between BBI blueprint legs and hk_transit_db.bin."
    )
    parser.add_argument("--db", type=Path, default=DEFAULT_DB)
    parser.add_argument("--blueprint-dir", type=Path, default=BLUEPRINT_DIR)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    report = build_alignment_report(args.db, args.blueprint_dir)

    out_path: Path = args.out
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out_path.parent) as tmp_dir_str:
        tmp_file = Path(tmp_dir_str) / out_path.name
        write_deterministic_json(tmp_file, report)
        shutil.move(str(tmp_file), str(out_path))

    return 0


if __name__ == "__main__":
    sys.exit(main())
