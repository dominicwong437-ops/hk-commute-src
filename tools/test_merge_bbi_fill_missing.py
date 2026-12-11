"""Tests for tools/merge_bbi_fill_missing.py using small synthetic bins."""
import gzip
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import merge_bbi_fill_missing as m  # noqa: E402


def mk(dests, xch, dirs, rules, v=2):
    return {"v": v, "source": "s", "dests": dests, "xchanges": xch,
            "dirs": dirs, "rules": rules}


def dec(d, r):
    return (r[0], d["dests"][r[1]], r[2], r[3], d["dests"][r[4]], r[5], r[6],
            r[7], d["xchanges"][r[8]], d["dirs"][r[9]])


BASE = mk(["", "A", "B"], ["", "X1"], ["", "D1"],
          {"10": [[1, 1, 1, "20", 2, 0, 5.8, 150, 1, 1]]})
FALL = mk(["", "B", "C"], ["", "X2", "X1"], ["", "D2"],
          {"10": [[1, 1, 1, "99", 2, 1, 0.0, 60, 1, 1]],
           "30": [[5, 2, 1, "108", 1, 0, 1.0, 180, 2, 1],
                  [5, 0, 1, "109", 2, 1, 0.0, 90, 1, 0]]}, v=1)


class MergeTest(unittest.TestCase):
    def setUp(self):
        self.out, self.keys, self.rows = m.merge(BASE, FALL, 2)

    def test_fills_only_missing_keys(self):
        self.assertEqual(self.keys, ["30"])
        self.assertEqual(self.rows, 2)
        self.assertEqual(sorted(self.out["rules"]), ["10", "30"])

    def test_never_overrides_base(self):
        self.assertEqual(self.out["rules"]["10"], BASE["rules"]["10"])
        for p in ("dests", "xchanges", "dirs"):
            self.assertEqual(self.out[p][:len(BASE[p])], BASE[p])

    def test_pool_remap_correct(self):
        for a, b in zip(FALL["rules"]["30"], self.out["rules"]["30"]):
            self.assertEqual(dec(FALL, a), dec(self.out, b))
        # "B" and "X1" reuse base indexes, "C", "X2", "D2" are appended
        self.assertEqual(self.out["dests"], ["", "A", "B", "C"])
        self.assertEqual(self.out["xchanges"], ["", "X1", "X2"])
        self.assertEqual(self.out["dirs"], ["", "D1", "D2"])

    def test_deterministic_and_schema(self):
        with tempfile.TemporaryDirectory() as d:
            outs = []
            for i in range(2):
                bp, fp = os.path.join(d, "b%d" % i), os.path.join(d, "f%d" % i)
                for p, obj in ((bp, BASE), (fp, FALL)):
                    open(p, "wb").write(m.encode(obj)[1])
                _, comp = m.encode(m.merge(m.load(bp), m.load(fp), 2)[0])
                outs.append(comp)
            self.assertEqual(outs[0], outs[1])
            got = json.loads(gzip.decompress(outs[0]))
            self.assertEqual(list(got), list(BASE))
            self.assertEqual(got["v"], 2)


if __name__ == "__main__":
    unittest.main()
