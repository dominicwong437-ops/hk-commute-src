#!/usr/bin/env python3
"""Unit tests for ctb_name override in tools/db_overrides_c7.py."""

from __future__ import annotations

import copy
import gzip
import json
import unittest
from pathlib import Path

from tools.db_overrides_c7 import apply_overrides

REPO_ROOT = Path(__file__).resolve().parent.parent
DB_PATH = REPO_ROOT / 'assets' / 'hk_transit_db.bin'


def _load_db() -> dict:
    return json.loads(gzip.decompress(DB_PATH.read_bytes()).decode('utf-8'))


def _find_stop(db: dict, stop_id: str) -> list:
    for s in db['stops']:
        if str(s[0]) == stop_id:
            return s
    raise AssertionError(f'Stop {stop_id} not found')


class CtbNameOverrideTest(unittest.TestCase):
    def setUp(self) -> None:
        self.base_db = _load_db()

    def test_apply_and_idempotent(self) -> None:
        db = copy.deepcopy(self.base_db)
        s = _find_stop(db, '002595')
        s[1] = '麗閣邨, 東京街'
        s[2] = 'Lai Kok Estate, Tonkin Street'

        report1: dict = {}
        apply_overrides(db, report=report1)
        self.assertEqual(report1['ctb_name_changed'], 1)
        self.assertEqual(s[1], '麗翠苑, 東京街')
        self.assertEqual(s[2], 'Lai Tsui Court, Tonkin Street')

        report2: dict = {}
        apply_overrides(db, report=report2)
        self.assertEqual(report2['ctb_name_changed'], 0)
        self.assertEqual(s[1], '麗翠苑, 東京街')
        self.assertEqual(s[2], 'Lai Tsui Court, Tonkin Street')

    def test_unexpected_value_raises(self) -> None:
        db = copy.deepcopy(self.base_db)
        s = _find_stop(db, '002595')
        s[1] = 'Unexpected Name'
        s[2] = 'Unexpected Name En'
        with self.assertRaises(ValueError):
            apply_overrides(db)

    def test_mixed_old_new_raises(self) -> None:
        db1 = copy.deepcopy(self.base_db)
        s1 = _find_stop(db1, '002595')
        s1[1] = '麗閣邨, 東京街'
        s1[2] = 'Lai Tsui Court, Tonkin Street'
        with self.assertRaises(ValueError):
            apply_overrides(db1)

        db2 = copy.deepcopy(self.base_db)
        s2 = _find_stop(db2, '002595')
        s2[1] = '麗翠苑, 東京街'
        s2[2] = 'Lai Kok Estate, Tonkin Street'
        with self.assertRaises(ValueError):
            apply_overrides(db2)

    def test_non_ctb_mask_raises(self) -> None:
        db = copy.deepcopy(self.base_db)
        s = _find_stop(db, '002595')
        s[5] = 1
        with self.assertRaises(ValueError):
            apply_overrides(db)

    def test_missing_stop_raises(self) -> None:
        db = copy.deepcopy(self.base_db)
        db['stops'] = [s for s in db['stops'] if str(s[0]) != '002595']
        with self.assertRaises(ValueError):
            apply_overrides(db)


if __name__ == '__main__':
    unittest.main()
