#!/usr/bin/env python3
"""Unit tests for tools/compare_data.py (offline fixtures, no network)."""

import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import compare_data


class CompareDataTest(unittest.TestCase):
    def test_compare_operator_ok_allowlisted_and_diff(self) -> None:
        bundled = {"1", "2A", "968"}
        payload_ok = {"data": [{"route": "1"}, {"route": "2A"}, {"route": "968"}]}
        res_ok = compare_data.compare_operator("kmb", bundled, payload_ok, None)
        self.assertEqual(res_ok["status"], "ok")

        # Special event route (e.g. 101R, SP1) is allowlisted and does not trigger diff
        payload_sp = {"data": [{"route": "1"}, {"route": "2A"}, {"route": "968"}, {"route": "101R"}, {"route": "SP1"}]}
        res_sp = compare_data.compare_operator("kmb", bundled, payload_sp, None)
        self.assertEqual(res_sp["status"], "allowlisted")
        self.assertEqual(res_sp["added"], [])
        self.assertEqual(res_sp["allowlisted_added"], ["101R", "SP1"])

        payload_diff = {"data": [{"route": "1"}, {"route": "2A"}, {"route": "600"}]}
        res_diff = compare_data.compare_operator("kmb", bundled, payload_diff, None)
        self.assertEqual(res_diff["status"], "diff")
        self.assertEqual(res_diff["added"], ["600"])
        self.assertEqual(res_diff["removed"], ["968"])

    def test_compare_operator_timeout_error(self) -> None:
        res_err = compare_data.compare_operator("ctb", {"10"}, None, "TimeoutError: timed out")
        self.assertEqual(res_err["status"], "error")
        self.assertIn("TimeoutError", res_err["error"])

    def test_load_bundled_routes_opcode_normalization(self) -> None:
        bundled = compare_data.load_bundled_routes(pathlib.Path("assets/hk_transit_db.bin"))
        self.assertGreater(len(bundled["kmb"]), 700)
        self.assertGreater(len(bundled["ctb"]), 350)
        self.assertEqual(len(bundled["gmb"]), 480)
        self.assertIn("101", bundled["kmb"])
        self.assertIn("101", bundled["ctb"])
        self.assertNotIn("AEL", bundled["gmb"])

    def test_offline_dry_run_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            p = pathlib.Path(td)
            (p / "kmb.json").write_text(json.dumps({"data": [{"route": "1"}]}), encoding="utf-8")
            (p / "ctb.json").write_text(json.dumps({"data": [{"route": "10"}]}), encoding="utf-8")
            (p / "gmb.json").write_text(json.dumps({"data": {"routes": {"HKI": ["1"]}}}), encoding="utf-8")
            out_md = p / "report.md"
            rc = compare_data.main(["--offline", td, "--dry-run", "--out", str(out_md)])
            self.assertEqual(rc, 1)
            self.assertTrue(out_md.exists())
            self.assertIn("Weekly Transit Data Comparison Report", out_md.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
