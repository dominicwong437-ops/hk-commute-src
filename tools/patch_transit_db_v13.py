#!/usr/bin/env python3
"""Targeted patcher for hk_transit_db.bin v13.

Applies only verified changes from hkbus routeFareList.min.json onto
assets/hk_transit_db.bin:
  - 290E O/1 (22 stops, jtMin=95) and I/1 (23 stops, jtMin=95)
  - E32A I/2 (23 stops) and O/4 (20 stops) as new routes
  - Live-equal KMB/LWB stop-sequence updates
  - jtMin updates only for stop-changed routes or routes in jt_update_allowlist.json
  - 795 and all other routes/stops (including kaito) left byte-identical to assets.
"""

from __future__ import annotations

import argparse
import gzip
import json
from pathlib import Path
from typing import Any


def patch_db(
    base_path: Path,
    hb_path: Path,
    out_path: Path,
    *,
    jt_allow_path: Path,
) -> dict[str, Any]:
    base = json.loads(gzip.decompress(base_path.read_bytes()))
    hb = json.loads(hb_path.read_text(encoding='utf-8'))
    hb_routes = hb['routeList']
    hb_stops = hb['stopList']

    jt_allow_routes: set[str] = set()
    if jt_allow_path.exists():
        jt_allow_data = json.loads(jt_allow_path.read_text(encoding='utf-8'))
        jt_allow_routes = {str(x['routeNo']) for x in jt_allow_data.get('routes', [])}

    # Index hkbus by (routeNo, bound, serviceType, gtfsId) for KMB/LWB/CTB
    hb_by_key: dict[tuple[str, str, str, str], dict[str, Any]] = {}
    for v in hb_routes.values():
        co = v.get('co') or []
        if not co:
            continue
        pco = co[0]
        b = str((v.get('bound') or {}).get(pco) or '')
        st = str(v.get('serviceType') or '1')
        gid = str(v.get('gtfsId') or '')
        rno = str(v.get('route') or '')
        if gid:
            hb_by_key[(rno, b, st, gid)] = v

    stops: list[list[Any]] = [list(s) for s in base['stops']]
    stop_to_idx: dict[str, int] = {str(s[0]): i for i, s in enumerate(stops)}

    def ensure_stop(sid: str, op_mask: int) -> int:
        if sid in stop_to_idx:
            return stop_to_idx[sid]
        st = hb_stops[sid]
        idx = len(stops)
        stops.append([
            sid,
            str((st.get('name') or {}).get('zh') or ''),
            str((st.get('name') or {}).get('en') or ''),
            float((st.get('location') or {}).get('lat') or 0.0),
            float((st.get('location') or {}).get('lng') or 0.0),
            op_mask,
        ])
        stop_to_idx[sid] = idx
        return idx

    routes: list[list[Any]] = [list(r) for r in base['routes']]
    seq_changed = 0
    jt_changed = 0

    for i, r in enumerate(routes):
        op = int(r[0])
        rno = str(r[1])
        bound = str(r[2])
        st = str(r[3])
        gid = str(r[9] or '')
        if op not in (0, 1, 3) or not gid:
            continue
        v = hb_by_key.get((rno, bound, st, gid))
        if v is None:
            continue
        pco = 'kmb' if op in (0, 3) else 'ctb'
        hb_sids = [str(s) for s in ((v.get('stops') or {}).get(pco) or []) if str(s) in hb_stops]
        old_sids = [str(stops[si][0]) for si in r[7]]
        sids_changed = bool(hb_sids) and (hb_sids != old_sids)
        # Only apply KMB/LWB stop-sequence updates (verified class A)
        if sids_changed and op in (0, 3):
            op_mask = 1 if op == 0 else 8
            r[7] = [ensure_stop(sid, op_mask) for sid in hb_sids]
            seq_changed += 1
        allow_jt = (rno in jt_allow_routes) or (sids_changed and op in (0, 3))
        if allow_jt:
            jt_val = v.get('jt')
            try:
                jt_num = int(round(float(jt_val))) if jt_val not in (None, '') else 0
            except (TypeError, ValueError):
                jt_num = 0
            if jt_num > 0 and jt_num != int(r[6]):
                r[6] = jt_num
                jt_changed += 1

    # Add E32A I/2 and E32A O/4
    added = 0
    for rno, bound, st, gid in [('E32A', 'I', '2', '1000744'), ('E32A', 'O', '4', '1000744')]:
        if any(str(r[1]) == rno and str(r[2]) == bound and str(r[3]) == st for r in routes):
            continue
        v = hb_by_key[(rno, bound, st, gid)]
        hb_sids = [str(s) for s in ((v.get('stops') or {}).get('kmb') or []) if str(s) in hb_stops]
        stop_indices = [ensure_stop(sid, 8) for sid in hb_sids]
        fares = [float(f) for f in (v.get('fares') or [])]
        jt_min = int(round(float(v.get('jt') or 0)))
        routes.append([
            3,
            rno,
            bound,
            st,
            str((v.get('orig') or {}).get('zh') or ''),
            str((v.get('dest') or {}).get('zh') or ''),
            jt_min,
            stop_indices,
            fares,
            gid,
            [],
        ])
        added += 1

    out = dict(base)
    out['stops'] = stops
    out['routes'] = routes
    out_path.write_bytes(gzip.compress(json.dumps(out, ensure_ascii=False, separators=(',', ':')).encode('utf-8')))
    return {'routes': len(routes), 'stops': len(stops), 'added': added, 'seq_changed': seq_changed, 'jt_changed': jt_changed}


def main() -> int:
    parser = argparse.ArgumentParser(description='Targeted v13 patcher for hk_transit_db.bin')
    parser.add_argument('--base', default='assets/hk_transit_db.bin')
    parser.add_argument('--hb', default='/tmp/routeFareList.min.json')
    parser.add_argument('--out', default='/tmp/hk_transit_db.v13.bin')
    parser.add_argument('--jt-allowlist', default='tools/jt_update_allowlist.json')
    args = parser.parse_args()
    stats = patch_db(Path(args.base), Path(args.hb), Path(args.out), jt_allow_path=Path(args.jt_allowlist))
    print(json.dumps(stats))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
