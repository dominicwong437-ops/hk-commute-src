#!/usr/bin/env python3
"""Generate static KMB-to-CTB stop map for opCode 5 (joint KMB+CTB) routes."""

import argparse
import gzip
import hashlib
import json
import math
from collections import defaultdict


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(65536), b''):
            h.update(chunk)
    return h.hexdigest()


def haversine_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lng2 - lng1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a))


def build_map(db_path: str, upstream_path: str, out_path: str) -> None:
    db_sha = sha256_file(db_path)
    upstream_sha = sha256_file(upstream_path)

    with open(db_path, 'rb') as f:
        db = json.loads(gzip.decompress(f.read()))
    with open(upstream_path, 'r', encoding='utf-8') as f:
        hb = json.load(f)

    db_stops = db['stops']
    db_stop_ids = {s[0] for s in db_stops}
    hb_routes = hb['routeList']
    hb_stops = hb['stopList']

    hb_by_key = defaultdict(list)
    for _, v in sorted(hb_routes.items(), key=lambda kv: kv[0]):
        co = set(v.get('co') or [])
        if 'kmb' in co and 'ctb' in co:
            route_no = str(v.get('route') or '')
            primary_co = 'kmb' if 'kmb' in (v.get('stops') or {}) else (v.get('co') or [''])[0]
            bound_map = v.get('bound') or {}
            bound = str(bound_map.get(primary_co) or bound_map.get((v.get('co') or [''])[0]) or 'O')
            service_type = str(v.get('serviceType') or '1')
            gtfs_id = str(v.get('gtfsId') or '')
            skey = (5, route_no, bound, service_type, gtfs_id)
            hb_by_key[skey].append(v)

    op5_rows = [r for r in db['routes'] if r[0] == 5]

    row_excluded = defaultdict(int)
    included_rows = 0
    bad_keys_from_excluded_rows = set()
    included_row_data = []

    for r in op5_rows:
        route_no = str(r[1])
        db_bound = str(r[2])
        skey = (5, route_no, db_bound, str(r[3]), str(r[9] or ''))
        cands = hb_by_key.get(skey, [])
        db_kmb_ids = [db_stops[idx][0] for idx in r[7]]

        def mark_row_bad():
            for ks in db_kmb_ids:
                bad_keys_from_excluded_rows.add(f'{route_no}|{db_bound}|{ks}')

        if len(cands) == 0:
            row_excluded['unmatched'] += 1
            mark_row_bad()
            continue
        if len(cands) > 1:
            row_excluded['ambiguous'] += 1
            mark_row_bad()
            continue

        v = cands[0]
        stops_map = v.get('stops') or {}
        kmb_list = [str(x) for x in (stops_map.get('kmb') or [])]
        ctb_list = [str(x) for x in (stops_map.get('ctb') or [])]

        if len(kmb_list) == 0 or len(ctb_list) == 0:
            row_excluded['empty_stops'] += 1
            mark_row_bad()
            continue
        if len(kmb_list) != len(ctb_list):
            row_excluded['length_mismatch'] += 1
            mark_row_bad()
            continue
        if db_kmb_ids != kmb_list:
            row_excluded['kmb_stop_sequence_mismatch'] += 1
            mark_row_bad()
            continue

        ctb_bound = str((v.get('bound') or {}).get('ctb') or '')
        if ctb_bound not in ('O', 'I'):
            row_excluded['invalid_ctb_bound'] += 1
            mark_row_bad()
            continue

        included_rows += 1
        included_row_data.append((route_no, db_bound, ctb_bound, kmb_list, ctb_list))

    pairs_considered = 0
    pair_excluded = defaultdict(int)
    key_candidates = defaultdict(set)

    for route_no, db_bound, ctb_bound, kmb_list, ctb_list in included_row_data:
        for ks, cs in zip(kmb_list, ctb_list):
            pairs_considered += 1
            kloc = (hb_stops.get(ks) or {}).get('location') or {}
            cloc = (hb_stops.get(cs) or {}).get('location') or {}
            klat, klng = kloc.get('lat'), kloc.get('lng')
            clat, clng = cloc.get('lat'), cloc.get('lng')
            if klat is None or klng is None or clat is None or clng is None:
                pair_excluded['missing_coords'] += 1
                continue
            d = haversine_m(float(klat), float(klng), float(clat), float(clng))
            if d > 120.0:
                pair_excluded['distance_gt_120m'] += 1
                continue
            key = f'{route_no}|{db_bound}|{ks}'
            key_candidates[key].add((cs, ctb_bound))

    final_map = {}
    dropped_conflict = 0
    dropped_excluded_row_disagree = 0
    for key in sorted(key_candidates.keys()):
        if key in bad_keys_from_excluded_rows:
            dropped_excluded_row_disagree += 1
            continue
        vals = key_candidates[key]
        if len(vals) > 1:
            dropped_conflict += 1
            continue
        cs, cb = next(iter(vals))
        final_map[key] = [cs, cb]

    out_obj = {
        'dbSha256': db_sha,
        'map': final_map,
        'upstreamSha256': upstream_sha,
    }
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(out_obj, f, sort_keys=True, separators=(',', ':'), ensure_ascii=False)

    distinct_ctb = {v[0] for v in final_map.values()}
    absent_ctb = {cid for cid in distinct_ctb if cid not in db_stop_ids}

    print(f'rows_total={len(op5_rows)} rows_included={included_rows} rows_excluded={dict(row_excluded)}')
    print(f'pairs_considered={pairs_considered} pair_excluded={dict(pair_excluded)} dropped_conflict={dropped_conflict} dropped_excluded_row_disagree={dropped_excluded_row_disagree} final_key_count={len(final_map)}')
    print(f'distinct_ctb_ids={len(distinct_ctb)} absent_from_db_stops={len(absent_ctb)}')


def main() -> None:
    parser = argparse.ArgumentParser(description='Build static KMB-to-CTB stop map for opCode 5 routes.')
    parser.add_argument('db_path')
    parser.add_argument('upstream_path')
    parser.add_argument('out_path')
    args = parser.parse_args()
    build_map(args.db_path, args.upstream_path, args.out_path)


if __name__ == '__main__':
    main()
