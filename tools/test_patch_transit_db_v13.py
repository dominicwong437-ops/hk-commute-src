#!/usr/bin/env python3
"""Unit tests for tools/patch_transit_db_v13.py."""

import gzip
import json
import tempfile
import unittest
from pathlib import Path

from patch_transit_db_v13 import patch_db


class PatchTransitDbV13Test(unittest.TestCase):
    def _make_base_and_hb(self, tmp: Path):
        base = {
            'stops': [
                ['S1', '站1', 'Stop1', 22.3, 114.1, 1],
                ['S2', '站2', 'Stop2', 22.31, 114.11, 1],
                ['S3', '站3', 'Stop3', 22.32, 114.12, 1],
                ['S4', '站4', 'Stop4', 22.33, 114.13, 1],
            ],
            'routes': [
                # Base O row for 795 (CTB)
                [1, '795', 'O', '1', 'A', 'B', 71, [0, 1, 2], [14.6, 14.6, 14.6], '1000313', []],
                # Base O row for 10 (KMB) with unchanged stops
                [0, '10', 'O', '1', 'C', 'D', 40, [0, 1], [5.0, 5.0], '1010', []],
                # Base O row for A28X (CTB) in allowlist
                [1, 'A28X', 'O', '1', 'E', 'F', 91, [0, 1], [40.0, 40.0], '1000665', []],
                # Base O row for 290E (KMB) with stop change
                [0, '290E', 'O', '1', 'G', 'H', 109, [0, 1, 2], [10.0, 10.0, 10.0], '1000315', []],
            ],
            'mtrFares': {},
            'kmbBbi': {},
            'holidays': [],
        }
        hb = {
            'stopList': {
                'S1': {'name': {'zh': '站1', 'en': 'Stop1'}, 'location': {'lat': 22.3, 'lng': 114.1}},
                'S2': {'name': {'zh': '站2', 'en': 'Stop2'}, 'location': {'lat': 22.31, 'lng': 114.11}},
                'S3': {'name': {'zh': '站3', 'en': 'Stop3'}, 'location': {'lat': 22.32, 'lng': 114.12}},
                'S4': {'name': {'zh': '站4', 'en': 'Stop4'}, 'location': {'lat': 22.33, 'lng': 114.13}},
            },
            'routeList': {
                '795_OI': {
                    'route': '795', 'co': ['ctb'], 'bound': {'ctb': 'OI'}, 'serviceType': '1',
                    'gtfsId': '1000313', 'stops': {'ctb': ['S1', 'S2']}, 'jt': 95,
                    'orig': {'zh': 'A'}, 'dest': {'zh': 'B'}, 'fares': [14.6, 14.6],
                },
                '10_O': {
                    'route': '10', 'co': ['kmb'], 'bound': {'kmb': 'O'}, 'serviceType': '1',
                    'gtfsId': '1010', 'stops': {'kmb': ['S1', 'S2']}, 'jt': 55,
                    'orig': {'zh': 'C'}, 'dest': {'zh': 'D'}, 'fares': [5.0, 5.0],
                },
                'A28X_O': {
                    'route': 'A28X', 'co': ['ctb'], 'bound': {'ctb': 'O'}, 'serviceType': '1',
                    'gtfsId': '1000665', 'stops': {'ctb': ['S1', 'S2']}, 'jt': 104,
                    'orig': {'zh': 'E'}, 'dest': {'zh': 'F'}, 'fares': [40.0, 40.0],
                },
                '290E_O': {
                    'route': '290E', 'co': ['kmb'], 'bound': {'kmb': 'O'}, 'serviceType': '1',
                    'gtfsId': '1000315', 'stops': {'kmb': ['S1', 'S2']}, 'jt': 95,
                    'orig': {'zh': 'G'}, 'dest': {'zh': 'H'}, 'fares': [10.0, 10.0],
                },
                'E32A_I2': {
                    'route': 'E32A', 'co': ['kmb'], 'bound': {'kmb': 'I'}, 'serviceType': '2',
                    'gtfsId': '1000744', 'stops': {'kmb': ['S1', 'S2']}, 'jt': 65,
                    'orig': {'zh': 'X'}, 'dest': {'zh': 'Y'}, 'fares': [12.0, 12.0],
                },
                'E32A_O4': {
                    'route': 'E32A', 'co': ['kmb'], 'bound': {'kmb': 'O'}, 'serviceType': '4',
                    'gtfsId': '1000744', 'stops': {'kmb': ['S2', 'S1']}, 'jt': 65,
                    'orig': {'zh': 'Y'}, 'dest': {'zh': 'X'}, 'fares': [12.0, 12.0],
                },
                '20R_O': {
                    'route': '20R', 'co': ['ctb'], 'bound': {'ctb': 'O'}, 'serviceType': '1',
                    'gtfsId': '1000400', 'stops': {'ctb': ['S1', 'S2']}, 'jt': 15,
                    'orig': {'zh': 'M'}, 'dest': {'zh': 'N'}, 'fares': [8.0, 8.0],
                },
            },
        }
        base_p = tmp / 'base.bin'
        hb_p = tmp / 'hb.json'
        out_p = tmp / 'out.bin'
        allow_p = tmp / 'jt_allow.json'
        base_p.write_bytes(gzip.compress(json.dumps(base).encode('utf-8')))
        hb_p.write_text(json.dumps(hb), encoding='utf-8')
        allow_p.write_text(json.dumps({'routes': [{'routeNo': 'A28X'}, {'routeNo': '290E'}]}), encoding='utf-8')
        return base_p, hb_p, out_p, allow_p

    def test_oi_bound_does_not_overwrite_base_o_and_20r_excluded_and_jt_frozen(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            base_p, hb_p, out_p, allow_p = self._make_base_and_hb(tmp)
            patch_db(base_p, hb_p, out_p, jt_allow_path=allow_p)
            out = json.loads(gzip.decompress(out_p.read_bytes()))
            by_r = {(r[1], r[2], r[3]): r for r in out['routes']}
            # (a) OI-bound 795 leaves base O row unchanged
            self.assertEqual(by_r[('795', 'O', '1')][7], [0, 1, 2])
            self.assertEqual(by_r[('795', 'O', '1')][6], 71)
            # (b) 20R excluded (not emitted)
            self.assertNotIn(('20R', 'O', '1'), by_r)
            # (c) jt frozen for 10 (unchanged stops, not in allowlist), updated for A28X & 290E
            self.assertEqual(by_r[('10', 'O', '1')][6], 40)
            self.assertEqual(by_r[('A28X', 'O', '1')][6], 104)
            self.assertEqual(by_r[('290E', 'O', '1')][6], 95)


if __name__ == '__main__':
    unittest.main()
