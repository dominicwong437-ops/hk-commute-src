#!/usr/bin/env python3
"""Tests for tools/build_transit_db.py (determinism + kmbBbi remap)."""

from __future__ import annotations

import hashlib
import tempfile
import unittest
from pathlib import Path

from build_transit_db import (
    _kaito_bound_schedules,
    build_db,
    kaito_day_mask,
    remap_kmb_bbi,
    write_deterministic_bin,
)


class BuildTransitDbTest(unittest.TestCase):
    def _sample_inputs(self):
        hb = {
            'serviceDayMap': {
                '287': ['0', '1', '1', '1', '1', '1', '0'],
                '288': ['0', '0', '0', '0', '0', '0', '1'],
            },
            'stopList': {
                'ST_A': {'location': {'lat': 22.30, 'lng': 114.17}, 'name': {'zh': '站A', 'en': 'Stop A'}},
                'ST_B': {'location': {'lat': 22.31, 'lng': 114.18}, 'name': {'zh': '站B', 'en': 'Stop B'}},
            },
            'routeList': {
                '1+1+A+B': {
                    'co': ['kmb'],
                    'route': '1',
                    'bound': {'kmb': 'O'},
                    'serviceType': '1',
                    'orig': {'zh': '站A', 'en': 'Stop A'},
                    'dest': {'zh': '站B', 'en': 'Stop B'},
                    'jt': 15,
                    'gtfsId': '1001',
                    'stops': {'kmb': ['ST_A', 'ST_B']},
                    'fares': ['5.8'],
                    'freq': {'287': {'0600': ['2300', '900']}},
                },
                '2+1+B+A': {
                    'co': ['kmb'],
                    'route': '2',
                    'bound': {'kmb': 'O'},
                    'serviceType': '1',
                    'orig': {'zh': '站B', 'en': 'Stop B'},
                    'dest': {'zh': '站A', 'en': 'Stop A'},
                    'jt': 20,
                    'gtfsId': '1002',
                    'stops': {'kmb': ['ST_B', 'ST_A']},
                    'fares': ['6.2'],
                    'freq': {'288': {'0700': ['2200', '1200']}},
                },
            },
        }
        base = {
            'stops': [
                ['ST_B', '站B', 'Stop B', 22.31, 114.18, 1],
                ['ST_A', '站A', 'Stop A', 22.30, 114.17, 1],
            ],
            'routes': [
                [0, '2', 'O', '1', '站B', '站A', 20, [0, 1], [6.2, 6.2], '1002', [[64, 420, 1320]]],
                [0, '1', 'O', '1', '站A', '站B', 15, [1, 0], [5.8, 5.8], '1001', [[62, 360, 1380]]],
            ],
            'mtrFares': {'CEN|ADM': [4.9, 3.2, 2.0, 3.2]},
            'kmbBbi': {'0': {'1': 'D4.2'}},
            'holidays': ['20250101'],
        }
        return hb, base

    def test_determinism_identical_sha256(self):
        hb, base = self._sample_inputs()
        with tempfile.TemporaryDirectory() as tmp:
            p1 = Path(tmp) / 'a.bin'
            p2 = Path(tmp) / 'b.bin'
            d1, _ = build_db(hb, base)
            d2, _ = build_db(hb, base)
            b1 = write_deterministic_bin(d1, p1)
            b2 = write_deterministic_bin(d2, p2)
            self.assertEqual(
                hashlib.sha256(b1).hexdigest(),
                hashlib.sha256(b2).hexdigest(),
            )

    def test_kmb_bbi_remap_survives_route_reordering(self):
        hb, base = self._sample_inputs()
        out, stats = build_db(hb, base)
        self.assertEqual(stats['unmapped_bbi_rules'], 0)
        # Index-stable build keeps base order: idx 0 is '2', idx 1 is '1'.
        self.assertEqual(out['routes'][0][1], '2')
        self.assertEqual(out['routes'][1][1], '1')
        self.assertEqual(out['kmbBbi'], {'0': {'1': 'D4.2'}})

        # remap_kmb_bbi still remaps accurately if target route list is reordered
        reordered = [out['routes'][1], out['routes'][0]]
        remapped, unmapped = remap_kmb_bbi(
            {'0': {'1': 'D4.2', '99': 'F'}},
            base['routes'],
            reordered,
        )
        self.assertEqual(remapped, {'1': {'0': 'D4.2'}})
        self.assertEqual(unmapped, 1)

    def test_index_stability_reorder_insertion_removal_and_guard(self):
        from build_transit_db import verify_prefix_identity

        hb, base = self._sample_inputs()
        # Base has unsorted stops ['ST_B', 'ST_A'] + soon-removed ['ST_OLD'] at idx 2,
        # and unsorted routes ['2', '1'] + soon-removed ['9'] at idx 2.
        base['stops'].append(['ST_OLD', '舊站', 'Old Stop', 22.32, 114.19, 1])
        base['routes'].append(
            [0, '9', 'O', '1', '舊起', '舊訖', 12, [2, 1], [4.5], '1009', [[62, 400, 1200]]],
        )
        # Reorder hb routeList dict keys and update stop/route data,
        # omit '9' and 'ST_OLD' (removal), and insert '3' + '0' + 'ST_NEW' + 'ST_ALPHA' (insertion).
        hb['stopList']['ST_NEW'] = {'location': {'lat': 22.33, 'lng': 114.20}, 'name': {'zh': '新站', 'en': 'New'}}
        hb['stopList']['ST_ALPHA'] = {'location': {'lat': 22.34, 'lng': 114.21}, 'name': {'zh': '甲站', 'en': 'Alpha'}}
        hb['routeList'] = {
            'z+3': {
                'co': ['kmb'], 'route': '3', 'bound': {'kmb': 'O'}, 'serviceType': '1',
                'orig': {'zh': '新站', 'en': 'N'}, 'dest': {'zh': '站A', 'en': 'A'},
                'jt': 10, 'gtfsId': '1003', 'stops': {'kmb': ['ST_NEW', 'ST_A']},
                'fares': ['5.0'], 'freq': {},
            },
            'a+0': {
                'co': ['kmb'], 'route': '0', 'bound': {'kmb': 'O'}, 'serviceType': '1',
                'orig': {'zh': '甲站', 'en': 'Alpha'}, 'dest': {'zh': '站B', 'en': 'B'},
                'jt': 10, 'gtfsId': '1000', 'stops': {'kmb': ['ST_ALPHA', 'ST_B']},
                'fares': ['4.0'], 'freq': {},
            },
            **dict(reversed(list(hb['routeList'].items()))),
        }

        out, stats = build_db(hb, base)
        # Base prefixes are strictly preserved in original order (stale stays in place)
        self.assertEqual([s[0] for s in out['stops'][:3]], ['ST_B', 'ST_A', 'ST_OLD'])
        self.assertEqual([s[0] for s in out['stops'][3:]], ['ST_ALPHA', 'ST_NEW'])
        self.assertEqual([r[1] for r in out['routes'][:3]], ['2', '1', '9'])
        self.assertEqual([r[1] for r in out['routes'][3:]], ['0', '3'])
        self.assertEqual(stats['stale_routes'], 1)
        self.assertEqual(stats['stale_stops'], 1)
        self.assertEqual(out['routes'][2][7], [2, 1])  # stale route keeps base stop indices
        verify_prefix_identity(base, out)

        # Guard rejects shifted/mismatched stop or route prefix
        bad_stops = {**out, 'stops': [out['stops'][1], out['stops'][0], *out['stops'][2:]]}
        with self.assertRaises(ValueError):
            verify_prefix_identity(base, bad_stops)
        bad_routes = {**out, 'routes': [out['routes'][1], out['routes'][0], *out['routes'][2:]]}
        with self.assertRaises(ValueError):
            verify_prefix_identity(base, bad_routes)

    def test_fallback_a_in_place_star_suffix_and_gtfs_refresh(self):
        hb, base = self._sample_inputs()
        # Base slot 2: LRT 506P with empty gtfsId and real fare 5.0
        # Base slot 3: NLB 1 with internal gtfsId '1' and serviceType '1'
        base['stops'].extend([
            ['NLB_1', '梅窩', 'Mui Wo', 22.26, 114.00, 128],
            ['NLB_2', '大澳', 'Tai O', 22.25, 113.86, 128],
        ])
        base['routes'].extend([
            [6, '506P', 'O', '1', '站A', '站B', 15, [1, 0], [5.0], '', []],
            [8, '1', 'O', '1', '梅窩', '大澳', 45, [2, 3], [11.0], '1', []],
        ])
        hb['stopList']['1'] = {'location': {'lat': 22.26, 'lng': 114.00}, 'name': {'zh': '梅窩', 'en': 'Mui Wo'}}
        hb['stopList']['2'] = {'location': {'lat': 22.25, 'lng': 113.86}, 'name': {'zh': '大澳', 'en': 'Tai O'}}
        hb['routeList']['506P'] = {
            'co': ['lightRail'], 'route': '506P*', 'bound': {'lightRail': 'O'}, 'serviceType': '1',
            'orig': {'zh': '站A', 'en': 'A'}, 'dest': {'zh': '站B', 'en': 'B'},
            'jt': 15, 'gtfsId': None, 'stops': {'lightRail': ['ST_A', 'ST_B']},
            'fares': [], 'freq': {},
        }
        hb['routeList']['NLB1'] = {
            'co': ['nlb'], 'route': '1', 'bound': {'nlb': 'O'}, 'serviceType': '2',
            'orig': {'zh': '梅窩', 'en': 'Mui Wo'}, 'dest': {'zh': '大澳', 'en': 'Tai O'},
            'jt': 45, 'gtfsId': '1723', 'stops': {'nlb': ['1', '2']},
            'fares': ['11.8'], 'freq': {},
        }
        out, stats = build_db(hb, base)
        self.assertEqual(len(out['routes']), 4)  # updated in-place, nothing appended
        self.assertEqual(stats['stale_routes'], 0)
        self.assertEqual(stats['new_routes'], 0)
        self.assertEqual(stats['fallback_a_count'], 2)
        self.assertEqual(stats['fallback_a_by_op'], {6: 1, 8: 1})
        # Identity fields stay as in base; non-identity fields (fares/stops/jtMin) refresh
        self.assertEqual(out['routes'][2][1], '506P')
        self.assertEqual(out['routes'][2][8], [5.0])  # base fare repaired into in-place slot
        self.assertEqual(out['routes'][3][3], '1')
        self.assertEqual(out['routes'][3][9], '1')
        self.assertEqual(out['routes'][3][8], [11.8])  # refreshed fare from hb

    def test_fallback_b_stop_overlap_and_reorder_guard(self):
        from build_transit_db import verify_prefix_identity

        hb, base = self._sample_inputs()
        base['stops'].extend([
            ['NLB_10', '站10', 'S10', 22.26, 114.00, 128],
            ['NLB_11', '站11', 'S11', 22.25, 113.95, 128],
            ['NLB_12', '站12', 'S12', 22.25, 113.90, 128],
            ['NLB_13', '站13', 'S13', 22.25, 113.86, 128],
        ])
        base['routes'].append(
            [8, '3M', 'O', '1', '舊起點', '舊終點', 40, [2, 3, 4, 5], [10.0], '7', []],
        )
        for sid in ('10', '11', '12', '13', '14'):
            hb['stopList'][sid] = {'location': {'lat': 22.25, 'lng': 113.9}, 'name': {'zh': sid, 'en': sid}}
        # Different bound ('I' vs 'O') and changed orig/dest -> (a) skips, (b) matches with 4/5 = 80% overlap
        hb['routeList']['NLB3M'] = {
            'co': ['nlb'], 'route': '3M', 'bound': {'nlb': 'I'}, 'serviceType': '2',
            'orig': {'zh': '新起點', 'en': 'NewOrig'}, 'dest': {'zh': '新終點', 'en': 'NewDest'},
            'jt': 42, 'gtfsId': '1732', 'stops': {'nlb': ['10', '11', '12', '13', '14']},
            'fares': ['12.0'], 'freq': {},
        }
        out, stats = build_db(hb, base)
        self.assertEqual(len(out['routes']), 3)
        self.assertEqual(stats['fallback_a_count'], 0)
        self.assertEqual(stats['fallback_b_count'], 1)
        self.assertEqual(stats['fallback_b_by_op'], {8: 1})
        # Identity fields preserved from base, non-identity fields refreshed
        self.assertEqual(out['routes'][2][2], 'O')
        self.assertEqual(out['routes'][2][3], '1')
        self.assertEqual(out['routes'][2][9], '7')
        self.assertEqual(out['routes'][2][6], 42)
        self.assertEqual(out['routes'][2][8], [12.0])
        self.assertEqual(len(out['routes'][2][7]), 5)

        # Strict prefix identity passes for out and rejects swapping idx 0 and idx 2
        verify_prefix_identity(base, out)
        swapped = {**out, 'routes': [out['routes'][2], out['routes'][1], out['routes'][0]]}
        with self.assertRaises(ValueError):
            verify_prefix_identity(base, swapped)

    def test_fallback_c_gtfs_stop_overlap_preserves_identity(self):
        hb, base = self._sample_inputs()
        base['stops'].extend([
            ['FERRY_101102', '中環五號碼頭', 'Central Pier 5', 22.287, 114.158, 512],
            ['FERRY_101101', '長洲碼頭', 'Cheung Chau', 22.208, 114.027, 512],
        ])
        base['routes'].extend([
            [10, '民光街中環五-新興海傍街長', 'O', '1', '中環五號碼頭', '長洲碼頭', 60, [2, 3], [16.7], '7005', []],
            [10, '新興海傍街長-民光街中環五', 'I', '1', '長洲碼頭', '中環五號碼頭', 60, [3, 2], [16.7], '7005', []],
        ])
        hb['stopList']['101102'] = {'location': {'lat': 22.287, 'lng': 114.158}, 'name': {'zh': '中環五號碼頭', 'en': 'Central 5'}}
        hb['stopList']['101101'] = {'location': {'lat': 22.208, 'lng': 114.027}, 'name': {'zh': '長洲碼頭', 'en': 'Cheung Chau'}}
        hb['routeList']['CECC'] = {
            'co': ['sunferry'], 'route': 'CECC', 'bound': {'sunferry': 'O'}, 'serviceType': '1',
            'orig': {'zh': '中環', 'en': 'Central'}, 'dest': {'zh': '長洲', 'en': 'Cheung Chau'},
            'jt': 40, 'gtfsId': '7005', 'stops': {'sunferry': ['101102', '101101']},
            'fares': ['16.7'], 'freq': {},
        }
        hb['routeList']['CCCE'] = {
            'co': ['sunferry'], 'route': 'CCCE', 'bound': {'sunferry': 'I'}, 'serviceType': '1',
            'orig': {'zh': '長洲', 'en': 'Cheung Chau'}, 'dest': {'zh': '中環', 'en': 'Central'},
            'jt': 40, 'gtfsId': '7005', 'stops': {'sunferry': ['101101', '101102']},
            'fares': ['16.7'], 'freq': {},
        }
        out, stats = build_db(hb, base)
        self.assertEqual(len(out['routes']), 4)
        self.assertEqual(stats['fallback_c_count'], 2)
        self.assertEqual(stats['fallback_c_by_op'], {10: 2})
        # Bound-aware matching keeps O at idx 2 and I at idx 3 with base routeNo, termini, and stops preserved
        self.assertEqual(out['routes'][2][1], '民光街中環五-新興海傍街長')
        self.assertEqual(out['routes'][2][2], 'O')
        self.assertEqual(out['routes'][2][4], '中環五號碼頭')
        self.assertEqual(out['routes'][2][5], '長洲碼頭')
        self.assertEqual([out['stops'][si][0] for si in out['routes'][2][7]], ['FERRY_101102', 'FERRY_101101'])
        self.assertEqual(out['routes'][3][1], '新興海傍街長-民光街中環五')
        self.assertEqual(out['routes'][3][2], 'I')

    def test_fallback_c_bound_and_direction_guard_7000010(self):
        hb, base = self._sample_inputs()
        base['stops'].extend([
            ['FERRY_101109', '坪洲碼頭', 'Peng Chau', 22.285, 114.039, 512],
            ['FERRY_101107', '梅窩碼頭', 'Mui Wo', 22.265, 114.001, 512],
            ['FERRY_101101', '長洲碼頭', 'Cheung Chau', 22.208, 114.027, 512],
        ])
        # Base has only O-bound 7000010 (Peng Chau -> Mui Wo) and O-bound 7000099 (Mui Wo -> Cheung Chau)
        base['routes'].extend([
            [10, '露坪街坪洲-大嶼山梅窩路', 'O', '1', '坪洲', '梅窩', 20, [2, 3], [14.0], '7000010', []],
            [10, '梅窩-長洲', 'O', '1', '梅窩', '長洲', 30, [3, 4], [14.0], '7000099', []],
        ])
        hb['stopList']['101109'] = {'location': {'lat': 22.285, 'lng': 114.039}, 'name': {'zh': '坪洲', 'en': 'Peng Chau'}}
        hb['stopList']['101107'] = {'location': {'lat': 22.265, 'lng': 114.001}, 'name': {'zh': '梅窩', 'en': 'Mui Wo'}}
        hb['stopList']['101101'] = {'location': {'lat': 22.208, 'lng': 114.027}, 'name': {'zh': '長洲', 'en': 'Cheung Chau'}}
        # IIMUWPEC (I) sorts before IIPECMUW (O), but must NOT steal O-bound base idx 2.
        # IIPECMUW (O) matches idx 2; IIMUWPEC (I) becomes a new appended route.
        hb['routeList']['IIMUWPEC'] = {
            'co': ['sunferry'], 'route': 'IIMUWPEC', 'bound': {'sunferry': 'I'}, 'serviceType': '1',
            'orig': {'zh': '梅窩', 'en': 'Mui Wo'}, 'dest': {'zh': '坪洲', 'en': 'Peng Chau'},
            'jt': 20, 'gtfsId': '7000010', 'stops': {'sunferry': ['101107', '101109']},
            'fares': ['14.0'], 'freq': {},
        }
        hb['routeList']['IIPECMUW'] = {
            'co': ['sunferry'], 'route': 'IIPECMUW', 'bound': {'sunferry': 'O'}, 'serviceType': '1',
            'orig': {'zh': '坪洲', 'en': 'Peng Chau'}, 'dest': {'zh': '梅窩', 'en': 'Mui Wo'},
            'jt': 20, 'gtfsId': '7000010', 'stops': {'sunferry': ['101109', '101107']},
            'fares': ['14.0'], 'freq': {},
        }
        # Both O-bound, but reversed stops (Cheung Chau -> Mui Wo vs Mui Wo -> Cheung Chau) -> must NOT match idx 3
        hb['routeList']['REV_O'] = {
            'co': ['sunferry'], 'route': 'REV_O', 'bound': {'sunferry': 'O'}, 'serviceType': '1',
            'orig': {'zh': '長洲', 'en': 'Cheung Chau'}, 'dest': {'zh': '梅窩', 'en': 'Mui Wo'},
            'jt': 30, 'gtfsId': '7000099', 'stops': {'sunferry': ['101101', '101107']},
            'fares': ['14.0'], 'freq': {},
        }
        out, stats = build_db(hb, base)
        self.assertEqual(stats['fallback_c_count'], 1)
        self.assertEqual(stats['fallback_c_by_op'], {10: 1})
        # idx 2 refreshed by IIPECMUW (O), stops stay Peng Chau -> Mui Wo while jtMin refreshes
        self.assertEqual(out['routes'][2][1], '露坪街坪洲-大嶼山梅窩路')
        self.assertEqual(out['routes'][2][4], '坪洲')
        self.assertEqual(out['routes'][2][5], '梅窩')
        self.assertEqual(out['routes'][2][6], 20)
        self.assertEqual([out['stops'][si][0] for si in out['routes'][2][7]], ['101109', '101107'])
        # IIMUWPEC and REV_O become new routes rather than overwriting wrong direction
        self.assertEqual([r[1] for r in out['routes'][4:]], ['IIMUWPEC', 'REV_O'])

    def test_fallback_d_op10_unique_gtfs_bound_zero_overlap(self):
        hb, base = self._sample_inputs()
        base['stops'].extend([
            ['FERRY_101126', '中環四號碼頭', 'Central 4', 22.286, 114.158, 512],
            ['FERRY_101348', '索罟灣碼頭', 'Sok Kwu Wan', 22.203, 114.132, 512],
        ])
        base['routes'].extend([
            [10, '民光街中環四-南丫島索罟灣', 'O', '1', '中環四號碼頭', '索罟灣碼頭', 35, [2, 3], [22.1], '7008', [[127, 420, 1200]]],
            # Ambiguous gtfs 7099 with two O base routes -> must NOT match via rule (d)
            [10, '甲線', 'O', '1', '甲', '乙', 20, [2, 3], [10.0], '7099', []],
            [10, '乙線', 'O', '2', '丙', '丁', 20, [2, 3], [10.0], '7099', []],
        ])
        hb['stopList']['KF1'] = {'location': {'lat': 22.286, 'lng': 114.158}, 'name': {'zh': '中環4號', 'en': 'C4'}}
        hb['stopList']['KF5'] = {'location': {'lat': 22.203, 'lng': 114.132}, 'name': {'zh': '索罟灣', 'en': 'SKW'}}
        hb['routeList']['KF1_O'] = {
            'co': ['hkkf'], 'route': 'KF1', 'bound': {'hkkf': 'O'}, 'serviceType': '1',
            'orig': {'zh': '中環4號渡輪碼頭', 'en': 'C4'}, 'dest': {'zh': '索罟灣公衆碼頭', 'en': 'SKW'},
            'jt': 32, 'gtfsId': '7008', 'stops': {'hkkf': ['KF1', 'KF5']},
            'fares': ['22.6'], 'freq': {'287': {'0700': ['2200', '1800']}},
        }
        hb['routeList']['AMB_O'] = {
            'co': ['hkkf'], 'route': 'KF_AMB', 'bound': {'hkkf': 'O'}, 'serviceType': '1',
            'orig': {'zh': '戊', 'en': 'E'}, 'dest': {'zh': '己', 'en': 'F'},
            'jt': 25, 'gtfsId': '7099', 'stops': {'hkkf': ['KF1', 'KF5']},
            'fares': ['11.0'], 'freq': {},
        }
        out, stats = build_db(hb, base)
        self.assertEqual(stats['fallback_d_count'], 1)
        self.assertEqual(stats['fallback_d_by_op'], {10: 1})
        # idx 2 refreshed via (d): identity, termini, and FERRY_* stops kept; fare/jt/sched refreshed
        self.assertEqual(out['routes'][2][1], '民光街中環四-南丫島索罟灣')
        self.assertEqual(out['routes'][2][4], '中環四號碼頭')
        self.assertEqual(out['routes'][2][5], '索罟灣碼頭')
        self.assertEqual([out['stops'][si][0] for si in out['routes'][2][7]], ['FERRY_101126', 'FERRY_101348'])
        self.assertEqual(out['routes'][2][6], 32)
        self.assertEqual(out['routes'][2][8], [22.6])
        self.assertEqual(out['routes'][2][10], [[62, 420, 1320, 30]])
        # Ambiguous 7099 stays appended as new route
        self.assertEqual([r[1] for r in out['routes'][5:]], ['KF_AMB'])

    def test_fare_compaction_and_fare_fixes(self):
        hb, base = self._sample_inputs()
        # Non-uniform stays full length; uniform compacts to [fare]; FARE_UPDATES overrides stale fare
        hb['routeList']['1+1+A+B']['fares'] = ['5.8', '4.2']
        hb['routeList']['2+1+B+A']['gtfsId'] = '8625'
        hb['routeList']['2+1+B+A']['bound'] = {'kmb': 'I'}
        hb['routeList']['2+1+B+A']['fares'] = ['12.1']
        base['routes'][0][2] = 'I'
        base['routes'][0][9] = '8625'
        out, _ = build_db(hb, base)
        by_no = {r[1]: r for r in out['routes']}
        self.assertEqual(by_no['1'][8], [5.8, 4.2])
        self.assertEqual(by_no['2'][8], [12.2])

    def test_mtr_bus_missing_fare_fallback(self):
        from build_transit_db import _normalize_fares

        # Missing / all-zero source fares for (op_code=7, route='K66A') -> 5.1
        fares_missing, warn_missing = _normalize_fares(
            None, 3, op_code=7, route_no='K66A', gtfs_id='9999', bound='O'
        )
        self.assertEqual(fares_missing, [5.1])
        self.assertIsNone(warn_missing)

        # Non-zero source fare for K66A must NEVER be overridden
        fares_nz, warn_nz = _normalize_fares(
            ['6.0'], 3, op_code=7, route_no='K66A', gtfs_id='9999', bound='O'
        )
        self.assertEqual(fares_nz, [6.0])
        self.assertIsNone(warn_nz)

        # Other zero-fare MTR Bus routes must remain unchanged (0.0 + warning)
        fares_other, warn_other = _normalize_fares(
            None, 3, op_code=7, route_no='K99', gtfs_id='9998', bound='O'
        )
        self.assertEqual(fares_other, [0.0])
        self.assertEqual(warn_other, 'new_route_no_base_no_data')

    def test_schedules_none_split_and_overnight(self):
        from build_transit_db import _schedules_from_freq

        sdm = {'287': ['0', '1', '1', '1', '1', '1', '0']}
        freq = {
            '287': {
                '0700': ['0930', '600'],
                '1700': None,          # -> 1020..1040
                '2100': ['0020', '900'], # end < start -> 1260..1460
            },
        }
        self.assertEqual(
            _schedules_from_freq(freq, sdm, include_headway=False),
            [
                [62, 420, 570],
                [62, 1020, 1040],
                [62, 1260, 1460],
            ],
        )

    def test_headway_present_absent_and_explicit_departures(self):
        from build_transit_db import _schedules_from_freq

        sdm = {
            '287': ['0', '1', '1', '1', '1', '1', '0'],
            '288': ['0', '0', '0', '0', '0', '0', '1'],
        }
        freq = {
            '287': {
                '0700': ['0800', '720'],  # 12 min
                '0800': ['0900', '360'],  # different headway -> MUST NOT collapse into 6 min
                '0900': ['1000', '360'],  # same headway (6 min), touching -> merges into 0800..1000
                '1800': ['1900', None],   # null headway -> length 3
                '2100': None,             # explicit fixed departure -> iv[4]
                '2130': None,
            },
            '288': {
                '0900': ['1000', '30'],   # 30s -> rounds to 0, clamped to min 1
            },
        }
        with_hw = _schedules_from_freq(freq, sdm)
        self.assertEqual(
            with_hw,
            [
                [62, 420, 480, 12],
                [62, 480, 600, 6],
                [62, 1080, 1140],
                [62, 1260, 1290, 30, [1260, 1290]],
                [64, 540, 600, 1],
            ],
        )
        no_hw = _schedules_from_freq(freq, sdm, include_headway=False)
        self.assertEqual(
            no_hw,
            [
                [62, 420, 600],
                [62, 1080, 1140],
                [62, 1260, 1310],
                [64, 540, 600],
            ],
        )

    def test_kmb_39m_preserves_headway_bands_without_min_collapsing(self):
        from build_transit_db import _schedules_from_freq

        sdm = {
            '287': ['0', '1', '1', '1', '1', '1', '0'],
            '448': ['1', '0', '0', '0', '0', '0', '0'],
        }
        freq = {
            '287': {
                '0545': ['0645', '1200'], # 20m
                '0700': ['0705', '300'],  # 5m peak
                '0929': ['1305', '720'],  # 12m midday
                '2320': ['2440', '1200'], # 20m night
            },
            '448': {
                '0545': ['0645', '1200'], # 20m
                '0915': ['2035', '600'],  # 10m
            },
        }
        scheds = _schedules_from_freq(freq, sdm)
        self.assertIn([62, 345, 405, 20], scheds)
        self.assertIn([62, 420, 425, 5], scheds)
        self.assertIn([62, 569, 785, 12], scheds)
        self.assertIn([62, 1400, 1480, 20], scheds)
        self.assertNotIn([62, 345, 1480, 5], scheds)
        self.assertIn([1, 345, 405, 20], scheds)
        self.assertIn([1, 555, 1235, 10], scheds)

    def test_fare_repair_priority_warnings_and_guard(self):
        import json
        import subprocess
        import sys

        from build_transit_db import find_disallowed_zero_fare_routes

        hb, base = self._sample_inputs()
        # Route '1' matches base route (0,'1','O','1','1001'): base fares [5.8, 5.8], hb has trailing 0 -> base repairs it
        hb['routeList']['1+1+A+B']['fares'] = ['0', '0']
        # Route '2' matches base (0,'2','O','1','1002') with base [6.2, 6.2], test forward-fill on a new route '3'
        hb['routeList']['3+1+A+B'] = {
            'co': ['kmb'],
            'route': '3',
            'bound': {'kmb': 'O'},
            'serviceType': '1',
            'orig': {'zh': '站A', 'en': 'A'},
            'dest': {'zh': '站B', 'en': 'B'},
            'gtfsId': '1003',
            'stops': {'kmb': ['ST_A', 'ST_B']},
            'fares': ['7.5', '0'],
            'freq': {},
        }
        # New route '4' with no base and empty fares -> warning + guard flags it
        hb['routeList']['4+1+A+B'] = {
            'co': ['kmb'],
            'route': '4',
            'bound': {'kmb': 'O'},
            'serviceType': '1',
            'orig': {'zh': '站A', 'en': 'A'},
            'dest': {'zh': '站B', 'en': 'B'},
            'gtfsId': '1004',
            'stops': {'kmb': ['ST_A', 'ST_B']},
            'fares': [],
            'freq': {},
        }
        out, stats = build_db(hb, base)
        by_no = {r[1]: r for r in out['routes']}
        self.assertEqual(by_no['1'][8], [5.8])  # repaired from base & compacted
        self.assertEqual(by_no['3'][8], [7.5])  # forward-filled & compacted
        self.assertEqual(stats['new_routes_no_base_no_data'], 1)
        self.assertEqual(len(stats['fare_warnings']), 1)
        self.assertEqual(find_disallowed_zero_fare_routes(out['routes']), [(0, '4', 'O', '1', '1004')])

        # CLI exits non-zero when disallowed all-zero fare route exists
        import gzip
        with tempfile.TemporaryDirectory() as tmp:
            hb_p = Path(tmp) / 'hb.json'
            base_p = Path(tmp) / 'base.bin'
            out_p = Path(tmp) / 'out.bin'
            hb_p.write_text(json.dumps(hb), encoding='utf-8')
            base_p.write_bytes(gzip.compress(json.dumps(base).encode('utf-8')))
            proc = subprocess.run(
                [sys.executable, 'tools/build_transit_db.py', '--hb', str(hb_p), '--base', str(base_p), '--out', str(out_p)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertFalse(out_p.exists())

    def test_kaito_daymask_mapping_including_holidays(self):
        # Bit 0 = Sun/Public Holiday, bits 1..6 = Mon..Sat (non-holiday)
        self.assertEqual(kaito_day_mask('weekday'), 62)
        self.assertEqual(kaito_day_mask('tue_thu'), 20)
        self.assertEqual(kaito_day_mask('saturday'), 64)
        self.assertEqual(kaito_day_mask('sunday_holiday'), 1)
        self.assertEqual(kaito_day_mask('saturday_sunday_holiday'), 65)
        self.assertEqual(kaito_day_mask('wed_to_mon_and_holiday'), 123)

        # On a public holiday falling on a Monday/Tuesday/Saturday, isOperatingAt maps dayBit -> 0
        self.assertEqual(kaito_day_mask('weekday') & (1 << 0), 0)
        self.assertEqual(kaito_day_mask('tue_thu') & (1 << 0), 0)
        self.assertEqual(kaito_day_mask('saturday') & (1 << 0), 0)
        self.assertNotEqual(kaito_day_mask('sunday_holiday') & (1 << 0), 0)
        self.assertNotEqual(kaito_day_mask('sat_sun_hol') & (1 << 0), 0)
        self.assertNotEqual(kaito_day_mask('wed_to_mon_and_holiday') & (1 << 0), 0)

        scheds = _kaito_bound_schedules([
            {'dayType': 'tue_thu', 'times': ['10:00'], 'remark': ''},
            {'dayType': 'sunday_holiday', 'times': ['10:00', '11:30', '15:30', '17:00'], 'remark': ''},
        ])
        # Single departure omits iv[3] (None) while keeping sorted explicit list at iv[4]
        self.assertEqual(scheds[0], [1, 600, 1020, 90, [600, 690, 930, 1020]])
        self.assertEqual(scheds[1], [20, 600, 600, None, [600]])

    def test_kaito_inplace_refresh_vs_append_and_explicit_departures(self):
        hb, base = self._sample_inputs()
        base['stops'].extend([
            ['FERRY_101125', '香港仔', 'Aberdeen', 22.247, 114.154, 512],
            ['FERRY_101326', '蒲台公眾碼頭', 'Po Toi', 22.163, 114.253, 512],
            ['FERRY_101133', '馬料水', 'MLS', 22.417, 114.214, 512],
            ['FERRY_101132', '東平洲', 'TPC', 22.545, 114.433, 512],
        ])
        base['routes'].extend([
            [10, '香港仔-蒲台', 'O', '1', '香港仔', '蒲台', 50, [2, 3], [30.0], '7057', [[127, 420, 1380]]],
            [10, '馬料水-東平洲', 'O', '1', '馬料水', '東平洲', 90, [4, 5], [50.0], '7016', [[127, 420, 1380]]],
        ])
        kaito_data = {
            'routes': [
                {
                    'id': 'kaito_singwai_shataukok_kato',
                    'routeName': '沙頭角-吉澳',
                    'operator': '聲威實業',
                    'bounds': [],
                    'piers': [],
                },
                {
                    'id': 'kaito_tsuiwah_aberdeen_potoi',
                    'routeName': '香港仔-蒲台島',
                    'operator': '翠華船務',
                    'bounds': [
                        {
                            'bound': 'O',
                            'fromPier': 'FERRY_101125',
                            'toPier': 'FERRY_101326',
                            'departures': [
                                {'dayType': 'tue_thu', 'times': ['10:00'], 'remark': ''},
                                {'dayType': 'saturday', 'times': ['10:00', '15:00'], 'remark': ''},
                            ],
                            'durationMin': 50,
                            'fares': [{'class': 'single_standard', 'adult': 30.0, 'child': 30.0}],
                        }
                    ],
                    'piers': [
                        {'id': 'FERRY_101125', 'nameZh': '香港仔', 'nameEn': 'Aberdeen', 'lat': 22.247, 'lng': 114.154},
                        {'id': 'FERRY_101326', 'nameZh': '蒲台公眾碼頭', 'nameEn': 'Po Toi', 'lat': 22.163, 'lng': 114.253},
                    ],
                },
                {
                    'id': 'kaito_tsuiwah_tp1_maliushui_tungpingchau',
                    'routeName': '馬料水-東平洲',
                    'operator': '翠華船務',
                    'bounds': [
                        {
                            'bound': 'O',
                            'fromPier': 'FERRY_101133',
                            'toPier': 'FERRY_101132',
                            'departures': [{'dayType': 'sunday_holiday', 'times': ['09:00'], 'remark': '來回'}],
                            'durationMin': 90,
                            'fares': [{'class': 'round_trip', 'adult': 100.0, 'child': 100.0}],
                        }
                    ],
                    'piers': [
                        {'id': 'FERRY_101133', 'nameZh': '馬料水', 'nameEn': 'MLS', 'lat': 22.417, 'lng': 114.214},
                        {'id': 'FERRY_101132', 'nameZh': '東平洲', 'nameEn': 'TPC', 'lat': 22.545, 'lng': 114.433},
                    ],
                },
                {
                    'id': 'kaito_skw6_saiwanho_tunglung',
                    'routeName': '西灣河-東龍島',
                    'operator': '碧海船務',
                    'bounds': [
                        {
                            'bound': 'O',
                            'fromPier': 'FERRY_101351',
                            'toPier': 'FERRY_101326',
                            'departures': [{'dayType': 'saturday_sunday_holiday', 'times': ['09:00', '09:45'], 'remark': ''}],
                            'durationMin': 40,
                            'fares': [{'class': 'round_trip', 'adult': 60.0, 'child': 40.0}],
                        }
                    ],
                    'piers': [
                        {'id': 'FERRY_101351', 'nameZh': '筲箕灣十號梯台', 'nameEn': 'SKW10', 'lat': 22.285, 'lng': 114.225},
                        {'id': 'FERRY_101326', 'nameZh': '蒲台公眾碼頭', 'nameEn': 'Po Toi', 'lat': 22.163, 'lng': 114.253},
                    ],
                },
            ]
        }
        out, stats = build_db(hb, base, kaito_data=kaito_data)
        self.assertEqual(stats['kaito_skipped'], ['kaito_singwai_shataukok_kato'])
        self.assertEqual(stats['kaito_refreshed'], 2)
        self.assertEqual(stats['kaito_appended'], 1)
        self.assertEqual(stats['disallowed_zero_fares'], [])
        # Po Toi refreshed in place at idx 2
        self.assertEqual(out['routes'][2][8], [30.0])
        self.assertEqual(out['routes'][2][10], [[20, 600, 600, None, [600]], [64, 600, 900, 300, [600, 900]]])
        # Tung Ping Chau round-trip-only refreshed in place at idx 3 preserves base non-zero fare [50.0]
        self.assertEqual(out['routes'][3][8], [50.0])
        self.assertEqual(out['routes'][3][10], [[1, 540, 540, None, [540]]])
        # Appended Tung Lung route reuses FERRY_101326 and adds FERRY_101351
        appended = out['routes'][-1]
        self.assertEqual(appended[0], 10)
        self.assertEqual(appended[8], [0.0])
        self.assertEqual(out['stops'][-1][0], 'FERRY_101351')
        self.assertEqual(len(out['stops']), 7)

    def test_kaito_ambiguous_zero_fare_preserves_existing_nonzero_and_allows_empty_zero(self):
        hb, base = self._sample_inputs()
        base['stops'].extend([
            ['FERRY_101133', '馬料水', 'MLS', 22.417, 114.214, 512],
            ['FERRY_101132', '東平洲', 'TPC', 22.545, 114.433, 512],
        ])
        base['routes'].extend([
            [10, '馬料水-東平洲', 'O', '1', '馬料水', '東平洲', 90, [2, 3], [50.0, 50.0], '7016', [[127, 420, 1380]]],
            [10, '東平洲-馬料水', 'I', '1', '東平洲', '馬料水', 90, [3, 2], [], '7016', [[127, 420, 1380]]],
        ])
        kaito_data = {
            'routes': [
                {
                    'id': 'kaito_tsuiwah_tp1_maliushui_tungpingchau',
                    'routeName': '馬料水-東平洲',
                    'operator': '翠華船務',
                    'bounds': [
                        {
                            'bound': 'O',
                            'fromPier': 'FERRY_101133',
                            'toPier': 'FERRY_101132',
                            'departures': [{'dayType': 'saturday', 'times': ['09:00'], 'remark': '來回'}],
                            'durationMin': 90,
                            'fares': [{'class': 'round_trip', 'adult': 100.0, 'child': 100.0}],
                        },
                        {
                            'bound': 'I',
                            'fromPier': 'FERRY_101132',
                            'toPier': 'FERRY_101133',
                            'departures': [{'dayType': 'saturday', 'times': ['17:15'], 'remark': '來回'}],
                            'durationMin': 90,
                            'fares': [{'class': 'round_trip', 'adult': 100.0, 'child': 100.0}],
                        },
                    ],
                    'piers': [
                        {'id': 'FERRY_101133', 'nameZh': '馬料水', 'nameEn': 'MLS', 'lat': 22.417, 'lng': 114.214},
                        {'id': 'FERRY_101132', 'nameZh': '東平洲', 'nameEn': 'TPC', 'lat': 22.545, 'lng': 114.433},
                    ],
                },
            ]
        }
        out, stats = build_db(hb, base, kaito_data=kaito_data)
        self.assertEqual(stats['disallowed_zero_fares'], [])
        self.assertEqual(out['routes'][2][8], [50.0, 50.0])
        self.assertEqual(out['routes'][3][8], [0.0])

    def test_nlb_holiday_fares_r11_additive_and_prefix_identity(self):
        hb, base = self._sample_inputs()
        base['stops'].extend([
            ['NLB_100', '梅窩碼頭', 'Mui Wo', 22.265, 114.001, 256],
            ['NLB_101', '長沙', 'Cheung Sha', 22.235, 113.952, 256],
            ['NLB_102', '大澳', 'Tai O', 22.253, 113.862, 256],
        ])
        base['routes'].append(
            [8, '1', 'O', '1', '梅窩碼頭', '大澳', 45, [2, 3, 4], [12.7, 6.2, 0.0], '9001', [[127, 360, 1380]]],
        )
        nlb_holiday_data = {
            'routes': [
                {
                    'routeId': '1',
                    'routeNo': '1',
                    'routeNameC': '梅窩碼頭>大澳',
                    'stops': [
                        {'stopName': '梅窩碼頭', 'fare': 12.7, 'fareHoliday': 21.4},
                        {'stopName': '長沙', 'fare': 6.2, 'fareHoliday': 9.8},
                        {'stopName': '大澳', 'fare': 0.0, 'fareHoliday': 0.0},
                    ],
                },
            ],
        }
        out, stats = build_db(hb, base, nlb_holiday_data=nlb_holiday_data)
        self.assertEqual(stats['nlb_holiday_updated'], 1)
        nlb_rec = out['routes'][2]
        # Weekday fares in r[8] unchanged, holiday section fares stored additively in r[11]
        self.assertEqual(nlb_rec[8], [12.7, 6.2, 0.0])
        self.assertEqual(nlb_rec[11], [21.4, 9.8, 0.0])

    def test_kaito_duration_min_updates_matched_route_and_official_ferry_timetables(self):
        hb, base = self._sample_inputs()
        base['stops'].extend([
            ['FERRY_101133', '馬料水', 'MLS', 22.417, 114.214, 512],
            ['FERRY_101132', '東平洲', 'TPC', 22.545, 114.433, 512],
            ['FERRY_101108', '中環六', 'Central 6', 22.286, 114.158, 512],
            ['FERRY_101107', '梅窩', 'Mui Wo', 22.265, 114.001, 512],
        ])
        base['routes'].extend([
            [10, '馬料水-東平洲', 'O', '1', '馬料水', '東平洲', 67, [2, 3], [50.0, 50.0], '7016', [[127, 420, 1380]]],
            [10, '中環六-梅窩', 'O', '1', '中環六', '梅窩', 55, [4, 5], [33.5], '7006', [[127, 420, 1380]]],
        ])
        kaito_data = {
            'routes': [
                {
                    'id': 'kaito_tsuiwah_tp1_maliushui_tungpingchau',
                    'routeName': '馬料水-東平洲',
                    'operator': '翠華船務',
                    'bounds': [
                        {
                            'bound': 'O',
                            'fromPier': 'FERRY_101133',
                            'toPier': 'FERRY_101132',
                            'departures': [
                                {'dayType': 'saturday', 'times': ['09:00', '15:30'], 'remark': '來回'},
                                {'dayType': 'sunday_holiday', 'times': ['09:00'], 'remark': '來回'},
                            ],
                            'durationMin': 90,
                            'fares': [{'class': 'round_trip', 'adult': 100.0, 'child': 100.0}],
                        },
                    ],
                    'piers': [],
                },
            ],
        }
        official_ferry_timetables = {
            'routes': {
                '7006_O': {
                    'jt': 40,
                    'schedules': [[126, 180, 1470, 44, [180, 370, 420, 1470]]],
                },
            },
        }
        out, _ = build_db(
            hb,
            base,
            kaito_data=kaito_data,
            official_ferry_timetables=official_ferry_timetables,
        )
        tpc_route = out['routes'][2]
        self.assertEqual(tpc_route[6], 90)
        self.assertEqual(tpc_route[10], [[1, 540, 540, None, [540]], [64, 540, 930, 390, [540, 930]]])
        mw_route = out['routes'][3]
        self.assertEqual(mw_route[6], 40)
        self.assertEqual(mw_route[10], [[126, 180, 1470, 44, [180, 370, 420, 1470]]])

    def test_pass4_oi_candidate_does_not_overwrite_base_o(self):
        hb = {
            'stopList': {
                'S1': {'name': {'zh': '站1', 'en': 'S1'}, 'location': {'lat': 22.3, 'lng': 114.1}},
                'S2': {'name': {'zh': '站2', 'en': 'S2'}, 'location': {'lat': 22.31, 'lng': 114.11}},
                'S3': {'name': {'zh': '站3', 'en': 'S3'}, 'location': {'lat': 22.32, 'lng': 114.12}},
            },
            'serviceDayMap': {},
            'routeList': {
                '795_OI': {
                    'route': '795', 'co': ['ctb'], 'bound': {'ctb': 'OI'}, 'serviceType': '1',
                    'gtfsId': '1000313', 'stops': {'ctb': ['S1', 'S2']}, 'jt': 95,
                    'orig': {'zh': 'A'}, 'dest': {'zh': 'B'}, 'fares': [14.6, 14.6], 'freq': {},
                },
            },
        }
        base = {
            'stops': [
                ['S1', '站1', 'S1', 22.3, 114.1, 2],
                ['S2', '站2', 'S2', 22.31, 114.11, 2],
                ['S3', '站3', 'S3', 22.32, 114.12, 2],
            ],
            'routes': [
                [1, '795', 'O', '1', 'A', 'B', 71, [0, 1, 2], [14.6, 14.6, 14.6], '1000313', []],
            ],
            'mtrFares': {}, 'kmbBbi': {}, 'holidays': [],
        }
        out, _ = build_db(hb, base)
        self.assertEqual(len(out['routes']), 1)
        self.assertEqual(out['routes'][0][2], 'O')
        self.assertEqual(out['routes'][0][7], [0, 1, 2])
        self.assertEqual(out['routes'][0][6], 71)

    def test_new_route_exclusions_skips_20r_and_emits_non_listed(self):
        hb = {
            'stopList': {
                'S1': {'name': {'zh': '站1', 'en': 'S1'}, 'location': {'lat': 22.3, 'lng': 114.1}},
                'S2': {'name': {'zh': '站2', 'en': 'S2'}, 'location': {'lat': 22.31, 'lng': 114.11}},
            },
            'serviceDayMap': {},
            'routeList': {
                '20R_O': {
                    'route': '20R', 'co': ['ctb'], 'bound': {'ctb': 'O'}, 'serviceType': '1',
                    'gtfsId': '1000400', 'stops': {'ctb': ['S1', 'S2']}, 'jt': 15,
                    'orig': {'zh': 'A'}, 'dest': {'zh': 'B'}, 'fares': [8.0, 8.0], 'freq': {},
                },
                'E32A_I2': {
                    'route': 'E32A', 'co': ['kmb'], 'bound': {'kmb': 'I'}, 'serviceType': '2',
                    'gtfsId': '1000744', 'stops': {'kmb': ['S1', 'S2']}, 'jt': 65,
                    'orig': {'zh': 'C'}, 'dest': {'zh': 'D'}, 'fares': [12.0, 12.0], 'freq': {},
                },
            },
        }
        base = {
            'stops': [
                ['S1', '站1', 'S1', 22.3, 114.1, 2],
                ['S2', '站2', 'S2', 22.31, 114.11, 2],
            ],
            'routes': [], 'mtrFares': {}, 'kmbBbi': {}, 'holidays': [],
        }
        out, _ = build_db(hb, base)
        rnos = [r[1] for r in out['routes']]
        self.assertNotIn('20R', rnos)
        self.assertIn('E32A', rnos)

    def test_jt_frozen_unless_stop_changed_or_allowlisted(self):
        hb = {
            'stopList': {
                'S1': {'name': {'zh': '站1', 'en': 'S1'}, 'location': {'lat': 22.3, 'lng': 114.1}},
                'S2': {'name': {'zh': '站2', 'en': 'S2'}, 'location': {'lat': 22.31, 'lng': 114.11}},
                'S3': {'name': {'zh': '站3', 'en': 'S3'}, 'location': {'lat': 22.32, 'lng': 114.12}},
            },
            'serviceDayMap': {},
            'routeList': {
                '10_O': {
                    'route': '10', 'co': ['kmb'], 'bound': {'kmb': 'O'}, 'serviceType': '1',
                    'gtfsId': '1010', 'stops': {'kmb': ['S1', 'S2']}, 'jt': 55,
                    'orig': {'zh': 'A'}, 'dest': {'zh': 'B'}, 'fares': [5.0, 5.0], 'freq': {},
                },
                'A28X_O': {
                    'route': 'A28X', 'co': ['ctb'], 'bound': {'ctb': 'O'}, 'serviceType': '1',
                    'gtfsId': '1000665', 'stops': {'ctb': ['S1', 'S2']}, 'jt': 104,
                    'orig': {'zh': 'C'}, 'dest': {'zh': 'D'}, 'fares': [40.0, 40.0], 'freq': {},
                },
                '290E_O': {
                    'route': '290E', 'co': ['kmb'], 'bound': {'kmb': 'O'}, 'serviceType': '1',
                    'gtfsId': '1000315', 'stops': {'kmb': ['S1', 'S2']}, 'jt': 95,
                    'orig': {'zh': 'E'}, 'dest': {'zh': 'F'}, 'fares': [10.0, 10.0], 'freq': {},
                },
            },
        }
        base = {
            'stops': [
                ['S1', '站1', 'S1', 22.3, 114.1, 1],
                ['S2', '站2', 'S2', 22.31, 114.11, 1],
                ['S3', '站3', 'S3', 22.32, 114.12, 1],
            ],
            'routes': [
                [0, '10', 'O', '1', 'A', 'B', 40, [0, 1], [5.0, 5.0], '1010', []],
                [1, 'A28X', 'O', '1', 'C', 'D', 91, [0, 1], [40.0, 40.0], '1000665', []],
                [0, '290E', 'O', '1', 'E', 'F', 109, [0, 1, 2], [10.0, 10.0, 10.0], '1000315', []],
            ],
            'mtrFares': {}, 'kmbBbi': {}, 'holidays': [],
        }
        out, _ = build_db(hb, base)
        self.assertEqual(out['routes'][0][6], 40)
        self.assertEqual(out['routes'][1][6], 104)
        self.assertEqual(out['routes'][2][6], 95)


if __name__ == '__main__':
    unittest.main()
