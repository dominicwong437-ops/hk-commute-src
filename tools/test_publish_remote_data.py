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


if __name__ == "__main__":
    unittest.main()
