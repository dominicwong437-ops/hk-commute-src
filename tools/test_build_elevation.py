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


if __name__ == "__main__":
    unittest.main()
