#!/usr/bin/env python3
"""Fill route keys missing from a base hkbus_wiki_bbi.bin using a fallback bin.

The base bin (verified-only, built by tools/build_bbi_rules.py) is the source
of truth: no base key or row is ever modified. Keys that exist only in the
fallback (older) bin are copied with their pool indices remapped into the
base pools (dests / xchanges / dirs). Missing pool strings are appended at the
end; existing base pool entries are never reordered.

Row layout (see BbiRuleEngine._loadHkBusWikiBin):
  [leg1Op, leg1Dest(dests), leg2Op, leg2Route, leg2Dest(dests),
   mode, amount, timeLimitMin, xchange(xchanges), dir(dirs)]

Usage:
  python3 tools/merge_bbi_fill_missing.py --base new.bin --fallback old.bin \
      --out merged.bin --version 2

Output is deterministic: sorted keys, compact JSON, gzip level 9, mtime 0.
"""
import argparse
import gzip
import hashlib
import json
import sys

POOLS = (("dests", (1, 4)), ("xchanges", (8,)), ("dirs", (9,)))


def load(path):
    with open(path, "rb") as f:
        return json.loads(gzip.decompress(f.read()).decode("utf-8"))


def encode(payload):
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    comp = gzip.compress(raw, compresslevel=9, mtime=0)
    # Pin the gzip header OS byte to 0xff (unknown) so output does not depend on
    # the host OS (Windows build of the base bin uses 0xff, Linux uses 0x03).
    return raw, comp[:9] + b"\xff" + comp[10:]


def merge(base, fallback, version):
    out = {k: v for k, v in base.items()}
    out["v"] = version
    pools = {name: list(base[name]) for name, _ in POOLS}
    index = {name: {s: i for i, s in reversed(list(enumerate(pools[name])))} for name in pools}

    def remap(name, i):
        s = fallback[name][i]
        if s not in index[name]:
            index[name][s] = len(pools[name])
            pools[name].append(s)
        return index[name][s]

    rules = dict(base["rules"])
    added_keys, added_rows = [], 0
    for key in sorted(fallback["rules"]):
        if key in base["rules"]:
            continue
        new_rows = []
        for row in fallback["rules"][key]:
            r = list(row)
            for name, cols in POOLS:
                for c in cols:
                    r[c] = remap(name, r[c])
            new_rows.append(r)
        rules[key] = new_rows
        added_keys.append(key)
        added_rows += len(new_rows)
    for name, _ in POOLS:
        out[name] = pools[name]
    out["rules"] = {k: rules[k] for k in sorted(rules)}
    return out, added_keys, added_rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True)
    ap.add_argument("--fallback", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--version", type=int, default=2)
    a = ap.parse_args()
    base, fb = load(a.base), load(a.fallback)
    out, keys, nrows = merge(base, fb, a.version)
    raw, comp = encode(out)
    with open(a.out, "wb") as f:
        f.write(comp)
    print("keys_added", len(keys))
    print("rows_added", nrows)
    print("pool_sizes", {n: len(out[n]) for n, _ in POOLS},
          "(base", {n: len(base[n]) for n, _ in POOLS}, ")")
    print("raw_bytes", len(raw), "compressed_bytes", len(comp))
    print("sha256", hashlib.sha256(comp).hexdigest())
    print("keys", json.dumps(keys, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
