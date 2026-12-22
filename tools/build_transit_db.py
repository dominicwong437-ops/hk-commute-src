#!/usr/bin/env python3
"""Stage-1 deterministic builder for hk_transit_db.bin (no headway yet).

Inputs:
  - /tmp/routeFareList.min.json (downloaded from hkbus if missing)
  - assets/hk_transit_db.bin (source for mtrFares, kmbBbi, holidays, tram/extra
    ferry/non-hkbus routes, and jtMin fallback)

Output:
  - --out <path> (default: /tmp/hk_transit_db.new.bin; refuses assets/)
"""

from __future__ import annotations

import argparse
import gzip
import json
import os
import statistics
import sys
import urllib.request
from pathlib import Path
from typing import Any

try:
    from apply_fare_fixes import FARE_UPDATES
except ImportError:
    from tools.apply_fare_fixes import FARE_UPDATES

try:
    from db_overrides_c7 import apply_overrides as apply_c7_overrides
except ImportError:
    from tools.db_overrides_c7 import apply_overrides as apply_c7_overrides

HKBUS_URL = 'https://hkbus.github.io/hk-bus-crawling/routeFareList.min.json'

# Known LWB route prefixes/exact numbers when hkbus lists co=['kmb']
LWB_EXACT = frozenset({'R8', 'R33', 'R42', 'S1', 'S64', 'S64C', 'S64P', 'S64X', 'S65', 'X33', 'X36', 'X40', 'X43', 'X47'})

OP_STOP_MASK = {
    0: 1,     # kmb
    1: 2,     # ctb
    2: 4,     # mtr
    3: 8,     # lwb
    4: 16,    # gmb
    5: 3,     # kmbCtb -> kmb | ctb
    6: 32,    # lrt
    7: 64,    # mtrBus
    8: 128,   # nlb
    9: 256,   # starFerry
    10: 512,  # ferry
    11: 1024, # tram
}


def stable_route_key(r: list[Any]) -> tuple[int, str, str, str, str]:
    """Stable identity key: (opCode, routeNo, bound, serviceType, gtfsId)."""
    return (int(r[0]), str(r[1]), str(r[2]), str(r[3]), str(r[9] or ''))


def _is_lwb_route(route_no: str, base_lwb_routes: set[str]) -> bool:
    if route_no in base_lwb_routes:
        return True
    if route_no in LWB_EXACT:
        return True
    if route_no.startswith(('A3', 'A4', 'E3', 'E4', 'NA3', 'NA4')):
        return True
    return False


def _map_co_to_opcode(co: list[str], route_no: str, base_lwb_routes: set[str]) -> int | None:
    co_set = set(co)
    if co_set == {'kmb', 'ctb'}:
        return 5
    if co_set == {'kmb'}:
        return 3 if _is_lwb_route(route_no, base_lwb_routes) else 0
    if co_set == {'ctb'}:
        return 1
    if co_set == {'mtr'}:
        return 2
    if co_set == {'gmb'}:
        return 4
    if co_set == {'lightRail'}:
        return 6
    if co_set == {'lrtfeeder'}:
        return 7
    if co_set == {'nlb'}:
        return 8
    if co_set <= {'sunferry', 'fortuneferry', 'hkkf'} and co_set:
        return 10
    return None


def _parse_hhmm(hhmm: str) -> int | None:
    s = str(hhmm).strip().replace(':', '')
    if len(s) != 4 or not s.isdigit():
        return None
    return int(s[:2]) * 60 + int(s[2:])


def _day_mask_from_service(days: list[Any]) -> int:
    mask = 0
    for i, flag in enumerate(days[:7]):
        if str(flag) == '1':
            mask |= 1 << i
    return mask


def _parse_headway_min(raw: Any) -> int | None:
    if raw is None or raw == '':
        return None
    try:
        secs = float(raw)
    except (TypeError, ValueError):
        return None
    if secs <= 0:
        return None
    return max(1, round(secs / 60))


def _schedules_from_freq(
    freq: Any,
    service_day_map: dict[str, list[Any]],
    *,
    merge_gap_min: int = 45,
    include_headway: bool = True,
) -> list[list[Any]]:
    if not isinstance(freq, dict):
        return []
    freq_by_mask: dict[int, list[tuple[int, int, int | None]]] = {}
    explicit_by_mask: dict[int, list[int]] = {}
    for svc_id in sorted(freq.keys(), key=str):
        windows = freq[svc_id]
        if not isinstance(windows, dict) or not windows:
            continue
        days = service_day_map.get(str(svc_id))
        if not isinstance(days, list):
            continue
        day_mask = _day_mask_from_service(days)
        if day_mask == 0:
            continue
        for start_str, val in windows.items():
            st = _parse_hhmm(start_str)
            if st is None:
                continue
            hw_min: int | None = None
            if isinstance(val, list) and val:
                en = _parse_hhmm(val[0])
                if en is None:
                    en = st + 20
                elif en < st:
                    en += 1440
                if include_headway and len(val) >= 2:
                    hw_min = _parse_headway_min(val[1])
                if include_headway and hw_min is None and en == st:
                    explicit_by_mask.setdefault(day_mask, []).append(st)
                else:
                    freq_by_mask.setdefault(day_mask, []).append((st, en, hw_min))
            elif include_headway:
                explicit_by_mask.setdefault(day_mask, []).append(st)
            else:
                freq_by_mask.setdefault(day_mask, []).append((st, st + 20, None))

    out: list[list[Any]] = []
    all_masks = sorted(set(freq_by_mask.keys()) | set(explicit_by_mask.keys()))
    for dm in all_masks:
        segs = sorted(set(freq_by_mask.get(dm, ())), key=lambda s: (s[0], s[1]))
        merged: list[list[Any]] = []
        for st, en, hw_min in segs:
            if not merged:
                merged.append([st, en, hw_min])
                continue
            prev = merged[-1]
            if not include_headway:
                if st <= prev[1] + merge_gap_min:
                    if en > prev[1]:
                        prev[1] = en
                else:
                    merged.append([st, en, None])
            else:
                # Preserve distinct headway bands and positive gaps; only merge
                # abutting/overlapping intervals with the exact same headway.
                if hw_min is not None and prev[2] == hw_min and st <= prev[1]:
                    if en > prev[1]:
                        prev[1] = en
                elif hw_min is None and prev[2] is None and st <= prev[1] + merge_gap_min:
                    if en > prev[1]:
                        prev[1] = en
                else:
                    merged.append([st, en, hw_min])
        for st, en, hw_min in merged:
            if include_headway and hw_min is not None:
                out.append([dm, st, en, hw_min])
            else:
                out.append([dm, st, en])

        deps = sorted(set(explicit_by_mask.get(dm, ())))
        if deps:
            clusters: list[list[int]] = []
            for d in deps:
                if not clusters or d - clusters[-1][-1] > 60:
                    clusters.append([d])
                else:
                    clusters[-1].append(d)
            for cl in clusters:
                if len(cl) == 1:
                    out.append([dm, cl[0], cl[0], None, cl])
                else:
                    gaps = [cl[i + 1] - cl[i] for i in range(len(cl) - 1)]
                    avg_hw = max(1, round(sum(gaps) / len(gaps)))
                    out.append([dm, cl[0], cl[-1], avg_hw, cl])

    out.sort(key=lambda iv: (iv[0], iv[1], iv[2]))
    return out


ZERO_FARE_ALLOWLIST = frozenset({
    # Free cemetery / mall shuttle routes
    (8, '34S', 'O', '5', '71'),
    (8, '7S', 'O', '5', '70'),
    (8, '7S', 'O', '5', '72'),
    (4, '15A', 'O', '2', '2006612'),
    (4, '15A', 'I', '3', '2006612'),
    # Unpriced hkbus-only special variants with no base .bin match
    (6, '506P*', 'O', '1', ''),
    (6, '507P*', 'O', '1', ''),
    (6, '610P*', 'O', '1', ''),
    (6, '720*', 'O', '1', ''),
    (6, '751*', 'O', '1', ''),
    (10, 'KF4', 'O', '1', ''),
    (10, 'KF4', 'I', '1', ''),
})


KAITO_SKIP_IDS = frozenset({'kaito_singwai_shataukok_kato'})

# Match DbRoute.isOperatingAt bitmask: bit 0 = Sun/PH, bit 1..6 = Mon..Sat
KAITO_DAY_TYPE_MASKS: dict[str, int] = {
    'weekday': (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 5),
    'tue_thu': (1 << 2) | (1 << 4),
    'saturday': 1 << 6,
    'sunday_holiday': 1 << 0,
    'sun_hol': 1 << 0,
    'saturday_sunday_holiday': (1 << 0) | (1 << 6),
    'sat_sun_hol': (1 << 0) | (1 << 6),
    'wed_to_mon_and_holiday': 127 & ~(1 << 2),
    'monday_to_saturday': 127 & ~(1 << 0),
    'daily': 127,
}


def kaito_day_mask(day_type: str) -> int:
    key = day_type.strip().lower()
    if key not in KAITO_DAY_TYPE_MASKS:
        raise ValueError(f'Unknown kaito dayType: {day_type!r}')
    return KAITO_DAY_TYPE_MASKS[key]


def _kaito_bound_schedules(departures: list[dict[str, Any]]) -> list[list[Any]]:
    intervals: list[list[Any]] = []
    for dep in departures:
        mask = kaito_day_mask(str(dep.get('dayType') or ''))
        mins = sorted({
            m
            for t in (dep.get('times') or [])
            for m in [_parse_hhmm(str(t))]
            if m is not None
        })
        if not mins:
            continue
        if len(mins) >= 2:
            gaps = [mins[i + 1] - mins[i] for i in range(len(mins) - 1)]
            hw = max(1, round(statistics.median(gaps)))
            intervals.append([mask, mins[0], mins[-1], hw, mins])
        else:
            # Omit headwayMin when only 1 departure; keep sorted explicit minutes at iv[4]
            intervals.append([mask, mins[0], mins[0], None, mins])
    intervals.sort(key=lambda iv: (iv[0], iv[1], iv[2]))
    return intervals


def _kaito_bound_fare(fares: list[dict[str, Any]]) -> float:
    single_cands: list[tuple[int, float]] = []
    priority = {
        'weekday': 0,
        'monday_to_saturday': 1,
        'daily': 2,
        'saturday_sunday_holiday': 3,
        'sunday_holiday': 4,
    }
    for f in fares:
        cls = str(f.get('class') or '').lower()
        if 'resident' in cls:
            continue
        if cls in ('single_standard', 'single_inbound_only', 'single'):
            dt = str(f.get('dayType') or 'daily').lower()
            adult = float(f.get('adult') or 0.0)
            if adult > 0:
                single_cands.append((priority.get(dt, 9), adult))
    if single_cands:
        single_cands.sort(key=lambda x: x[0])
        return round(single_cands[0][1], 1)
    # Round-trip-only or ambiguous fare -> 0.0 (app renders 車資待定)
    return 0.0


def find_disallowed_zero_fare_routes(
    routes: list[list[Any]],
    *,
    extra_allowlist: frozenset[tuple[int, str, str, str, str]] | set[tuple[int, str, str, str, str]] = frozenset(),
) -> list[tuple[int, str, str, str, str]]:
    """Returns stable keys of routes ending with all-zero/empty fares not in allowlist."""
    bad: list[tuple[int, str, str, str, str]] = []
    for r in routes:
        op_code = int(r[0])
        if op_code == 2:
            # MTR uses mtrFares OD matrix; r[8] is intentionally [].
            continue
        fares = r[8]
        if not fares or all(float(x) == 0.0 for x in fares):
            key = stable_route_key(r)
            if key not in ZERO_FARE_ALLOWLIST and key not in extra_allowlist:
                bad.append(key)
    return bad


# Missing-only official fare fallbacks keyed by (op_code, route_no).
# Applied only after zero-fare repairs when ALL fares are still 0.0/missing.
MISSING_FARE_FALLBACKS: dict[tuple[int, str], float] = {
    (7, 'K66A'): 5.1,  # MTR Bus K66A (Long Ping - Tai Tong Shan Rd), MTR official website 2026-12-22
}


def _normalize_fares(
    raw_fares: Any,
    stop_count: int,
    *,
    op_code: int = 0,
    route_no: str = '',
    gtfs_id: str = '',
    bound: str = '',
    base_route: list[Any] | None = None,
) -> tuple[list[float], str | None]:
    if stop_count <= 0:
        return [], None
    has_raw = isinstance(raw_fares, list) and len(raw_fares) > 0
    if op_code == 2 and not has_raw:
        # MTR routes store fares in mtrFares OD table, keeping r[8] = [].
        return [], None

    fares: list[float] = []
    if has_raw:
        for f in raw_fares:
            try:
                fares.append(round(float(f), 2))
            except (TypeError, ValueError):
                fares.append(0.0)
    if not fares:
        fares = [0.0] * stop_count
    while len(fares) < stop_count:
        fares.append(fares[-1])
    fares = fares[:stop_count]

    # Repair step: ONLY when a value is 0.0 / empty
    if any(f == 0.0 for f in fares):
        # Priority 1: base .bin fare for the same stable route key (same stop count)
        if base_route is not None and len(base_route[7]) == stop_count:
            base_fares = base_route[8] or []
            if len(base_fares) == stop_count:
                for i, f in enumerate(fares):
                    if f == 0.0 and float(base_fares[i]) > 0.0:
                        fares[i] = round(float(base_fares[i]), 2)
            elif len(base_fares) == 1 and float(base_fares[0]) > 0.0:
                bf = round(float(base_fares[0]), 2)
                for i, f in enumerate(fares):
                    if f == 0.0:
                        fares[i] = bf

        # Priority 2: forward-fill non-zero fare within route
        last_nz = 0.0
        for i, f in enumerate(fares):
            if f > 0.0:
                last_nz = f
            elif last_nz > 0.0:
                fares[i] = last_nz

        # Priority 3: missing-only official fallback keyed by (op_code, route_no)
        if all(f == 0.0 for f in fares):
            fallback = MISSING_FARE_FALLBACKS.get((op_code, _norm_route_no(route_no)))
            if fallback is not None:
                fares = [fallback] * stop_count

    fixed = FARE_UPDATES.get((gtfs_id, bound))
    if fixed is not None:
        cur_max = max(fares)
        if abs(cur_max - fixed) > 0.001:
            fares = [fixed if abs(x - cur_max) < 0.001 else x for x in fares]
            if max(fares) < fixed:
                fares[0] = fixed

    warning_reason: str | None = None
    if any(f == 0.0 for f in fares):
        if base_route is None and not has_raw:
            warning_reason = 'new_route_no_base_no_data'
        elif base_route is None:
            warning_reason = 'new_route_zero_fare'
        else:
            warning_reason = 'unresolved_zero_fare'

    if len(set(fares)) == 1:
        return [fares[0]], warning_reason
    return fares, warning_reason


def _norm_route_no(route_no: str) -> str:
    return str(route_no).strip().rstrip('*')


def _norm_stop_id_for_overlap(op_code: int, stop_id: str) -> str:
    s = str(stop_id)
    if op_code == 8 and s.startswith('NLB_'):
        return s[4:]
    if op_code == 10 and s.startswith('FERRY_'):
        return s[6:]
    if op_code == 6 and s.startswith('LR') and s[2:].isdigit():
        return f'LR{int(s[2:])}'
    return s


def remap_kmb_bbi(
    old_kmb_bbi: dict[str, dict[str, str]],
    old_routes: list[list[Any]],
    new_routes: list[list[Any]],
    *,
    in_place_indices: set[int] | None = None,
) -> tuple[dict[str, dict[str, str]], int]:
    """Remaps kmbBbi route indices via stable route keys. Returns (remapped, unmapped_count)."""
    old_idx_to_key = {i: stable_route_key(r) for i, r in enumerate(old_routes)}
    new_key_to_idx: dict[tuple[int, str, str, str, str], int] = {}
    new_fallback_to_idx: dict[tuple[int, str, str, str], int] = {}
    for i, r in enumerate(new_routes):
        k = stable_route_key(r)
        new_key_to_idx.setdefault(k, i)
        new_fallback_to_idx.setdefault((k[0], k[1], k[2], k[3]), i)

    def resolve_new_idx(old_idx_str: str) -> int | None:
        try:
            old_idx = int(old_idx_str)
        except ValueError:
            return None
        if in_place_indices is not None and old_idx in in_place_indices and 0 <= old_idx < len(new_routes):
            return old_idx
        key = old_idx_to_key.get(old_idx)
        if key is None:
            return None
        if key in new_key_to_idx:
            return new_key_to_idx[key]
        return new_fallback_to_idx.get((key[0], key[1], key[2], key[3]))

    remapped: dict[str, dict[str, str]] = {}
    unmapped = 0
    for old_r_str, partners in old_kmb_bbi.items():
        new_r = resolve_new_idx(old_r_str)
        if new_r is None:
            unmapped += len(partners)
            continue
        new_partners: dict[str, str] = {}
        for old_p_str, rule in partners.items():
            new_p = resolve_new_idx(old_p_str)
            if new_p is None:
                unmapped += 1
                continue
            new_partners[str(new_p)] = rule
        if new_partners:
            remapped[str(new_r)] = new_partners
    return remapped, unmapped


def verify_prefix_identity(
    base: dict[str, Any],
    out: dict[str, Any],
    fallback_key_map: dict[int, tuple[tuple[int, str, str, str, str], tuple[int, str, str, str, str]]] | None = None,
) -> None:
    """Fails if any base stop or route index maps to an unexpected/reordered key in out."""
    base_stops = base.get('stops') or []
    out_stops = out.get('stops') or []
    if len(out_stops) < len(base_stops):
        raise ValueError(
            f'Stop prefix truncated: base={len(base_stops)}, out={len(out_stops)}',
        )
    for idx, bs in enumerate(base_stops):
        out_sid = str(out_stops[idx][0])
        base_sid = str(bs[0])
        if out_sid != base_sid:
            raise ValueError(
                f'Stop prefix identity mismatch at idx {idx}: '
                f'base={base_sid!r} != out={out_sid!r}',
            )

    base_routes = base.get('routes') or []
    out_routes = out.get('routes') or []
    if len(out_routes) < len(base_routes):
        raise ValueError(
            f'Route prefix truncated: base={len(base_routes)}, out={len(out_routes)}',
        )
    for idx, br in enumerate(base_routes):
        out_key = stable_route_key(out_routes[idx])
        base_key = stable_route_key(br)
        if out_key == base_key:
            continue
        if fallback_key_map is not None and idx in fallback_key_map:
            fb_old_key, fb_new_key = fallback_key_map[idx]
            if (
                fb_old_key == base_key
                and fb_new_key == out_key
                and fb_old_key[0] == fb_new_key[0]
                and _norm_route_no(fb_old_key[1]) == _norm_route_no(fb_new_key[1])
            ):
                continue
        raise ValueError(
            f'Route prefix identity mismatch at idx {idx}: '
            f'base={base_key!r} != out={out_key!r}',
        )


def _compact_fare_list(fares: list[float]) -> list[float]:
    if not fares:
        return []
    rounded = [round(float(x), 1) for x in fares]
    if len(set(rounded)) == 1:
        return [rounded[0]]
    return rounded


def _attach_nlb_holiday_fares(
    final_routes: list[list[Any]],
    final_stops: list[list[Any]],
    nlb_holiday_data: dict[str, Any],
) -> int:
    """Attaches additive r[11] holidayFares to op=8 NLB routes from official NLB data."""
    by_no: dict[str, list[dict[str, Any]]] = {}
    for entry in nlb_holiday_data.get('routes') or []:
        rno = str(entry.get('routeNo') or '').strip()
        stops = entry.get('stops') or []
        if not rno or not stops:
            continue
        if not any(
            float(s.get('fareHoliday') or 0) > 0.05
            and abs(float(s.get('fareHoliday') or 0) - float(s.get('fare') or 0)) > 0.05
            for s in stops
        ):
            continue
        by_no.setdefault(rno, []).append(entry)

    updated = 0
    for rec in final_routes:
        if int(rec[0]) != 8:
            continue
        rno = str(rec[1]).strip()
        stop_indices = rec[7]
        raw_fares = [round(float(x), 1) for x in (rec[8] or [])]
        if not stop_indices or not raw_fares or max(raw_fares, default=0.0) <= 0.0:
            continue
        cands = by_no.get(rno)
        if not cands:
            continue

        orig = str(rec[4]).strip()
        dest = str(rec[5]).strip()
        db_snames = [
            str(final_stops[si][1]).strip() if 0 <= si < len(final_stops) else ''
            for si in stop_indices
        ]
        # Expand compacted base fares along stop sequence if length 1
        wk_fares = (
            [raw_fares[0]] * len(db_snames)
            if len(raw_fares) == 1
            else (
                raw_fares
                if len(raw_fares) == len(db_snames)
                else (raw_fares + [raw_fares[-1]] * (len(db_snames) - len(raw_fares)))[:len(db_snames)]
            )
        )

        best_entry = max(
            cands,
            key=lambda item: (
                (100 if len(item['stops']) == len(db_snames) else 0)
                + (25 if len(str(item.get('routeNameC', '')).split('>')) == 2 and str(item['routeNameC']).split('>')[0].strip()[:2] == orig[:2] else 0)
                + (25 if len(str(item.get('routeNameC', '')).split('>')) == 2 and str(item['routeNameC']).split('>')[1].strip()[:2] == dest[:2] else 0)
                + sum(1 for sn in db_snames if sn in {str(s.get('stopName') or '').strip() for s in item['stops']})
            ),
        )
        astops = best_entry['stops']
        if len(astops) == len(db_snames) and all(
            db_snames[k][:2] == str(astops[k].get('stopName') or '').strip()[:2]
            for k in range(len(db_snames))
        ):
            hol_fares = [round(float(s.get('fareHoliday') or 0), 1) for s in astops]
        else:
            name_wk_to_hol: dict[tuple[str, float], float] = {}
            wk_to_hol: dict[float, float] = {}
            name_to_hol: dict[str, float] = {}
            for s in astops:
                sn = str(s.get('stopName') or '').strip()
                wf = round(float(s.get('fare') or 0), 1)
                hf = round(float(s.get('fareHoliday') or 0), 1)
                if hf > 0:
                    name_to_hol.setdefault(sn, hf)
                    if wf > 0:
                        name_wk_to_hol[(sn, wf)] = hf
                        wk_to_hol.setdefault(wf, hf)
            hol_fares = [
                name_wk_to_hol.get((sn, wf))
                or wk_to_hol.get(wf)
                or name_to_hol.get(sn)
                or 0.0
                for sn, wf in zip(db_snames, wk_fares)
            ]

        if hol_fares and hol_fares[-1] <= 0.0:
            hol_fares[-1] = hol_fares[0] if wk_fares[-1] > 0.0 else 0.0

        if any(h <= 0.0 for h in hol_fares[:-1]):
            continue
        if not any(abs(h - w) > 0.05 for h, w in zip(hol_fares, wk_fares)):
            continue

        compact_hol = _compact_fare_list(hol_fares)
        while len(rec) < 11:
            rec.append([])
        if len(rec) == 11:
            rec.append(compact_hol)
        else:
            rec[11] = compact_hol
        updated += 1
    return updated


def build_db(
    hb: dict[str, Any],
    base: dict[str, Any],
    *,
    include_headway: bool = True,
    kaito_data: dict[str, Any] | None = None,
    nlb_holiday_data: dict[str, Any] | None = None,
    official_ferry_timetables: dict[str, Any] | None = None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Builds the index-stable hk_transit_db dict from hkbus JSON + base .bin."""
    base_stops = base['stops']
    base_routes = base['routes']
    base_lwb_routes = {str(r[1]) for r in base_routes if int(r[0]) == 3}

    base_indices_by_key: dict[tuple[int, str, str, str, str], list[int]] = {}
    base_by_4key: dict[tuple[int, str, str, str], list[Any]] = {}
    base_norm_stop_sets: list[set[str]] = []
    for idx, r in enumerate(base_routes):
        base_indices_by_key.setdefault(stable_route_key(r), []).append(idx)
        base_by_4key.setdefault((int(r[0]), str(r[1]), str(r[2]), str(r[3])), r)
        op_i = int(r[0])
        base_norm_stop_sets.append({
            _norm_stop_id_for_overlap(op_i, str(base_stops[s_idx][0]))
            for s_idx in r[7]
            if 0 <= s_idx < len(base_stops)
        })

    hb_stops = hb.get('stopList', {})
    hb_sdm = hb.get('serviceDayMap', {})
    hb_routes = hb.get('routeList', {})

    # Collect valid deterministic candidate entries from hkbus
    hb_candidates: list[dict[str, Any]] = []
    seen_keys: set[tuple[int, str, str, str, str]] = set()
    for _, v in sorted(hb_routes.items(), key=lambda kv: kv[0]):
        co = v.get('co') or []
        if not co:
            continue
        route_no = str(v.get('route') or '')
        op_code = _map_co_to_opcode(co, route_no, base_lwb_routes)
        if op_code is None:
            continue

        primary_co = 'kmb' if op_code == 5 and 'kmb' in (v.get('stops') or {}) else co[0]
        stop_ids = [str(s) for s in ((v.get('stops') or {}).get(primary_co) or []) if str(s) in hb_stops]
        if not stop_ids:
            continue

        gtfs_id = str(v.get('gtfsId') or '')
        # Bus/GMB/NLB routes without gtfsId are excluded in hk_transit_db.bin
        if op_code in (0, 1, 3, 4, 5, 8) and not gtfs_id:
            continue

        bound_map = v.get('bound') or {}
        bound = str(bound_map.get(primary_co) or bound_map.get(co[0]) or 'O')
        service_type = str(v.get('serviceType') or '1')
        skey = (op_code, route_no, bound, service_type, gtfs_id)
        if skey in seen_keys:
            continue
        seen_keys.add(skey)

        hb_candidates.append({
            'skey': skey,
            'op_code': op_code,
            'route_no': route_no,
            'norm_route_no': _norm_route_no(route_no),
            'bound': bound,
            'service_type': service_type,
            'gtfs_id': gtfs_id,
            'orig_zh': str((v.get('orig') or {}).get('zh') or ''),
            'dest_zh': str((v.get('dest') or {}).get('zh') or ''),
            'stop_ids': stop_ids,
            'norm_stop_set': {_norm_stop_id_for_overlap(op_code, sid) for sid in stop_ids},
            'raw': v,
        })

    # Ordered one-to-one matching:
    #   Pass 1: primary stable key (op, routeNo, bound, serviceType, gtfsId)
    #   Pass 2 (rule a): op + routeNo(normalized '*') + bound + origZh + destZh
    #   Pass 3 (rule b): op + routeNo(normalized '*') + stop-id overlap >= 70%
    base_to_hb: dict[int, int] = {}
    matched_hb: set[int] = set()
    fallback_key_map: dict[int, tuple[tuple[int, str, str, str, str], tuple[int, str, str, str, str]]] = {}
    fallback_a_by_op: dict[int, int] = {}
    fallback_b_by_op: dict[int, int] = {}

    for hi, cand in enumerate(hb_candidates):
        c_slots = [
            idx for idx in base_indices_by_key.get(cand['skey'], ())
            if idx not in base_to_hb
        ]
        if not c_slots:
            continue
        chosen: int | None = None
        if len(c_slots) == 1:
            chosen = c_slots[0]
        else:
            for idx in c_slots:
                br = base_routes[idx]
                if str(br[4]) == cand['orig_zh'] and str(br[5]) == cand['dest_zh']:
                    chosen = idx
                    break
            if chosen is None:
                for idx in c_slots:
                    if len(base_routes[idx][7]) == len(cand['stop_ids']):
                        chosen = idx
                        break
            if chosen is None:
                chosen = c_slots[0]
        base_to_hb[chosen] = hi
        matched_hb.add(hi)

    # Index unmatched base routes by (op, norm_route_no, bound, orig_zh, dest_zh), (op, gtfsId), and (op, norm_route_no)
    unmatched_by_a_key: dict[tuple[int, str, str, str, str], list[int]] = {}
    unmatched_by_op_gtfs: dict[tuple[int, str], list[int]] = {}
    unmatched_by_op_rno: dict[tuple[int, str], list[int]] = {}
    for idx, br in enumerate(base_routes):
        if idx in base_to_hb:
            continue
        op_i = int(br[0])
        nrno_i = _norm_route_no(str(br[1]))
        gtfs_i = str(br[9] or '')
        unmatched_by_a_key.setdefault(
            (op_i, nrno_i, str(br[2]), str(br[4]), str(br[5])),
            [],
        ).append(idx)
        if gtfs_i:
            unmatched_by_op_gtfs.setdefault((op_i, gtfs_i), []).append(idx)
        unmatched_by_op_rno.setdefault((op_i, nrno_i), []).append(idx)

    fallback_c_by_op: dict[int, int] = {}
    fallback_c_slots: set[int] = set()

    # Pass 2: Fallback (a) op + norm(routeNo) + bound + orig/dest names
    for hi, cand in enumerate(hb_candidates):
        if hi in matched_hb:
            continue
        a_key = (
            cand['op_code'],
            cand['norm_route_no'],
            cand['bound'],
            cand['orig_zh'],
            cand['dest_zh'],
        )
        c_slots = [idx for idx in unmatched_by_a_key.get(a_key, ()) if idx not in base_to_hb]
        if not c_slots:
            continue
        # Prefer exact routeNo, then matching stop count, then lowest base index
        c_slots.sort(
            key=lambda idx: (
                0 if str(base_routes[idx][1]) == cand['route_no'] else 1,
                0 if len(base_routes[idx][7]) == len(cand['stop_ids']) else 1,
                idx,
            )
        )
        chosen = c_slots[0]
        base_to_hb[chosen] = hi
        matched_hb.add(hi)
        fallback_key_map[chosen] = (stable_route_key(base_routes[chosen]), cand['skey'])
        fallback_a_by_op[cand['op_code']] = fallback_a_by_op.get(cand['op_code'], 0) + 1

    # Pass 3: Fallback (c) op + non-empty gtfsId + bound + normalized stop-id overlap >= 70%, ignoring routeNo
    for hi, cand in enumerate(hb_candidates):
        if hi in matched_hb or not cand['gtfs_id']:
            continue
        nset = cand['norm_stop_set']
        src_sids = cand['stop_ids']
        if not nset or not src_sids:
            continue
        op_c = cand['op_code']
        c_bound = cand['bound']
        src_norm_seq = [_norm_stop_id_for_overlap(op_c, s) for s in src_sids]
        q_len = max(1, (len(src_norm_seq) + 3) // 4)
        src_head = set(src_norm_seq[:q_len])
        src_tail = set(src_norm_seq[-q_len:])
        best: tuple[tuple[float, int, int], int] | None = None
        for idx in unmatched_by_op_gtfs.get((op_c, cand['gtfs_id']), ()):
            if idx in base_to_hb:
                continue
            br = base_routes[idx]
            b_bound = str(br[2])
            if b_bound != c_bound:
                continue
            b_stop_indices = [si for si in br[7] if 0 <= si < len(base_stops)]
            if not b_stop_indices:
                continue
            if b_bound in ('', 'O') and c_bound in ('', 'O'):
                b_first = _norm_stop_id_for_overlap(op_c, str(base_stops[b_stop_indices[0]][0]))
                b_last = _norm_stop_id_for_overlap(op_c, str(base_stops[b_stop_indices[-1]][0]))
                if b_first not in src_head or b_last not in src_tail:
                    continue
            bset = base_norm_stop_sets[idx]
            if not bset:
                continue
            ov = len(nset & bset) / max(len(nset), len(bset))
            if ov >= 0.70:
                score = (
                    ov,
                    1 if str(br[4]) == cand['orig_zh'] else 0,
                    -idx,
                )
                if best is None or score > best[0]:
                    best = (score, idx)
        if best is None:
            continue
        chosen = best[1]
        base_to_hb[chosen] = hi
        matched_hb.add(hi)
        fallback_c_slots.add(chosen)
        fallback_key_map[chosen] = (stable_route_key(base_routes[chosen]), cand['skey'])
        fallback_c_by_op[op_c] = fallback_c_by_op.get(op_c, 0) + 1

    # Pass 3b: Fallback (d) op == 10 unique unmatched (gtfsId, bound) on both sides (even 0% stop overlap)
    unmatched_base_op10_gb: dict[tuple[str, str], list[int]] = {}
    for idx, br in enumerate(base_routes):
        if idx in base_to_hb or int(br[0]) != 10:
            continue
        gtfs_i = str(br[9] or '')
        if gtfs_i:
            unmatched_base_op10_gb.setdefault((gtfs_i, str(br[2])), []).append(idx)
    unmatched_hb_op10_gb: dict[tuple[str, str], list[int]] = {}
    for hi, cand in enumerate(hb_candidates):
        if hi in matched_hb or cand['op_code'] != 10 or not cand['gtfs_id']:
            continue
        unmatched_hb_op10_gb.setdefault((cand['gtfs_id'], cand['bound']), []).append(hi)

    fallback_d_by_op: dict[int, int] = {}
    fallback_d_slots: set[int] = set()
    for gb_key, hb_list in sorted(unmatched_hb_op10_gb.items()):
        base_list = unmatched_base_op10_gb.get(gb_key, ())
        if len(hb_list) == 1 and len(base_list) == 1:
            hi = hb_list[0]
            chosen = base_list[0]
            cand = hb_candidates[hi]
            br = base_routes[chosen]
            nset = cand['norm_stop_set']
            bset = base_norm_stop_sets[chosen]
            if str(br[2]) in ('', 'O') and cand['bound'] in ('', 'O') and (nset & bset):
                src_norm_seq = [_norm_stop_id_for_overlap(10, s) for s in cand['stop_ids']]
                b_stop_indices = [si for si in br[7] if 0 <= si < len(base_stops)]
                if src_norm_seq and b_stop_indices:
                    q_len = max(1, (len(src_norm_seq) + 3) // 4)
                    b_first = _norm_stop_id_for_overlap(10, str(base_stops[b_stop_indices[0]][0]))
                    b_last = _norm_stop_id_for_overlap(10, str(base_stops[b_stop_indices[-1]][0]))
                    if b_first not in set(src_norm_seq[:q_len]) or b_last not in set(src_norm_seq[-q_len:]):
                        continue
            base_to_hb[chosen] = hi
            matched_hb.add(hi)
            fallback_d_slots.add(chosen)
            fallback_key_map[chosen] = (stable_route_key(base_routes[chosen]), cand['skey'])
            fallback_d_by_op[10] = fallback_d_by_op.get(10, 0) + 1

    # Pass 4: Fallback (b) op + norm(routeNo) + stop-id overlap >= 70%
    for hi, cand in enumerate(hb_candidates):
        if hi in matched_hb:
            continue
        nset = cand['norm_stop_set']
        if not nset:
            continue
        best_b: tuple[tuple[float, int, int, int], int] | None = None
        for idx in unmatched_by_op_rno.get((cand['op_code'], cand['norm_route_no']), ()):
            if idx in base_to_hb:
                continue
            if cand['bound'] == 'OI' and str(base_routes[idx][2]) != cand['bound']:
                continue
            bset = base_norm_stop_sets[idx]
            if not bset:
                continue
            ov = len(nset & bset) / max(len(nset), len(bset))
            if ov >= 0.70:
                score = (
                    ov,
                    1 if str(base_routes[idx][2]) == cand['bound'] else 0,
                    1 if str(base_routes[idx][1]) == cand['route_no'] else 0,
                    -idx,
                )
                if best_b is None or score > best_b[0]:
                    best_b = (score, idx)
        if best_b is None:
            continue
        chosen = best_b[1]
        base_to_hb[chosen] = hi
        matched_hb.add(hi)
        fallback_key_map[chosen] = (stable_route_key(base_routes[chosen]), cand['skey'])
        fallback_b_by_op[cand['op_code']] = fallback_b_by_op.get(cand['op_code'], 0) + 1

    fare_warnings: list[tuple[tuple[int, str, str, str, str], str]] = []
    new_routes_no_base_no_data = 0

    def _build_route_rec(cand: dict[str, Any], chosen_slot: int | None) -> tuple[list[Any], list[str]]:
        nonlocal new_routes_no_base_no_data
        v = cand['raw']
        base_skey_match = base_routes[chosen_slot] if chosen_slot is not None else None
        is_fallback = chosen_slot is not None and chosen_slot in fallback_key_map
        if is_fallback and base_skey_match is not None:
            op_code = int(base_skey_match[0])
            route_no = str(base_skey_match[1])
            bound = str(base_skey_match[2])
            service_type = str(base_skey_match[3])
            gtfs_id = str(base_skey_match[9] or '')
            skey = stable_route_key(base_skey_match)
        else:
            op_code = cand['op_code']
            route_no = cand['route_no']
            bound = cand['bound']
            service_type = cand['service_type']
            gtfs_id = cand['gtfs_id']
            skey = cand['skey']
        stop_ids = cand['stop_ids']
        orig_zh = cand['orig_zh']
        dest_zh = cand['dest_zh']
        if (
            chosen_slot is not None
            and base_skey_match is not None
            and op_code == 10
            and (
                chosen_slot in fallback_d_slots
                or (
                    chosen_slot in fallback_c_slots
                    and (str(base_skey_match[4]) != orig_zh or str(base_skey_match[5]) != dest_zh)
                )
            )
        ):
            orig_zh = str(base_skey_match[4])
            dest_zh = str(base_skey_match[5])
            base_sids = [str(base_stops[si][0]) for si in base_skey_match[7] if 0 <= si < len(base_stops)]
            if base_sids:
                stop_ids = base_sids

        jt_allow_path = Path(__file__).resolve().parent / 'jt_update_allowlist.json'
        jt_allow_routes: set[str] = set()
        if jt_allow_path.exists():
            jt_allow_data = json.loads(jt_allow_path.read_text(encoding='utf-8'))
            jt_allow_routes = {str(x['routeNo']) for x in jt_allow_data.get('routes', [])}
        base_match = base_skey_match or base_by_4key.get((op_code, route_no, bound, service_type))
        base_sids_for_jt = (
            [str(base_stops[si][0]) for si in base_match[7] if 0 <= si < len(base_stops)]
            if base_match is not None
            else None
        )
        allow_jt_update = (
            (op_code not in (0, 1, 3, 5))
            or (base_match is None)
            or (route_no in jt_allow_routes)
            or (base_sids_for_jt != stop_ids)
        )
        jt_val = v.get('jt')
        if not allow_jt_update and base_match is not None:
            jt_min = int(base_match[6])
        elif isinstance(jt_val, (int, float)) and jt_val > 0:
            jt_min = int(round(jt_val))
        elif isinstance(jt_val, str) and jt_val.isdigit() and int(jt_val) > 0:
            jt_min = int(jt_val)
        elif base_match is not None:
            jt_min = int(base_match[6])
        else:
            jt_min = 0

        fares, fare_warn = _normalize_fares(
            v.get('fares'),
            len(stop_ids),
            op_code=op_code,
            route_no=route_no,
            gtfs_id=cand['gtfs_id'],
            bound=cand['bound'],
            base_route=base_skey_match,
        )
        if fare_warn is not None:
            fare_warnings.append((skey, fare_warn))
            if fare_warn == 'new_route_no_base_no_data':
                new_routes_no_base_no_data += 1
        schedules = _schedules_from_freq(
            v.get('freq'),
            hb_sdm,
            include_headway=include_headway,
        )
        if not schedules and base_match is not None and len(base_match) > 10:
            schedules = [list(iv[:3]) for iv in base_match[10]]

        route_rec = [
            op_code,
            route_no,
            bound,
            service_type,
            orig_zh,
            dest_zh,
            jt_min,
            [],  # stopIndices filled after stop indexing
            fares,
            gtfs_id,
            schedules,
        ]
        if base_skey_match is not None and len(base_skey_match) > 11 and base_skey_match[11]:
            route_rec.append([float(f) for f in base_skey_match[11]])
        return route_rec, stop_ids

    # Keep all base routes at exact original indices; absent/stale routes stay in place
    ordered_routes_tmp: list[tuple[list[Any], list[str]]] = []
    stale_routes_count = 0
    for idx, r in enumerate(base_routes):
        if idx in base_to_hb:
            ordered_routes_tmp.append(_build_route_rec(hb_candidates[base_to_hb[idx]], idx))
            continue
        stale_routes_count += 1
        stop_ids = [str(base_stops[s_idx][0]) for s_idx in r[7] if 0 <= s_idx < len(base_stops)]
        scheds = [list(iv) for iv in r[10]] if len(r) > 10 else []
        route_rec = [
            int(r[0]),
            str(r[1]),
            str(r[2]),
            str(r[3]),
            str(r[4]),
            str(r[5]),
            int(r[6]),
            [],
            [float(f) for f in r[8]],
            str(r[9] or ''),
            scheds,
        ]
        if len(r) > 11 and r[11]:
            route_rec.append([float(f) for f in r[11]])
        ordered_routes_tmp.append((route_rec, stop_ids))

    # Append brand-new routes in deterministic order after the base prefix
    excl_path = Path(__file__).resolve().parent / 'new_route_exclusions.json'
    excluded_new_keys: set[tuple[int, str, str, str, str]] = set()
    if excl_path.exists():
        excl_data = json.loads(excl_path.read_text(encoding='utf-8'))
        for x in excl_data.get('exclusions', []):
            excluded_new_keys.add((
                int(x['opCode']),
                str(x['routeNo']),
                str(x['bound']),
                str(x['serviceType']),
                str(x['gtfsId']),
            ))

    new_routes_tmp = [
        _build_route_rec(cand, None)
        for hi, cand in enumerate(hb_candidates)
        if hi not in matched_hb
        and cand['bound'] != 'OI'
        and cand['skey'] not in excluded_new_keys
    ]
    new_routes_tmp.sort(
        key=lambda item: (
            str(item[0][1]),
            int(item[0][0]),
            str(item[0][2]),
            str(item[0][3]),
            str(item[0][9]),
            str(item[0][4]),
            str(item[0][5]),
        )
    )
    ordered_routes_tmp.extend(new_routes_tmp)

    kaito_skipped: list[str] = []
    kaito_refreshed_indices: set[int] = set()
    kaito_appended_tmp: list[tuple[list[Any], list[str]]] = []
    kaito_stops: dict[str, dict[str, Any]] = {}
    kaito_zero_fare_keys: set[tuple[int, str, str, str, str]] = set()
    if kaito_data is not None:
        op10_by_od: dict[tuple[str, str], list[int]] = {}
        for ri, (rec, sids) in enumerate(ordered_routes_tmp):
            if int(rec[0]) == 10 and len(sids) >= 2:
                op10_by_od.setdefault((sids[0], sids[-1]), []).append(ri)

        for kr in kaito_data.get('routes') or []:
            kid = str(kr.get('id') or '')
            if kid in KAITO_SKIP_IDS:
                kaito_skipped.append(kid)
                continue
            piers_by_id = {
                str(p['id']): p
                for p in (kr.get('piers') or [])
                if p.get('id')
            }
            for b in kr.get('bounds') or []:
                fp = str(b['fromPier'])
                tp = str(b['toPier'])
                kaito_scheds = _kaito_bound_schedules(b.get('departures') or [])
                kaito_fare = _kaito_bound_fare(b.get('fares') or [])
                matched_indices = op10_by_od.get((fp, tp), [])
                dur_min = int(b.get('durationMin') or 0)
                if matched_indices:
                    for ri in matched_indices:
                        rec, _ = ordered_routes_tmp[ri]
                        if dur_min > 0:
                            rec[6] = dur_min
                        rec[10] = [list(iv) for iv in kaito_scheds]
                        has_existing_fare = bool(rec[8]) and any(float(x) > 0.0 for x in rec[8])
                        if not has_existing_fare:
                            if kaito_fare > 0.0:
                                rec[8] = [kaito_fare]
                            else:
                                rec[8] = [0.0]
                                kaito_zero_fare_keys.add(stable_route_key(rec))
                        if ri < len(base_routes) and ri not in base_to_hb and ri not in kaito_refreshed_indices:
                            stale_routes_count -= 1
                        kaito_refreshed_indices.add(ri)
                else:
                    p_from = piers_by_id[fp]
                    p_to = piers_by_id[tp]
                    for sid, pobj in ((fp, p_from), (tp, p_to)):
                        if pobj.get('lat') is not None and pobj.get('lng') is not None:
                            kaito_stops.setdefault(sid, pobj)
                    route_no = f"{p_from['nameZh']}-{p_to['nameZh']}"
                    rec = [
                        10,
                        route_no,
                        str(b.get('bound') or 'O'),
                        '1',
                        str(p_from['nameZh']),
                        str(p_to['nameZh']),
                        int(b.get('durationMin') or 30),
                        [],
                        [kaito_fare],
                        kid,
                        kaito_scheds,
                    ]
                    if kaito_fare == 0.0:
                        kaito_zero_fare_keys.add(stable_route_key(rec))
                    kaito_appended_tmp.append((rec, [fp, tp]))

        kaito_appended_tmp.sort(
            key=lambda item: (
                str(item[0][9]),
                str(item[0][2]),
                str(item[0][1]),
            )
        )
        ordered_routes_tmp.extend(kaito_appended_tmp)

    if official_ferry_timetables is not None:
        ft_routes = official_ferry_timetables.get('routes') or {}
        for ri, (rec, _) in enumerate(ordered_routes_tmp):
            if int(rec[0]) != 10:
                continue
            ft_key = f"{str(rec[9] or '').strip()}_{str(rec[2] or '').strip()}"
            entry = ft_routes.get(ft_key)
            if not entry:
                continue
            jt_val = int(entry.get('jt') or 0)
            if jt_val > 0:
                rec[6] = jt_val
            scheds_val = entry.get('schedules')
            if isinstance(scheds_val, list) and scheds_val:
                rec[10] = [list(iv) for iv in scheds_val]
            if ri < len(base_routes) and ri not in base_to_hb and ri not in kaito_refreshed_indices:
                stale_routes_count -= 1
                kaito_refreshed_indices.add(ri)

    # Keep all base stops at exact original indices; append newly referenced stops deterministically
    base_stop_ids = [str(s[0]) for s in base_stops]
    base_stop_id_set = set(base_stop_ids)
    used_stop_ids: set[str] = set()
    for _, sids in ordered_routes_tmp:
        used_stop_ids.update(sids)

    new_stop_ids = sorted(sid for sid in used_stop_ids if sid not in base_stop_id_set)
    ordered_stop_ids = base_stop_ids + new_stop_ids
    stop_id_to_idx = {sid: idx for idx, sid in enumerate(ordered_stop_ids)}
    stop_masks = [0] * len(ordered_stop_ids)

    final_routes: list[list[Any]] = []
    for route_rec, sids in ordered_routes_tmp:
        indices = [stop_id_to_idx[sid] for sid in sids]
        route_rec[7] = indices
        bit = OP_STOP_MASK.get(int(route_rec[0]), 0)
        for s_idx in indices:
            stop_masks[s_idx] |= bit
        final_routes.append(route_rec)

    final_stops: list[list[Any]] = []
    stale_stops_count = 0
    for idx, sid in enumerate(ordered_stop_ids):
        is_base = idx < len(base_stops)
        if is_base and sid not in hb_stops and sid not in kaito_stops:
            stale_stops_count += 1
        if sid in hb_stops:
            hs = hb_stops[sid]
            loc = hs.get('location') or {}
            name = hs.get('name') or {}
            mask = stop_masks[idx] or (int(base_stops[idx][5]) if is_base else 0)
            final_stops.append([
                sid,
                str(name.get('zh') or ''),
                str(name.get('en') or ''),
                float(loc.get('lat') or 0.0),
                float(loc.get('lng') or 0.0),
                mask,
            ])
        elif is_base:
            bs = base_stops[idx]
            final_stops.append([
                sid,
                str(bs[1]),
                str(bs[2]),
                float(bs[3]),
                float(bs[4]),
                stop_masks[idx] or int(bs[5]),
            ])
        elif sid in kaito_stops:
            kp = kaito_stops[sid]
            final_stops.append([
                sid,
                str(kp.get('nameZh') or ''),
                str(kp.get('nameEn') or ''),
                float(kp['lat']),
                float(kp['lng']),
                stop_masks[idx] or OP_STOP_MASK[10],
            ])

    nlb_holiday_updated = (
        _attach_nlb_holiday_fares(final_routes, final_stops, nlb_holiday_data)
        if nlb_holiday_data
        else 0
    )

    remapped_bbi, unmapped_bbi = remap_kmb_bbi(
        base.get('kmbBbi', {}),
        base_routes,
        final_routes,
        in_place_indices=set(range(len(base_routes))),
    )

    out = {
        'stops': final_stops,
        'routes': final_routes,
        'mtrFares': base.get('mtrFares', {}),
        'kmbBbi': remapped_bbi,
        'holidays': base.get('holidays', []),
    }
    if len(base_stops) >= 10000:
        apply_c7_overrides(out)
    verify_prefix_identity(base, out)

    disallowed_zero_fares = find_disallowed_zero_fare_routes(
        final_routes,
        extra_allowlist=kaito_zero_fare_keys,
    )
    stale_keep_path = Path(__file__).resolve().parent / 'stale_keep.json'
    stale_keep_keys: set[tuple[int, str, str, str, str]] = set()
    if stale_keep_path.exists():
        raw_keep = json.loads(stale_keep_path.read_text(encoding='utf-8')).get('keys') or []
        for k in raw_keep:
            if isinstance(k, list) and len(k) == 5:
                stale_keep_keys.add((int(k[0]), str(k[1]), str(k[2]), str(k[3]), str(k[4])))

    stale_by_op: dict[int, int] = {}
    stale_entries: list[dict[str, Any]] = []
    for idx in range(len(base_routes)):
        if idx not in base_to_hb and idx not in kaito_refreshed_indices:
            rec = final_routes[idx]
            skey = stable_route_key(rec)
            if skey in stale_keep_keys:
                continue
            op = int(rec[0])
            stale_by_op[op] = stale_by_op.get(op, 0) + 1
            stale_entries.append({
                'index': idx,
                'key': list(skey),
            })
    stale_entries.sort(key=lambda e: (tuple(e['key']), int(e['index'])))
    new_by_op: dict[int, int] = {}
    for rec, _ in new_routes_tmp + kaito_appended_tmp:
        op = int(rec[0])
        new_by_op[op] = new_by_op.get(op, 0) + 1

    stats = {
        'stops': len(final_stops),
        'routes': len(final_routes),
        'stale_routes': stale_routes_count,
        'stale_by_op': dict(sorted(stale_by_op.items())),
        'stale_entries': stale_entries,
        'stale_stops': stale_stops_count,
        'new_routes': len(new_routes_tmp) + len(kaito_appended_tmp),
        'new_by_op': dict(sorted(new_by_op.items())),
        'new_stops': len(new_stop_ids),
        'kaito_skipped': kaito_skipped,
        'kaito_refreshed': len(kaito_refreshed_indices),
        'kaito_appended': len(kaito_appended_tmp),
        'nlb_holiday_updated': nlb_holiday_updated,
        'fallback_a_count': sum(fallback_a_by_op.values()),
        'fallback_b_count': sum(fallback_b_by_op.values()),
        'fallback_c_count': sum(fallback_c_by_op.values()),
        'fallback_d_count': sum(fallback_d_by_op.values()),
        'fallback_a_by_op': dict(sorted(fallback_a_by_op.items())),
        'fallback_b_by_op': dict(sorted(fallback_b_by_op.items())),
        'fallback_c_by_op': dict(sorted(fallback_c_by_op.items())),
        'fallback_d_by_op': dict(sorted(fallback_d_by_op.items())),
        'preserved_routes': stale_routes_count,
        'kmb_bbi_routes': len(remapped_bbi),
        'unmapped_bbi_rules': unmapped_bbi,
        'fare_warnings_count': len(fare_warnings),
        'new_routes_no_base_no_data': new_routes_no_base_no_data,
        'fare_warnings': fare_warnings,
        'disallowed_zero_fares': disallowed_zero_fares,
    }
    return out, stats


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


def main() -> int:
    parser = argparse.ArgumentParser(description='Build hk_transit_db.bin (stage 1)')
    parser.add_argument('--hb', default='/tmp/routeFareList.min.json', help='Path to routeFareList.min.json')
    parser.add_argument('--base', default='assets/hk_transit_db.bin', help='Path to current hk_transit_db.bin')
    parser.add_argument('--kaito', default=None, help='Optional curated kaito ferry JSON path')
    parser.add_argument('--nlb-fares', default=None, help='Optional NLB holiday fares JSON path')
    parser.add_argument(
        '--ferry-timetables',
        default=str(Path(__file__).resolve().parent / 'official_ferry_timetables.json'),
        help='Optional official TD ferry timetables JSON path',
    )
    parser.add_argument('--out', default='/tmp/hk_transit_db.new.bin', help='Output .bin path')
    parser.add_argument('--emit-stale', default=None, help='Optional path to write deterministic stale_routes.json')
    parser.add_argument('--no-headway', action='store_true', help='Omit iv[3] headwayMin (emit length-3 intervals only)')
    args = parser.parse_args()

    out_path = Path(args.out).resolve()
    if 'assets' in out_path.parts:
        print(f'Refusing to write inside assets/: {out_path}', file=sys.stderr)
        return 2

    hb_path = Path(args.hb)
    if not hb_path.exists():
        print(f'Downloading {HKBUS_URL} -> {hb_path} ...')
        urllib.request.urlretrieve(HKBUS_URL, hb_path)

    hb = json.loads(hb_path.read_text(encoding='utf-8'))
    base = json.loads(gzip.decompress(Path(args.base).read_bytes()))
    kaito_data = (
        json.loads(Path(args.kaito).read_text(encoding='utf-8'))
        if args.kaito
        else None
    )
    nlb_holiday_data = (
        json.loads(Path(args.nlb_fares).read_text(encoding='utf-8'))
        if args.nlb_fares
        else None
    )
    ft_path = Path(args.ferry_timetables) if args.ferry_timetables else None
    official_ferry_timetables = (
        json.loads(ft_path.read_text(encoding='utf-8'))
        if ft_path is not None and ft_path.exists()
        else None
    )
    out_data, stats = build_db(
        hb,
        base,
        include_headway=not args.no_headway,
        kaito_data=kaito_data,
        nlb_holiday_data=nlb_holiday_data,
        official_ferry_timetables=official_ferry_timetables,
    )
    for skipped_id in stats.get('kaito_skipped') or []:
        print(f'SKIP kaito route (Closed Area permit): {skipped_id}')
    if stats['fare_warnings']:
        print(
            f"Fare warnings ({stats['fare_warnings_count']}, "
            f"new_no_base_no_data={stats['new_routes_no_base_no_data']}):",
        )
        for wk, reason in stats['fare_warnings']:
            print(f'  WARN {wk}: {reason}')
    if stats['disallowed_zero_fares']:
        print('ERROR: routes with all-zero fares not in ZERO_FARE_ALLOWLIST:', file=sys.stderr)
        for dk in stats['disallowed_zero_fares']:
            print(f'  {dk}', file=sys.stderr)
        return 3

    if args.emit_stale:
        stale_path = Path(args.emit_stale)
        stale_path.parent.mkdir(parents=True, exist_ok=True)
        stale_payload = {
            '_comment': 'generated by build_transit_db.py --emit-stale',
            'count': len(stats['stale_entries']),
            'routes': stats['stale_entries'],
        }
        stale_path.write_text(
            json.dumps(stale_payload, indent=2, ensure_ascii=False) + '\n',
            encoding='utf-8',
        )

    write_deterministic_bin(out_data, out_path)
    summary = {k: v for k, v in stats.items() if k not in ('fare_warnings', 'stale_entries')}
    print(f'Wrote {out_path}: {summary}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
