#!/usr/bin/env python3
"""Unit tests for tools/publish_remote_data.py (--seed-from and --only)."""

from __future__ import annotations

import hashlib
import io
import json
import pathlib
import tempfile
import unittest
from contextlib import redirect_stdout

import publish_remote_data as prd


class PublishRemoteDataTest(unittest.TestCase):
    def test_seed_from_and_only_walk_matrix_preserves_existing_and_unmanaged(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            seed_dir = root / "seed"
            out_dir = root / "out"
            seed_dir.mkdir()

            # Seed files with distinct bytes & sha256 so we verify they stay byte-identical
            seeded_blobs = {
                "ferry_fares.json": b'{"routes": [{"name": "seed"}]}',
                "hk_transit_db.bin": b"FAKE_SEED_DB_BYTES",
                "hk_places.json": b'{"places": [{"id": "cuhk"}]}',
            }
            seed_files = {}
            for name, blob in seeded_blobs.items():
                (seed_dir / name).write_bytes(blob)
                seed_files[name] = {
                    "url": name,
                    "sha256": hashlib.sha256(blob).hexdigest(),
                    "version": 8 if name == "hk_places.json" else 2,
                    "minAppSchema": 2 if name == "hk_transit_db.bin" else 1,
                }
            seed_manifest = {
                "schemaVersion": 1,
                "dataVersion": 12,
                "generatedAt": "2026-11-29T00:00:00Z",
                "files": seed_files,
            }
            (seed_dir / "manifest.json").write_text(
                json.dumps(seed_manifest, indent=2) + "\n", encoding="utf-8"
            )

            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = prd.main(
                    [
                        "--seed-from",
                        str(seed_dir),
                        "--only",
                        "walk_matrix.bin",
                        "--out-dir",
                        str(out_dir),
                        "--allow-stale-remote",
                    ]
                )
            self.assertEqual(rc, 0)
            out_text = buf.getvalue()
            self.assertIn("dataVersion=12->13", out_text)
            self.assertIn("Added: ['walk_matrix.bin']", out_text)
            self.assertIn("Removed: none", out_text)
            self.assertIn("Changed: none", out_text)

            manifest = json.loads((out_dir / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["schemaVersion"], 1)
            self.assertEqual(manifest["dataVersion"], 13)

            wm_entry = manifest["files"]["walk_matrix.bin"]
            self.assertEqual(wm_entry["minAppSchema"], 3)
            self.assertNotIn("maxAppSchema", wm_entry)
            wm_bytes = (prd.ASSETS / "walk_matrix.bin").read_bytes()
            self.assertEqual(wm_entry["sha256"], hashlib.sha256(wm_bytes).hexdigest())

            for name, blob in seeded_blobs.items():
                self.assertEqual((out_dir / name).read_bytes(), blob)
                self.assertEqual(manifest["files"][name], seed_files[name])
                self.assertNotIn("maxAppSchema", manifest["files"][name])

    def test_validate_walk_matrix_legacy_wmb2_truncated_garbage_and_real(self) -> None:
        import gzip
        import struct

        legacy = gzip.compress(
            json.dumps({"v": 1, "stops": ["A", "B"], "places": {"p1": [[0, 50]]}}).encode("utf-8")
        )
        self.assertEqual(prd._validate_walk_matrix_bytes(legacy), 1)

        header = json.dumps({"v": 2, "stops": ["A", "B"], "places": {"p1": [[0, 50], [1, 80]]}}).encode("utf-8")
        pair_bytes = struct.pack("<IIH", 1, (0 << 15) | 1, 120)
        wmb2 = gzip.compress(b"WMB2" + struct.pack("<I", len(header)) + header + pair_bytes)
        self.assertEqual(prd._validate_walk_matrix_bytes(wmb2), 2)

        trunc = gzip.compress(b"WMB2" + struct.pack("<I", len(header)) + header + pair_bytes[:-2])
        with self.assertRaises(ValueError):
            prd._validate_walk_matrix_bytes(trunc)

        with self.assertRaises(ValueError):
            prd._validate_walk_matrix_bytes(b"not-gzip-garbage")

        real_count = prd._validate_walk_matrix_bytes((prd.ASSETS / "walk_matrix.bin").read_bytes())
        self.assertGreater(real_count, 10000)

    def test_min_version_floor_and_stale_remote_guard(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            seed_dir = tmp_path / "seed"
            out_fail = tmp_path / "out_fail"
            out_ok = tmp_path / "out_ok"
            seed_dir.mkdir()
            (seed_dir / "manifest.json").write_text(
                json.dumps({"schemaVersion": 1, "dataVersion": 13, "files": {}}),
                encoding="utf-8",
            )
            rc_fail = prd.main(["--seed-from", str(seed_dir), "--only", "walk_matrix.bin", "--out-dir", str(out_fail)])
            self.assertEqual(rc_fail, 1)

            rc_ok = prd.main([
                "--seed-from", str(seed_dir),
                "--only", "walk_matrix.bin",
                "--min-version", "walk_matrix.bin=12",
                "--out-dir", str(out_ok),
            ])
            self.assertEqual(rc_ok, 0)
            m = json.loads((out_ok / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(m["files"]["walk_matrix.bin"]["version"], 12)

    def test_changed_file_bumps_above_bundled_version(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            seed_dir = tmp_path / "seed"
            out_dir = tmp_path / "out"
            seed_dir.mkdir()
            import gzip

            old_blob = gzip.compress(json.dumps({"routes": []}).encode("utf-8"))
            (seed_dir / "hk_transit_db.bin").write_bytes(old_blob)
            (seed_dir / "manifest.json").write_text(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "dataVersion": 5,
                        "files": {
                            "hk_transit_db.bin": {
                                "url": "hk_transit_db.bin",
                                "sha256": hashlib.sha256(old_blob).hexdigest(),
                                "version": 2,
                                "minAppSchema": 2,
                            }
                        },
                    }
                ),
                encoding="utf-8",
            )
            rc = prd.main([
                "--seed-from", str(seed_dir),
                "--only", "hk_transit_db.bin",
                "--out-dir", str(out_dir),
            ])
            self.assertEqual(rc, 0)
            m = json.loads((out_dir / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(m["files"]["hk_transit_db.bin"]["version"], 21)

    @staticmethod
    def _valid_route_geom_dict(count: int = 2501) -> dict:
        return {
            f"0|{i + 1}|O|1|": [[22.30, 114.17], [22.31, 114.18]]
            for i in range(count)
        }

    def test_default_run_does_not_add_route_geometries_and_other_schemas_unchanged(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            seed_dir = tmp_path / "seed"
            out_dir = tmp_path / "out"
            seed_dir.mkdir()
            (seed_dir / "manifest.json").write_text(
                json.dumps({"schemaVersion": 1, "dataVersion": 1, "files": {}}),
                encoding="utf-8",
            )
            rc = prd.main([
                "--seed-from", str(seed_dir),
                "--out-dir", str(out_dir),
                "--allow-stale-remote",
            ])
            self.assertEqual(rc, 0)
            m = json.loads((out_dir / "manifest.json").read_text(encoding="utf-8"))
            self.assertNotIn("route_geometries.bin", m["files"])
            self.assertFalse((out_dir / "route_geometries.bin").exists())
            self.assertEqual(m["files"]["walk_matrix.bin"]["minAppSchema"], 3)
            self.assertEqual(m["files"]["hk_transit_db.bin"]["minAppSchema"], 2)
            self.assertEqual(m["files"]["ferry_fares.json"]["minAppSchema"], 1)

    def test_seeded_route_geometries_preserved_without_opt_in(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            seed_dir = tmp_path / "seed"
            out_dir = tmp_path / "out"
            seed_dir.mkdir()
            seeded_blob = b"SEEDED_ROUTE_GEOM_BYTES"
            seeded_entry = {
                "url": "route_geometries.bin",
                "sha256": hashlib.sha256(seeded_blob).hexdigest(),
                "size": len(seeded_blob),
                "version": 5,
                "minAppSchema": 4,
                "minAppVersion": "1.0.0",
            }
            (seed_dir / "route_geometries.bin").write_bytes(seeded_blob)
            (seed_dir / "manifest.json").write_text(
                json.dumps({
                    "schemaVersion": 1,
                    "dataVersion": 7,
                    "files": {"route_geometries.bin": seeded_entry},
                }),
                encoding="utf-8",
            )
            rc = prd.main([
                "--seed-from", str(seed_dir),
                "--only", "walk_matrix.bin",
                "--out-dir", str(out_dir),
                "--allow-stale-remote",
            ])
            self.assertEqual(rc, 0)
            m = json.loads((out_dir / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(m["files"]["route_geometries.bin"], seeded_entry)
            self.assertEqual((out_dir / "route_geometries.bin").read_bytes(), seeded_blob)

    def test_opt_in_route_geometries_adds_min_app_schema_4_and_valid_version_sha(self) -> None:
        import gzip

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            seed_dir = tmp_path / "seed"
            out_dir = tmp_path / "out"
            geom_path = tmp_path / "route_geometries.bin"
            seed_dir.mkdir()
            blob = gzip.compress(json.dumps(self._valid_route_geom_dict(2501)).encode("utf-8"))
            geom_path.write_bytes(blob)
            (seed_dir / "manifest.json").write_text(
                json.dumps({"schemaVersion": 1, "dataVersion": 1, "files": {}}),
                encoding="utf-8",
            )
            rc = prd.main([
                "--seed-from", str(seed_dir),
                "--only", "walk_matrix.bin",
                "--min-version", "walk_matrix.bin=12",
                "--route-geometries", str(geom_path),
                "--out-dir", str(out_dir),
            ])
            self.assertEqual(rc, 0)
            m = json.loads((out_dir / "manifest.json").read_text(encoding="utf-8"))
            entry = m["files"]["route_geometries.bin"]
            self.assertEqual(entry["minAppSchema"], 4)
            self.assertEqual(entry["sha256"], hashlib.sha256(blob).hexdigest())
            self.assertEqual(entry["size"], len(blob))
            bundled = json.loads((prd.ASSETS / "bundled_data_versions.json").read_text(encoding="utf-8"))
            self.assertGreater(entry["version"], bundled["route_geometries.bin"])
            self.assertEqual((out_dir / "route_geometries.bin").read_bytes(), blob)
            self.assertEqual(m["files"]["walk_matrix.bin"]["minAppSchema"], 3)

    def test_route_geometries_validator_rejections_abort_publish(self) -> None:
        import gzip

        base = self._valid_route_geom_dict(2501)
        fewer_pts = dict(base)
        fewer_pts["0|1|O|1|"] = [[22.30, 114.17]]
        bad_numeric = dict(base)
        bad_numeric["0|1|O|1|"] = [[22.30, 114.17], [True, 114.18]]
        outside_hk = dict(base)
        outside_hk["0|1|O|1|"] = [[22.30, 114.17], [23.13, 113.26]]

        cases = {
            "empty": b"",
            "bad_gzip": b"not-gzip",
            "bad_utf8_json": gzip.compress(b"{invalid"),
            "non_object_root": gzip.compress(json.dumps([1, 2, 3]).encode("utf-8")),
            "too_few_keys": gzip.compress(json.dumps(self._valid_route_geom_dict(2500)).encode("utf-8")),
            "too_many_keys": gzip.compress(json.dumps(self._valid_route_geom_dict(4644)).encode("utf-8")),
            "fewer_than_2_pts": gzip.compress(json.dumps(fewer_pts).encode("utf-8")),
            "bool_coord": gzip.compress(json.dumps(bad_numeric).encode("utf-8")),
            "outside_hk": gzip.compress(json.dumps(outside_hk).encode("utf-8")),
        }

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            seed_dir = tmp_path / "seed"
            seed_dir.mkdir()
            (seed_dir / "manifest.json").write_text(
                json.dumps({"schemaVersion": 1, "dataVersion": 1, "files": {}}),
                encoding="utf-8",
            )
            for label, payload in cases.items():
                with self.subTest(case=label):
                    geom_path = tmp_path / f"{label}.bin"
                    out_dir = tmp_path / f"out_{label}"
                    geom_path.write_bytes(payload)
                    with self.assertRaises(ValueError):
                        prd.main([
                            "--seed-from", str(seed_dir),
                            "--only", "walk_matrix.bin",
                            "--route-geometries", str(geom_path),
                            "--out-dir", str(out_dir),
                            "--allow-stale-remote",
                        ])
                    self.assertFalse((out_dir / "route_geometries.bin").exists())


if __name__ == "__main__":
    unittest.main()
