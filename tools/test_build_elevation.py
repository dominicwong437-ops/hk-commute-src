#!/usr/bin/env python3
"""Unit tests for tools/build_elevation.py (offline, synthetic ASC)."""

import gzip
import io
import json
import unittest

import build_elevation as be


class BuildElevationTest(unittest.TestCase):
    def test_min_3x3_and_encoding(self):
        asc = (
            "ncols 4\n"
            "nrows 4\n"
            "xllcorner 800000.0\n"
            "yllcorner 800000.0\n"
            "cellsize 5\n"
            "NODATA_value -9999\n"
            "100 100 100 100\n"
            "100 12 20 100\n"
            "100 -9999 30 100\n"
            "100 100 100 100\n"
        )
        # Center of cell (row=1, col=1) is E=800007.5, N=800012.5
        res = be.sample_asc_min_3x3(
            io.StringIO(asc),
            [("p1", 800012.5, 800007.5), ("out", 800500.0, 800500.0)],
            is_hk1980=True,
        )
        self.assertEqual(res["p1"], 12)
        self.assertNotIn("out", res)

        payload = be.build_elevation_payload(res)
        self.assertEqual(payload["v"], 1)
        self.assertEqual(payload["offset"], be.ELEV_OFFSET_M)
        self.assertEqual(payload["ids"], ["p1"])
        self.assertEqual(payload["elev"], [12 + be.ELEV_OFFSET_M])
        decoded = json.loads(gzip.decompress(be.encode_elevation_bytes(payload)))
        self.assertEqual(decoded["elev"], [12 + be.ELEV_OFFSET_M])

    def test_elevated_station_uses_min_of_exits_and_nearby_stops(self):
        elev = {"mtr:AAA": 40, "exit:MTR_EXIT_AAA_A": 8, "BUS1": 5, "BUS_FAR": 1, "mtr:BBB": 30}
        station_xy = {"AAA": (22.30, 114.20), "BBB": (22.40, 114.10)}
        exits = {"AAA": ["exit:MTR_EXIT_AAA_A"]}
        stops = {"BUS1": (22.30010, 114.20), "BUS_FAR": (22.31, 114.20)}
        n = be.apply_elevated_station_rule(elev, ["AAA"], station_xy, exits, stops)
        self.assertEqual(n, 1)
        self.assertEqual(elev["mtr:AAA"], 5)  # BUS1 ~11 m away; BUS_FAR ignored
        self.assertEqual(elev["mtr:BBB"], 30)  # not elevated -> untouched

    def test_station_and_exit_keys(self):
        import json as _j, pathlib, tempfile
        d = tempfile.mkdtemp()
        p = pathlib.Path(d) / "e.json"
        p.write_text(_j.dumps({"exits": {"AAA": [{"code": "A1", "lat": 22.3, "lng": 114.2}]}}))
        pts, by = be.load_station_exit_points(p, {"AAA": (22.3, 114.2)})
        self.assertEqual([k for k, _, _ in pts], ["mtr:AAA", "exit:MTR_EXIT_AAA_A1"])
        self.assertEqual(by, {"AAA": ["exit:MTR_EXIT_AAA_A1"]})

    def test_elevated_list_is_the_31_and_names_resolve(self):
        import gzip as _g, json as _j
        cfg = _j.loads(be.DEFAULT_ELEVATED.read_text(encoding="utf-8"))
        self.assertEqual(len(cfg["stations"]), 31)
        self.assertEqual(len(set(cfg["stations"])), 31)
        for bad in ["CHH", "TAP", "SHS", "FAN", "LMC", "DIS", "TUC", "TWO", "SUN"]:
            self.assertNotIn(bad, cfg["stations"])
        self.assertIn("_lrt_not_modelled", cfg)
        db = _j.load(_g.open(be.DEFAULT_DB, "rt", encoding="utf-8"))
        names = {str(s[0]): str(s[1]) for s in db["stops"]}
        norm = lambda t: t.replace("茘", "荔").replace("恆", "恒").rstrip("站")
        for code in cfg["stations"]:
            self.assertIn(code, names)
            self.assertEqual(norm(names[code]), norm(cfg["names"][code]), code)


if __name__ == "__main__":
    unittest.main()
