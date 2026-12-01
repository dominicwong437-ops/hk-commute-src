#!/usr/bin/env python3
"""Compare two hk_transit_db.bin files on route/stop counts, keys, fields, and kmbBbi."""

from __future__ import annotations

import argparse
import gzip
import json
from collections import Counter
from pathlib import Path
from typing import Any


def stable_route_key(r: list[Any]) -> tuple[int, str, str, str, str]:
    return (int(r[0]), str(r[1]), str(r[2]), str(r[3]), str(r[9] or ''))


def compare_bins(old_path: Path, new_path: Path, *, normalize: bool = False) -> dict[str, Any]:
    old = json.loads(gzip.decompress(old_path.read_bytes()))
    new = json.loads(gzip.decompress(new_path.read_bytes()))

    old_stops = old['stops']
    new_stops = new['stops']
    old_routes = old['routes']
    new_routes = new['routes']

    old_by_key = {stable_route_key(r): r for r in old_routes}
    new_by_key = {stable_route_key(r): r for r in new_routes}

    only_old = sorted(set(old_by_key) - set(new_by_key))
    only_new = sorted(set(new_by_key) - set(old_by_key))
    common = sorted(set(old_by_key) & set(new_by_key))

    field_names = [
        'origZh',
        'destZh',
        'jtMin',
        'stopIds',
        'fares',
        'schedules',
    ]
    mismatches: Counter[str] = Counter()
    fare_digits = 1 if normalize else 2
    for k in common:
        ro = old_by_key[k]
        rn = new_by_key[k]
        if ro[4] != rn[4]:
            mismatches['origZh'] += 1
        if ro[5] != rn[5]:
            mismatches['destZh'] += 1
        if ro[6] != rn[6]:
            mismatches['jtMin'] += 1
        old_sids = [old_stops[i][0] for i in ro[7]]
        new_sids = [new_stops[i][0] for i in rn[7]]
        if old_sids != new_sids:
            mismatches['stopIds'] += 1
        if [round(float(x), fare_digits) for x in ro[8]] != [round(float(x), fare_digits) for x in rn[8]]:
            mismatches['fares'] += 1
        old_sched = [list(iv[:3]) for iv in (ro[10] if len(ro) > 10 else [])]
        new_sched = [list(iv[:3]) for iv in (rn[10] if len(rn) > 10 else [])]
        if normalize:
            old_sched.sort()
            new_sched.sort()
        if old_sched != new_sched:
            mismatches['schedules'] += 1

    # Check kmbBbi rule preservation by stable key
    old_bbi_pairs: dict[tuple[tuple[int, str, str, str, str], tuple[int, str, str, str, str]], str] = {}
    for rk_str, partners in old.get('kmbBbi', {}).items():
        rk = stable_route_key(old_routes[int(rk_str)])
        for pk_str, rule in partners.items():
            pk = stable_route_key(old_routes[int(pk_str)])
            old_bbi_pairs[(rk, pk)] = rule

    new_bbi_pairs: dict[tuple[tuple[int, str, str, str, str], tuple[int, str, str, str, str]], str] = {}
    for rk_str, partners in new.get('kmbBbi', {}).items():
        rk = stable_route_key(new_routes[int(rk_str)])
        for pk_str, rule in partners.items():
            pk = stable_route_key(new_routes[int(pk_str)])
            new_bbi_pairs[(rk, pk)] = rule

    unmapped_bbi = sum(1 for pair in old_bbi_pairs if pair not in new_bbi_pairs)

    return {
        'normalized': normalize,
        'old_routes': len(old_routes),
        'new_routes': len(new_routes),
        'old_stops': len(old_stops),
        'new_stops': len(new_stops),
        'common_routes': len(common),
        'only_old_count': len(only_old),
        'only_new_count': len(only_new),
        'only_old_sample': only_old[:8],
        'only_new_sample': only_new[:8],
        'mismatch_rates': {
            f: f'{mismatches[f]}/{len(common)} ({(mismatches[f] * 100 / len(common)):.2f}%)'
            for f in field_names
        } if common else {},
        'old_bbi_rules': len(old_bbi_pairs),
        'new_bbi_rules': len(new_bbi_pairs),
        'unmapped_bbi_rules': unmapped_bbi,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description='Compare two hk_transit_db.bin files')
    parser.add_argument('old_bin', help='Baseline .bin')
    parser.add_argument('new_bin', help='New .bin')
    parser.add_argument('--normalize', action='store_true', help='Sort schedules and round fares to 0.1')
    args = parser.parse_args()

    res = compare_bins(Path(args.old_bin), Path(args.new_bin), normalize=args.normalize)
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
