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
                    'ctb_name': {
                        'CTB_T1': {
                            'old_zh': '麗閣邨, 東京街', 'old_en': 'Lai Kok Estate, Tonkin Street',
                            'new_zh': '麗翠苑, 東京街', 'new_en': 'Lai Tsui Court, Tonkin Street',
                        },
                    },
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

            # --- Fixture for stages 11-14 (GMB 23K, D2-6a fares, ctb_name) ---
            def expand(spec: str) -> list:
                out: list = []
                for part in spec.split():
                    v, c = part.split('x')
                    out.extend([float(v)] * int(c))
                return out

            def add_stop(sid: str, mask: int, name: str = None) -> int:
                stops.append([sid, name or sid, name or sid, 22.4, 114.1, mask])
                return len(stops) - 1

            gm = {sid: add_stop(sid, 16) for sid in (
                '20001212', '20008225', '20008221', '20008222', '20001193',
                '20006554', '20008217', '20008216', '20008226', '20006559')}
            idx_ctb = add_stop('CTB_T1', 2, '麗閣邨, 東京街')
            stops[idx_ctb][2] = 'Lai Kok Estate, Tonkin Street'
            # 2001326: 10 stops, pos 2 -> 20008225, pos 6 -> 20006554 (pre-override)
            r23k_stops = [gm['20001212'], gm['20008225'], gm['20008221'],
                          gm['20008222'], gm['20001193'], gm['20006554'],
                          gm['20008217'], gm['20008216'], gm['20008226'],
                          gm['20001212']]
            routes.append([4, '23K', 'O', '1', 'A', 'B', 10, list(r23k_stops),
                           [5.7], '2001326', []])
            d26_t = (
                ('2003045', 'I', '1', 21, '9.2x1 6.6x12 5.3x5 2.7x3', '9.9x1 7.1x12 5.7x5 2.9x3'),
                ('2003045', 'O', '1', 31, '9.2x7 6.6x24', '9.9x7 7.1x24'),
                ('2000997', 'O', '2', 28, '9.2x4 6.6x24', '9.9x4 7.1x24'),
                ('2000997', 'I', '3', 19, '9.2x1 6.6x13 5.3x3 2.7x2', '9.9x1 7.1x13 5.7x3 2.9x2'),
                ('2001004', 'O', '2', 21, '9.2x1 6.6x12 5.3x5 2.7x3', '9.9x1 7.1x12 5.7x5 2.9x3'),
                ('2000999', 'O', '2', 28, '9.2x4 6.6x24', '9.9x4 7.1x24'),
                ('2000999', 'I', '3', 18, '9.2x1 6.6x12 5.3x3 2.7x2', '9.9x1 7.1x12 5.7x3 2.9x2'),
                ('2003050', 'O', '3', 31, '9.2x7 6.6x24', '9.9x7 7.1x24'),
                ('2003048', 'O', '2', 10, '9.2x4 6.6x6', '9.9x4 7.1x6'),
                ('2003048', 'I', '3', 14, '9.2x2 6.6x5 5.3x4 2.7x3', '9.9x2 7.1x5 5.7x4 2.9x3'),
                ('2003042', 'O', '1', 27, '7.1x10 5.3x3 7.1x6 5.3x8', '7.8x10 5.7x3 7.8x6 5.7x8'),
                ('2003043', 'O', '2', 9, '7.1x2 5.3x7', '7.8x2 5.7x7'),
                ('2003043', 'I', '3', 12, '7.1x6 5.3x6', '7.8x6 5.7x6'),
                ('2001689', 'O', '1', 6, '4.6x1', '5.0x1'),
                ('2001890', 'O', '1', 28, '10.1x2 7.9x1 7.3x2 5.9x9 10.1x4 7.3x1 6.9x7 4.6x2', '10.7x2 8.5x1 7.9x2 6.4x9 10.7x4 7.9x1 7.5x7 5.0x2'),
                ('2001891', 'O', '2', 22, '10.1x2 7.9x1 7.3x1 5.9x7 7.3x5 6.9x6', '10.7x2 8.5x1 7.9x1 6.4x7 7.9x5 7.5x6'),
                ('2011160', 'O', '2', 9, '4.8x1', '5.8x4 4.8x5'),
                ('2004761', 'O', '2', 13, '8.7x6 4.3x7', '6.6x6 4.3x7'),
            )
            d26_l = (
                ('2003240', 'I', '1', 9, '10.9x4 6.6x5', '10.4x4 6.6x5'),
                ('2001015', 'O', '2', 9, '11.5x1', '5.2x1'),
                ('2010274', 'I', '3', 5, '4.2x1', '3.9x1'),
                ('2001229', 'O', '2', 8, '9.3x1', '6.2x1'),
                ('2004089', 'I', '3', 6, '12.5x1 6.6x3 4.7x2', '11.7x1 6.6x3 4.7x2'),
            )
            d26_rows = []
            for gid, b, st, n, old, new in d26_t:
                routes.append([4, 'D26', b, st, 'A', 'B', 10, [gm['20001212']] * n,
                               expand(old), gid, []])
                d26_rows.append((len(routes) - 1, expand(new)))
            for gid, b, st, n, dbs, hk in d26_l:
                routes.append([4, 'D26L', b, st, 'A', 'B', 10, [gm['20001212']] * n,
                               expand(hk), gid, []])
                d26_rows.append((len(routes) - 1, expand(dbs)))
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

            self.assertEqual(rep1['gmb_23k_stop_added'], 1)
            self.assertEqual(rep1['gmb_23k_route_updated'], 1)
            self.assertEqual(rep1['gmb_23k_2001359_added'], 1)
            self.assertEqual(rep1['gmb_fares_d26_updated'], 18)
            self.assertEqual(rep1['gmb_fares_d26_locks_restored'], 5)
            self.assertEqual(rep1['ctb_name_changed'], 1)
            idx_8227 = next(i for i, x in enumerate(db['stops']) if x[0] == '20008227')
            r23 = next(r for r in db['routes'] if r[9] == '2001326')
            exp23 = list(r23k_stops)
            exp23[1], exp23[5] = idx_8227, gm['20006559']
            self.assertEqual(r23[7], exp23)
            last = db['routes'][-1]
            self.assertEqual(last, [
                4, '23K', 'O', '3', '新屋家', '大埔墟', 13,
                [gm[x] for x in ('20001212', '20008225', '20008221', '20008222',
                                 '20001193', '20006554', '20008217', '20008216',
                                 '20008226', '20001212')],
                [5.7], '2001359', [[126, 960, 1200, 15]]])
            for ridx, fares in d26_rows:
                self.assertEqual(db['routes'][ridx][8], fares)
            self.assertEqual(db['stops'][idx_ctb][1], '麗翠苑, 東京街')
            self.assertEqual(db['stops'][idx_ctb][2], 'Lai Tsui Court, Tonkin Street')

            snap = json.dumps(db, sort_keys=True)
            rep2: dict = {}
            apply_overrides(db, lrt_csv_path=lrt_csv, config_path=cfg_json, report=rep2)
            self.assertEqual(snap, json.dumps(db, sort_keys=True))
            self.assertEqual(rep2['lrt_coords_changed'], 0)
            self.assertEqual(rep2['nlb_routes_repointed'], 0)
            for k in ('gmb_23k_stop_added', 'gmb_23k_route_updated',
                      'gmb_23k_2001359_added', 'gmb_fares_d26_updated',
                      'gmb_fares_d26_locks_restored', 'ctb_name_changed'):
                self.assertEqual(rep2[k], 0, k)


if __name__ == '__main__':
    unittest.main()
