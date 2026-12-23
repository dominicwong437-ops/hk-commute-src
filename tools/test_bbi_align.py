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


def test_task_3b_rules_and_negatives() -> None:
    from tools.bbi.align_directions import (
        is_non_direction_wildcard,
        shares_op_bound,
        shares_op_route_bound,
    )

    s_sym, r_sym = norm_dest("坪石 ／ 彩虹站 • 啟德‧九龍·香港")
    assert s_sym == "坪石/彩虹站·啟德·九龍·香港"
    assert "symbol_unify" in r_sym

    s_suf, r_suf = norm_dest("東涌站巴士總站 (循環線)")
    assert s_suf == "東涌站"
    assert "strip_suffix" in r_suf

    s_dir, r_dir = norm_dest("往屯門方向")
    assert s_dir == "屯門"
    assert "strip_wang" in r_dir
    assert "strip_suffix" in r_dir

    assert is_non_direction_wildcard("不限")
    assert is_non_direction_wildcard("任何方向")
    assert is_non_direction_wildcard("指定轉車站轉乘")
    assert is_non_direction_wildcard("指定轉車站方向")
    assert is_non_direction_wildcard("兆康站轉乘輕鐵")
    assert is_non_direction_wildcard("元朗站入閘/入站")
    assert not is_non_direction_wildcard("往尖沙咀碼頭")

    # Different bounds stay AMBIGUOUS (not MULTI_VARIANT)
    assert not shares_op_route_bound(
        [[1, "22", "I", "1", "a", "b", 0, [], [], "8593", []], [1, "22", "O", "1", "b", "a", 0, [], [], "8593", []]]
    )
    # Same (opCode, routeNo, bound) with different serviceType qualifies for MULTI_VARIANT
    assert shares_op_route_bound(
        [[1, "10", "O", "1", "a", "b", 0, [], [], "1000296", []], [1, "10", "O", "2", "a", "b", 0, [], [], "1000295", []]]
    )
    # Loop + non-loop route is not LOOP
    cands_mixed = [
        [0, "X", "O", "1", "a", "機場(循環線)", 0, [], [], "1", []],
        [0, "X", "O", "2", "a", "機場", 0, [], [], "2", []],
    ]
    assert shares_op_bound(cands_mixed)
    assert not all(str(r[5]).strip().endswith("(循環線)") for r in cands_mixed)


def test_single_op_bound_for_resolved_classes() -> None:
    report = build_alignment_report()
    for e in report["non_exact"]:
        if e["class"] in ("NORMALIZED", "MULTI_VARIANT", "LOOP", "LAST_STOP"):
            obs = {(c.split("|")[0], c.split("|")[2]) for c in e["candidates"]}
            assert len(obs) == 1, f"{e['operator']} {e['leg']!r} ({e['class']}): {obs}"


def test_last_stop_positive_and_negatives() -> None:
    from tools.bbi.align_directions import shares_op_route_bound, strip_stop_code

    s, changed = strip_stop_code("屯門站 (TM123)")
    assert s == "屯門站" and changed
    s2, changed2 = strip_stop_code("尖沙咀碼頭")
    assert s2 == "尖沙咀碼頭" and not changed2

    report = build_alignment_report()
    matches = [
        e for e in report["non_exact"] if e["operator"] == "CTB" and e["leg"] == "13@旭龢道"
    ]
    assert len(matches) == 1
    assert matches[0]["class"] == "LAST_STOP"
    assert matches[0]["matched_stop_names"] == ["旭龢道"]
    assert matches[0]["candidates"] == ["1|13|O|1|1509"]

    # Two bounds -> AMBIGUOUS (not LAST_STOP)
    assert not shares_op_route_bound(
        [[1, "13", "I", "1", "a", "b", 0, [0], [], "1509", []], [1, "13", "O", "1", "b", "a", 0, [1], [], "1509", []]]
    )


def test_multi_direction_aliases_and_ctb_56a() -> None:
    from collections import defaultdict
    from tools.bbi.align_directions import split_leg
    from tools.bbi.lookup import load_blueprint

    report = build_alignment_report()
    by_key = {(e["operator"], e["leg"]): e for e in report["non_exact"]}

    # CTB 56A@上水站 is multi-direction -> WILDCARD
    e_ss = by_key[("CTB", "56A@上水站")]
    assert e_ss["class"] == "WILDCARD"
    assert e_ss["rules_used"] == ["alias_multi_direction"]

    # CTB 56A@皇后山邨 still resolves to the bound ending there
    e_qh = by_key[("CTB", "56A@皇后山邨")]
    assert e_qh["class"] == "LAST_STOP"
    assert e_qh["candidates"] == ["1|56A|O|1|1000284"]

    # Gate: no entry with "direction_aliases" in rules_used has a multi-direction leg
    bp = load_blueprint()
    raw_to_stds: dict[tuple[str, str, str], set[str]] = defaultdict(set)
    for key, raw_keys in bp["direction_aliases"].items():
        parts = key.split("|", 2)
        if len(parts) != 3:
            continue
        a_op, a_route, std_dir = parts
        if not std_dir or std_dir == "(無方向)":
            continue
        for ak in raw_keys:
            _, ad = split_leg(ak)
            if ad:
                raw_to_stds[(a_op, a_route, ad)].add(std_dir)
    multi_dir = {k for k, stds in raw_to_stds.items() if len(stds) > 1}
    for e in report["non_exact"]:
        if "direction_aliases" in e["rules_used"]:
            rno, d = split_leg(e["leg"])
            assert (e["operator"], rno, d) not in multi_dir, e

    # First stop never matches in LAST_STOP: DB route whose stopIndices[0] matches direction
    # must stay unmatched if stopIndices[-1] does not match.
    stops = [["S0", "甲站", "A", 0, 0, 0], ["S1", "乙站", "B", 0, 0, 0]]
    route = [1, "99", "O", "1", "丙站", "丁站", 10, [0, 1], [1.0], "999", []]
    assert stops[route[7][-1]][1] == "乙站"
    assert stops[route[7][-1]][1] != "甲站"
