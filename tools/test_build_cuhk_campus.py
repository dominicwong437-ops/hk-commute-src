#!/usr/bin/env python3
"""Unit tests for tools/build_cuhk_campus.py."""

import json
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
        poly = data["polygon"]
        self.assertLessEqual(len(poly), 200)
        self.assertGreaterEqual(len(poly), 20)
        self.assertGreater(data["area_km2"], 0.8)


if __name__ == "__main__":
    unittest.main()
