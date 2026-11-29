#!/usr/bin/env python3
"""
Idempotent script to update stale full-route fares in assets/hk_transit_db.bin
based on verified official TD data (tools/official/official_routes.csv).
"""
import gzip
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB_PATH = os.path.join(ROOT, "assets", "hk_transit_db.bin")

# Verified stale full-route fares: (gtfsId, bound) -> new_max_fare
FARE_UPDATES = {
    ("8625", "I"): 12.2,     # CTB 608 inbound
    ("8469", "O"): 15.3,     # KMB B1 outbound
    ("2001015", "O"): 11.5,  # GMB 55K
    ("2001229", "O"): 9.3,   # GMB 807K
    ("2003240", "I"): 10.9,  # GMB 101M
    ("2004089", "I"): 12.5,  # GMB N4C
    ("2004761", "O"): 8.7,   # GMB 808P
    ("2010274", "I"): 4.2,   # GMB 803K
}


def main():
    with gzip.open(DB_PATH, "rb") as f:
        db = json.loads(f.read().decode("utf-8"))

    updated = 0
    for r in db["routes"]:
        gtfs_id = str(r[9]) if len(r) > 9 and r[9] is not None else ""
        bound = str(r[2])
        key = (gtfs_id, bound)
        if key in FARE_UPDATES:
            new_fare = FARE_UPDATES[key]
            fares = r[8] if len(r) > 8 and r[8] else []
            if not fares:
                r[8] = [new_fare]
                updated += 1
            else:
                cur_max = max(fares)
                if abs(cur_max - new_fare) > 0.001:
                    # Update first/max fare(s) that equal cur_max, or set fares[0]
                    r[8] = [new_fare if abs(x - cur_max) < 0.001 else x for x in fares]
                    if max(r[8]) < new_fare:
                        r[8][0] = new_fare
                    updated += 1
        elif r[0] == 7 and str(r[1]) in MTR_BUS_FARE_UPDATES:
            new_fare = MTR_BUS_FARE_UPDATES[str(r[1])]
            fares = r[8] if len(r) > 8 and r[8] else []
            if not fares or abs(max(fares) - new_fare) > 0.001:
                r[8] = [new_fare] * len(fares) if fares else [new_fare]
                updated += 1

    with gzip.open(DB_PATH, "wb") as f:
        f.write(json.dumps(db, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))

    print(f"Updated {updated} routes in {DB_PATH}")


if __name__ == "__main__":
    main()
