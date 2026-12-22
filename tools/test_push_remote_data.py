#!/usr/bin/env python3
"""Unit tests for tools/push_remote_data.py."""

from __future__ import annotations

import os
import subprocess
import sys
import unittest
from unittest import mock

import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import push_remote_data  # noqa: E402


class PushRemoteDataTests(unittest.TestCase):
    def test_missing_github_token_aborts_before_clone(self) -> None:
        env = {k: v for k, v in os.environ.items() if k != "GITHUB_TOKEN"}
        with mock.patch.dict(os.environ, env, clear=True):
            with mock.patch("sys.argv", ["push_remote_data.py"]):
                with mock.patch.object(push_remote_data, "_git") as mock_git:
                    rc = push_remote_data.main()
        self.assertEqual(rc, 1)
        mock_git.assert_not_called()

    def test_removed_files_aborts(self) -> None:
        fake_proc = subprocess.CompletedProcess(
            args=[],
            returncode=0,
            stdout="Wrote out\nAdded: none\nRemoved: ['holidays.json']\nChanged: none\n",
            stderr="",
        )
        with mock.patch("subprocess.run", return_value=fake_proc):
            with self.assertRaises(RuntimeError) as ctx:
                push_remote_data._run_publish()
        self.assertIn("removed files", str(ctx.exception))

    def test_validation_failure_aborts(self) -> None:
        fake_proc = subprocess.CompletedProcess(
            args=[],
            returncode=1,
            stdout="",
            stderr="AssertionError",
        )
        with mock.patch("subprocess.run", return_value=fake_proc):
            with self.assertRaises(RuntimeError) as ctx:
                push_remote_data._run_publish()
        self.assertIn("failed with exit code 1", str(ctx.exception))

    def test_docs_data_matches_detects_file_content_mismatch(self) -> None:
        import hashlib
        import json
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            docs_dir = root / "docs"
            out_dir = root / "out"
            docs_dir.mkdir()
            out_dir.mkdir()

            payload = b'{"ok":true}'
            sha = hashlib.sha256(payload).hexdigest()
            manifest = {"dataVersion": 1, "files": {"a.json": {"sha256": sha, "version": 1}}}
            (docs_dir / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            (out_dir / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            (out_dir / "a.json").write_bytes(payload)
            (docs_dir / "a.json").write_bytes(b'{"ok":false}')  # mismatched content

            self.assertFalse(push_remote_data._docs_data_matches(docs_dir, out_dir))

            (docs_dir / "a.json").write_bytes(payload)
            self.assertTrue(push_remote_data._docs_data_matches(docs_dir, out_dir))

    def test_verify_live_ok_and_mismatch(self) -> None:
        import hashlib
        import io
        import json

        good_bytes = b'{"hello":"world"}'
        good_sha = hashlib.sha256(good_bytes).hexdigest()
        manifest_bytes = json.dumps({
            "dataVersion": 3,
            "files": {"a.json": {"url": "a.json", "sha256": good_sha}},
        }).encode("utf-8")

        class _FakeResp(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

        def _urlopen_ok(req, timeout=15):
            if "manifest.json" in req.full_url:
                return _FakeResp(manifest_bytes)
            return _FakeResp(good_bytes)

        with mock.patch("urllib.request.urlopen", side_effect=_urlopen_ok):
            with mock.patch("sys.argv", ["push_remote_data.py", "--verify-live"]):
                self.assertEqual(push_remote_data.main(), 0)

        def _urlopen_bad(req, timeout=15):
            if "manifest.json" in req.full_url:
                return _FakeResp(manifest_bytes)
            return _FakeResp(b"corrupted")

        with mock.patch("urllib.request.urlopen", side_effect=_urlopen_bad):
            with mock.patch("sys.argv", ["push_remote_data.py", "--verify-live"]):
                self.assertEqual(push_remote_data.main(), 1)

    def test_clone_before_publish_passes_seed_from_and_min_versions(self) -> None:
        calls: list[tuple[str, list[str]]] = []

        def fake_git(args, cwd, env):
            calls.append(("git", list(args)))
            if args[0] == "clone":
                return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")
            if args[0] == "status":
                return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")
            return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")

        def fake_run_publish(*args, **kwargs):
            calls.append(("publish", list(args)))
            return 15

        with mock.patch.object(push_remote_data, "_git", side_effect=fake_git):
            with mock.patch.object(push_remote_data, "_run_publish", side_effect=fake_run_publish):
                with mock.patch.object(push_remote_data, "_docs_data_matches", return_value=True):
                    with mock.patch(
                        "sys.argv",
                        [
                            "push_remote_data.py",
                            "--dry-run",
                            "--min-version",
                            "search_denylist.json=2",
                            "--min-version",
                            "hk_transit_db.bin=22",
                        ],
                    ):
                        rc = push_remote_data.main()

        self.assertEqual(rc, 0)
        self.assertGreaterEqual(len(calls), 2)
        self.assertEqual(calls[0][0], "git")
        self.assertEqual(calls[0][1][0], "clone")
        self.assertEqual(calls[1][0], "publish")
        clone_repo_dir = pathlib.Path(calls[0][1][4])
        expected_seed = clone_repo_dir / "docs"
        # _run_publish(seed_from=..., min_versions=...)
        self.assertEqual(len(calls[1][1]), 2)
        self.assertEqual(calls[1][1][0], expected_seed)
        self.assertEqual(calls[1][1][1], ["search_denylist.json=2", "hk_transit_db.bin=22"])

    def test_failed_clone_aborts_before_publish_and_commit(self) -> None:
        with mock.patch.object(
            push_remote_data,
            "_git",
            side_effect=subprocess.CalledProcessError(128, ["git", "clone"], stderr="clone failed"),
        ):
            with mock.patch.object(push_remote_data, "_run_publish") as mock_publish:
                with mock.patch("sys.argv", ["push_remote_data.py", "--dry-run"]):
                    rc = push_remote_data.main()
        self.assertEqual(rc, 1)
        mock_publish.assert_not_called()

    def test_failed_publish_aborts_before_commit(self) -> None:
        git_calls: list[list[str]] = []

        def fake_git(args, cwd, env):
            git_calls.append(list(args))
            return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")

        with mock.patch.object(push_remote_data, "_git", side_effect=fake_git):
            with mock.patch.object(
                push_remote_data,
                "_run_publish",
                side_effect=RuntimeError("publish failed"),
            ):
                with mock.patch("sys.argv", ["push_remote_data.py", "--dry-run"]):
                    rc = push_remote_data.main()
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in git_calls], ["clone"])

    def _make_throwaway_key_and_out(self, root: pathlib.Path) -> tuple[pathlib.Path, pathlib.Path, pathlib.Path, str]:
        import hashlib
        import json

        key_path = root / "test_key.pem"
        key_path.write_text("-----BEGIN PRIVATE KEY-----\nTHROWAWAY\n-----END PRIVATE KEY-----\n", encoding="utf-8")
        key_id = "test-key-001"
        trusted_keys_path = root / "trusted_keys.dart"
        trusted_keys_path.write_text(
            f"const kTrustedManifestKeys = [TrustedPublicKey(keyId: '{key_id}', publicKeyBase64: 'AAAA')];\n",
            encoding="utf-8",
        )
        out_dir = root / "out"
        out_dir.mkdir()
        payload = b'{"ok":true}'
        (out_dir / "a.json").write_bytes(payload)
        manifest = {
            "schemaVersion": 1,
            "dataVersion": 15,
            "files": {"a.json": {"url": "a.json", "sha256": hashlib.sha256(payload).hexdigest(), "version": 1}},
        }
        (out_dir / "manifest.json").write_bytes(
            (json.dumps(manifest, indent=2) + "\r\n").encode("utf-8")
        )
        return key_path, trusted_keys_path, out_dir, key_id

    def test_changed_data_without_key_aborts_before_commit(self) -> None:
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            out_dir = root / "out"
            out_dir.mkdir()
            (out_dir / "manifest.json").write_text('{"dataVersion": 15, "files": {}}\n', encoding="utf-8")
            git_calls: list[list[str]] = []

            def fake_git(args, cwd, env):
                git_calls.append(list(args))
                return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")

            with mock.patch.dict(os.environ, {"GITHUB_TOKEN": "fake-token"}, clear=False):
                with mock.patch.object(push_remote_data, "OUT_DIR", out_dir):
                    with mock.patch.object(push_remote_data, "MANIFEST_PATH", out_dir / "manifest.json"):
                        with mock.patch.object(push_remote_data, "_git", side_effect=fake_git):
                            with mock.patch.object(push_remote_data, "_run_publish", return_value=15):
                                with mock.patch.object(push_remote_data, "_docs_data_matches", return_value=False):
                                    with mock.patch("sys.argv", ["push_remote_data.py"]):
                                        rc = push_remote_data.main()

            self.assertEqual(rc, 1)
            self.assertNotIn("commit", [c[0] for c in git_calls])
            self.assertNotIn("add", [c[0] for c in git_calls])

    def test_sign_and_verify_before_commit_with_lf(self) -> None:
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            key_path, _trusted_keys_path, out_dir, key_id = self._make_throwaway_key_and_out(root)
            calls: list[tuple[str, list[str]]] = []

            def fake_git(args, cwd, env):
                calls.append(("git", list(args)))
                if args[0] == "status":
                    return subprocess.CompletedProcess(
                        args=args, returncode=0, stdout=" M docs/manifest.json\n", stderr=""
                    )
                return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")

            orig_run = subprocess.run

            def fake_subprocess_run(cmd, *args, **kwargs):
                calls.append(("subprocess", [str(c) for c in cmd]))
                return subprocess.CompletedProcess(args=cmd, returncode=0, stdout="OK\n", stderr="")

            env = {k: v for k, v in os.environ.items() if k != "GITHUB_TOKEN"}
            with mock.patch.dict(os.environ, env, clear=True):
                with mock.patch.object(push_remote_data, "OUT_DIR", out_dir):
                    with mock.patch.object(push_remote_data, "MANIFEST_PATH", out_dir / "manifest.json"):
                        with mock.patch.object(push_remote_data, "_git", side_effect=fake_git):
                            with mock.patch.object(push_remote_data, "_run_publish", return_value=15):
                                with mock.patch.object(push_remote_data, "_docs_data_matches", return_value=False):
                                    with mock.patch("subprocess.run", side_effect=fake_subprocess_run):
                                        with mock.patch(
                                            "sys.argv",
                                            [
                                                "push_remote_data.py",
                                                "--dry-run",
                                                "--key",
                                                str(key_path),
                                                "--key-id",
                                                key_id,
                                            ],
                                        ):
                                            rc = push_remote_data.main()

            self.assertEqual(rc, 0)
            sub_cmds = [c[1] for c in calls if c[0] == "subprocess"]
            self.assertEqual(len(sub_cmds), 2)
            self.assertIn("sign_manifest.py", sub_cmds[0][1])
            self.assertIn("--no-bump", sub_cmds[0])
            self.assertIn("--key", sub_cmds[0])
            self.assertIn(str(key_path), sub_cmds[0])
            self.assertIn("--key-id", sub_cmds[0])
            self.assertIn(key_id, sub_cmds[0])
            self.assertIn("verify_manifest.py", sub_cmds[1][1])
            self.assertNotIn(b"\r\n", (out_dir / "manifest.json").read_bytes())

    def test_failed_sign_aborts_before_commit(self) -> None:
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            key_path, _trusted_keys_path, out_dir, key_id = self._make_throwaway_key_and_out(root)
            git_calls: list[list[str]] = []

            def fake_git(args, cwd, env):
                git_calls.append(list(args))
                return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")

            def fake_subprocess_run(cmd, *args, **kwargs):
                return subprocess.CompletedProcess(args=cmd, returncode=1, stdout="", stderr="sign error")

            env = {k: v for k, v in os.environ.items() if k != "GITHUB_TOKEN"}
            with mock.patch.dict(os.environ, env, clear=True):
                with mock.patch.object(push_remote_data, "OUT_DIR", out_dir):
                    with mock.patch.object(push_remote_data, "MANIFEST_PATH", out_dir / "manifest.json"):
                        with mock.patch.object(push_remote_data, "_git", side_effect=fake_git):
                            with mock.patch.object(push_remote_data, "_run_publish", return_value=15):
                                with mock.patch.object(push_remote_data, "_docs_data_matches", return_value=False):
                                    with mock.patch("subprocess.run", side_effect=fake_subprocess_run):
                                        with mock.patch(
                                            "sys.argv",
                                            [
                                                "push_remote_data.py",
                                                "--dry-run",
                                                "--key",
                                                str(key_path),
                                                "--key-id",
                                                key_id,
                                            ],
                                        ):
                                            rc = push_remote_data.main()

            self.assertEqual(rc, 1)
            self.assertNotIn("add", [c[0] for c in git_calls])
            self.assertNotIn("commit", [c[0] for c in git_calls])

    def test_failed_verify_aborts_before_commit(self) -> None:
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            key_path, _trusted_keys_path, out_dir, key_id = self._make_throwaway_key_and_out(root)
            git_calls: list[list[str]] = []

            def fake_git(args, cwd, env):
                git_calls.append(list(args))
                return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")

            def fake_subprocess_run(cmd, *args, **kwargs):
                if "sign_manifest.py" in str(cmd[1]):
                    return subprocess.CompletedProcess(args=cmd, returncode=0, stdout="Signed\n", stderr="")
                return subprocess.CompletedProcess(args=cmd, returncode=1, stdout="", stderr="Invalid signature")

            env = {k: v for k, v in os.environ.items() if k != "GITHUB_TOKEN"}
            with mock.patch.dict(os.environ, env, clear=True):
                with mock.patch.object(push_remote_data, "OUT_DIR", out_dir):
                    with mock.patch.object(push_remote_data, "MANIFEST_PATH", out_dir / "manifest.json"):
                        with mock.patch.object(push_remote_data, "_git", side_effect=fake_git):
                            with mock.patch.object(push_remote_data, "_run_publish", return_value=15):
                                with mock.patch.object(push_remote_data, "_docs_data_matches", return_value=False):
                                    with mock.patch("subprocess.run", side_effect=fake_subprocess_run):
                                        with mock.patch(
                                            "sys.argv",
                                            [
                                                "push_remote_data.py",
                                                "--dry-run",
                                                "--key",
                                                str(key_path),
                                                "--key-id",
                                                key_id,
                                            ],
                                        ):
                                            rc = push_remote_data.main()

            self.assertEqual(rc, 1)
            self.assertNotIn("add", [c[0] for c in git_calls])
            self.assertNotIn("commit", [c[0] for c in git_calls])


if __name__ == "__main__":
    unittest.main()


