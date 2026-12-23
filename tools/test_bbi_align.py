"""Tests for BBI direction alignment report against assets/hk_transit_db.bin."""

from __future__ import annotations

from tools.bbi.align_directions import (
    EXPECTED_OPERATOR_LEG_COUNTS,
    VALID_CLASSES,
    build_alignment_report,
    norm_dest,
)


def test_alignment_gates() -> None:
    report = build_alignment_report()
    assert report["distinct_operator_legs"] == 4795

    by_op = report["by_operator"]
    assert set(by_op.keys()) == set(EXPECTED_OPERATOR_LEG_COUNTS.keys())
    for op, expected_n in EXPECTED_OPERATOR_LEG_COUNTS.items():
        actual_n = sum(by_op[op].values())
        assert actual_n == expected_n, f"{op}: expected {expected_n}, got {actual_n}"

    totals = report["totals_by_class"]
    assert set(totals.keys()) == set(VALID_CLASSES)
    assert sum(totals.values()) == 4795

    non_exact = report["non_exact"]
    expected_non_exact = 4795 - totals["EXACT"]
    assert len(non_exact) == expected_non_exact
    seen = {(e["operator"], e["leg"]) for e in non_exact}
    assert len(seen) == expected_non_exact


def test_norm_dest_rules() -> None:
    s, rules = norm_dest("往跑馬地（上） ")
    assert s == "跑馬地(上)"
    assert "trim" in rules
    assert "strip_wang" in rules
    assert "fullwidth_brackets_spaces" in rules


def test_real_alias_only_match() -> None:
    report = build_alignment_report()
    matches = [
        e
        for e in report["non_exact"]
        if e["operator"] == "CTB" and e["leg"] == "15C@花園道纜車總站"
    ]
    assert len(matches) == 1
    entry = matches[0]
    assert entry["class"] == "NORMALIZED"
    assert entry["rules_used"] == ["direction_aliases"]
    assert entry["candidates"] == ["1|15C|O|1|1511"]
