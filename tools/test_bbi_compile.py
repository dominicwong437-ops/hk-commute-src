"""Tests for the BBI rule compiler and formula enum mapping."""

from __future__ import annotations

from collections import Counter

import pytest

from tools.bbi.compile_rules import (
    EXPECTED_EXCLUDED_RULES,
    EXPECTED_MODES,
    EXPECTED_STOP_RESTRICTIONS,
    compile_blueprint,
)
from tools.bbi.formulas import parse_formula, parse_stop_restriction
from tools.bbi.lookup import rule_leg_set


def test_compile_gates() -> None:
    compiled = compile_blueprint()
    rules = compiled["rules"]
    route_sets = compiled["route_sets"]
    excluded = compiled["excluded_rules"]

    assert len(rules) == 8728
    assert excluded == EXPECTED_EXCLUDED_RULES

    mode_counts = Counter(r["mode"] for r in rules)
    assert dict(mode_counts) == EXPECTED_MODES

    stop_counts = Counter(r["stop_restriction_enum"] for r in rules)
    for stop_enum, expected_n in EXPECTED_STOP_RESTRICTIONS.items():
        assert stop_counts.get(stop_enum, 0) == expected_n
    assert set(stop_counts.keys()).issubset(set(EXPECTED_STOP_RESTRICTIONS.keys()))

    expanded: set[tuple[str, str, str, str, str]] = set()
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
    assert len(expanded) == 128396


def test_unknown_formula_raises() -> None:
    with pytest.raises(ValueError, match="unknown"):
        parse_formula("formula", "second_leg_fare * 0.5", rule_id="R9999")
    with pytest.raises(ValueError, match="unknown"):
        parse_formula("unknown_type", None, rule_id="R9998")
    with pytest.raises(ValueError, match="unknown stop_restriction"):
        parse_stop_restriction("teleport_only", rule_id="R9997")
