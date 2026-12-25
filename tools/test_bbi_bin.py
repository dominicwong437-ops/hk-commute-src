"""Tests for tools/bbi/build_bin.py (bbi_rules_v2.bin)."""

from __future__ import annotations

import hashlib
from pathlib import Path

from tools.bbi.build_bin import (
    GENERAL_MTR_GMB_RULES,
    build_bin_payload,
    write_deterministic_gzip_json,
)
from tools.bbi.compile_rules import compile_blueprint
from tools.bbi.lookup import rule_leg_set


def test_build_bin_determinism(tmp_path: Path) -> None:
    p1 = tmp_path / "run1.bin"
    p2 = tmp_path / "run2.bin"
    write_deterministic_gzip_json(p1, build_bin_payload())
    write_deterministic_gzip_json(p2, build_bin_payload())
    h1 = hashlib.sha256(p1.read_bytes()).hexdigest()
    h2 = hashlib.sha256(p2.read_bytes()).hexdigest()
    assert h1 == h2


def test_build_bin_contract_and_roundtrip() -> None:
    payload = build_bin_payload()
    compiled = compile_blueprint()

    assert payload["formatVersion"] == 2
    assert payload["exclusions"]["light_rail_and_airport_express"] is True
    assert len(payload["rules"]) == 8740
    assert all(r["status"] != "unverified" for r in payload["rules"])

    # Round-trip expanded pair set equals compile_blueprint() output
    def expand(rules: list[dict], route_sets: dict) -> set[tuple[str, str, str, str, str]]:
        out: set[tuple[str, str, str, str, str]] = set()
        for r in rules:
            rid, op1, op2, excl = r["rule_id"], r["first_operator"], r["second_operator"], r["exclude_self"]
            for l1 in rule_leg_set(r, "from", route_sets):
                for l2 in rule_leg_set(r, "to", route_sets):
                    if excl and op1 == op2 and l1 == l2:
                        continue
                    out.add((rid, op1, l1, op2, l2))
        return out

    special_ids = {f"S00{i:02d}" for i in range(1, 13)}
    blueprint_rules = [r for r in payload["rules"] if r["rule_id"] not in special_ids]
    special_rules = [r for r in payload["rules"] if r["rule_id"] in special_ids]
    assert len(special_rules) == 12
    assert len(expand(special_rules, payload["route_sets"])) == 164
    assert expand(blueprint_rules, payload["route_sets"]) == expand(
        compiled["rules"], compiled["route_sets"]
    )

    # GMB multi-gtfsId wildcard must NOT bind except the 5 explicit MANUAL_GMB_GTFS_OVERRIDES
    from tools.bbi.align_directions import build_alignment_report
    from tools.bbi.build_bin import MANUAL_GMB_GTFS_OVERRIDES

    alignment = build_alignment_report()
    leg_map = payload["leg_to_route_ids"]
    unresolved = {(u["operator"], u["leg"]): u for u in payload["unresolved_legs"]}
    assert "GMB|101M" not in leg_map
    assert ("GMB", "101M") in unresolved
    assert unresolved[("GMB", "101M")]["reason"] == "GMB_AMBIGUOUS_ROUTE"

    gmb_ambig_count = 0
    for e in alignment["non_exact"]:
        if e["class"] != "WILDCARD":
            continue
        op, leg = e["operator"], e["leg"]
        key_str = f"{op}|{leg}"
        if op == "GMB" and len({c.split("|")[4] for c in e["candidates"]}) > 1:
            if (op, leg) in MANUAL_GMB_GTFS_OVERRIDES:
                target_gid = MANUAL_GMB_GTFS_OVERRIDES[(op, leg)]
                bound = leg_map[key_str]
                assert len(bound) >= 1
                assert {c.split("|")[4] for c in bound} == {target_gid}
                assert (op, leg) not in unresolved
            else:
                gmb_ambig_count += 1
                assert key_str not in leg_map, f"Bound multi-gtfsId GMB wildcard: {key_str}"
                assert unresolved[(op, leg)]["reason"] == "GMB_AMBIGUOUS_ROUTE"
        elif op in ("KMB", "CTB"):
            assert leg_map[key_str] == e["candidates"], f"Changed {op} wildcard: {key_str}"
    assert gmb_ambig_count == 185

    # ANY_GMB resolves as operator-wide wildcard
    assert leg_map["GMB|ANY_GMB@指定港鐵站轉乘"] == ["OPERATOR_WILDCARD:GMB"]
    assert ("GMB", "ANY_GMB@指定港鐵站轉乘") not in unresolved

    # Priority & valid_until & R8723
    by_id = {r["rule_id"]: r for r in payload["rules"]}
    assert by_id["R0039"]["valid_until"] == "2028-06-30"
    assert by_id["R8722"]["valid_until"] == "2028-06-30"
    assert by_id["R0039"]["priority"] == 0
    assert by_id["R8722"]["priority"] == 0
    assert by_id["R8723"]["adult_hkd"] is None

    for r in payload["rules"]:
        if r["rule_id"] not in GENERAL_MTR_GMB_RULES:
            assert r["valid_until"] is None
        if {r["first_operator"], r["second_operator"]} == {"MTR", "GMB"} and r["rule_id"] not in GENERAL_MTR_GMB_RULES:
            assert r["priority"] == 1


def test_r8_joint_route_fallback() -> None:
    payload = build_bin_payload()
    leg_map = payload["leg_to_route_ids"]
    unresolved = {(u["operator"], u["leg"]): u for u in payload["unresolved_legs"]}

    expected_ids = ["5|R8|O|1|1453", "5|R8|O|2|8769"]
    for op, leg in [
        ("CTB", "R8@迪士尼樂園"),
        ("LWB", "R8@往迪士尼樂園"),
        ("CTB", "R8@青嶼幹線巴士轉乘站"),
        ("CTB", "R8@青嶼幹線轉乘站"),
        ("LWB", "R8@往青嶼幹線轉車站"),
    ]:
        assert leg_map[f"{op}|{leg}"] == expected_ids
        assert (op, leg) not in unresolved

    # Toll plaza leg must stay unresolved
    assert "CTB|R8@青嶼幹線繳費廣場" not in leg_map
    assert unresolved[("CTB", "R8@青嶼幹線繳費廣場")]["reason"] == "ROUTE_NOT_FOUND"

    # 4M, 52, 58, 59A alias_multi_direction GMB legs must remain unresolved
    for leg in [
        "4M@往港島",
        "52@往港島",
        "52@海洋公園站轉乘",
        "58@往港島",
        "59A@往港島",
    ]:
        assert f"GMB|{leg}" not in leg_map
        assert unresolved[("GMB", leg)]["reason"] == "GMB_AMBIGUOUS_ROUTE"

    # Task 47 expected counts (41 audited MTRBUS legs bound via MANUAL_MTRBUS_BINDINGS)
    stats = payload["stats"]
    assert stats["bound_leg_count"] == 3810
    assert stats["unresolved_leg_count"] == 949
    assert stats["rule_count"] == 8740
    assert stats["expanded_pair_count"] == 128560
    assert stats["pair_coverage"]["BOTH_RESOLVED"] == 97485
    assert stats["pair_coverage"]["HAS_WILDCARD"] == 4322
    assert stats["pair_coverage"]["HAS_UNRESOLVED"] == 26753
    assert sum(stats["pair_coverage"].values()) == 128560
    assert len(leg_map) == 3810
    assert len(unresolved) == 949

    # K65 bindings and intentionally unresolved MTRBUS legs
    assert leg_map["MTRBUS|K65@往元朗方向"] == ["7|K65|I|1|1876"]
    assert leg_map["MTRBUS|K65@往天水圍方向"] == ["7|K65|I|1|1876", "7|K65|O|1|1876"]
    assert leg_map["MTRBUS|K65@元朗站轉乘港鐵巴士"] == ["7|K65|O|1|1876"]
    assert leg_map["MTRBUS|K65@天水圍站轉乘港鐵巴士"] == ["7|K65|I|1|1876", "7|K65|O|1|1876"]
    assert ("MTRBUS", "K52P@屯門站轉乘港鐵巴士") in unresolved
    assert ("MTRBUS", "K66S@往朗屏方向") in unresolved
    assert ("MTRBUS", "K66S@朗屏站轉乘港鐵巴士") in unresolved


def test_mtr_legs() -> None:
    payload = build_bin_payload()
    mtr_legs = payload["mtr_legs"]
    leg_map = payload["leg_to_route_ids"]
    unresolved = {(u["operator"], u["leg"]) for u in payload["unresolved_legs"]}

    assert len(mtr_legs) == 36

    # All 36 entries must NOT be in leg_to_route_ids or unresolved_legs
    for key in mtr_legs:
        op, leg = key.split("|", 1)
        assert key not in leg_map
        assert (op, leg) not in unresolved

    # "*" sentinels only for 'MTR', 'MTR@不限', and 所有港鐵站
    star_keys = {k for k, v in mtr_legs.items() if v["codes"] == "*"}
    assert star_keys == {
        "MTR|MTR",
        "MTR|MTR@不限",
        "MTR|ANY@所有港鐵站（輕鐵及機場快綫除外）出閘",
    }
    for k in star_keys:
        assert mtr_legs[k]["lrt_codes"] == []

    # Exact LR codes for MTR/LRT legs (Long Ping has no LR stop in DB)
    expected_lrt = {
        "MTR/LRT|ANY@屯門站入閘/入站": ["LR295"],
        "MTR/LRT|ANY@屯門站出閘/出站": ["LR295"],
        "MTR/LRT|ANY@天水圍站入閘/入站": ["LR430"],
        "MTR/LRT|ANY@天水圍站出閘/出站": ["LR430"],
        "MTR/LRT|ANY@兆康站入閘/入站": ["LR100"],
        "MTR/LRT|ANY@兆康站出閘/出站": ["LR100"],
        "MTR/LRT|ANY@元朗站入閘/入站": ["LR600"],
        "MTR/LRT|ANY@元朗站出閘/出站": ["LR600"],
        "MTR/LRT|ANY@朗屏站入閘/入站": [],
        "MTR/LRT|ANY@朗屏站出閘/出站": [],
    }
    for k, exp_lr in expected_lrt.items():
        assert mtr_legs[k]["lrt_codes"] == exp_lr
        assert isinstance(mtr_legs[k]["codes"], list)
        assert len(mtr_legs[k]["codes"]) == 1

    # MTR legs (including TML@) must have empty lrt_codes and no line field
    for k, v in mtr_legs.items():
        assert set(v.keys()) == {"codes", "lrt_codes"}
        if k.startswith("MTR|"):
            assert v["lrt_codes"] == []
            if v["codes"] != "*":
                assert isinstance(v["codes"], list) and len(v["codes"]) >= 1

    # Station lists expand to all listed codes
    assert len(mtr_legs["MTR|ANY@啟德 / 宋皇臺站出閘"]["codes"]) == 2
    assert len(mtr_legs["MTR|ANY@調景嶺 / 將軍澳站出閘"]["codes"]) == 2
    assert len(mtr_legs["MTR|ANY@馬鞍山 / 烏溪沙站出閘"]["codes"]) == 2

