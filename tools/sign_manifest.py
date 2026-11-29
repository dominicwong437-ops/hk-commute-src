#!/usr/bin/env python3
"""Sign manifest.json with an Ed25519 private key, bumping manifestVersion."""

from __future__ import annotations

import argparse
import base64
import json
import sys
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


def main() -> int:
    parser = argparse.ArgumentParser(description="Sign manifest.json with Ed25519")
    parser.add_argument("manifest", help="Path to manifest.json")
    parser.add_argument("--key", required=True, help="Path to Ed25519 private key PEM")
    parser.add_argument("--key-id", default="key-1", help="Key ID to embed in .sig")
    parser.add_argument(
        "--no-bump",
        action="store_true",
        help="Do not increment manifestVersion",
    )
    args = parser.parse_args()

    manifest_path = Path(args.manifest)
    key_path = Path(args.key).expanduser()

    priv = serialization.load_pem_private_key(key_path.read_bytes(), password=None)
    if not isinstance(priv, Ed25519PrivateKey):
        print("ERROR: Key is not an Ed25519PrivateKey", file=sys.stderr)
        return 1

    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    current_ver = int(data.get("manifestVersion", 0))
    if not args.no_bump:
        data["manifestVersion"] = current_ver + 1
        manifest_path.write_text(
            json.dumps(data, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    manifest_bytes = manifest_path.read_bytes()
    sig = priv.sign(manifest_bytes)
    sig_payload = {
        "keyId": args.key_id,
        "signature": base64.b64encode(sig).decode("ascii"),
    }
    sig_path = manifest_path.with_suffix(".json.sig")
    sig_path.write_text(json.dumps(sig_payload, indent=2) + "\n", encoding="utf-8")
    print(f"Signed {manifest_path} (manifestVersion={data.get('manifestVersion')}) -> {sig_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
