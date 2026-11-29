#!/usr/bin/env python3
"""Verify manifest.json + manifest.json.sig using an Ed25519 public key (base64)."""

from __future__ import annotations

import argparse
import base64
import json
import sys
from pathlib import Path

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify manifest.json.sig")
    parser.add_argument("manifest", help="Path to manifest.json")
    parser.add_argument("--pub", required=True, help="Base64-encoded 32-byte Ed25519 public key")
    parser.add_argument("--sig", help="Path to .sig file (default: <manifest>.sig)")
    args = parser.parse_args()

    manifest_path = Path(args.manifest)
    sig_path = Path(args.sig) if args.sig else Path(f"{manifest_path}.sig")

    pub_bytes = base64.b64decode(args.pub)
    pub = Ed25519PublicKey.from_public_bytes(pub_bytes)
    sig_data = json.loads(sig_path.read_text(encoding="utf-8"))
    sig_bytes = base64.b64decode(sig_data["signature"])

    try:
        pub.verify(sig_bytes, manifest_path.read_bytes())
        print(f"OK: {manifest_path} verified with keyId={sig_data.get('keyId')}")
        return 0
    except InvalidSignature:
        print("ERROR: Invalid Ed25519 signature", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
