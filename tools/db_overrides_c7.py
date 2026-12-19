#!/usr/bin/env python3
"""C-7 deterministic DB override stage (idempotent, append-only stop indices)."""

from __future__ import annotations

import argparse
import csv
import gzip
import json
from pathlib import Path
from typing import Any

OVERRIDES_DIR = Path(__file__).resolve().parent / 'overrides'
LRT_CSV_PATH = OVERRIDES_DIR / 'lrt_coords_c7.csv'
CONFIG_JSON_PATH = OVERRIDES_DIR / 'c7_overrides.json'


def _load_lrt_csv(path: Path = LRT_CSV_PATH) -> dict[str, tuple[float, float]]:
    out: dict[str, tuple[float, float]] = {}
    with path.open('r', encoding='utf-8', newline='') as f:
        reader = csv.DictReader(f)
        for row in reader:
            out[str(row['stopId'])] = (round(float(row['lat']), 6), round(float(row['lng']), 6))
    return out


def _load_config(path: Path = CONFIG_JSON_PATH) -> dict[str, Any]:
    return json.loads(path.read_text(encoding='utf-8'))


def write_deterministic_bin(data: dict[str, Any], out_path: Path) -> bytes:
    raw = json.dumps(
        data,
        sort_keys=True,
        separators=(',', ':'),
        ensure_ascii=False,
    ).encode('utf-8')
    compressed = gzip.compress(raw, compresslevel=9, mtime=0)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(compressed)
    return compressed


def apply_overrides(
    db_dict: dict[str, Any],
    *,
    lrt_csv_path: Path = LRT_CSV_PATH,
    config_path: Path = CONFIG_JSON_PATH,
    report: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Apply C-7 overrides in-place/deterministically and return db_dict."""
    stops = db_dict.get('stops') or []
    routes = db_dict.get('routes') or []
    id_to_idx = {str(s[0]): i for i, s in enumerate(stops)}

    lrt_coords = _load_lrt_csv(lrt_csv_path)
    cfg = _load_config(config_path)

    stats: dict[str, Any] = {
        'lrt_coords_changed': 0,
        'nlb_152_changed': 0,
        'nlb_pairs_merged': 0,
        'nlb_routes_repointed': 0,
        'kmb_name_changed': 0,
        'lwb_routes_changed': 0,
        'mtrbus_ws_changed': 0,
        'gmb_ws_changed': 0,
        'tram_typo_changed': 0,
        'ctb_name_changed': 0,
        'ferry_routes_repointed': 0,
        'orphans_verified': [],
    }

    # 1. LRT coordinates (all 80 stops, mask & 32)
    lrt_db_ids = {str(s[0]) for s in stops if int(s[5]) & 32}
    if set(lrt_coords.keys()) != lrt_db_ids:
        raise ValueError(
            f'LRT CSV mismatch: csv={len(lrt_coords)} db={len(lrt_db_ids)} '
            f'diff={set(lrt_coords.keys()) ^ lrt_db_ids}'
        )
    for sid, (nlat, nlng) in lrt_coords.items():
        s = stops[id_to_idx[sid]]
        if (float(s[3]), float(s[4])) != (nlat, nlng):
            s[3], s[4] = nlat, nlng
            stats['lrt_coords_changed'] += 1

    # 2. NLB 152 (深圳灣口岸) coordinates
    for sid, coords in cfg['nlb_152_coords'].items():
        if sid not in id_to_idx:
            raise ValueError(f'Missing NLB 152 stop {sid!r}')
        s = stops[id_to_idx[sid]]
        if not (int(s[5]) & 128) or s[1] != '深圳灣口岸':
            raise ValueError(f'Unexpected NLB 152 stop row: {s!r}')
        nlat, nlng = float(coords[0]), float(coords[1])
        if (float(s[3]), float(s[4])) != (nlat, nlng):
            s[3], s[4] = nlat, nlng
            stats['nlb_152_changed'] += 1

    # 3. NLB 332 pairs merge: bare n -> NLB_n
    nlb_merge_idx: dict[int, int] = {}
    for i, s in enumerate(stops):
        sid = str(s[0])
        if (int(s[5]) & 128) and not sid.startswith('NLB_') and f'NLB_{sid}' in id_to_idx:
            target_idx = id_to_idx[f'NLB_{sid}']
            target = stops[target_idx]
            if s[1] != target[1] or abs(float(s[3]) - float(target[3])) > 1e-6 or abs(float(s[4]) - float(target[4])) > 1e-6:
                raise ValueError(f'NLB pair mismatch for {sid}: {s!r} vs {target!r}')
            nlb_merge_idx[i] = target_idx
    if len(nlb_merge_idx) != 332:
        raise ValueError(f'Expected 332 NLB pairs, found {len(nlb_merge_idx)}')
    stats['nlb_pairs_merged'] = len(nlb_merge_idx)

    # 4. KMB North District Sports Ground English name
    for sid, spec in cfg['kmb_name_en'].items():
        if sid not in id_to_idx:
            raise ValueError(f'Missing KMB stop {sid!r}')
        s = stops[id_to_idx[sid]]
        if s[2] not in (spec['old'], spec['new']):
            raise ValueError(f'KMB {sid} unexpected nameEn={s[2]!r}')
        if s[2] == spec['old']:
            s[2] = spec['new']
            stats['kmb_name_changed'] += 1

    # 5. R33 and R42 opCode 0 -> 3
    lwb_routes = set(cfg['lwb_routes'])
    for r in routes:
        if r[1] in lwb_routes:
            if int(r[0]) not in (0, 3):
                raise ValueError(f'Route {r[1]} unexpected opCode={r[0]!r}')
            if int(r[0]) == 0:
                r[0] = 3
                stats['lwb_routes_changed'] += 1

    # 6. MTRBUS (mask & 64) 20 known stops whitespace/TAB strip
    mtrbus_ids = set(cfg['mtrbus_ws_ids'])
    for sid in mtrbus_ids:
        if sid not in id_to_idx:
            raise ValueError(f'Missing MTRBUS stop {sid!r}')
        s = stops[id_to_idx[sid]]
        if not (int(s[5]) & 64):
            raise ValueError(f'MTRBUS {sid} unexpected mask={s[5]!r}')
        nz, ne = str(s[1]).strip(' \t\r\n'), str(s[2]).strip(' \t\r\n')
        if (nz, ne) != (s[1], s[2]):
            s[1], s[2] = nz, ne
            stats['mtrbus_ws_changed'] += 1

    # 7. GMB (mask & 16) whitespace/TAB strip
    for s in stops:
        if int(s[5]) & 16:
            nz, ne = str(s[1]).strip(' \t\r\n'), str(s[2]).strip(' \t\r\n')
            if (nz, ne) != (s[1], s[2]):
                s[1], s[2] = nz, ne
                stats['gmb_ws_changed'] += 1

    # 8. TRAM_99104 typo
    for sid, spec in cfg['tram_name_en'].items():
        if sid not in id_to_idx:
            raise ValueError(f'Missing TRAM stop {sid!r}')
        s = stops[id_to_idx[sid]]
        if not (int(s[5]) & 1024):
            raise ValueError(f'TRAM {sid} unexpected mask={s[5]!r}')
        if s[2] not in (spec['old'], spec['new']):
            raise ValueError(f'TRAM {sid} unexpected nameEn={s[2]!r}')
        if s[2] == spec['old']:
            s[2] = spec['new']
            stats['tram_typo_changed'] += 1

    # 9. FERRY merges: 101101/101107/101109 -> FERRY_*
    ferry_merge_idx: dict[int, int] = {}
    for old_id, new_id in cfg['ferry_merges'].items():
        if old_id not in id_to_idx or new_id not in id_to_idx:
            raise ValueError(f'Missing ferry merge pair {old_id!r} -> {new_id!r}')
        src_idx = id_to_idx[old_id]
        dst_idx = id_to_idx[new_id]
        src, dst = stops[src_idx], stops[dst_idx]
        if not (int(src[5]) & 512) or not (int(dst[5]) & 512):
            raise ValueError(f'Ferry merge mask invalid: {src!r} -> {dst!r}')
        if src[1] != dst[1] or abs(float(src[3]) - float(dst[3])) > 1e-6 or abs(float(src[4]) - float(dst[4])) > 1e-6:
            raise ValueError(f'Ferry merge mismatch: {src!r} vs {dst!r}')
        ferry_merge_idx[src_idx] = dst_idx

    # Re-point route stop indices for NLB & Ferry merges
    for r in routes:
        changed_nlb = False
        changed_ferry = False
        new_indices: list[int] = []
        for idx in r[7]:
            if idx in nlb_merge_idx:
                new_indices.append(nlb_merge_idx[idx])
                changed_nlb = True
            elif idx in ferry_merge_idx:
                new_indices.append(ferry_merge_idx[idx])
                changed_ferry = True
            else:
                new_indices.append(idx)
        if changed_nlb or changed_ferry:
            r[7] = new_indices
        if changed_nlb:
            stats['nlb_routes_repointed'] += 1
        if changed_ferry:
            stats['ferry_routes_repointed'] += 1

    # 10. Verify untouched orphans have 0 routes
    referenced = {idx for r in routes for idx in r[7]}
    for oid in cfg['orphans']:
        if oid not in id_to_idx:
            raise ValueError(f'Missing orphan stop {oid!r}')
        oidx = id_to_idx[oid]
        if oidx in referenced:
            raise ValueError(f'Orphan stop {oid!r} unexpectedly has routes')
        stats['orphans_verified'].append({'stopId': oid, 'idx': oidx, 'mask': stops[oidx][5]})

    # 11. GMB NT 23K (2001326): append stop 20008227 and fix pos 2 & 6
    s_20008227 = ['20008227', '碗窰路, 碗窰', 'Wun Yiu Road, Wun Yiu', 22.43451, 114.16373, 16]
    if '20008227' not in id_to_idx:
        id_to_idx['20008227'] = len(stops)
        stops.append(s_20008227)
        stats['gmb_23k_stop_added'] = 1
    else:
        existing = stops[id_to_idx['20008227']]
        if existing != s_20008227:
            raise ValueError(f'Unexpected 20008227 stop row: {existing!r}')
        stats['gmb_23k_stop_added'] = 0

    for sid_req in ('20008225', '20006554', '20006559', '20008227'):
        if sid_req not in id_to_idx:
            raise ValueError(f'Missing required stop {sid_req!r} for 23K override')

    idx_8225 = id_to_idx['20008225']
    idx_8227 = id_to_idx['20008227']
    idx_6554 = id_to_idx['20006554']
    idx_6559 = id_to_idx['20006559']

    matches_23k = [
        r for r in routes
        if r[0] == 4 and r[1] == '23K' and r[2] == 'O' and r[3] == '1' and r[9] == '2001326'
    ]
    if len(matches_23k) != 1:
        raise ValueError(f'Expected 1 GMB 23K 2001326 route, found {len(matches_23k)}')
    r_23k = matches_23k[0]
    if len(r_23k[7]) != 10:
        raise ValueError(f'Expected 10 stops for 2001326, found {len(r_23k[7])}')
    if r_23k[7][1] == idx_8225 and r_23k[7][5] == idx_6554:
        r_23k[7][1] = idx_8227
        r_23k[7][5] = idx_6559
        stats['gmb_23k_route_updated'] = 1
    elif r_23k[7][1] == idx_8227 and r_23k[7][5] == idx_6559:
        stats['gmb_23k_route_updated'] = 0
    else:
        raise ValueError(
            f'Unexpected 2001326 pos 2/6 indices: pos2={r_23k[7][1]} pos6={r_23k[7][5]}'
        )

    # 12. GMB NT 23K (2001359): append afternoon additional service route
    sids_2001359 = (
        '20001212', '20008225', '20008221', '20008222', '20001193',
        '20006554', '20008217', '20008216', '20008226', '20001212',
    )
    for sid_req in sids_2001359:
        if sid_req not in id_to_idx:
            raise ValueError(f'Missing required stop {sid_req!r} for 2001359 override')
    stop_indices_2001359 = [id_to_idx[sid] for sid in sids_2001359]
    row_2001359 = [
        4, '23K', 'O', '3', '新屋家', '大埔墟', 13,
        stop_indices_2001359, [5.7], '2001359', [[126, 960, 1200, 15]],
    ]
    matches_2001359 = [
        r for r in routes
        if r[0] == 4 and r[1] == '23K' and r[9] == '2001359'
    ]
    if not matches_2001359:
        routes.append(row_2001359)
        stats['gmb_23k_2001359_added'] = 1
    elif len(matches_2001359) == 1 and matches_2001359[0] == row_2001359:
        stats['gmb_23k_2001359_added'] = 0
    else:
        raise ValueError(f'Unexpected existing 2001359 route(s): {matches_2001359!r}')

    # 13. GMB D2-6a fare overrides (18 target rows + 5 lock rows)
    def _expand_fares(spec: str) -> list[float]:
        out: list[float] = []
        for part in spec.split():
            val_s, cnt_s = part.split('x')
            out.extend([float(val_s)] * int(cnt_s))
        return out

    d26_targets = (
        (4, '2003045', 'I', '1', 21, '9.2x1 6.6x12 5.3x5 2.7x3', '9.9x1 7.1x12 5.7x5 2.9x3'),
        (4, '2003045', 'O', '1', 31, '9.2x7 6.6x24', '9.9x7 7.1x24'),
        (4, '2000997', 'O', '2', 28, '9.2x4 6.6x24', '9.9x4 7.1x24'),
        (4, '2000997', 'I', '3', 19, '9.2x1 6.6x13 5.3x3 2.7x2', '9.9x1 7.1x13 5.7x3 2.9x2'),
        (4, '2001004', 'O', '2', 21, '9.2x1 6.6x12 5.3x5 2.7x3', '9.9x1 7.1x12 5.7x5 2.9x3'),
        (4, '2000999', 'O', '2', 28, '9.2x4 6.6x24', '9.9x4 7.1x24'),
        (4, '2000999', 'I', '3', 18, '9.2x1 6.6x12 5.3x3 2.7x2', '9.9x1 7.1x12 5.7x3 2.9x2'),
        (4, '2003050', 'O', '3', 31, '9.2x7 6.6x24', '9.9x7 7.1x24'),
        (4, '2003048', 'O', '2', 10, '9.2x4 6.6x6', '9.9x4 7.1x6'),
        (4, '2003048', 'I', '3', 14, '9.2x2 6.6x5 5.3x4 2.7x3', '9.9x2 7.1x5 5.7x4 2.9x3'),
        (4, '2003042', 'O', '1', 27, '7.1x10 5.3x3 7.1x6 5.3x8', '7.8x10 5.7x3 7.8x6 5.7x8'),
        (4, '2003043', 'O', '2', 9, '7.1x2 5.3x7', '7.8x2 5.7x7'),
        (4, '2003043', 'I', '3', 12, '7.1x6 5.3x6', '7.8x6 5.7x6'),
        (4, '2001689', 'O', '1', 6, '4.6x1', '5.0x1'),
        (4, '2001890', 'O', '1', 28, '10.1x2 7.9x1 7.3x2 5.9x9 10.1x4 7.3x1 6.9x7 4.6x2', '10.7x2 8.5x1 7.9x2 6.4x9 10.7x4 7.9x1 7.5x7 5.0x2'),
        (4, '2001891', 'O', '2', 22, '10.1x2 7.9x1 7.3x1 5.9x7 7.3x5 6.9x6', '10.7x2 8.5x1 7.9x1 6.4x7 7.9x5 7.5x6'),
        (4, '2011160', 'O', '2', 9, '4.8x1', '5.8x4 4.8x5'),
        (4, '2004761', 'O', '2', 13, '8.7x6 4.3x7', '6.6x6 4.3x7'),
    )

    # Lock rows: manually verified as correct in current DB; hkbus is wrong.
    d26_locks = (
        (4, '2003240', 'I', '1', 9, '10.9x4 6.6x5', '10.4x4 6.6x5'),
        (4, '2001015', 'O', '2', 9, '11.5x1', '5.2x1'),
        (4, '2010274', 'I', '3', 5, '4.2x1', '3.9x1'),
        (4, '2001229', 'O', '2', 8, '9.3x1', '6.2x1'),
        (4, '2004089', 'I', '3', 6, '12.5x1 6.6x3 4.7x2', '11.7x1 6.6x3 4.7x2'),
    )

    stats['gmb_fares_d26_updated'] = 0
    stats['gmb_fares_d26_locks_restored'] = 0

    for op_code, gtfs_id, bound, st, stop_count, old_spec, new_spec in d26_targets:
        matches = [
            r for r in routes
            if len(r) > 9 and r[0] == op_code and r[9] == gtfs_id and r[2] == bound and str(r[3]) == st and len(r[7]) == stop_count
        ]
        if len(matches) != 1:
            raise ValueError(f'Expected 1 row for D2-6a target {(op_code, gtfs_id, bound, st, stop_count)}, found {len(matches)}')
        r = matches[0]
        old_fares = _expand_fares(old_spec)
        new_fares = _expand_fares(new_spec)
        if r[8] == old_fares:
            r[8] = new_fares
            stats['gmb_fares_d26_updated'] += 1
        elif r[8] != new_fares:
            raise ValueError(f'Unexpected fares for D2-6a target {(op_code, gtfs_id, bound, st, stop_count)}: {r[8]!r}')

    for op_code, gtfs_id, bound, st, stop_count, db_spec, hkbus_spec in d26_locks:
        matches = [
            r for r in routes
            if len(r) > 9 and r[0] == op_code and r[9] == gtfs_id and r[2] == bound and str(r[3]) == st and len(r[7]) == stop_count
        ]
        if len(matches) != 1:
            raise ValueError(f'Expected 1 row for D2-6a lock {(op_code, gtfs_id, bound, st, stop_count)}, found {len(matches)}')
        r = matches[0]
        db_fares = _expand_fares(db_spec)
        hkbus_fares = _expand_fares(hkbus_spec)
        if r[8] == hkbus_fares:
            r[8] = db_fares
            stats['gmb_fares_d26_locks_restored'] += 1
        elif r[8] != db_fares:
            raise ValueError(f'Unexpected fares for D2-6a lock {(op_code, gtfs_id, bound, st, stop_count)}: {r[8]!r}')

    # 14. CTB stop name overrides (zh + en)
    for sid, spec in cfg.get('ctb_name', {}).items():
        if sid not in id_to_idx:
            raise ValueError(f'Missing CTB stop {sid!r}')
        s = stops[id_to_idx[sid]]
        if not (int(s[5]) & 2):
            raise ValueError(f'CTB {sid} unexpected mask={s[5]!r}')
        old_pair = (spec['old_zh'], spec['old_en'])
        new_pair = (spec['new_zh'], spec['new_en'])
        cur_pair = (s[1], s[2])
        if cur_pair == old_pair:
            s[1], s[2] = new_pair
            stats['ctb_name_changed'] += 1
        elif cur_pair != new_pair:
            raise ValueError(f'CTB {sid} unexpected name pair={cur_pair!r}')

    # 15. KMB-family route label fixes (D3-3b: routeNo/bound/serviceType only)
    stats['kmb_route_relabels_changed'] = 0
    for spec in cfg.get('kmb_route_relabels', []):
        op_req = spec['op']
        gtfs_id = spec['gtfs_id']
        orig_zh = spec['orig_zh']
        dest_zh = spec['dest_zh']
        old_key = (spec['old_route'], spec['old_bound'], str(spec['old_st']))
        new_key = (spec['new_route'], spec['new_bound'], str(spec['new_st']))
        matches = [
            r for r in routes
            if len(r) > 9 and r[0] == op_req and r[9] == gtfs_id
            and r[4] == orig_zh and r[5] == dest_zh
        ]
        if len(matches) != 1:
            raise ValueError(
                f'Expected 1 row for kmb_route_relabel op={op_req} gtfs={gtfs_id} '
                f'{orig_zh!r}->{dest_zh!r}, found {len(matches)}'
            )
        r = matches[0]
        cur_key = (r[1], r[2], str(r[3]))
        if cur_key == old_key:
            r[1], r[2], r[3] = new_key
            stats['kmb_route_relabels_changed'] += 1
        elif cur_key != new_key:
            raise ValueError(
                f'Unexpected key for kmb_route_relabel gtfs={gtfs_id}: '
                f'got {cur_key!r}, expected {old_key!r} or {new_key!r}'
            )

    if report is not None:
        report.update(stats)
    return db_dict


def main() -> int:
    parser = argparse.ArgumentParser(description='Apply C-7 overrides to hk_transit_db.bin')
    parser.add_argument('input_bin', type=Path, help='Input gzipped JSON DB (.bin)')
    parser.add_argument('output_bin', type=Path, help='Output gzipped JSON DB (.bin)')
    args = parser.parse_args()

    db = json.loads(gzip.decompress(args.input_bin.read_bytes()).decode('utf-8'))
    report: dict[str, Any] = {}
    apply_overrides(db, report=report)
    write_deterministic_bin(db, args.output_bin)
    print(json.dumps(report, ensure_ascii=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
