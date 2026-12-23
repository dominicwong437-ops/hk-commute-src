"""Tests for the checked-in BBI blueprint JSON artifacts (no xlsx needed)."""

from __future__ import annotations

import hashlib
from collections import Counter

from tools.bbi.lookup import load_blueprint, lookup_rules, normalize_leg, rule_leg_set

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


def test_counts_and_unique_rule_ids() -> None:
    bp = load_blueprint()
    rules = bp["rules"]
    route_sets = bp["route_sets"]
    assert len(rules) == 8733
    assert len({r["rule_id"] for r in rules}) == 8733
    assert len(route_sets) == 890


def test_leg_counts_and_self_excluded_count() -> None:
    bp = load_blueprint()
    rules = bp["rules"]
    route_sets = bp["route_sets"]
    for r in rules:
        flegs = rule_leg_set(r, "from", route_sets)
        tlegs = rule_leg_set(r, "to", route_sets)
        assert len(flegs) == r["from_leg_count"], r["rule_id"]
        assert len(tlegs) == r["to_leg_count"], r["rule_id"]
        assert len(flegs) == len(set(flegs)), f"dup from_legs in {r['rule_id']}"
        assert len(tlegs) == len(set(tlegs)), f"dup to_legs in {r['rule_id']}"
        expected_self = 0
        if r["exclude_self"] and r["first_operator"] == r["second_operator"]:
            expected_self = len(set(flegs) & set(tlegs))
        assert expected_self == r["self_excluded_count"], r["rule_id"]
        assert r["covered_pairs"] == r["from_leg_count"] * r["to_leg_count"] - r["self_excluded_count"]


def test_status_by_pairs_and_unverified_rules() -> None:
    bp = load_blueprint()
    status_by_pairs: Counter[str] = Counter()
    unverified_rules: list[str] = []
    for r in bp["rules"]:
        status_by_pairs[r["status"]] += r["covered_pairs"]
        if r["status"] == "unverified":
            unverified_rules.append(r["rule_id"])
    assert status_by_pairs["verified"] == 122459
    assert status_by_pairs["secondary"] == 5937
    assert status_by_pairs["unverified"] == 72
    assert sorted(unverified_rules) == ["R0340", "R1436", "R1437", "R6122", "R6152"]


def test_expanded_pairs_and_multi_rule() -> None:
    bp = load_blueprint()
    route_sets = bp["route_sets"]
    expanded: set[tuple[str, str, str, str, str]] = set()
    pair_counts: Counter[tuple[str, str, str, str]] = Counter()
    for r in bp["rules"]:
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

    assert len(expanded) == 128468
    multi_pairs = sum(1 for c in pair_counts.values() if c > 1)
    multi_rows = sum(c for c in pair_counts.values() if c > 1)
    assert multi_pairs == 596
    assert multi_rows == 1288


def test_tc01_to_tc24() -> None:
    bp = load_blueprint()
    rules = bp["rules"]
    route_sets = bp["route_sets"]
    direction_aliases = bp["direction_aliases"]
    test_cases = bp["test_cases"]
    assert len(test_cases) == 24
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
        assert len(matched) == tc["expected_hits"], f"{tc['id']}: {matched}"
        exp_rule = EXPECTED_TC_RULES.get(tc["id"])
        if exp_rule is not None:
            assert exp_rule in matched, f"{tc['id']}: expected {exp_rule} in {matched}"


def test_whitespace_variant_legs_stay_distinct() -> None:
    bp = load_blueprint()
    route_sets = bp["route_sets"]
    all_legs: set[str] = set()
    for r in bp["rules"]:
        all_legs.update(rule_leg_set(r, "from", route_sets))
        all_legs.update(rule_leg_set(r, "to", route_sets))

    stripped_map: dict[str, set[str]] = {}
    for leg in all_legs:
        stripped_map.setdefault(leg.strip(), set()).add(leg)
    variants = {k: v for k, v in stripped_map.items() if len(v) > 1}
    assert len(variants) > 0, "Expected at least one whitespace-variant leg pair"
    assert normalize_leg("281", "往新田圍 ") != normalize_leg("281", "往新田圍")


def test_expanded_content_sha256() -> None:
    bp = load_blueprint()
    route_sets = bp["route_sets"]
    expanded: set[tuple[str, str, str, str, str]] = set()
    for r in bp["rules"]:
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

    lines = ("\t".join(t) + "\n" for t in sorted(expanded))
    digest = hashlib.sha256("".join(lines).encode("utf-8")).hexdigest()
    assert digest == "c28e828583323944dc695545a4b31dda77e492947e200f3256d51cff9bd14d53"
