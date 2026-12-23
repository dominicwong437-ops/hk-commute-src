"""Import the BBI Excel blueprint into deterministic gzipped JSON and verify gates.

Never reads formula cells; computes covered_pairs directly from leg counts and
self_excluded_count.
"""

from __future__ import annotations

import argparse
import gzip
import json
import shutil
import sys
import tempfile
from collections import Counter
from pathlib import Path
from typing import Any

import openpyxl

try:
    from tools.bbi.lookup import lookup_rules, normalize_leg, rule_leg_set
except ImportError:
    from lookup import lookup_rules, normalize_leg, rule_leg_set

DEFAULT_XLSX = Path.home() / "hk_data" / "bbi" / "blueprint_v11.xlsx"
DEFAULT_OUT = Path(__file__).resolve().parent / "blueprint"

EXPECTED_TC_RULES: dict[str, str] = {
    "TC01": "R0615",
    "TC02": "R0015",
    "TC03": "R0013",
    "TC04": "R0002",
    "TC05": "R0008",
    "TC06": "R0036",
    "TC07": "R0038",
    "TC08": "R4427",
    "TC09": "R0059",
    "TC10": "R1776",
    "TC11": "R6977",
    "TC12": "R2953",
    "TC13": "R0007",
    "TC14": "R0010",
    "TC15": "R0039",
    "TC16": "R0242",
    "TC17": "R0055",
    "TC18": "R0181",
    "TC19": "R6452",
    "TC20": "R6507",
    "TC21": "R6280",
}


def parse_pipe_legs(raw: Any) -> list[str]:
    """Parse pipe-delimited leg string like '|1@往尖沙咀碼頭|2@往尖沙咀碼頭|'.

    Preserves whitespace inside leg strings; only drops empty segments.
    """
    if raw is None:
        return []
    s = str(raw)
    if not s:
        return []
    return [p for p in s.split("|") if p != ""]


def parse_bool(val: Any) -> bool:
    if isinstance(val, bool):
        return val
    if val is None:
        return False
    return str(val).strip().upper() == "TRUE"


def clean_str(val: Any) -> str:
    if val is None:
        return ""
    return str(val).strip()


def clean_optional_str(val: Any) -> str | None:
    if val is None:
        return None
    s = str(val).strip()
    return s if s != "" else None


def clean_optional_num(val: Any, rule_id: str = "", column: str = "") -> float | int | None:
    if val is None:
        return None
    if isinstance(val, (int, float)):
        return val
    s = str(val).strip()
    if s == "" or s == "-":
        return None
    try:
        return int(s) if "." not in s else float(s)
    except ValueError as exc:
        raise ValueError(
            f"Rule {rule_id} column {column!r}: cannot parse numeric value {val!r}"
        ) from exc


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


def import_blueprint(xlsx_path: Path, out_dir: Path) -> int:
    wb = openpyxl.load_workbook(xlsx_path, read_only=True, data_only=False)

    # 1. Route sets (路線集合)
    route_sets: dict[str, dict[str, Any]] = {}
    ws_sets = wb["路線集合"]
    rows_sets = ws_sets.iter_rows(values_only=True)
    header_sets = [clean_str(h) for h in next(rows_sets)]
    idx_sets = {h: i for i, h in enumerate(header_sets)}
    for row in rows_sets:
        set_id = clean_str(row[idx_sets["set_id"]])
        if not set_id:
            continue
        legs = sorted(parse_pipe_legs(row[idx_sets["legs_list"]]))
        leg_count = int(row[idx_sets["leg_count"]])
        used_in_rules = int(row[idx_sets["used_in_rules"]])
        if len(legs) != leg_count:
            raise ValueError(f"Route set {set_id}: len(legs)={len(legs)} != leg_count={leg_count}")
        route_sets[set_id] = {
            "operator": clean_str(row[idx_sets["operator"]]),
            "leg_count": leg_count,
            "used_in_rules": used_in_rules,
            "legs": legs,
        }

    # 2. Rules (轉乘規則) — never read covered_pairs formula cell (col I)
    rules: list[dict[str, Any]] = []
    ws_rules = wb["轉乘規則"]
    rows_rules = ws_rules.iter_rows(values_only=True)
    header_rules = [clean_str(h) for h in next(rows_rules)]
    idx_r = {h: i for i, h in enumerate(header_rules)}

    for row in rows_rules:
        rule_id = clean_str(row[idx_r["rule_id"]])
        if not rule_id:
            continue
        first_op = clean_str(row[idx_r["first_operator"]])
        second_op = clean_str(row[idx_r["second_operator"]])
        from_leg_count = int(row[idx_r["from_leg_count"]])
        to_leg_count = int(row[idx_r["to_leg_count"]])
        exclude_self = parse_bool(row[idx_r["exclude_self"]])
        self_excluded_count = int(row[idx_r["self_excluded_count"]])
        from_set_id = clean_str(row[idx_r["from_set_id"]]) or "-"
        to_set_id = clean_str(row[idx_r["to_set_id"]]) or "-"

        from_legs_raw = sorted(parse_pipe_legs(row[idx_r["from_legs"]]))
        to_legs_raw = sorted(parse_pipe_legs(row[idx_r["to_legs"]]))

        if from_set_id != "-":
            if route_sets[from_set_id]["legs"] != from_legs_raw:
                raise ValueError(f"Rule {rule_id}: from_legs differs from {from_set_id}")
            from_legs_store: list[str] = []
        else:
            from_legs_store = from_legs_raw

        if to_set_id != "-":
            if route_sets[to_set_id]["legs"] != to_legs_raw:
                raise ValueError(f"Rule {rule_id}: to_legs differs from {to_set_id}")
            to_legs_store: list[str] = []
        else:
            to_legs_store = to_legs_raw

        if len(from_legs_raw) != from_leg_count:
            raise ValueError(f"Rule {rule_id}: from_legs {len(from_legs_raw)} != {from_leg_count}")
        if len(to_legs_raw) != to_leg_count:
            raise ValueError(f"Rule {rule_id}: to_legs {len(to_legs_raw)} != {to_leg_count}")

        calc_self = 0
        if exclude_self and first_op == second_op:
            calc_self = len(set(from_legs_raw) & set(to_legs_raw))
        if calc_self != self_excluded_count:
            raise ValueError(
                f"Rule {rule_id}: computed self_excluded_count={calc_self} != {self_excluded_count}"
            )

        covered_pairs = from_leg_count * to_leg_count - self_excluded_count

        rules.append(
            {
                "rule_id": rule_id,
                "part": clean_str(row[idx_r["part"]]),
                "first_operator": first_op,
                "second_operator": second_op,
                "from_leg_count": from_leg_count,
                "to_leg_count": to_leg_count,
                "exclude_self": exclude_self,
                "self_excluded_count": self_excluded_count,
                "covered_pairs": covered_pairs,
                "from_set_id": from_set_id,
                "to_set_id": to_set_id,
                "from_legs": from_legs_store,
                "to_legs": to_legs_store,
                "discount_type": clean_str(row[idx_r["discount_type"]]),
                "adult_hkd": clean_optional_num(row[idx_r["adult_hkd"]], rule_id, "adult_hkd"),
                "child_hkd": clean_optional_num(row[idx_r["child_hkd"]], rule_id, "child_hkd"),
                "elderly_hkd": clean_optional_num(row[idx_r["elderly_hkd"]], rule_id, "elderly_hkd"),
                "student_hkd": clean_optional_num(row[idx_r["student_hkd"]], rule_id, "student_hkd"),
                "other_hkd": clean_optional_num(row[idx_r["other_hkd"]], rule_id, "other_hkd"),
                "formula": clean_optional_str(row[idx_r["formula"]]),
                "formula_zh": clean_optional_str(row[idx_r["formula_zh"]]),
                "formula_semantics": clean_optional_str(row[idx_r["formula_semantics"]]),
                "second_leg_payable_formula": clean_optional_str(
                    row[idx_r["second_leg_payable_formula"]]
                ),
                "second_leg_payable_hkd": clean_optional_num(
                    row[idx_r["second_leg_payable_hkd"]], rule_id, "second_leg_payable_hkd"
                ),
                "total_adult_hkd": clean_optional_num(
                    row[idx_r["total_adult_hkd"]], rule_id, "total_adult_hkd"
                ),
                "interchange_stop_name": clean_optional_str(row[idx_r["interchange_stop_name"]]),
                "stop_restriction": clean_optional_str(row[idx_r["stop_restriction"]]),
                "time_limit_minutes": clean_optional_num(
                    row[idx_r["time_limit_minutes"]], rule_id, "time_limit_minutes"
                ),
                "max_consecutive_interchanges": clean_optional_num(
                    row[idx_r["max_consecutive_interchanges"]],
                    rule_id,
                    "max_consecutive_interchanges",
                ),
                "payment": clean_optional_str(row[idx_r["payment"]]),
                "conditions": clean_optional_str(row[idx_r["conditions"]]),
                "group_id": clean_optional_str(row[idx_r["group_id"]]),
                "joint_route": parse_bool(row[idx_r["joint_route"]]),
                "status": clean_str(row[idx_r["status"]]),
            }
        )

    rules.sort(key=lambda x: x["rule_id"])

    # 3. Direction aliases (方向別名對照表)
    direction_aliases: dict[str, list[str]] = {}
    ws_alias = wb["方向別名對照表"]
    rows_alias = ws_alias.iter_rows(values_only=True)
    next(rows_alias)  # header
    for row in rows_alias:
        key = clean_str(row[0])
        if not key:
            continue
        match_keys: list[str] = []
        for col in row[5:13]:
            val = clean_str(col)
            if not val or val == "-":
                continue
            # Strip outer pipes '|'
            if val.startswith("|") and val.endswith("|"):
                val = val[1:-1]
            match_keys.append(val)
        direction_aliases[key] = match_keys

    # 4. Test cases TC01-TC24 (即時查詢測試 rows 14-37)
    test_cases: list[dict[str, Any]] = []
    ws_tc = wb["即時查詢測試"]
    for row in ws_tc.iter_rows(min_row=14, max_row=37, values_only=True):
        tc_id = clean_str(row[0])
        if not tc_id:
            continue
        test_cases.append(
            {
                "id": tc_id,
                "category": clean_str(row[1]),
                "description": clean_str(row[2]),
                "first_operator": clean_str(row[3]),
                "first_route": clean_str(row[4]),
                "first_direction": clean_optional_str(row[5]),
                "second_operator": clean_str(row[6]),
                "second_route": clean_str(row[7]),
                "second_direction": clean_optional_str(row[8]),
                "expected_hits": int(row[9]),
            }
        )

    # --- Gates (explicit raises so python -O cannot skip them) ---
    unique_rule_ids = len({r["rule_id"] for r in rules})
    print(f"GATE rules: {len(rules)}, unique rule_id: {unique_rule_ids}, route_sets: {len(route_sets)}")
    if len(rules) != 8733:
        raise ValueError(f"Expected 8733 rules, got {len(rules)}")
    if unique_rule_ids != 8733:
        raise ValueError(f"Expected 8733 unique rule_ids, got {unique_rule_ids}")
    if len(route_sets) != 890:
        raise ValueError(f"Expected 890 route_sets, got {len(route_sets)}")
    print("GATE leg counts & self_excluded_count: OK (all rules verified)")

    status_by_pairs: Counter[str] = Counter()
    unverified_rules: list[str] = []
    for r in rules:
        status_by_pairs[r["status"]] += r["covered_pairs"]
        if r["status"] == "unverified":
            unverified_rules.append(r["rule_id"])
    print(
        f"GATE status by pairs: verified={status_by_pairs['verified']}, "
        f"secondary={status_by_pairs['secondary']}, "
        f"unverified={status_by_pairs['unverified']} "
        f"(rules: {' '.join(sorted(unverified_rules))})"
    )
    if status_by_pairs["verified"] != 122459:
        raise ValueError(f"Expected verified=122459, got {status_by_pairs['verified']}")
    if status_by_pairs["secondary"] != 5937:
        raise ValueError(f"Expected secondary=5937, got {status_by_pairs['secondary']}")
    if status_by_pairs["unverified"] != 72:
        raise ValueError(f"Expected unverified=72, got {status_by_pairs['unverified']}")
    expected_unverified = ["R0340", "R1436", "R1437", "R6122", "R6152"]
    if sorted(unverified_rules) != expected_unverified:
        raise ValueError(
            f"Expected unverified rules {expected_unverified}, got {sorted(unverified_rules)}"
        )

    # Always run round-trip check
    expanded: set[tuple[str, str, str, str, str]] = set()
    pair_counts: Counter[tuple[str, str, str, str]] = Counter()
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
                expanded.add((rid, op1, l1, op2, l2))
                pair_counts[(op1, l1, op2, l2)] += 1

    multi_pairs = sum(1 for c in pair_counts.values() if c > 1)
    multi_rows = sum(c for c in pair_counts.values() if c > 1)
    print(f"GATE multi-rule: {multi_pairs} pairs, {multi_rows} rows")
    if multi_pairs != 596:
        raise ValueError(f"Expected multi_pairs=596, got {multi_pairs}")
    if multi_rows != 1288:
        raise ValueError(f"Expected multi_rows=1288, got {multi_rows}")

    sheet_pairs: set[tuple[str, str, str, str, str]] = set()
    ws_pairs = wb["配對明細_補回欄位"]
    rows_pairs = ws_pairs.iter_rows(values_only=True)
    header_p = [clean_str(h) for h in next(rows_pairs)]
    idx_p = {h: i for i, h in enumerate(header_p)}
    for row in rows_pairs:
        rid = clean_str(row[idx_p["rule_id"]])
        if not rid:
            continue
        op1 = clean_str(row[idx_p["first_operator"]])
        l1 = normalize_leg(row[idx_p["first_route"]], row[idx_p["first_direction"]])
        op2 = clean_str(row[idx_p["second_operator"]])
        l2 = normalize_leg(row[idx_p["second_route"]], row[idx_p["second_direction"]])
        sheet_pairs.add((rid, op1, l1, op2, l2))

    missing = len(sheet_pairs - expanded)
    extra = len(expanded - sheet_pairs)
    print(f"GATE round-trip: expanded={len(expanded)}, missing={missing}, extra={extra}")
    if len(expanded) != 128468:
        raise ValueError(f"Expected expanded=128468, got {len(expanded)}")
    if missing != 0:
        raise ValueError(f"Expected missing=0, got {missing}")
    if extra != 0:
        raise ValueError(f"Expected extra=0, got {extra}")

    # Test cases TC01-TC24
    passed = 0
    for tc in test_cases:
        matched = lookup_rules(
            tc["first_operator"],
            tc["first_route"],
            tc["first_direction"],
            tc["second_operator"],
            tc["second_route"],
            tc["second_direction"],
            rules,
            route_sets,
            direction_aliases,
        )
        ok_count = len(matched) == tc["expected_hits"]
        exp_rule = EXPECTED_TC_RULES.get(tc["id"])
        ok_rule = True if exp_rule is None else (exp_rule in matched)
        if not (ok_count and ok_rule):
            raise ValueError(
                f"{tc['id']} FAILED: expected hits={tc['expected_hits']} rule={exp_rule}, "
                f"got hits={len(matched)} matched={matched}"
            )
        passed += 1
    print(f"GATE test cases: {passed}/{len(test_cases)} PASS")
    if passed != 24:
        raise ValueError(f"Expected 24 passed test cases, got {passed}")

    wb.close()

    # Write deterministic gzipped JSON outputs to a temp dir first, then move into out_dir
    out_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out_dir) as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)
        outputs = {
            "rules.json.gz": rules,
            "route_sets.json.gz": route_sets,
            "direction_aliases.json.gz": direction_aliases,
            "test_cases.json.gz": test_cases,
        }
        for name, data in outputs.items():
            write_deterministic_gzip_json(tmp_dir / name, data)
        for name in outputs:
            shutil.move(str(tmp_dir / name), str(out_dir / name))

    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Import BBI Excel blueprint to gzipped JSON.")
    parser.add_argument("--input", type=Path, default=DEFAULT_XLSX)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = parser.parse_args()
    return import_blueprint(args.input, args.out)


if __name__ == "__main__":
    sys.exit(main())
