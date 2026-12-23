"""Tests for BBI alignment coverage and wildcard cross-route risk report."""

from __future__ import annotations

from tools.bbi.coverage import build_coverage_report


def test_coverage_gates() -> None:
    report = build_coverage_report()

    legs = report["leg_class_summary"]
    assert legs["resolved"] == 2636
    assert legs["WILDCARD"] == 1320
    assert legs["unresolved"] == 839
    assert legs["resolved"] + legs["WILDCARD"] + legs["unresolved"] == 4795

    assert report["total_expanded_pairs"] == 128396
    pt = report["pair_totals"]
    assert pt["BOTH_RESOLVED"] + pt["HAS_WILDCARD"] + pt["HAS_UNRESOLVED"] == 128396

    op_sum = sum(
        sum(v.values()) for v in report["by_operator_pair"].values()
    )
    assert op_sum == 128396

    assert len(report["top_50_unresolved_legs"]) == 50
    gmb_ex = report["wildcard_cross_route_risk"]["gmb_examples"]
    assert len(gmb_ex) == 30
    for item in gmb_ex:
        assert item["operator"] == "GMB"
        assert item["distinct_gtfs_ids"] > 1
        assert len(item["candidates"]) >= 2
