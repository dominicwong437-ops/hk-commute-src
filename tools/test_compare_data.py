#!/usr/bin/env python3
"""Unit tests for tools/compare_data.py (offline fixtures, no network)."""

import json
import pathlib
import tempfile
import unittest

import sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import compare_data


class CompareDataTest(unittest.TestCase):
    def test_compare_operator_ok_and_diff(self) -> None:
        bundled = {"1", "2A", "968"}
        payload_ok = {"data": [{"route": "1"}, {"route": "2A"}, {"route": "968"}]}
        res_ok = compare_data.compare_operator("kmb", bundled, payload_ok, None)
        self.assertEqual(res_ok["status"], "ok")
        self.assertEqual(res_ok["added"], [])
        self.assertEqual(res_ok["removed"], [])

        payload_diff = {"data": [{"route": "1"}, {"route": "2A"}, {"route": "X6"}]}
        res_diff = compare_data.compare_operator("kmb", bundled, payload_diff, None)
        self.assertEqual(res_diff["status"], "diff")
        self.assertEqual(res_diff["added"], ["X6"])
        self.assertEqual(res_diff["removed"], ["968"])

    def test_compare_operator_timeout_error(self) -> None:
        res_err = compare_data.compare_operator("ctb", {"10"}, None, "TimeoutError: timed out")
        self.assertEqual(res_err["status"], "error")
        self.assertIn("TimeoutError", res_err["error"])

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
