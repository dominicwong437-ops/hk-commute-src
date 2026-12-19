#!/usr/bin/env python3
"""Unit tests for Stage 15 (kmb_route_relabels) in tools/db_overrides_c7.py."""

import copy
import gzip
import json
import unittest
from pathlib import Path

from db_overrides_c7 import apply_overrides

REPO_ROOT = Path(__file__).resolve().parent.parent
DB_BIN = REPO_ROOT / 'assets' / 'hk_transit_db.bin'
CFG_JSON = REPO_ROOT / 'tools' / 'overrides' / 'c7_overrides.json'

RELABELS = [
    ('1000238', '73B', 'O', '2', '73B', 'O', '3', '那打素醫院', '上水轉車站 - 上水站'),
    ('1348',    '83X', 'I', '1', '83X', 'I', '2', '觀塘碼頭',   '黃泥頭巴士總站'),
    ('8341',    '101', 'I', '1', '101', 'O', '3', '觀塘 (裕民坊)', '聯邦新樓, 卑路乍街'),
    ('8340',    '101', 'I', '2', '101', 'O', '2', '觀塘 (裕民坊)', '置地廣場, 德輔道中'),
    ('1506',    '118P', 'O', '1', '118P', 'O', '4', '小西灣 (藍灣半島)', '基榮小學, 荔枝角道'),
    ('8656',    '307', 'O', '1', '307', 'O', '3', '大埔中心',   '永吉街, 德輔道中'),
]


def _load_db() -> dict:
    return json.loads(gzip.decompress(DB_BIN.read_bytes()).decode('utf-8'))


class KmbRouteRelabelsTest(unittest.TestCase):
    def test_apply_idempotent_and_only_labels_change(self) -> None:
        db = _load_db()
        before = copy.deepcopy(db)
        rep1: dict = {}
        apply_overrides(db, config_path=CFG_JSON, report=rep1)

        self.assertIn('kmb_route_relabels_changed', rep1)
        self.assertEqual(len(db['routes']), len(before['routes']))
        self.assertEqual(len(db['stops']), len(before['stops']))

        # Only fields 1, 2, 3 may change on KMB-family rows; all other fields identical.
        kmb_count = 0
        for r_old, r_new in zip(before['routes'], db['routes']):
            if r_old[0] in (0, 3, 5):
                kmb_count += 1
                self.assertEqual(r_old[0], r_new[0])
                self.assertEqual(r_old[4:], r_new[4:])
        self.assertEqual(kmb_count, 1487)

        for gtfs, _r0, _b0, _s0, r1, b1, s1, orig, dest in RELABELS:
            hits = [
                r for r in db['routes']
                if r[0] in (0, 3, 5) and r[9] == gtfs and r[4] == orig and r[5] == dest
            ]
            self.assertEqual(len(hits), 1, f'expected 1 row for gtfs={gtfs}')
            self.assertEqual((hits[0][1], hits[0][2], str(hits[0][3])), (r1, b1, s1))

        # Second run is idempotent with 0 changes.
        snap = json.dumps(db, sort_keys=True)
        rep2: dict = {}
        apply_overrides(db, config_path=CFG_JSON, report=rep2)
        self.assertEqual(snap, json.dumps(db, sort_keys=True))
        self.assertEqual(rep2['kmb_route_relabels_changed'], 0)

    def test_fails_closed_on_mismatched_row(self) -> None:
        db = _load_db()
        target = next(
            r for r in db['routes']
            if r[0] == 0 and r[9] == '1000238' and r[1] == '73B'
        )
        target[3] = '9'
        with self.assertRaises(ValueError):
            apply_overrides(db, config_path=CFG_JSON)


if __name__ == '__main__':
    unittest.main()
