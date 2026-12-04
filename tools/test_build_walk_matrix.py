#!/usr/bin/env python3
"""Unit tests for tools/build_walk_matrix.py (offline, deterministic, no Docker)."""

import gzip
import json
import unittest

import build_walk_matrix as bwm


class BuildWalkMatrixTest(unittest.TestCase):
    def test_determinism_dedupe_limit_and_filtering(self):
        # Stops include duplicate coords at stopA (MTR exit preferred over bus stop),
        # 9 stops within 1500m (nearest 8 kept), 1 out-of-range stop (>1500m),
        # 1 unreachable stop (None), and 1 excessive detour stop (ratio > 6).
        stops = bwm.dedupe_stops_by_coord(
            [
                {"id": "BUS_DUP", "lat": 22.41620, "lng": 114.19966, "priority": 1},
                {"id": "MTR_EXIT_UNI_A", "lat": 22.41620, "lng": 114.19966, "priority": 0},
                {"id": "S_UNREACH", "lat": 22.41700, "lng": 114.20100, "priority": 1},
                {"id": "S_RATIO6", "lat": 22.41850, "lng": 114.20500, "priority": 1},  # ~220m straight
                {"id": "S_OK1", "lat": 22.41900, "lng": 114.20600, "priority": 1},
                {"id": "S_OK2", "lat": 22.41920, "lng": 114.20620, "priority": 1},
                {"id": "S_OK3", "lat": 22.41940, "lng": 114.20640, "priority": 1},
                {"id": "S_OK4", "lat": 22.41950, "lng": 114.20650, "priority": 1},
                {"id": "S_OK5", "lat": 22.41955, "lng": 114.20655, "priority": 1},
                {"id": "S_9TH", "lat": 22.42800, "lng": 114.21500, "priority": 1},  # ~1260m, 9th in <=1500m
                {"id": "S_FAR", "lat": 22.44000, "lng": 114.23000, "priority": 1},  # > 1500m
            ]
        )
        # BUS_DUP was deduped in favor of MTR_EXIT_UNI_A (same rounded coord).
        stop_ids = {s["id"] for s in stops}
        self.assertIn("MTR_EXIT_UNI_A", stop_ids)
        self.assertNotIn("BUS_DUP", stop_ids)

        places = [
            {"id": "p_b", "lat": 22.41960, "lng": 114.20680},
            {"id": "p_a", "lat": 22.41960, "lng": 114.20680},
        ]

        def fake_distance(place, cand_stops, cand_straight):
            out = []
            for s, st_m in zip(cand_stops, cand_straight):
                sid = s["id"]
                if sid == "S_UNREACH":
                    out.append(None)
                elif sid == "S_RATIO6":
                    out.append(st_m * 6.5)  # > 6x -> dropped
                elif sid == "MTR_EXIT_UNI_A":
                    out.append(3634.0)  # ~4.4x -> kept (< 6x)
                else:
                    out.append(round(st_m * 1.25))
            return out

        payload1, count1 = bwm.build_walk_matrix(places, stops, "2026-12-01", distance_fn=fake_distance)
        payload2, count2 = bwm.build_walk_matrix(
            list(reversed(places)), list(reversed(stops)), "2026-12-01", distance_fn=fake_distance
        )

        bytes1 = bwm.encode_walk_matrix_bytes(payload1)
        bytes2 = bwm.encode_walk_matrix_bytes(payload2)
        self.assertEqual(bytes1, bytes2)
        self.assertEqual(count1, count2)

        decoded = json.loads(gzip.decompress(bytes1).decode("utf-8"))
        self.assertEqual(decoded["v"], 1)
        self.assertEqual(decoded["osm"], "2026-12-01")
        self.assertEqual(list(decoded["places"].keys()), ["p_a", "p_b"])

        # S_UNREACH, S_RATIO6, S_9TH (beyond nearest 8), S_FAR (>1500m) all excluded.
        kept_ids = set(decoded["stops"])
        self.assertIn("MTR_EXIT_UNI_A", kept_ids)
        self.assertNotIn("S_UNREACH", kept_ids)
        self.assertNotIn("S_RATIO6", kept_ids)
        self.assertNotIn("S_9TH", kept_ids)
        self.assertNotIn("S_FAR", kept_ids)

        uni_ref = decoded["stops"].index("MTR_EXIT_UNI_A")
        p_a_map = {ref: meters for ref, meters in decoded["places"]["p_a"]}
        self.assertEqual(p_a_map[uni_ref], 3634)

    def test_guarantees_nearest_two_distinct_mtr_stations_within_1200m(self):
        # 8 bus stops very close (~100-300m) push all MTR exits outside top-8.
        # Two exits of UNI (~600m, ~700m), one exit of FOT (~950m), one exit of SHT (~1350m > 1200m).
        stops = bwm.dedupe_stops_by_coord(
            [
                {"id": f"BUS_{i}", "lat": 22.4196 + i * 0.0002, "lng": 114.2068, "priority": 1}
                for i in range(1, 9)
            ]
            + [
                {"id": "MTR_EXIT_UNI_A", "lat": 22.4145, "lng": 114.2090, "priority": 0},  # ~610m
                {"id": "MTR_EXIT_UNI_D", "lat": 22.4136, "lng": 114.2095, "priority": 0},  # ~720m (same sta)
                {"id": "MTR_EXIT_FOT_A", "lat": 22.4115, "lng": 114.2040, "priority": 0},  # ~950m (2nd sta)
                {"id": "MTR_EXIT_SHT_A", "lat": 22.4075, "lng": 114.2068, "priority": 0},  # ~1350m (>1200m)
            ]
        )
        places = [{"id": "p_campus", "lat": 22.4196, "lng": 114.2068}]
        payload, count = bwm.build_walk_matrix(
            places,
            stops,
            "2026-12-01",
            distance_fn=lambda p, cands, straight: [round(m * 1.2) for m in straight],
        )
        kept_ids = set(payload["stops"])
        # All 8 buses + best exit of UNI (UNI_A) + best exit of FOT (FOT_A) = 10 pairs
        self.assertEqual(count, 10)
        self.assertIn("MTR_EXIT_UNI_A", kept_ids)
        self.assertIn("MTR_EXIT_FOT_A", kept_ids)
        self.assertNotIn("MTR_EXIT_UNI_D", kept_ids)
        self.assertNotIn("MTR_EXIT_SHT_A", kept_ids)

    def test_wide_access_campus_keeps_all_stops_within_1500m(self):
        # 12 stops within 1500m + 1 beyond 1500m
        stops = bwm.dedupe_stops_by_coord(
            [
                {"id": f"STOP_{i:02d}", "lat": 22.4196 + i * 0.0005, "lng": 114.2068, "priority": 1}
                for i in range(1, 13)
            ]
            + [{"id": "STOP_FAR", "lat": 22.4400, "lng": 114.2068, "priority": 1}]
        )
        places = [
            {"id": "cuhk", "zh": "香港中文大學 (中大)", "type": "landmark", "lat": 22.4196, "lng": 114.2068},
            {"id": "near_cuhk", "zh": "文物館", "type": "poi", "lat": 22.4190, "lng": 114.2062},  # <300m
            {"id": "ordinary", "zh": "沙田第一城", "type": "estate", "lat": 22.4196, "lng": 114.2068},  # same coord? test >300m
        ]
        # Move ordinary >300m away (at 22.4240 -> ~490m away, still has >8 stops within 1500m)
        places[2]["lat"] = 22.4240

        wide_ids = bwm.find_wide_access_place_ids(places, ["香港中文大學"])
        self.assertEqual(wide_ids, {"cuhk", "near_cuhk"})

        payload, _ = bwm.build_walk_matrix(
            places,
            stops,
            "2026-12-01",
            distance_fn=lambda p, cands, straight: [round(m * 1.2) for m in straight],
            wide_access_place_ids=wide_ids,
        )
        # Wide-access campus places keep all 12 stops within 1500m; ordinary stays capped at 8
        self.assertEqual(len(payload["places"]["cuhk"]), 12)
        self.assertEqual(len(payload["places"]["near_cuhk"]), 12)
        self.assertEqual(len(payload["places"]["ordinary"]), 8)

    def test_station_and_exit_origins_all_stops_within_1000m_road_cap_3000m(self):
        base_lat, base_lng = 22.3568, 114.1279  # synthetic station
        deg_m = 1.0 / 111320.0
        stops = bwm.dedupe_stops_by_coord(
            [
                {"id": f"S_NEAR{i:02d}", "lat": base_lat + (100 + i * 70) * deg_m, "lng": base_lng, "priority": 1}
                for i in range(12)  # 12 stops 100..870 m: more than the 8-stop place cap
            ]
            + [
                {"id": "S_LONGROAD", "lat": base_lat + 900 * deg_m, "lng": base_lng, "priority": 1},
                {"id": "S_OUT", "lat": base_lat + 1200 * deg_m, "lng": base_lng, "priority": 1},
            ]
        )
        origins = [
            {"id": "mtr:KWF", "lat": base_lat, "lng": base_lng, "kind": "station"},
            {"id": "exit:MTR_EXIT_KWF_A", "lat": base_lat, "lng": base_lng + 20 * deg_m, "kind": "exit"},
            {"id": "p_old", "lat": base_lat, "lng": base_lng},
        ]

        def fake_distance(origin, cand_stops, cand_straight):
            out = []
            for s, st_m in zip(cand_stops, cand_straight):
                out.append(3500.0 if s["id"] == "S_LONGROAD" else round(st_m * 1.3))
            return out

        payload, count = bwm.build_walk_matrix(origins, stops, "2026-12-01", distance_fn=fake_distance)
        sid = payload["stops"]
        kept_station = {sid[ref] for ref, _ in payload["places"]["mtr:KWF"]}
        self.assertEqual(len(kept_station), 12)  # ALL within 1000 m, not nearest-8
        self.assertNotIn("S_LONGROAD", kept_station)  # real foot distance > 3000 m
        self.assertNotIn("S_OUT", kept_station)  # beyond 1000 m straight
        self.assertEqual(len(payload["places"]["exit:MTR_EXIT_KWF_A"]), 12)
        self.assertEqual(len(payload["places"]["p_old"]), 8)  # hk_places cap unchanged
        self.assertEqual(set(payload["origins"].keys()), {"mtr:KWF", "exit:MTR_EXIT_KWF_A"})
        self.assertEqual(payload["v"], 1)
        self.assertEqual(count, sum(len(v) for v in payload["places"].values()))

        # Place-only build is byte-identical to the pre-change format (no "origins" key).
        only_places, _ = bwm.build_walk_matrix(origins[2:], stops, "2026-12-01", distance_fn=fake_distance)
        self.assertNotIn("origins", only_places)
        self.assertEqual(set(only_places.keys()), {"v", "osm", "stops", "places"})
        gzip.decompress(bwm.encode_walk_matrix_bytes(payload))  # encodes cleanly

    def test_real_db_station_origins_match_db_stop_coords(self):
        origins = bwm.load_station_origins(bwm.DEFAULT_DB, bwm.DEFAULT_EXITS)
        by_id = {o["id"]: o for o in origins}
        with gzip.open(bwm.DEFAULT_DB, "rt", encoding="utf-8") as fh:
            db = json.load(fh)
        db_by_id = {str(s[0]).strip(): (float(s[3]), float(s[4])) for s in db["stops"]}
        for code in ("KWF", "TUM", "MOK", "SHT", "CEN", "KWT"):
            key = f"mtr:{code}"
            self.assertIn(key, by_id)
            self.assertAlmostEqual(by_id[key]["lat"], db_by_id[code][0], places=6)
            self.assertAlmostEqual(by_id[key]["lng"], db_by_id[code][1], places=6)


if __name__ == "__main__":
    unittest.main()
