#!/usr/bin/env python3
"""
Validate the app's MTR line/station sequence (assets/hk_transit_db.bin, opCode == 2)
against tools/official/mtr_rail_station_sequence.csv by (Line Code, Direction) ordered by Sequence.
Exits non-zero if >0 diffs or 0 lines compared.
"""
import csv
import gzip
import json
import os
import sys
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB_PATH = os.path.join(ROOT, "assets", "hk_transit_db.bin")
MTR_CSV = os.path.join(ROOT, "tools", "official", "mtr_rail_station_sequence.csv")


def main():
    with gzip.open(DB_PATH, "rb") as f:
        db = json.loads(f.read().decode("utf-8"))
    stops = db["stops"]

    off_lines = defaultdict(list)
    with open(MTR_CSV, "r", encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            line = r["Line Code"].strip()
            direction = r["Direction"].strip()
            seq = int(float(r["Sequence"]))
            code = r["Station Code"].strip()
            off_lines[(line, direction)].append((seq, code))

    for k in off_lines:
        off_lines[k].sort(key=lambda x: x[0])

    app_mtr = {}
    for r in db["routes"]:
        if r[0] == 2:
            key = (str(r[1]).strip(), str(r[2]).strip())
            app_mtr[key] = [str(stops[i][0]).strip() for i in r[7]]

    compared = 0
    diffs = 0
    for key in sorted(off_lines.keys()):
        off_codes = [x[1] for x in off_lines[key]]
        if key not in app_mtr:
            print(f"MISSING_IN_APP: {key} ({len(off_codes)} stations)")
            diffs += 1
            continue
        compared += 1
        app_codes = app_mtr[key]
        if app_codes != off_codes:
            print(f"DIFF {key}: app={app_codes} vs off={off_codes}")
            diffs += 1

    print(f"Compared: {compared} / {len(off_lines)}, Diffs: {diffs}")
    if compared == 0 or diffs > 0:
        sys.exit(1)


if __name__ == "__main__":
    main()
