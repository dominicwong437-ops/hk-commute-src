"""Tests for geometry-only mode and coverage guard in push_remote_data.py."""

from __future__ import annotations

import gzip
import hashlib
import io
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from tools import build_route_geometries as brg
from tools import publish_remote_data as prd
from tools import push_remote_data as push


def _gz_json(obj: object) -> bytes:
    payload = json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=buf, mtime=0) as gz:
        gz.write(payload)
    return buf.getvalue()


def _make_geom(counts_by_op: dict[str, int], extra_lat: float = 0.0) -> dict[str, list[list[float]]]:
    data: dict[str, list[list[float]]] = {}
    for op, n in counts_by_op.items():
        for i in range(n):
            key = f"{op}|R{i}|O|1|{op}{i:04d}"
            data[key] = [[22.30 + extra_lat, 114.17], [22.31 + extra_lat, 114.18]]
    return data


def _sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


class CoverageGuardTests(unittest.TestCase):
    def test_passes_within_five_percent(self) -> None:
        old = _gz_json(_make_geom({"0": 100, "1": 20}))
        new = _gz_json(_make_geom({"0": 95, "1": 19}))
        self.assertEqual(push._check_route_geom_coverage(old, new), [])

    def test_aborts_when_opcode_drops_over_five_percent(self) -> None:
        old = _gz_json(_make_geom({"0": 100, "1": 20}))
        new = _gz_json(_make_geom({"0": 94, "1": 20}))
        failures = push._check_route_geom_coverage(old, new)
        self.assertEqual(len(failures), 1)
        self.assertIn("opCode 0", failures[0])
        self.assertIn("old=100", failures[0])
        self.assertIn("new=94", failures[0])

    def test_aborts_when_opcode_disappears(self) -> None:
        old = _gz_json(_make_geom({"0": 10, "2": 5}))
        new = _gz_json(_make_geom({"0": 10}))
        failures = push._check_route_geom_coverage(old, new)
        self.assertEqual(len(failures), 1)
        self.assertIn("opCode 2", failures[0])
        self.assertIn("old=5", failures[0])
        self.assertIn("new=0", failures[0])


class DeterminismTests(unittest.TestCase):
    def test_build_route_geometries_byte_identical(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            up_dir = root / "up"
            up_dir.mkdir()
            (up_dir / "1001-O.json").write_text(
                json.dumps(
                    {
                        "type": "FeatureCollection",
                        "features": [
                            {
                                "type": "Feature",
                                "geometry": {
                                    "type": "LineString",
                                    "coordinates": [[114.170, 22.300], [114.175, 22.305], [114.180, 22.310]],
                                },
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            base = {
                "1|1A|O|1|1001": [[22.300, 114.170], [22.310, 114.180]],
                "0|2B|I|1|1002": [[22.320, 114.160], [22.330, 114.170]],
            }
            res1, _ = brg.build_route_geometries(up_dir, base)
            res2, _ = brg.build_route_geometries(up_dir, dict(reversed(list(base.items()))))
            out1 = root / "out1.bin"
            out2 = root / "out2.bin"
            b1 = brg.write_deterministic_gzip_json(out1, res1)
            b2 = brg.write_deterministic_gzip_json(out2, res2)
            self.assertEqual(b1, b2)


class GeometryOnlyPushTests(unittest.TestCase):
    def _init_fake_remote(self, root: pathlib.Path, geom_bytes: bytes | None) -> tuple[pathlib.Path, dict[str, bytes]]:
        remote = root / "remote.git"
        work = root / "work"
        docs = work / "docs"
        docs.mkdir(parents=True)

        files_bytes = {
            "hk_transit_db.bin": b"REMOTE-DB-BYTES",
            "walk_matrix.bin": b"REMOTE-WALK-BYTES",
            "ferry_fares.json": b'{"routes":["remote"]}\n',
            "holidays.json": b'["2026-01-01"]\n',
        }
        if geom_bytes is not None:
            files_bytes["route_geometries.bin"] = geom_bytes

        manifest_files = {}
        for name, data in files_bytes.items():
            (docs / name).write_bytes(data)
            entry = {
                "url": name,
                "sha256": _sha(data),
                "version": 10,
                "minAppSchema": 4 if name == "route_geometries.bin" else 1,
            }
            if name.endswith(".bin"):
                entry["size"] = len(data)
                entry["minAppVersion"] = "1.0.0"
            manifest_files[name] = entry

        manifest = {
            "schemaVersion": 1,
            "dataVersion": 42,
            "generatedAt": "2026-01-01T00:00:00Z",
            "files": manifest_files,
        }
        (docs / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

        subprocess.run(["git", "init", "--bare", "-b", "main", str(remote)], check=True, capture_output=True)
        subprocess.run(["git", "init", "-b", "main", str(work)], check=True, capture_output=True)
        subprocess.run(["git", "config", "user.name", "test"], cwd=work, check=True, capture_output=True)
        subprocess.run(["git", "config", "user.email", "t@example.com"], cwd=work, check=True, capture_output=True)
        subprocess.run(["git", "add", "."], cwd=work, check=True, capture_output=True)
        subprocess.run(["git", "commit", "-m", "init"], cwd=work, check=True, capture_output=True)
        subprocess.run(["git", "remote", "add", "origin", str(remote)], cwd=work, check=True, capture_output=True)
        subprocess.run(["git", "push", "origin", "main"], cwd=work, check=True, capture_output=True)
        return remote, files_bytes

    def _run_push_with_local_remote(
        self,
        root: pathlib.Path,
        remote: pathlib.Path,
        geom_path: pathlib.Path,
        extra_args: list[str] | None = None,
    ) -> tuple[int, str, str]:
        fake_root = root / "fake_repo"
        fake_assets = fake_root / "assets"
        fake_assets.mkdir(parents=True, exist_ok=True)
        # Deliberately stale local assets that must never reach the remote
        (fake_assets / "hk_transit_db.bin").write_bytes(b"STALE-LOCAL-DB")
        (fake_assets / "walk_matrix.bin").write_bytes(b"STALE-LOCAL-WALK")
        (fake_assets / "ferry_fares.json").write_bytes(b'{"routes":["stale"]}\n')
        fake_out = fake_root / "tools" / "out" / "remote_data"
        fake_manifest = fake_out / "manifest.json"

        argv = ["push_remote_data.py", "--route-geometries", str(geom_path), "--key", "fake.pem", *(extra_args or [])]
        with (
            mock.patch.object(sys, "argv", argv),
            mock.patch.dict("os.environ", {"GITHUB_TOKEN": "tok"}),
            mock.patch.object(push, "REPO_URL", str(remote)),
            mock.patch.object(push, "ROOT", fake_root),
            mock.patch.object(push, "OUT_DIR", fake_out),
            mock.patch.object(push, "MANIFEST_PATH", fake_manifest),
            mock.patch.object(push, "_sign_and_verify", return_value=True) as mock_sign,
            mock.patch.object(push, "_poll_live_manifest", return_value=True),
            mock.patch.object(push, "_verify_live_files", return_value=True),
            mock.patch.object(
                push,
                "_run_publish",
                side_effect=lambda seed_from, min_versions, only=None, route_geometries=None: (
                    prd.main(
                        [
                            "--seed-from",
                            str(seed_from),
                            "--out-dir",
                            str(fake_out),
                            *(["--only", only] if only else []),
                            *(["--route-geometries", str(route_geometries)] if route_geometries else []),
                        ],
                        assets_dir=fake_assets,
                    )
                    and (_ for _ in ()).throw(RuntimeError("publish failed"))
                    if False
                    else int(json.loads(fake_manifest.read_text(encoding="utf-8"))["dataVersion"])
                ),
            ),
        ):
            def _real_publish(seed_from, min_versions, only=None, route_geometries=None):
                cmd = ["--seed-from", str(seed_from), "--out-dir", str(fake_out)]
                if only is not None:
                    cmd.extend(["--only", only])
                if route_geometries is not None:
                    cmd.extend(["--route-geometries", str(route_geometries)])
                rc = prd.main(cmd, assets_dir=fake_assets)
                if rc != 0:
                    raise RuntimeError(f"publish failed: {rc}")
                return int(json.loads(fake_manifest.read_text(encoding="utf-8"))["dataVersion"])

            with mock.patch.object(push, "_run_publish", side_effect=_real_publish):
                with mock.patch.object(prd, "ROUTE_GEOM_MIN_KEYS", 1):
                    rc = push.main()
        return rc, str(mock_sign.called), str(fake_root)

    def test_stale_local_files_never_reach_remote(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            old_geom = _gz_json(_make_geom({"0": 20, "1": 20}))
            new_geom = _gz_json(_make_geom({"0": 20, "1": 20}, extra_lat=0.001))
            remote, orig_files = self._init_fake_remote(root, old_geom)
            geom_path = root / "new_route_geometries.bin"
            geom_path.write_bytes(new_geom)

            rc, sign_called, _ = self._run_push_with_local_remote(root, remote, geom_path)
            self.assertEqual(rc, 0)
            self.assertEqual(sign_called, "True")

            check = root / "check"
            subprocess.run(["git", "clone", str(remote), str(check)], check=True, capture_output=True)
            for name in ("hk_transit_db.bin", "walk_matrix.bin", "ferry_fares.json", "holidays.json"):
                self.assertEqual((check / "docs" / name).read_bytes(), orig_files[name], name)
            self.assertEqual((check / "docs" / "route_geometries.bin").read_bytes(), new_geom)

            manifest = json.loads((check / "docs" / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["files"]["hk_transit_db.bin"]["sha256"], _sha(orig_files["hk_transit_db.bin"]))
            self.assertEqual(manifest["files"]["hk_transit_db.bin"]["version"], 10)
            self.assertEqual(manifest["files"]["route_geometries.bin"]["sha256"], _sha(new_geom))
            self.assertEqual(manifest["files"]["route_geometries.bin"]["version"], 11)

    def test_unchanged_geometry_is_noop(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            geom = _gz_json(_make_geom({"0": 20, "1": 20}))
            remote, _ = self._init_fake_remote(root, geom)
            geom_path = root / "same_route_geometries.bin"
            geom_path.write_bytes(geom)

            before = subprocess.run(
                ["git", "--git-dir", str(remote), "rev-parse", "main"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout.strip()

            rc, sign_called, _ = self._run_push_with_local_remote(root, remote, geom_path)
            self.assertEqual(rc, 0)
            self.assertEqual(sign_called, "False")

            after = subprocess.run(
                ["git", "--git-dir", str(remote), "rev-parse", "main"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout.strip()
            self.assertEqual(before, after)

    def test_guard_aborts_before_push(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            old_geom = _gz_json(_make_geom({"0": 20, "1": 20}))
            bad_geom = _gz_json(_make_geom({"0": 18, "1": 20}))  # 10% drop on opCode 0
            remote, _ = self._init_fake_remote(root, old_geom)
            geom_path = root / "bad_route_geometries.bin"
            geom_path.write_bytes(bad_geom)

            before = subprocess.run(
                ["git", "--git-dir", str(remote), "rev-parse", "main"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout.strip()

            rc, sign_called, _ = self._run_push_with_local_remote(root, remote, geom_path)
            self.assertEqual(rc, 1)
            self.assertEqual(sign_called, "False")

            after = subprocess.run(
                ["git", "--git-dir", str(remote), "rev-parse", "main"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout.strip()
            self.assertEqual(before, after)


if __name__ == "__main__":
    unittest.main()
