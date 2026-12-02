#!/usr/bin/env python3
"""Unit test running tools/validate_kaito_ferry.py on tools/kaito_ferry.json."""

import json
import unittest
from pathlib import Path

from validate_kaito_ferry import validate_kaito_data


class KaitoFerryValidationTest(unittest.TestCase):
    def test_kaito_ferry_json_is_valid_and_covers_all_target_routes(self) -> None:
        json_path = Path(__file__).resolve().parent / "kaito_ferry.json"
        data = json.loads(json_path.read_text(encoding="utf-8"))
        errors = validate_kaito_data(data)
        self.assertEqual(errors, [], f"Validation errors: {errors}")

        ids = {r["id"] for r in data["routes"]}
        self.assertEqual(len(ids), 7)
        for expected in (
            "kaito_skw6_saiwanho_tunglung",
            "kaito_tsuiwah_aberdeen_potoi",
            "kaito_tsuiwah_stanley_potoi",
            "kaito_singwai_shataukok_kato",
            "kaito_singwai_tp17_maliushui_kato_apchau",
            "kaito_tsuiwah_tp3_maliushui_tapmun",
            "kaito_tsuiwah_tp1_maliushui_tungpingchau",
        ):
            self.assertIn(expected, ids)


if __name__ == "__main__":
    unittest.main()
