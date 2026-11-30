#!/usr/bin/env python3
"""End-to-end tests for gen_signing_key.py, sign_manifest.py, and verify_manifest.py."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent


class ManifestSigningE2ETest(unittest.TestCase):
    def test_gen_sign_verify_and_refuse_unknown_keyid(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            key_dir = tmp_path / "keys"
            key_id = "key-e2e-20261129"

            # 1. Generate keypair + sidecar .keyid
            gen = subprocess.run(
                [
                    sys.executable,
                    str(TOOLS_DIR / "gen_signing_key.py"),
                    "--out-dir",
                    str(key_dir),
                    "--key-id",
                    key_id,
                ],
                capture_output=True,
                text=True,
                check=True,
            )
            priv_key = key_dir / "ed25519_private.pem"
            sidecar = key_dir / "ed25519_private.pem.keyid"
            self.assertTrue(priv_key.exists())
            self.assertTrue(sidecar.exists())
            self.assertEqual(sidecar.read_text(encoding="utf-8").strip(), key_id)

            pub_b64 = ""
            for line in gen.stdout.splitlines():
                if line.startswith("publicKeyBase64:"):
                    pub_b64 = line.split(":", 1)[1].strip()
            self.assertTrue(pub_b64)

            # Create a temporary trusted_keys.dart containing key_id
            trusted_dart = tmp_path / "trusted_keys.dart"
            trusted_dart.write_text(
                f"const kTrustedManifestKeys = [TrustedPublicKey(keyId: '{key_id}', publicKeyBase64: '{pub_b64}')];\n",
                encoding="utf-8",
            )

            # Create a sample manifest.json
            manifest = tmp_path / "manifest.json"
            manifest.write_text(
                json.dumps({"schemaVersion": 1, "dataVersion": 1, "files": {}}, indent=2) + "\n",
                encoding="utf-8",
            )

            # 2. Sign using sidecar keyId -> succeeds
            sign_ok = subprocess.run(
                [
                    sys.executable,
                    str(TOOLS_DIR / "sign_manifest.py"),
                    str(manifest),
                    "--key",
                    str(priv_key),
                    "--trusted-keys",
                    str(trusted_dart),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(sign_ok.returncode, 0, msg=sign_ok.stderr)
            sig_path = tmp_path / "manifest.json.sig"
            self.assertTrue(sig_path.exists())
            self.assertEqual(json.loads(sig_path.read_text(encoding="utf-8"))["keyId"], key_id)

            # 3. Verify -> succeeds
            verify_ok = subprocess.run(
                [
                    sys.executable,
                    str(TOOLS_DIR / "verify_manifest.py"),
                    str(manifest),
                    "--pub",
                    pub_b64,
                    "--trusted-keys",
                    str(trusted_dart),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(verify_ok.returncode, 0, msg=verify_ok.stderr)

            # 4. Sign with wrong --key-id -> refused
            sign_bad = subprocess.run(
                [
                    sys.executable,
                    str(TOOLS_DIR / "sign_manifest.py"),
                    str(manifest),
                    "--key",
                    str(priv_key),
                    "--key-id",
                    "key-wrong-999",
                    "--trusted-keys",
                    str(trusted_dart),
                ],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(sign_bad.returncode, 0)
            self.assertIn("key-wrong-999", sign_bad.stderr)
            self.assertIn(key_id, sign_bad.stderr)

            # 5. Verify against a trusted_keys.dart that does NOT list key_id -> fails
            other_trusted = tmp_path / "other_trusted_keys.dart"
            other_trusted.write_text(
                "const kTrustedManifestKeys = [TrustedPublicKey(keyId: 'key-other', publicKeyBase64: 'AAA')];\n",
                encoding="utf-8",
            )
            verify_bad = subprocess.run(
                [
                    sys.executable,
                    str(TOOLS_DIR / "verify_manifest.py"),
                    str(manifest),
                    "--pub",
                    pub_b64,
                    "--trusted-keys",
                    str(other_trusted),
                ],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(verify_bad.returncode, 0)
            self.assertIn(key_id, verify_bad.stderr)
            self.assertIn("key-other", verify_bad.stderr)


if __name__ == "__main__":
    unittest.main()
