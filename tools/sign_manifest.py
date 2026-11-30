#!/usr/bin/env python3
"""Sign manifest.json with an Ed25519 private key, bumping dataVersion."""

from __future__ import annotations

import argparse
import base64
import json
import re
import sys
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

DEFAULT_TRUSTED_KEYS = Path(__file__).resolve().parent.parent / "lib" / "config" / "trusted_keys.dart"
KEY_ID_RE = re.compile(r"keyId\s*:\s*['\"]([^'\"]+)['\"]")


def parse_trusted_key_ids(dart_path: Path) -> list[str]:
    if not dart_path.exists():
        return []
    text = dart_path.read_text(encoding="utf-8")
    return KEY_ID_RE.findall(text)


def resolve_key_id(key_path: Path, explicit_key_id: str | None) -> str | None:
    if explicit_key_id:
        return explicit_key_id.strip()
    sidecar = Path(f"{key_path}.keyid")
    if sidecar.exists():
        val = sidecar.read_text(encoding="utf-8").strip()
        if val:
            return val
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description="Sign manifest.json with Ed25519")
    parser.add_argument("manifest", help="Path to manifest.json")
    parser.add_argument("--key", required=True, help="Path to Ed25519 private key PEM")
    parser.add_argument(
        "--key-id",
        default=None,
        help="Key ID to embed in .sig (defaults to reading <key>.keyid sidecar)",
    )
    parser.add_argument(
        "--trusted-keys",
        default=str(DEFAULT_TRUSTED_KEYS),
        help="Path to lib/config/trusted_keys.dart",
    )
    parser.add_argument(
        "--allow-unknown",
        action="store_true",
        help="Allow signing with a keyId not present in trusted_keys.dart",
    )
    parser.add_argument(
        "--no-bump",
        action="store_true",
        help="Do not increment dataVersion",
    )
    args = parser.parse_args()

    manifest_path = Path(args.manifest)
    key_path = Path(args.key).expanduser()

    key_id = resolve_key_id(key_path, args.key_id)
    if not key_id:
        print(
            f"ERROR: No --key-id provided and sidecar {key_path}.keyid not found.",
            file=sys.stderr,
        )
        return 1

    trusted_ids = parse_trusted_key_ids(Path(args.trusted_keys))
    if not args.allow_unknown and key_id not in trusted_ids:
        print(
            f"ERROR: Refusing to sign: keyId={key_id!r} is not in {args.trusted_keys} "
            f"(trusted={trusted_ids}). Pass --allow-unknown to override.",
            file=sys.stderr,
        )
        return 1

    priv = serialization.load_pem_private_key(key_path.read_bytes(), password=None)
    if not isinstance(priv, Ed25519PrivateKey):
        print("ERROR: Key is not an Ed25519PrivateKey", file=sys.stderr)
        return 1

    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    current_ver = int(data.get("dataVersion", 0))
    if not args.no_bump:
        data["dataVersion"] = current_ver + 1
        manifest_path.write_text(
            json.dumps(data, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    manifest_bytes = manifest_path.read_bytes()
    sig = priv.sign(manifest_bytes)
    sig_payload = {
        "keyId": key_id,
        "signature": base64.b64encode(sig).decode("ascii"),
    }
    sig_path = manifest_path.with_suffix(".json.sig")
    sig_path.write_text(json.dumps(sig_payload, indent=2) + "\n", encoding="utf-8")
    print(
        f"Signed {manifest_path} (dataVersion={data.get('dataVersion')}, keyId={key_id}) -> {sig_path}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
