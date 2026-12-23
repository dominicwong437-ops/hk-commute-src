"""Compile the checked-in BBI blueprint JSON into a normalized intermediate form.

Excludes status == "unverified", maps (discount_type, exact formula) to fixed
enums + numeric params, and maps stop_restriction to its enum without conversion.
All gates use explicit raises so `python -O` cannot skip them.
Outputs deterministic gzipped JSON (mtime=0) only after all gates pass.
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

try:
    from tools.bbi.formulas import parse_formula, parse_stop_restriction
    from tools.bbi.lookup import BLUEPRINT_DIR, load_blueprint, rule_leg_set
except ImportError:
    from formulas import parse_formula, parse_stop_restriction
    from lookup import BLUEPRINT_DIR, load_blueprint, rule_leg_set

EXPECTED_EXCLUDED_RULES = ["R0340", "R1436", "R1437", "R6122", "R6152"]

EXPECTED_MODES: dict[str, int] = {
    "CAPPED_BUS_FARE_OFF": 2,
    "CONDITIONAL_TEXT": 9,
    "FIXED_OFF": 5434,
    "FREE": 1438,
    "LR_PAY_ABOVE": 4,
    "LR_REFUND_IF_AT_MOST": 4,
    "PAY_HIGHER": 68,
    "PAY_HIGHER_MIN_OFF": 1,
    "REFUND_FIRST_LEG": 304,
    "SECOND_MINUS_FIRST": 602,
    "SECOND_PAYABLE_CONST": 41,
    "TOTAL_AMOUNT": 816,
    "TOTAL_BY_DAY_VARIANT": 5,
}

EXPECTED_STOP_RESTRICTIONS: dict[str, int] = {
    "ANY_CONNECTING_STOP": 4308,
    "PHYSICAL_STOP_ONLY": 4420,
    "SAME_FARE_SECTION": 0,
}

AMOUNT_FIELDS = (
    "adult_hkd",
    "child_hkd",
    "elderly_hkd",
    "student_hkd",
    "other_hkd",
    "second_leg_payable_hkd",
    "total_adult_hkd",
)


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


def compile_blueprint(blueprint_dir: Path = BLUEPRINT_DIR) -> dict[str, Any]:
    bp = load_blueprint(blueprint_dir)
    raw_rules: list[dict[str, Any]] = bp["rules"]
    route_sets: dict[str, dict[str, Any]] = bp["route_sets"]
    direction_aliases: dict[str, list[str]] = bp["direction_aliases"]
    test_cases: list[dict[str, Any]] = bp["test_cases"]

    compiled_rules: list[dict[str, Any]] = []
    excluded_rules: list[str] = []
    mode_counts: Counter[str] = Counter()
    stop_counts: Counter[str] = Counter()
    formula_and_amount_count = 0

    for r in raw_rules:
        rid = r["rule_id"]
        if r["status"] == "unverified":
            excluded_rules.append(rid)
            continue

        mode, mode_params = parse_formula(r["discount_type"], r["formula"], rule_id=rid)
        stop_enum = parse_stop_restriction(r["stop_restriction"], rule_id=rid)

        if r["formula"] is not None and any(r.get(f) is not None for f in AMOUNT_FIELDS):
            formula_and_amount_count += 1

        entry = dict(r)
        entry["mode"] = mode
        entry["mode_params"] = mode_params
        entry["stop_restriction_enum"] = stop_enum
        compiled_rules.append(entry)

        mode_counts[mode] += 1
        stop_counts[stop_enum] += 1

    compiled_rules.sort(key=lambda x: x["rule_id"])
    excluded_rules.sort()

    # Count unique expanded pairs with exclude_self applied
    expanded: set[tuple[str, str, str, str, str]] = set()
    for r in compiled_rules:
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

    # --- Gates (explicit raises so python -O cannot skip them) ---
    if len(compiled_rules) != 8728:
        raise ValueError(f"Expected 8728 compiled rules, got {len(compiled_rules)}")
    if len(expanded) != 128396:
        raise ValueError(f"Expected 128396 expanded unique pairs, got {len(expanded)}")
    if excluded_rules != EXPECTED_EXCLUDED_RULES:
        raise ValueError(
            f"Expected excluded rules {EXPECTED_EXCLUDED_RULES}, got {excluded_rules}"
        )

    for mode, expected_n in EXPECTED_MODES.items():
        actual_n = mode_counts.get(mode, 0)
        if actual_n != expected_n:
            raise ValueError(f"Mode {mode}: expected {expected_n}, got {actual_n}")
    extra_modes = set(mode_counts.keys()) - set(EXPECTED_MODES.keys())
    if extra_modes:
        raise ValueError(f"Unexpected modes: {sorted(extra_modes)}")

    for stop_enum, expected_n in EXPECTED_STOP_RESTRICTIONS.items():
        actual_n = stop_counts.get(stop_enum, 0)
        if actual_n != expected_n:
            raise ValueError(
                f"Stop restriction {stop_enum}: expected {expected_n}, got {actual_n}"
            )
    extra_stops = set(stop_counts.keys()) - set(EXPECTED_STOP_RESTRICTIONS.keys())
    if extra_stops:
        raise ValueError(f"Unexpected stop restrictions: {sorted(extra_stops)}")

    print(
        f"GATE rules: {len(compiled_rules)}, expanded unique pairs: {len(expanded)}, "
        f"excluded: {' '.join(excluded_rules)}"
    )
    print(
        "GATE modes: "
        + ", ".join(f"{m} {mode_counts.get(m, 0)}" for m in sorted(EXPECTED_MODES))
    )
    print(
        "GATE stop: "
        + ", ".join(
            f"{s} {stop_counts.get(s, 0)}" for s in sorted(EXPECTED_STOP_RESTRICTIONS)
        )
    )
    print(
        f"INFO rules with both formula and non-null amount field: {formula_and_amount_count}"
    )

    return {
        "rules": compiled_rules,
        "route_sets": route_sets,
        "direction_aliases": direction_aliases,
        "test_cases": test_cases,
        "excluded_rules": excluded_rules,
    }


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Compile BBI blueprint JSON into normalized intermediate form."
    )
    parser.add_argument("--blueprint-dir", type=Path, default=BLUEPRINT_DIR)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    compiled = compile_blueprint(args.blueprint_dir)

    out_path: Path = args.out
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out_path.parent) as tmp_dir_str:
        tmp_file = Path(tmp_dir_str) / out_path.name
        write_deterministic_gzip_json(tmp_file, compiled)
        shutil.move(str(tmp_file), str(out_path))

    return 0


if __name__ == "__main__":
    sys.exit(main())
