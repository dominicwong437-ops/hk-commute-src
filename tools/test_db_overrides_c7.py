#!/usr/bin/env python3
"""Unit tests for tools/db_overrides_c7.py on a synthetic fixture."""

import csv
import json
import tempfile
import unittest
from pathlib import Path

from db_overrides_c7 import apply_overrides


class DbOverridesC7Test(unittest.TestCase):
    def test_synthetic_fixture_and_idempotence(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            lrt_csv = tmp_dir / 'lrt.csv'
            with lrt_csv.open('w', newline='', encoding='utf-8') as f:
                w = csv.writer(f)
                w.writerow(['stopId', 'lat', 'lng'])
                w.writerow(['LR30', '22.385000', '113.965000'])
                w.writerow(['LR030', '22.385000', '113.965000'])

            cfg_json = tmp_dir / 'cfg.json'
            cfg_json.write_text(
                json.dumps({
                    'nlb_152_coords': {'NLB_152': [22.501407, 113.945805], '152': [22.501407, 113.945805]},
                    'kmb_name_en': {'KMB_1': {'old': 'NORTH DISTRICT SPORT GROUND', 'new': 'NORTH DISTRICT SPORTS GROUND'}},
                    'tram_name_en': {'TRAM_99104': {'old': 'Holy Cross Patht (West bound)', 'new': 'Holy Cross Path (West bound)'}},
                    'mtrbus_ws_ids': ['MB_1'],
                    'ferry_merges': {'101101': 'FERRY_101101'},
                    'lwb_routes': ['R33', 'R42'],
                    'orphans': ['ORPHAN_1'],
                }),
                encoding='utf-8',
            )

            # Build 332 NLB pairs
            stops = [
                ['LR30', '龍門', 'Lung Mun', 22.38, 113.96, 32],
                ['LR030', '龍門', 'Lung Mun', 22.38, 113.96, 32],
                ['KMB_1', '北區運動場', 'NORTH DISTRICT SPORT GROUND', 22.50, 114.13, 1],
                ['MB_1', '屯門站 ', 'Tuen Mun Station \t', 22.39, 113.97, 64],
                ['GMB_1', '旺角\t ', 'Mong Kok ', 22.31, 114.16, 16],
                ['TRAM_99104', '聖十字徑', 'Holy Cross Patht (West bound)', 22.28, 114.22, 1024],
                ['101101', '中環碼頭', 'Central Pier', 22.28, 114.15, 512],
                ['FERRY_101101', '中環碼頭', 'Central Pier', 22.28, 114.15, 512],
                ['ORPHAN_1', '孤立站', 'Orphan', 22.30, 114.17, 1],
            ]
            for n in range(1, 333):
                name = '深圳灣口岸' if n == 152 else f'站{n}'
                stops.append([str(n), name, f'Stop {n}', 22.25 + n * 1e-5, 113.95, 128])
                stops.append([f'NLB_{n}', name, f'Stop {n}', 22.25 + n * 1e-5, 113.95, 128])

            idx_101101 = 6
            idx_bare_152 = 9 + (152 - 1) * 2
            idx_nlb_152 = idx_bare_152 + 1
            routes = [
                [0, 'R33', 'O', '1', 'A', 'B', 10, [0], [1.0], '1000309', []],
                [8, 'B2', 'O', '1', 'A', 'B', 10, [idx_bare_152], [1.0], '37', []],
                [10, 'F1', 'O', '1', 'A', 'B', 10, [idx_101101], [1.0], 'F1', []],
            ]
            db = {'stops': stops, 'routes': routes}

            rep1: dict = {}
            apply_overrides(db, lrt_csv_path=lrt_csv, config_path=cfg_json, report=rep1)
            self.assertEqual(db['stops'][0][3], 22.385)
            self.assertEqual(db['stops'][2][2], 'NORTH DISTRICT SPORTS GROUND')
            self.assertEqual(db['stops'][3][1], '屯門站')
            self.assertEqual(db['stops'][3][2], 'Tuen Mun Station')
            self.assertEqual(db['stops'][4][1], '旺角')
            self.assertEqual(db['stops'][5][2], 'Holy Cross Path (West bound)')
            self.assertEqual(db['routes'][0][0], 3)
            self.assertEqual(db['routes'][1][7], [idx_nlb_152])
            self.assertEqual(db['routes'][2][7], [7])
            self.assertEqual(db['stops'][idx_nlb_152][3], 22.501407)

            snap = json.dumps(db, sort_keys=True)
            rep2: dict = {}
            apply_overrides(db, lrt_csv_path=lrt_csv, config_path=cfg_json, report=rep2)
            self.assertEqual(snap, json.dumps(db, sort_keys=True))
            self.assertEqual(rep2['lrt_coords_changed'], 0)
            self.assertEqual(rep2['nlb_routes_repointed'], 0)


if __name__ == '__main__':
    unittest.main()
