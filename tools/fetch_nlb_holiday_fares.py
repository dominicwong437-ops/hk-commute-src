#!/usr/bin/env python3
"""Fetch NLB official stop-level weekday & Sunday/holiday fares into tools/nlb_holiday_fares.json."""
from __future__ import annotations

import json
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_PATH = ROOT / 'tools' / 'nlb_holiday_fares.json'
LIST_URL = 'https://rt.data.gov.hk/v2/transport/nlb/route.php?action=list'
STOP_URL = 'https://rt.data.gov.hk/v2/transport/nlb/stop.php?action=list&routeId={route_id}'


def _fetch_json(url: str) -> dict:
    with urllib.request.urlopen(url, timeout=15) as resp:
        return json.loads(resp.read().decode('utf-8'))


def _fetch_route_stops(route: dict) -> dict | None:
    rid = route['routeId']
    stops = _fetch_json(STOP_URL.format(route_id=rid)).get('stops') or []
    entries = [
        {
            'stopName': str(s.get('stopName_c') or '').strip(),
            'fare': round(float(s.get('fare') or 0), 1),
            'fareHoliday': round(float(s.get('fareHoliday') or 0), 1),
        }
        for s in stops
    ]
    has_diff = any(
        e['fareHoliday'] > 0.05 and abs(e['fareHoliday'] - e['fare']) > 0.05
        for e in entries
    )
    has_positive_hol = any(e['fareHoliday'] > 0.05 for e in entries)
    if not (has_diff and has_positive_hol):
        return None
    return {
        'routeId': rid,
        'routeNo': str(route.get('routeNo') or '').strip(),
        'routeNameC': str(route.get('routeName_c') or '').strip(),
        'stops': entries,
    }


def main() -> int:
    routes = _fetch_json(LIST_URL).get('routes') or []
    with ThreadPoolExecutor(max_workers=8) as ex:
        fetched = [r for r in ex.map(_fetch_route_stops, routes) if r is not None]
    fetched.sort(key=lambda r: (r['routeNo'], r['routeId']))
    payload = {
        'source': 'https://rt.data.gov.hk/v2/transport/nlb/',
        'routes': fetched,
    }
    OUT_PATH.write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + '\n',
        encoding='utf-8',
    )
    print(f'Saved {OUT_PATH}: {len(fetched)} NLB routes with distinct holiday fares')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
