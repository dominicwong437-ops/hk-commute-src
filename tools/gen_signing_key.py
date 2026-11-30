#!/usr/bin/env python3
"""Generate an Ed25519 signing keypair outside the repository."""

from __future__ import annotations

import argparse
import base64
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Ed25519 signing keypair")
    parser.add_argument(
        "--out-dir",
        default=str(Path.home() / ".hk_commute_signing"),
        help="Directory outside repo to store private key (default: ~/.hk_commute_signing)",
    )
    parser.add_argument(
        "--key-id",
        default=f"key-{datetime.now(timezone.utc).strftime('%Y%m%d-%H%M%S')}",
        help="Key identifier",
    )
    args = parser.parse_args()

    out_dir = Path(args.out_dir).expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    priv_path = out_dir / "ed25519_private.pem"
    if priv_path.exists():
        print(f"ERROR: {priv_path} already exists; refusing to overwrite.", file=sys.stderr)
        return 1

    private_key = Ed25519PrivateKey.generate()
    pem = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    )
    priv_path.write_bytes(pem)
    os.chmod(priv_path, 0o600)

    keyid_path = Path(f"{priv_path}.keyid")
    keyid_path.write_text(f"{args.key_id}\n", encoding="utf-8")

    pub_raw = private_key.public_key().public_bytes(
        encoding=serialization.Encoding.Raw,
        format=serialization.PublicFormat.Raw,
    )
    pub_b64 = base64.b64encode(pub_raw).decode("ascii")

    print(f"Private key saved (chmod 600): {priv_path}")
    print(f"Key ID sidecar saved: {keyid_path}")
    print(f"keyId: {args.key_id}")
    print(f"publicKeyBase64: {pub_b64}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
