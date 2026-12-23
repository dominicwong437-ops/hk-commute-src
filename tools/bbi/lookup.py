"""Deterministic lookup reference for the BBI blueprint rules.

Ports the alias expansion logic from rows 40-41 of sheet 即時查詢測試 and
sheet 方向別名對照表. Operates purely on the checked-in JSON artifacts.
"""

from __future__ import annotations

import gzip
import json
from pathlib import Path
from typing import Any

BLUEPRINT_DIR = Path(__file__).resolve().parent / "blueprint"


def load_gzip_json(path: Path) -> Any:
    with gzip.open(path, "rb") as f:
        return json.loads(f.read().decode("utf-8"))


def normalize_leg(route: Any, direction: Any) -> str:
    """Format a leg key without the outer pipes, preserving whitespace.

    An empty or "-" direction has no trailing "@".
    """
    r = "" if route is None else str(route)
    d = "" if direction is None else str(direction)
    if d == "" or d == "-" or d == "(無方向)":
        return r
    return f"{r}@{d}"


def expand_leg_keys(
    operator: str,
    route: str,
    direction: str | None,
    direction_aliases: dict[str, list[str]],
) -> list[str]:
    """Expand (operator, route, direction) to candidate leg keys (no outer pipes).

    Ports Excel formula in rows 40-41 of 即時查詢測試:
      key = op & "|" & route & "|" & IF(dir="", "(無方向)", dir)
      lookup key in 方向別名對照表!A:A -> match_key_1..8 (skipping "-")
      if not found: fallback to "|" & route & IF(OR(dir="", dir="(無方向)"), "", "@" & dir) & "|"
    """
    op = str(operator).strip()
    r = str(route).strip()
    d = "" if direction is None else str(direction).strip()
    std_dir = "(無方向)" if d == "" else d
    lookup_key = f"{op}|{r}|{std_dir}"

    if lookup_key in direction_aliases:
        return list(direction_aliases[lookup_key])
    return [normalize_leg(r, d)]


def rule_leg_set(
    rule: dict[str, Any],
    side: str,
    route_sets: dict[str, dict[str, Any]],
) -> list[str]:
    set_id = rule[f"{side}_set_id"]
    if set_id and set_id != "-":
        return route_sets[set_id]["legs"]
    return rule[f"{side}_legs"]


def load_blueprint(blueprint_dir: Path = BLUEPRINT_DIR) -> dict[str, Any]:
    rules = load_gzip_json(blueprint_dir / "rules.json.gz")
    route_sets = load_gzip_json(blueprint_dir / "route_sets.json.gz")
    direction_aliases = load_gzip_json(blueprint_dir / "direction_aliases.json.gz")
    test_cases = load_gzip_json(blueprint_dir / "test_cases.json.gz")
    return {
        "rules": rules,
        "route_sets": route_sets,
        "direction_aliases": direction_aliases,
        "test_cases": test_cases,
    }


def lookup_rules(
    first_operator: str,
    first_route: str,
    first_direction: str | None,
    second_operator: str,
    second_route: str,
    second_direction: str | None,
    rules: list[dict[str, Any]],
    route_sets: dict[str, dict[str, Any]],
    direction_aliases: dict[str, list[str]],
) -> list[str]:
    """Return sorted rule_ids matching the given two-leg journey."""
    op1 = str(first_operator).strip()
    op2 = str(second_operator).strip()
    keys1 = set(expand_leg_keys(op1, first_route, first_direction, direction_aliases))
    keys2 = set(expand_leg_keys(op2, second_route, second_direction, direction_aliases))

    matched: list[str] = []
    for rule in rules:
        if rule["first_operator"] != op1 or rule["second_operator"] != op2:
            continue
        from_legs = set(rule_leg_set(rule, "from", route_sets))
        to_legs = set(rule_leg_set(rule, "to", route_sets))
        hit1 = keys1 & from_legs
        if not hit1:
            continue
        hit2 = keys2 & to_legs
        if not hit2:
            continue
        if rule["exclude_self"] and op1 == op2:
            # Matches if there exists at least one (k1, k2) pair with k1 != k2
            if len(hit1) == 1 and len(hit2) == 1 and hit1 == hit2:
                continue
        matched.append(rule["rule_id"])
    return sorted(matched)
