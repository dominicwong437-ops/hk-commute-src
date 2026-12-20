#!/usr/bin/env python3
"""Unit tests for tools/build_cuhk_campus.py."""

import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

import build_cuhk_campus as bcc


class BuildCuhkCampusTest(unittest.TestCase):
    def test_simplify_ring_caps_vertices(self):
        # 300-point circle -> simplified to <= 200 vertices
        import math

        ring = [
            (22.4196 + 0.005 * math.cos(2 * math.pi * i / 300),
             114.2068 + 0.005 * math.sin(2 * math.pi * i / 300))
            for i in range(300)
        ]
        simp = bcc.simplify_ring(ring, max_vertices=200)
        self.assertLessEqual(len(simp), 200)
        self.assertGreaterEqual(len(simp), 10)
        self.assertGreater(bcc.polygon_area_km2(simp), 0.5)

    def test_bundled_cuhk_campus_json_valid(self):
        if not bcc.DEFAULT_OUT.exists():
            self.skipTest("assets/cuhk_campus.json not generated yet")
        data = json.loads(bcc.DEFAULT_OUT.read_text(encoding="utf-8"))
        polys = data["polygons"]
        self.assertIsInstance(polys, list)
        self.assertGreater(len(polys), 0)
        for i, ring in enumerate(polys):
            self.assertIsInstance(ring, list, f"ring {i}")
            self.assertGreaterEqual(len(ring), 3, f"ring {i}")
            self.assertLessEqual(len(ring), 200, f"ring {i}")
            for pt in ring:
                self.assertIsInstance(pt, list, f"ring {i} point {pt!r}")
                self.assertEqual(len(pt), 2, f"ring {i} point {pt!r}")
                lat, lng = pt
                self.assertIsInstance(lat, float, f"ring {i} point {pt!r}")
                self.assertIsInstance(lng, float, f"ring {i} point {pt!r}")
                self.assertTrue(22.40 <= lat <= 22.43, f"ring {i} lat {lat}")
                self.assertTrue(114.19 <= lng <= 114.22, f"ring {i} lng {lng}")
        self.assertGreaterEqual(max(len(r) for r in polys), 20)
        total = sum(bcc.polygon_area_km2([tuple(p) for p in r]) for r in polys)
        self.assertGreater(total, 0.8)

    def test_cli_retired_fails_closed(self):
        script = pathlib.Path(bcc.__file__).resolve()
        with tempfile.TemporaryDirectory() as tmpdir:
            out_path = pathlib.Path(tmpdir) / "out.json"
            proc = subprocess.run(
                [sys.executable, str(script), "--out", str(out_path)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 2, f"stderr={proc.stderr!r}")
            self.assertIn("RETIRED", proc.stderr)
            self.assertFalse(out_path.exists())


if __name__ == "__main__":
    unittest.main()
