"""Map BBI (discount_type, exact formula string) pairs to fixed enums and numeric params.

No eval/exec is used. Any unknown combination raises ValueError.
"""

from __future__ import annotations

import re
from typing import Any

# Stop restriction enum values (copied from source, no conversion)
STOP_RESTRICTION_MAP: dict[str, str] = {
    "any_connecting_stop": "ANY_CONNECTING_STOP",
    "same_fare_section": "SAME_FARE_SECTION",
    "physical_stop_only": "PHYSICAL_STOP_ONLY",
}

VALID_MODES: frozenset[str] = frozenset(
    {
        "CAPPED_BUS_FARE_OFF",
        "CONDITIONAL_TEXT",
        "FIXED_OFF",
        "FREE",
        "LR_PAY_ABOVE",
        "LR_REFUND_IF_AT_MOST",
        "PAY_HIGHER",
        "PAY_HIGHER_MIN_OFF",
        "REFUND_FIRST_LEG",
        "SECOND_MINUS_FIRST",
        "SECOND_PAYABLE_CONST",
        "TOTAL_AMOUNT",
        "TOTAL_BY_DAY_VARIANT",
    }
)

_SECOND_PAYABLE_RE = re.compile(r"^second_leg_payable(?:_hkd)?=([0-9]+(?:\.[0-9]+)?)$")
_TOTAL_FARE_RE = re.compile(r"^total_fare=([0-9]+(?:\.[0-9]+)?)$")

_NO_FORMULA_MAP: dict[str, str] = {
    "fixed_discount": "FIXED_OFF",
    "free": "FREE",
    "total_fare": "TOTAL_AMOUNT",
    "refund_first_leg": "REFUND_FIRST_LEG",
    "conditional_discount": "CONDITIONAL_TEXT",
}


def parse_stop_restriction(raw: str | None, rule_id: str = "") -> str:
    if raw not in STOP_RESTRICTION_MAP:
        raise ValueError(f"Rule {rule_id}: unknown stop_restriction {raw!r}")
    return STOP_RESTRICTION_MAP[raw]


def parse_formula(
    discount_type: str,
    formula: str | None,
    rule_id: str = "",
) -> tuple[str, dict[str, Any]]:
    """Return (mode_enum, numeric_params) for a (discount_type, formula) pair."""
    if formula is None:
        if discount_type in _NO_FORMULA_MAP:
            return _NO_FORMULA_MAP[discount_type], {}
        raise ValueError(
            f"Rule {rule_id}: unknown (discount_type={discount_type!r}, formula=None)"
        )

    # Exact string matches for known formula variants
    if (
        discount_type == "refund_first_leg"
        and formula == "discount = first_leg_fare_paid"
    ):
        return "REFUND_FIRST_LEG", {}

    if (
        discount_type == "formula"
        and formula == "max(0, second_leg_fare - first_leg_fare)"
    ):
        return "SECOND_MINUS_FIRST", {}

    if (
        discount_type == "formula"
        and formula == "max(first_leg_fare, second_leg_fare)"
    ):
        return "PAY_HIGHER", {}

    if (
        discount_type == "formula"
        and formula
        == "min(max(first_leg_fare, second_leg_full_fare), first_leg_fare + second_leg_fare - 4.2)"
    ):
        return "PAY_HIGHER_MIN_OFF", {"min_off_hkd": 4.2}

    if (
        discount_type == "formula"
        and formula == "discount = light_rail_fare if light_rail_fare<=5.4 (adult) else 0"
    ):
        return "LR_REFUND_IF_AT_MOST", {"threshold_hkd": 5.4}

    if (
        discount_type == "formula"
        and formula == "max(0, light_rail_fare - 5.4) for adult; light_rail_fare<=5.4 => free"
    ):
        return "LR_PAY_ABOVE", {"threshold_hkd": 5.4}

    if (
        discount_type == "total_fare"
        and formula == "total_fare = weekday/holiday amount in variants"
    ):
        return "TOTAL_BY_DAY_VARIANT", {}

    if discount_type == "conditional_discount":
        if (
            formula
            == "discount = min(5.1, bus_fare) adult; min(2.2, bus_fare) child/elderly/student"
        ):
            return "CAPPED_BUS_FARE_OFF", {
                "adult_cap_hkd": 5.1,
                "child_cap_hkd": 2.2,
                "elderly_cap_hkd": 2.2,
                "student_cap_hkd": 2.2,
                "other_cap_hkd": None,
            }
        if formula == "discount = min(5.1, bus_fare_paid) adult":
            return "CAPPED_BUS_FARE_OFF", {
                "adult_cap_hkd": 5.1,
                "child_cap_hkd": None,
                "elderly_cap_hkd": None,
                "student_cap_hkd": None,
                "other_cap_hkd": None,
            }

    if discount_type == "formula":
        m = _SECOND_PAYABLE_RE.match(formula)
        if m:
            return "SECOND_PAYABLE_CONST", {"amount_hkd": float(m.group(1))}

    if discount_type == "total_fare":
        m = _TOTAL_FARE_RE.match(formula)
        if m:
            return "TOTAL_AMOUNT", {"amount_hkd": float(m.group(1))}

    raise ValueError(
        f"Rule {rule_id}: unknown (discount_type={discount_type!r}, formula={formula!r})"
    )
