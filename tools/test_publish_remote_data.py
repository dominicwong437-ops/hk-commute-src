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


if __name__ == "__main__":
    unittest.main()
