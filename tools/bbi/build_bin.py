"""Build bbi_rules_v2.bin (deterministic gzipped JSON) from blueprint and transit DB.

Reuses compile_blueprint() and build_alignment_report().
All gates use explicit raises so `python -O` cannot skip them.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import shutil
import sys
import tempfile
from collections import Counter
from pathlib import Path
from typing import Any

try:
    from tools.bbi.align_directions import (
        DEFAULT_DB,
        OP_TO_CODES,
        build_alignment_report,
        load_db_with_stops,
        norm_dest,
        route_id,
        split_leg,
        strip_stop_code,
    )
    from tools.bbi.compile_rules import compile_blueprint
    from tools.bbi.lookup import BLUEPRINT_DIR, rule_leg_set
except ImportError:
    from align_directions import (
        DEFAULT_DB,
        OP_TO_CODES,
        build_alignment_report,
        load_db_with_stops,
        norm_dest,
        route_id,
        split_leg,
        strip_stop_code,
    )
    from compile_rules import compile_blueprint
    from lookup import BLUEPRINT_DIR, rule_leg_set

DEFAULT_OUT = Path("bbi_rules_v2.bin")
JOINT_ROUTE_OP_FALLBACK: dict[tuple[str, str], int] = {
    ("CTB", "R8"): 5,
    ("LWB", "R8"): 5,
}
MANUAL_R8_BINDINGS: dict[tuple[str, str], list[str]] = {
    ("CTB", "R8@青嶼幹線巴士轉乘站"): ["5|R8|O|1|1453", "5|R8|O|2|8769"],
    ("CTB", "R8@青嶼幹線轉乘站"): ["5|R8|O|1|1453", "5|R8|O|2|8769"],
    ("LWB", "R8@往青嶼幹線轉車站"): ["5|R8|O|1|1453", "5|R8|O|2|8769"],
}
# Audited MTRBUS leg bindings: (station_token, route_ids)
# K52P@屯門站轉乘港鐵巴士 is intentionally omitted (7|K52P|O|1|1000471 terminates at 屯門站).
# K66S legs are intentionally omitted (ROUTE_NOT_FOUND in hk_transit_db.bin).
MANUAL_MTRBUS_BINDINGS: dict[tuple[str, str], tuple[str, list[str]]] = {
    ("MTRBUS", "506@屯門站轉乘港鐵巴士"): ("屯門站", ["7|506|I|1|1862", "7|506|O|1|1862"]),
    ("MTRBUS", "506@往屯門方向"): ("屯門站", ["7|506|I|1|1862", "7|506|O|1|1862", "7|506|O|2|8422"]),
    ("MTRBUS", "K51@兆康站轉乘港鐵巴士"): ("兆康站", ["7|K51|I|1|1871", "7|K51|O|1|1871", "7|K51|O|3|"]),
    ("MTRBUS", "K51@屯門站轉乘港鐵巴士"): ("屯門站", ["7|K51|I|1|1871", "7|K51|O|1|1871"]),
    ("MTRBUS", "K51@往兆康方向"): ("兆康站", ["7|K51|I|1|1871", "7|K51|O|1|1871", "7|K51|O|2|1000657"]),
    ("MTRBUS", "K51@往屯門方向"): ("屯門站", ["7|K51|I|1|1871", "7|K51|O|1|1871"]),
    ("MTRBUS", "K51A@兆康站轉乘港鐵巴士"): ("兆康站", ["7|K51A|I|1|1000268", "7|K51A|O|1|1000268"]),
    ("MTRBUS", "K51A@屯門站轉乘港鐵巴士"): ("屯門站", ["7|K51A|I|1|1000268", "7|K51A|O|1|1000268"]),
    ("MTRBUS", "K51A@往兆康方向"): ("兆康站", ["7|K51A|I|1|1000268", "7|K51A|O|1|1000268"]),
    ("MTRBUS", "K51A@往屯門方向"): ("屯門站", ["7|K51A|I|1|1000268", "7|K51A|O|1|1000268"]),
    ("MTRBUS", "K52@屯門站轉乘港鐵巴士"): ("屯門站", ["7|K52|I|1|1000472", "7|K52|O|1|1000472", "7|K52|O|2|"]),
    ("MTRBUS", "K52@往屯門方向"): ("屯門站", ["7|K52|I|1|1000472", "7|K52|O|1|1000472"]),
    ("MTRBUS", "K52P@往屯門方向"): ("屯門站", ["7|K52P|O|1|1000471"]),
    ("MTRBUS", "K53@屯門站轉乘港鐵巴士"): ("屯門站", ["7|K53|O|1|1874"]),
    ("MTRBUS", "K53@往屯門方向"): ("屯門站", ["7|K53|O|1|1874", "7|K53|O|2|1000572"]),
    ("MTRBUS", "K54A@兆康站轉乘港鐵巴士"): ("兆康站", ["7|K54A|I|1|1000573"]),
    ("MTRBUS", "K54A@往兆康方向"): ("兆康站", ["7|K54A|O|1|1000573"]),
    ("MTRBUS", "K58@兆康站轉乘港鐵巴士"): ("兆康站", ["7|K58|I|1|1875", "7|K58|O|1|1875"]),
    ("MTRBUS", "K58@屯門站轉乘港鐵巴士"): ("屯門站", ["7|K58|I|1|1875", "7|K58|O|1|1875"]),
    ("MTRBUS", "K58@往兆康方向"): ("兆康站", ["7|K58|I|1|1875", "7|K58|O|1|1875"]),
    ("MTRBUS", "K58@往屯門方向"): ("屯門站", ["7|K58|I|1|1875", "7|K58|O|1|1875"]),
    ("MTRBUS", "K65@元朗站轉乘港鐵巴士"): ("元朗站", ["7|K65|O|1|1876"]),
    ("MTRBUS", "K65@天水圍站轉乘港鐵巴士"): ("天水圍站", ["7|K65|I|1|1876", "7|K65|O|1|1876"]),
    ("MTRBUS", "K65@往元朗方向"): ("元朗站", ["7|K65|I|1|1876"]),
    ("MTRBUS", "K65@往天水圍方向"): ("天水圍站", ["7|K65|I|1|1876", "7|K65|O|1|1876"]),
    ("MTRBUS", "K65A@天水圍站轉乘港鐵巴士"): ("天水圍站", ["7|K65A|O|1|1000235"]),
    ("MTRBUS", "K65A@往天水圍方向"): ("天水圍站", ["7|K65A|I|1|1000235"]),
    ("MTRBUS", "K66@往朗屏方向"): ("朗屏", ["7|K66|I|1|1877", "7|K66|I|2|1000658", "7|K66|O|2|", "7|K66|O|4|"]),
    ("MTRBUS", "K66@朗屏站轉乘港鐵巴士"): ("朗屏", ["7|K66|O|1|1877"]),
    ("MTRBUS", "K68@往朗屏方向"): ("朗屏", ["7|K68|O|1|1878", "7|K68|O|2|1000660", "7|K68|O|3|", "7|K68|O|4|", "7|K68|O|5|1000661"]),
    ("MTRBUS", "K68@朗屏站轉乘港鐵巴士"): ("朗屏", ["7|K68|O|1|1878", "7|K68|O|2|1000660", "7|K68|O|3|", "7|K68|O|4|", "7|K68|O|5|1000661"]),
    ("MTRBUS", "K73@往朗屏方向"): ("朗屏", ["7|K73|I|1|1879", "7|K73|O|1|1879", "7|K73|O|2|8421", "7|K73|O|3|1880"]),
    ("MTRBUS", "K73@朗屏站轉乘港鐵巴士"): ("朗屏", ["7|K73|I|1|1879", "7|K73|O|1|1879", "7|K73|O|2|8421", "7|K73|O|3|1880"]),
    ("MTRBUS", "K75P@天水圍站轉乘港鐵巴士"): ("天水圍站", ["7|K75P|O|1|1883"]),
    ("MTRBUS", "K75P@往天水圍方向"): ("天水圍站", ["7|K75P|O|1|1883"]),
    ("MTRBUS", "K75S@天水圍站轉乘港鐵巴士"): ("天水圍站", ["7|K75S|O|1|1870"]),
    ("MTRBUS", "K75S@往天水圍方向"): ("天水圍站", ["7|K75S|O|1|", "7|K75S|O|1|1870"]),
    ("MTRBUS", "K76@天水圍站轉乘港鐵巴士"): ("天水圍站", ["7|K76|I|1|1884"]),
    ("MTRBUS", "K76@往天水圍方向"): ("天水圍站", ["7|K76|O|1|1884"]),
    ("MTRBUS", "K76S@天水圍站轉乘港鐵巴士"): ("天水圍站", ["7|K76S|I|1|1000066"]),
    ("MTRBUS", "K76S@往天水圍方向"): ("天水圍站", ["7|K76S|O|1|1000066"]),
}
MANUAL_GMB_GTFS_OVERRIDES: dict[tuple[str, str], str] = {
    ("GMB", "26@土瓜灣(浙江街)方向班次"): "2002815",
    ("GMB", "31@往港島"): "2006738",
    ("GMB", "4A@往港島"): "2004095",
    ("GMB", "4A@往銅鑼灣/灣仔方向，只限石排灣至香港仔"): "2004095",
    ("GMB", "69A@往港島"): "2000819",
}
GENERAL_MTR_GMB_RULES = frozenset({"R0039", "R8722"})
VALID_UNTIL_MAP: dict[str, str] = {
    "R0039": "2028-06-30",
    "R8722": "2028-06-30",
}
MTR_OPS = frozenset({"MTR", "MTR/LRT"})
# Explicit table of all 36 MTR and MTR/LRT blueprint legs.
# Values: (heavy_rail_names_or_star, lrt_station_names)
#   "*" = any heavy-rail station, Airport Express (AEL) excluded.
MTR_LEG_TABLE: dict[tuple[str, str], tuple[str | tuple[str, ...], tuple[str, ...]]] = {
    ("MTR", "MTR"): ("*", ()),
    ("MTR", "MTR@不限"): ("*", ()),
    ("MTR", "ANY@所有港鐵站（輕鐵及機場快綫除外）出閘"): ("*", ()),
    ("MTR", "ANY@上水站出閘"): (("上水",), ()),
    ("MTR", "ANY@何文田站出閘"): (("何文田",), ()),
    ("MTR", "ANY@利東站出閘"): (("利東",), ()),
    ("MTR", "ANY@啟德 / 宋皇臺站出閘"): (("啟德", "宋皇臺"), ()),
    ("MTR", "ANY@大埔墟站入閘"): (("大埔墟",), ()),
    ("MTR", "ANY@大埔墟站出閘"): (("大埔墟",), ()),
    ("MTR", "ANY@太和站出閘"): (("太和",), ()),
    ("MTR", "ANY@會展站出閘"): (("會展",), ()),
    ("MTR", "ANY@東涌站入閘"): (("東涌",), ()),
    ("MTR", "ANY@東涌站出閘"): (("東涌",), ()),
    ("MTR", "ANY@海洋公園站出閘"): (("海洋公園",), ()),
    ("MTR", "ANY@調景嶺 / 將軍澳站出閘"): (("調景嶺", "將軍澳"), ()),
    ("MTR", "ANY@鑽石山站出閘"): (("鑽石山",), ()),
    ("MTR", "ANY@馬鞍山 / 烏溪沙站出閘"): (("馬鞍山", "烏溪沙"), ()),
    ("MTR", "ANY@黃竹坑站出閘"): (("黃竹坑",), ()),
    ("MTR", "TML@兆康站入閘"): (("兆康",), ()),
    ("MTR", "TML@兆康站出閘"): (("兆康",), ()),
    ("MTR", "TML@元朗站入閘"): (("元朗",), ()),
    ("MTR", "TML@元朗站出閘"): (("元朗",), ()),
    ("MTR", "TML@天水圍站入閘"): (("天水圍",), ()),
    ("MTR", "TML@天水圍站出閘"): (("天水圍",), ()),
    ("MTR", "TML@屯門站入閘"): (("屯門",), ()),
    ("MTR", "TML@屯門站出閘"): (("屯門",), ()),
    ("MTR/LRT", "ANY@兆康站入閘/入站"): (("兆康",), ("兆康",)),
    ("MTR/LRT", "ANY@兆康站出閘/出站"): (("兆康",), ("兆康",)),
    ("MTR/LRT", "ANY@元朗站入閘/入站"): (("元朗",), ("元朗",)),
    ("MTR/LRT", "ANY@元朗站出閘/出站"): (("元朗",), ("元朗",)),
    ("MTR/LRT", "ANY@天水圍站入閘/入站"): (("天水圍",), ("天水圍",)),
    ("MTR/LRT", "ANY@天水圍站出閘/出站"): (("天水圍",), ("天水圍",)),
    ("MTR/LRT", "ANY@屯門站入閘/入站"): (("屯門",), ("屯門",)),
    ("MTR/LRT", "ANY@屯門站出閘/出站"): (("屯門",), ("屯門",)),
    # Long Ping is heavy-rail only (no opCode 6 Light Rail stop in DB).
    ("MTR/LRT", "ANY@朗屏站入閘/入站"): (("朗屏",), ()),
    ("MTR/LRT", "ANY@朗屏站出閘/出站"): (("朗屏",), ()),
}
RESOLVED_CLASSES = frozenset(
    {"EXACT", "NORMALIZED", "MULTI_VARIANT", "LOOP", "LAST_STOP", "MTR_STATION_SET"}
)
UNRESOLVED_CLASSES = frozenset(
    {
        "GMB_AMBIGUOUS_ROUTE",
        "AMBIGUOUS",
        "DIRECTION_UNMATCHED",
        "ROUTE_NOT_FOUND",
        "OPERATOR_NOT_IN_DB",
    }
)
BLUEPRINT_FILES = (
    "rules.json.gz",
    "route_sets.json.gz",
    "direction_aliases.json.gz",
    "test_cases.json.gz",
)

# Hand-specified Tuen Mun Road BBI special rules appended AFTER blueprint gates.
TMR_STOP_SET_A: list[str] = [
    "18C9D0216996D75A",
    "1D5D89F395EA4948",
    "21FC719DAF5F9D28",
    "376C4835851621D4",
    "620557B9486BE4BF",
    "6437BDE588337654",
    "846872B8B3E76E7D",
    "ACB5FEA2BF9FC5AD",
    "CA6AB8446B694566",
]
TMR_STOP_SET_B: list[str] = [
    "0CF05B00D82FECB2",
    "2560149CE75EABA0",
    "376C4835851621D4",
    "620557B9486BE4BF",
    "ACB5FEA2BF9FC5AD",
    "CA6AB8446B694566",
]
TMR_STOP_SET_C: list[str] = [
    "21FC719DAF5F9D28",
    "376C4835851621D4",
]
TMR_STOP_SET_D: list[str] = [
    "872110C8ADA14DA1",
    "C1590716F6FABC50",
    "DFE346B2C7332BC0",
]
TMR_S0001_TO_ROUTES: list[tuple[str, str]] = [
    (r, "I" if r == "960B" else "O")
    for r in [
        "252S", "258D", "258X", "259D", "259S", "259X", "260X",
        "263", "263A", "263B", "263C", "52X", "59X", "60X", "61X",
        "62X", "63X", "66X", "67X", "960", "960B", "960C", "960P",
        "960S", "960X", "961", "961P", "961S", "N260", "N960",
    ]
]
TMR_N1_ROUTES: list[tuple[str, str]] = [
    (r, "I")
    for r in [
        "252S", "258D", "258X", "259D", "259S", "259X", "260X",
        "263", "263A", "263B", "263C", "52X", "59X", "60X", "61X",
        "62X", "63X", "66X", "67X", "960C", "960P", "960S", "960X",
        "961", "N260", "N960", "960",
    ]
] + [("960A", "O"), ("960B", "O"), ("N252", "O")]
TMR_N2_FIRST_ROUTES: list[tuple[str, str]] = [
    ("57M", "I"),
    ("58M", "I"),
    ("58P", "O"),
    ("59M", "I"),
    ("60M", "I"),
    ("61M", "I"),
    ("61P", "I"),
    ("66M", "I"),
    ("67M", "I"),
]

EXPECTED_SPECIAL_ROUTE_PAIRS: dict[str, int] = {
    "S0001": 72,
    "S0002": 2,
    "S0003": 14,
    "S0004": 6,
    "S0005": 8,
    "S0006": 6,
    "S0007": 64,
    "S0008": 2,
    "S0009": 1,
    "S0010": 1,
    "S0011": 9,
    "S0012": 9,
}
EXPECTED_SPECIAL_LEG_PAIRS: dict[str, int] = {
    "S0001": 60,
    "S0002": 2,
    "S0003": 9,
    "S0004": 4,
    "S0005": 5,
    "S0006": 2,
    "S0007": 60,
    "S0008": 2,
    "S0009": 1,
    "S0010": 1,
    "S0011": 9,
    "S0012": 9,
}

_SPECIAL_COMMON: dict[str, Any] = {
    "first_operator": "KMB",
    "second_operator": "KMB",
    "priority": 2,
    "stop_restriction": "PHYSICAL_STOP_ONLY",
    "discount_type": "formula",
    "formula_semantics": "second_leg_payable",
    "conditions": "同一張八達通或同一電子支付工具; 期間不可搭其他交通工具",
    "payment": "octopus; e-payment",
    "time_limit_minutes": 150,
    "max_consecutive_interchanges": 2,
    "group_id": "TUEN_MUN_ROAD_BBI",
    "joint_route": False,
    "exclude_self": True,
    "status": "verified",
    "valid_until": None,
}

SPECIAL_RULES: list[dict[str, Any]] = [
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0001",
        "from_routes": [("53", "O"), ("68A", "O")],
        "to_routes": TMR_S0001_TO_ROUTES,
        "mode": "SECOND_MINUS_FIRST",
        "mode_params": {"surcharge_hkd": 0.7, "elderly_free": True},
        "requires_leg1_full_fare": True,
        "interchange_stop_ids": TMR_STOP_SET_A,
        "formula": "max(0, second_leg_fare - first_leg_fare + 0.7)",
        "formula_zh": "補差價：次程應付 = 次程車費減首程已付車資加$0.7的正差額，如為零或負則免費",
        "second_leg_payable_formula": "max(0, second_leg_fare - first_leg_fare + 0.7)",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0002",
        "from_routes": [("53", "O"), ("68A", "O")],
        "to_routes": [("P960", "O")],
        "mode": "SECOND_MINUS_FIRST",
        "mode_params": {"surcharge_hkd": 0.7},
        "requires_leg1_full_fare": True,
        "interchange_stop_ids": TMR_STOP_SET_A,
        "formula": "max(0, second_leg_fare - first_leg_fare + 0.7)",
        "formula_zh": "補差價：次程應付 = 次程車費減首程已付車資加$0.7的正差額，如為零或負則免費",
        "second_leg_payable_formula": "max(0, second_leg_fare - first_leg_fare + 0.7)",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0003",
        "from_routes": [("68A", "O")],
        "to_routes": [(r, "O") for r in ["53", "57M", "58M", "59M", "60M", "61M", "61P", "66M", "67M"]],
        "mode": "FREE",
        "mode_params": {"elderly_free": True},
        "requires_leg1_full_fare": True,
        "interchange_stop_ids": TMR_STOP_SET_B,
        "formula": "0",
        "formula_zh": "次程免費",
        "second_leg_payable_formula": "0",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0004",
        "from_routes": [("53", "O")],
        "to_routes": [(r, "O") for r in ["59M", "60M", "61P", "66M"]],
        "mode": "FREE",
        "mode_params": {"elderly_free": True},
        "requires_leg1_full_fare": True,
        "interchange_stop_ids": TMR_STOP_SET_B,
        "formula": "0",
        "formula_zh": "次程免費",
        "second_leg_payable_formula": "0",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0005",
        "from_routes": [("53", "O")],
        "to_routes": [(r, "O") for r in ["57M", "58M", "61M", "67M", "68A"]],
        "mode": "SECOND_PAYABLE_CONST",
        "mode_params": {"amount_hkd": 0.4, "elderly_free": True},
        "requires_leg1_full_fare": True,
        "interchange_stop_ids": TMR_STOP_SET_B,
        "formula": "0.4",
        "formula_zh": "次程應付 $0.4",
        "second_leg_payable_formula": "0.4",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0006",
        "from_routes": [("59M", "O")],
        "to_routes": [("60X", "O"), ("67X", "O")],
        "mode": "SECOND_PAYABLE_CONST",
        "mode_params": {"amount_hkd": 3.4, "elderly_free": True},
        "interchange_stop_ids": TMR_STOP_SET_C,
        "formula": "3.4",
        "formula_zh": "次程應付 $3.4",
        "second_leg_payable_formula": "3.4",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0007",
        "from_routes": TMR_N1_ROUTES,
        "to_routes": [("53", "I"), ("68A", "I")],
        "mode": "SECOND_PAYABLE_CONST",
        "mode_params": {"amount_hkd": 0.7, "elderly_free": True},
        "interchange_stop_ids": TMR_STOP_SET_D,
        "formula": "0.7",
        "formula_zh": "次程應付 $0.7",
        "second_leg_payable_formula": "0.7",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0008",
        "from_routes": [("P960", "I")],
        "to_routes": [("53", "I"), ("68A", "I")],
        "mode": "SECOND_PAYABLE_CONST",
        "mode_params": {"amount_hkd": 0.7},
        "interchange_stop_ids": TMR_STOP_SET_D,
        "formula": "0.7",
        "formula_zh": "次程應付 $0.7",
        "second_leg_payable_formula": "0.7",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0009",
        "from_routes": [("53", "I")],
        "to_routes": [("68A", "I")],
        "mode": "FREE",
        "mode_params": {"elderly_free": True},
        "interchange_stop_ids": TMR_STOP_SET_D,
        "formula": "0",
        "formula_zh": "次程免費",
        "second_leg_payable_formula": "0",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0010",
        "from_routes": [("68A", "I")],
        "to_routes": [("53", "I")],
        "mode": "FREE",
        "mode_params": {"elderly_free": True},
        "interchange_stop_ids": TMR_STOP_SET_D,
        "formula": "0",
        "formula_zh": "次程免費",
        "second_leg_payable_formula": "0",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0011",
        "from_routes": TMR_N2_FIRST_ROUTES,
        "to_routes": [("53", "I")],
        "mode": "SECOND_MINUS_FIRST",
        "mode_params": {"ref_l2_hkd": 12.2, "elderly_free": True},
        "interchange_stop_ids": TMR_STOP_SET_D,
        "formula": "max(0, 12.2 - first_leg_fare)",
        "formula_zh": "補差價：次程應付 = max(0, $12.2 - 首程已付車資)",
        "second_leg_payable_formula": "max(0, 12.2 - first_leg_fare)",
    },
    {
        **_SPECIAL_COMMON,
        "rule_id": "S0012",
        "from_routes": TMR_N2_FIRST_ROUTES,
        "to_routes": [("68A", "I")],
        "mode": "SECOND_MINUS_FIRST",
        "mode_params": {"ref_l2_hkd": 12.1, "elderly_free": True},
        "interchange_stop_ids": TMR_STOP_SET_D,
        "formula": "max(0, 12.1 - first_leg_fare)",
        "formula_zh": "補差價：次程應付 = max(0, $12.1 - 首程已付車資)",
        "second_leg_payable_formula": "max(0, 12.1 - first_leg_fare)",
    },
]


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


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


def build_bin_payload(
    db_path: Path = DEFAULT_DB,
    blueprint_dir: Path = BLUEPRINT_DIR,
) -> dict[str, Any]:
    compiled = compile_blueprint(blueprint_dir=blueprint_dir)
    alignment = build_alignment_report(db_path=db_path, blueprint_dir=blueprint_dir)
    by_op_route, db_stops = load_db_with_stops(db_path)

    source_db_sha256 = _sha256_file(db_path)
    blueprint_hashes = {
        name: _sha256_file(blueprint_dir / name) for name in BLUEPRINT_FILES
    }

    raw_rules: list[dict[str, Any]] = compiled["rules"]
    route_sets: dict[str, dict[str, Any]] = compiled["route_sets"]

    # Build leg -> route_id table and unresolved legs list
    non_exact_map: dict[tuple[str, str], dict[str, Any]] = {
        (e["operator"], e["leg"]): e for e in alignment["non_exact"]
    }

    distinct_legs: set[tuple[str, str]] = set()
    expanded_pairs: set[tuple[str, str, str, str, str]] = set()
    for r in raw_rules:
        rid = r["rule_id"]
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
                expanded_pairs.add((rid, op1, l1, op2, l2))

    leg_to_route_ids: dict[str, list[str]] = {}
    mtr_legs: dict[str, dict[str, Any]] = {}
    unresolved_legs: list[dict[str, Any]] = []
    leg_status: dict[tuple[str, str], str] = {}

    # Fail if any manual R8 binding, MTRBUS binding, or GMB gtfsId override leg no longer exists
    missing_manual_r8 = set(MANUAL_R8_BINDINGS.keys()) - distinct_legs
    if missing_manual_r8:
        raise ValueError(f"Manual R8 binding leg(s) not found in blueprint: {sorted(missing_manual_r8)}")
    missing_manual_mtrbus = set(MANUAL_MTRBUS_BINDINGS.keys()) - distinct_legs
    if missing_manual_mtrbus:
        raise ValueError(f"Manual MTRBUS binding leg(s) not found in blueprint: {sorted(missing_manual_mtrbus)}")
    missing_manual_gmb = set(MANUAL_GMB_GTFS_OVERRIDES.keys()) - distinct_legs
    if missing_manual_gmb:
        raise ValueError(f"Manual GMB override leg(s) not found in blueprint: {sorted(missing_manual_gmb)}")

    # Hard gate: every MANUAL_MTRBUS_BINDINGS route id must exist in DB (opCode 7) and serve the named station
    mtrbus_db_by_id: dict[str, list[Any]] = {}
    for (op_code, _), routes in by_op_route.items():
        if op_code == 7:
            for r in routes:
                mtrbus_db_by_id[route_id(r)] = r
    for key, (station_token, target_rids) in MANUAL_MTRBUS_BINDINGS.items():
        if not target_rids:
            raise ValueError(f"Manual MTRBUS binding {key}: empty route_id list")
        for trid in target_rids:
            r = mtrbus_db_by_id.get(trid)
            if r is None:
                raise ValueError(f"Manual MTRBUS binding {key}: route_id {trid!r} not found in DB")
            stop_names = [str(db_stops[sid][1]) for sid in r[7]]
            if not (any(station_token in sn for sn in stop_names) or station_token in str(r[5])):
                raise ValueError(
                    f"Manual MTRBUS binding {key}: route_id {trid!r} does not serve station {station_token!r}"
                )

    # Validate MTR_LEG_TABLE covers every MTR and MTR/LRT leg in blueprint exactly
    blueprint_mtr_legs = {(op, leg) for op, leg in distinct_legs if op in MTR_OPS}
    uncovered_mtr = blueprint_mtr_legs - set(MTR_LEG_TABLE.keys())
    if uncovered_mtr:
        raise ValueError(f"Uncovered MTR/MTR/LRT blueprint leg(s): {sorted(uncovered_mtr)}")
    stale_mtr = set(MTR_LEG_TABLE.keys()) - blueprint_mtr_legs
    if stale_mtr:
        raise ValueError(f"Stale MTR_LEG_TABLE leg(s) not in blueprint: {sorted(stale_mtr)}")

    # Index exact stop codes by Chinese name for heavy-rail MTR (opCode 2) and Light Rail (opCode 6)
    mtr_name_to_codes: dict[str, set[str]] = {}
    lrt_name_to_codes: dict[str, set[str]] = {}
    for (op_code, _), routes in by_op_route.items():
        if op_code == 2:
            for r in routes:
                for sid in r[7]:
                    s = db_stops[sid]
                    mtr_name_to_codes.setdefault(str(s[1]), set()).add(str(s[0]))
        elif op_code == 6:
            for r in routes:
                for sid in r[7]:
                    s = db_stops[sid]
                    lrt_name_to_codes.setdefault(str(s[1]), set()).add(str(s[0]))

    def _resolve_exact_code(name: str, mapping: dict[str, set[str]], label: str) -> str:
        hits = sorted(mapping.get(name, set()))
        if len(hits) != 1:
            raise ValueError(f"{label} station {name!r}: expected 1 exact code, got {hits}")
        return hits[0]

    # Pre-index GMB DB route IDs by gtfsId and validate all manual override gtfsIds exist
    gmb_routes_by_gtfs: dict[str, list[str]] = {}
    for (op_code, _), routes in by_op_route.items():
        if op_code != 4:
            continue
        for r in routes:
            gid = str(r[9])
            gmb_routes_by_gtfs.setdefault(gid, []).append(route_id(r))
    for gid in gmb_routes_by_gtfs:
        gmb_routes_by_gtfs[gid].sort()
    for key, target_gid in MANUAL_GMB_GTFS_OVERRIDES.items():
        if not gmb_routes_by_gtfs.get(target_gid):
            raise ValueError(f"Manual GMB override {key}: gtfsId {target_gid!r} not found in DB")

    for op, leg in sorted(distinct_legs):
        key_str = f"{op}|{leg}"
        route_no, direction = split_leg(leg)

        # MTR and MTR/LRT legs encoded as station-code sets (not in leg_to_route_ids)
        if (op, leg) in MTR_LEG_TABLE:
            hr_spec, lrt_names = MTR_LEG_TABLE[(op, leg)]
            codes: str | list[str]
            if hr_spec == "*":
                codes = "*"
            else:
                codes = sorted(_resolve_exact_code(n, mtr_name_to_codes, "MTR") for n in hr_spec)
            lrt_codes = sorted(_resolve_exact_code(n, lrt_name_to_codes, "LRT") for n in lrt_names)
            mtr_legs[key_str] = {"codes": codes, "lrt_codes": lrt_codes}
            leg_status[(op, leg)] = "MTR_STATION_SET"
            continue

        # Manual R8 interchange leg bindings (exact match)
        if (op, leg) in MANUAL_R8_BINDINGS:
            leg_to_route_ids[key_str] = sorted(MANUAL_R8_BINDINGS[(op, leg)])
            leg_status[(op, leg)] = "MANUAL"
            continue

        # Manual MTRBUS audited leg bindings (exact match)
        if (op, leg) in MANUAL_MTRBUS_BINDINGS:
            _, target_rids = MANUAL_MTRBUS_BINDINGS[(op, leg)]
            leg_to_route_ids[key_str] = sorted(target_rids)
            leg_status[(op, leg)] = "MANUAL"
            continue

        # Manual GMB single-gtfsId overrides (exact match, no strip/normalization)
        if (op, leg) in MANUAL_GMB_GTFS_OVERRIDES:
            target_gid = MANUAL_GMB_GTFS_OVERRIDES[(op, leg)]
            leg_to_route_ids[key_str] = list(gmb_routes_by_gtfs[target_gid])
            leg_status[(op, leg)] = "MANUAL"
            continue

        # Operator-wide wildcard ANY_GMB resolves to all GMB routes (explicit marker)
        if op == "GMB" and (route_no == "ANY_GMB"):
            leg_to_route_ids[key_str] = ["OPERATOR_WILDCARD:GMB"]
            leg_status[(op, leg)] = "WILDCARD"
            continue

        entry = non_exact_map.get((op, leg))
        if entry is None:
            # EXACT: look up exact route_id from DB
            cids = sorted(
                route_id(r)
                for code in OP_TO_CODES[op]
                for r in by_op_route.get((code, route_no), [])
                if str(r[5]) == direction
            )
            if len(cids) != 1:
                raise ValueError(
                    f"EXACT leg {op} {leg!r}: expected 1 DB route_id, got {cids}"
                )
            leg_to_route_ids[key_str] = cids
            leg_status[(op, leg)] = "EXACT"
            continue

        cls = entry["class"]
        if (
            cls == "WILDCARD"
            and op == "GMB"
            and route_no != "ANY_GMB"
            and len({c.split("|")[4] for c in entry["candidates"]}) > 1
        ):
            leg_status[(op, leg)] = "GMB_AMBIGUOUS_ROUTE"
            rules_used = list(entry["rules_used"])
            if "gmb_multi_gtfs_id" not in rules_used:
                rules_used.append("gmb_multi_gtfs_id")
            unresolved_legs.append(
                {
                    "operator": op,
                    "leg": leg,
                    "reason": "GMB_AMBIGUOUS_ROUTE",
                    "rules_used": rules_used,
                    "affected_pairs": entry["affected_pairs"],
                }
            )
            continue

        # Explicit per-route joint-operator fallback (e.g. CTB/LWB R8 -> opCode 5)
        # Direction must match the last stop; otherwise leave unresolved.
        if cls == "ROUTE_NOT_FOUND" and (op, route_no) in JOINT_ROUTE_OP_FALLBACK:
            fb_code = JOINT_ROUTE_OP_FALLBACK[(op, route_no)]
            norm_leg_dir, _ = norm_dest(direction)
            fb_hits: list[str] = []
            for r in by_op_route.get((fb_code, route_no), []):
                stop_indices = r[7]
                if not stop_indices:
                    continue
                raw_last = str(db_stops[stop_indices[-1]][1])
                stripped_last, _ = strip_stop_code(raw_last)
                norm_last, _ = norm_dest(stripped_last)
                if norm_last == norm_leg_dir:
                    fb_hits.append(route_id(r))
            if fb_hits:
                leg_to_route_ids[key_str] = sorted(fb_hits)
                leg_status[(op, leg)] = "LAST_STOP"
                continue

        leg_status[(op, leg)] = cls
        if cls in RESOLVED_CLASSES or cls == "WILDCARD":
            leg_to_route_ids[key_str] = list(entry["candidates"])
        else:
            unresolved_legs.append(
                {
                    "operator": op,
                    "leg": leg,
                    "reason": cls,
                    "rules_used": list(entry["rules_used"]),
                    "affected_pairs": entry["affected_pairs"],
                }
            )

    # Build output rules (preserve all rules per pair, no de-duplication; exclude unverified)
    out_rules: list[dict[str, Any]] = []
    for r in raw_rules:
        if r["status"] == "unverified":
            raise ValueError(f"Unverified rule leaked into compiled rules: {r['rule_id']}")
        rid = r["rule_id"]
        op1 = r["first_operator"]
        op2 = r["second_operator"]
        is_mtr_gmb = {op1, op2} == {"MTR", "GMB"}
        priority = 1 if (is_mtr_gmb and rid not in GENERAL_MTR_GMB_RULES) else 0
        valid_until = VALID_UNTIL_MAP.get(rid)

        out_rules.append(
            {
                "rule_id": rid,
                "first_operator": op1,
                "second_operator": op2,
                "from_set_id": r["from_set_id"],
                "to_set_id": r["to_set_id"],
                "from_legs": list(r["from_legs"]),
                "to_legs": list(r["to_legs"]),
                "exclude_self": r["exclude_self"],
                "covered_pairs": r["covered_pairs"],
                "mode": r["mode"],
                "mode_params": dict(r["mode_params"]),
                "discount_type": r["discount_type"],
                "adult_hkd": r["adult_hkd"],
                "child_hkd": r["child_hkd"],
                "elderly_hkd": r["elderly_hkd"],
                "student_hkd": r["student_hkd"],
                "other_hkd": r["other_hkd"],
                "formula": r["formula"],
                "formula_zh": r["formula_zh"],
                "formula_semantics": r["formula_semantics"],
                "second_leg_payable_formula": r["second_leg_payable_formula"],
                "second_leg_payable_hkd": r["second_leg_payable_hkd"],
                "total_adult_hkd": r["total_adult_hkd"],
                "stop_restriction": r["stop_restriction_enum"],
                "time_limit_minutes": r["time_limit_minutes"],
                "max_consecutive_interchanges": r["max_consecutive_interchanges"],
                "payment": r["payment"],
                "conditions": r["conditions"],
                "group_id": r["group_id"],
                "joint_route": r["joint_route"],
                "status": r["status"],
                "priority": priority,
                "valid_until": valid_until,
            }
        )

    out_rules.sort(key=lambda x: x["rule_id"])

    # Compute pair coverage summary
    pair_counts: Counter[str] = Counter()
    for _, op1, l1, op2, l2 in expanded_pairs:
        c1 = leg_status[(op1, l1)]
        c2 = leg_status[(op2, l2)]
        if c1 in UNRESOLVED_CLASSES or c2 in UNRESOLVED_CLASSES:
            pair_counts["HAS_UNRESOLVED"] += 1
        elif c1 == "WILDCARD" or c2 == "WILDCARD":
            pair_counts["HAS_WILDCARD"] += 1
        else:
            pair_counts["BOTH_RESOLVED"] += 1

    # Explicit blueprint gates (unchanged)
    if len(out_rules) != 8728:
        raise ValueError(f"Expected 8728 rules, got {len(out_rules)}")
    if len(expanded_pairs) != 128396:
        raise ValueError(f"Expected 128396 expanded pairs, got {len(expanded_pairs)}")
    if sum(pair_counts.values()) != 128396:
        raise ValueError(
            f"Pair class sum != 128396: {dict(pair_counts)}"
        )

    # Append hardcoded special rules AFTER blueprint gates.
    if len(SPECIAL_RULES) != 12:
        raise ValueError(f"Expected 12 special rules, got {len(SPECIAL_RULES)}")

    # Gate against DB: 53 bound I first-stop fare = 12.2; 68A bound I 荃灣眾安街 fare = 12.1
    r53_i = sorted(
        (
            r
            for code in OP_TO_CODES["KMB"]
            for r in by_op_route.get((code, "53"), [])
            if route_id(r).split("|")[2] == "I"
        ),
        key=route_id,
    )
    if len(r53_i) != 1 or len(r53_i[0]) <= 8 or not r53_i[0][8]:
        raise ValueError(f"DB fare gate failed for KMB 53 bound I: found {len(r53_i)} route(s)")
    fare_53_i_first = r53_i[0][8][0]
    if not isinstance(fare_53_i_first, (int, float)) or abs(fare_53_i_first - 12.2) > 1e-9:
        raise ValueError(
            f"DB fare gate failed: KMB 53 bound I first-stop fare expected 12.2, got {fare_53_i_first!r}"
        )

    r68a_i = sorted(
        (
            r
            for code in OP_TO_CODES["KMB"]
            for r in by_op_route.get((code, "68A"), [])
            if route_id(r).split("|")[2] == "I"
        ),
        key=route_id,
    )
    if len(r68a_i) != 1 or len(r68a_i[0]) <= 8:
        raise ValueError(f"DB fare gate failed for KMB 68A bound I: found {len(r68a_i)} route(s)")
    r68a_stop_matches = [
        (i, db_stops[sidx], r68a_i[0][8][i])
        for i, sidx in enumerate(r68a_i[0][7])
        if str(db_stops[sidx][1]) == "荃灣眾安街"
    ]
    if len(r68a_stop_matches) != 1:
        raise ValueError(
            f"DB fare gate failed: KMB 68A bound I expected 1 stop named '荃灣眾安街', got {len(r68a_stop_matches)}"
        )
    fare_68a_i_chung_on = r68a_stop_matches[0][2]
    if not isinstance(fare_68a_i_chung_on, (int, float)) or abs(fare_68a_i_chung_on - 12.1) > 1e-9:
        raise ValueError(
            f"DB fare gate failed: KMB 68A bound I 荃灣眾安街 fare expected 12.1, got {fare_68a_i_chung_on!r}"
        )

    db_stop_codes: set[str] = {str(s[0]) for s in db_stops}
    stop_idx_to_code: list[str] = [str(s[0]) for s in db_stops]

    def _resolve_special_legs(
        rid: str,
        op: str,
        route_specs: list[tuple[str, str]],
        side: str,
    ) -> tuple[list[str], list[str], list[Any]]:
        legs: list[str] = []
        rids: list[str] = []
        route_objs: list[Any] = []
        for rno, bound in route_specs:
            hits = sorted(
                (
                    r
                    for code in OP_TO_CODES[op]
                    for r in by_op_route.get((code, rno), [])
                    if route_id(r).split("|")[2] == bound
                ),
                key=route_id,
            )
            if not hits:
                raise ValueError(
                    f"Special rule {rid}: {side} route {op} {rno} bound={bound} did not resolve in DB"
                )
            by_dest: dict[str, list[Any]] = {}
            for r in hits:
                by_dest.setdefault(str(r[5]), []).append(r)
            for dest in sorted(by_dest):
                group = by_dest[dest]
                hit_ids = [route_id(r) for r in group]
                leg = f"{rno}@往{dest}"
                key_str = f"{op}|{leg}"
                existing = leg_to_route_ids.get(key_str)
                if existing is not None and existing != hit_ids:
                    raise ValueError(
                        f"Special rule {rid}: leg key {key_str!r} conflicts with existing {existing}"
                    )
                leg_to_route_ids[key_str] = hit_ids
                legs.append(leg)
                rids.extend(hit_ids)
                route_objs.extend(group)
        return legs, rids, route_objs

    special_leg_pairs = 0
    special_route_pairs = 0
    special_leg_pair_map: dict[str, int] = {}
    special_route_pair_map: dict[str, int] = {}
    stop_set_served_by_group: dict[tuple[str, ...], set[str]] = {}
    for sr in SPECIAL_RULES:
        rid = sr["rule_id"]
        op1 = sr["first_operator"]
        op2 = sr["second_operator"]
        stop_ids = list(sr["interchange_stop_ids"])

        # Gate: every interchange stop id exists in DB
        missing_stops = [sid for sid in stop_ids if sid not in db_stop_codes]
        if missing_stops:
            raise ValueError(f"Special rule {rid}: missing stop id(s) in DB: {missing_stops}")

        from_legs, from_rids, _ = _resolve_special_legs(rid, op1, sr["from_routes"], "first")
        to_legs, to_rids, to_route_objs = _resolve_special_legs(rid, op2, sr["to_routes"], "second")

        # Gate: second-leg routes serve at least one stop in this rule's stop set
        served_stops: set[str] = set()
        for r in to_route_objs:
            for idx in r[7]:
                served_stops.add(stop_idx_to_code[idx])
        if not (served_stops & set(stop_ids)):
            raise ValueError(
                f"Special rule {rid}: no interchange stop is served by any second-leg route"
            )
        stop_set_key = tuple(stop_ids)
        stop_set_served_by_group.setdefault(stop_set_key, set()).update(served_stops)

        covered_leg_pairs = len(from_legs) * len(to_legs)
        covered_route_pairs = len(from_rids) * len(to_rids)
        exp_rp = EXPECTED_SPECIAL_ROUTE_PAIRS.get(rid)
        if exp_rp is None or covered_route_pairs != exp_rp:
            raise ValueError(
                f"Special rule {rid}: expected {exp_rp} route-id pairs, got {covered_route_pairs}"
            )
        exp_lp = EXPECTED_SPECIAL_LEG_PAIRS.get(rid)
        if exp_lp is None or covered_leg_pairs != exp_lp:
            raise ValueError(
                f"Special rule {rid}: expected {exp_lp} leg-level pairs, got {covered_leg_pairs}"
            )

        special_leg_pair_map[rid] = covered_leg_pairs
        special_route_pair_map[rid] = covered_route_pairs
        special_leg_pairs += covered_leg_pairs
        special_route_pairs += covered_route_pairs
        pair_counts["BOTH_RESOLVED"] += covered_leg_pairs

        rule_obj: dict[str, Any] = {
            "rule_id": rid,
            "first_operator": op1,
            "second_operator": op2,
            "from_set_id": "-",
            "to_set_id": "-",
            "from_legs": from_legs,
            "to_legs": to_legs,
            "exclude_self": sr["exclude_self"],
            "covered_pairs": covered_leg_pairs,
            "mode": sr["mode"],
            "mode_params": dict(sr["mode_params"]),
            "discount_type": sr["discount_type"],
            "adult_hkd": None,
            "child_hkd": None,
            "elderly_hkd": None,
            "student_hkd": None,
            "other_hkd": None,
            "formula": sr["formula"],
            "formula_zh": sr["formula_zh"],
            "formula_semantics": sr["formula_semantics"],
            "second_leg_payable_formula": sr["second_leg_payable_formula"],
            "second_leg_payable_hkd": None,
            "total_adult_hkd": None,
            "stop_restriction": sr["stop_restriction"],
            "time_limit_minutes": sr["time_limit_minutes"],
            "max_consecutive_interchanges": sr["max_consecutive_interchanges"],
            "payment": sr["payment"],
            "conditions": sr["conditions"],
            "group_id": sr["group_id"],
            "joint_route": sr["joint_route"],
            "status": sr["status"],
            "priority": sr["priority"],
            "valid_until": sr["valid_until"],
            "interchange_stop_ids": stop_ids,
        }
        if "requires_leg1_full_fare" in sr:
            rule_obj["requires_leg1_full_fare"] = sr["requires_leg1_full_fare"]
        out_rules.append(rule_obj)

    for stop_set_key, served_union in stop_set_served_by_group.items():
        unserved_in_group = [sid for sid in stop_set_key if sid not in served_union]
        if unserved_in_group:
            raise ValueError(
                f"Special rules stop set has unserved stop(s) across group: {unserved_in_group}"
            )
    if special_route_pairs != 194:
        raise ValueError(f"Expected 194 total special route-id pairs, got {special_route_pairs}")

    out_rules.sort(key=lambda x: x["rule_id"])
    total_expanded_pairs = len(expanded_pairs) + special_leg_pairs

    print(
        f"GATE special_rules: count={len(SPECIAL_RULES)}, leg_pairs={special_leg_pairs}, "
        f"route_pairs={special_route_pairs}"
    )
    print(f"GATE special_route_pairs: {special_route_pair_map}")
    print(f"GATE special_leg_pairs: {special_leg_pair_map}")
    print(
        f"GATE bbi_rules_v2: rules={len(out_rules)}, pairs={total_expanded_pairs}, "
        f"bound_legs={len(leg_to_route_ids)}, unresolved_legs={len(unresolved_legs)}"
    )
    print(
        f"GATE coverage: BOTH_RESOLVED={pair_counts['BOTH_RESOLVED']}, "
        f"HAS_WILDCARD={pair_counts['HAS_WILDCARD']}, "
        f"HAS_UNRESOLVED={pair_counts['HAS_UNRESOLVED']}"
    )

    return {
        "formatVersion": 2,
        "sourceDbSha256": source_db_sha256,
        "blueprintHashes": blueprint_hashes,
        "exclusions": {
            "light_rail_and_airport_express": True,
            "description": "Light Rail and Airport Express excluded from general MTR interchange rules",
        },
        "rules": out_rules,
        "route_sets": route_sets,
        "leg_to_route_ids": leg_to_route_ids,
        "mtr_legs": mtr_legs,
        "unresolved_legs": unresolved_legs,
        "stats": {
            "rule_count": len(out_rules),
            "expanded_pair_count": total_expanded_pairs,
            "bound_leg_count": len(leg_to_route_ids),
            "unresolved_leg_count": len(unresolved_legs),
            "pair_coverage": dict(pair_counts),
        },
    }


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Build bbi_rules_v2.bin from blueprint JSON and hk_transit_db.bin."
    )
    parser.add_argument("--db", type=Path, default=DEFAULT_DB)
    parser.add_argument("--blueprint-dir", type=Path, default=BLUEPRINT_DIR)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = parser.parse_args()

    payload = build_bin_payload(db_path=args.db, blueprint_dir=args.blueprint_dir)

    out_path: Path = args.out
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out_path.parent) as tmp_dir_str:
        tmp_file = Path(tmp_dir_str) / out_path.name
        write_deterministic_gzip_json(tmp_file, payload)
        shutil.move(str(tmp_file), str(out_path))

    print(f"Wrote {out_path} ({out_path.stat().st_size} bytes, sha256={_sha256_file(out_path)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
