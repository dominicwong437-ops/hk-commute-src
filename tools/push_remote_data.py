#!/usr/bin/env python3
"""Publish remote data and push tools/out/remote_data/* to hk_transit_app/docs/."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import os
import pathlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
PUBLISH_SCRIPT = ROOT / "tools" / "publish_remote_data.py"
SIGN_SCRIPT = ROOT / "tools" / "sign_manifest.py"
VERIFY_SCRIPT = ROOT / "tools" / "verify_manifest.py"
TRUSTED_KEYS_PATH = ROOT / "lib" / "config" / "trusted_keys.dart"
OUT_DIR = ROOT / "tools" / "out" / "remote_data"
MANIFEST_PATH = OUT_DIR / "manifest.json"
REPO_URL = "https://github.com/dominicwong437-ops/hk_transit_app.git"
LIVE_BASE_URL = "https://dominicwong437-ops.github.io/hk_transit_app"
LIVE_MANIFEST_URL = f"{LIVE_BASE_URL}/manifest.json"
POLL_TIMEOUT_SEC = 120
POLL_INTERVAL_SEC = 5


def _normalize_lf(path: pathlib.Path) -> None:
    if not path.exists():
        return
    raw = path.read_bytes()
    lf = raw.replace(b"\r\n", b"\n")
    if lf != raw:
        path.write_bytes(lf)


def _lookup_trusted_pub(key_id: str | None) -> str | None:
    if not key_id or not TRUSTED_KEYS_PATH.exists():
        return None
    text = TRUSTED_KEYS_PATH.read_text(encoding="utf-8")
    pattern = re.compile(
        r"keyId\s*:\s*['\"]" + re.escape(key_id) + r"['\"].*?publicKeyBase64\s*:\s*['\"]([^'\"]+)['\"]",
        re.S,
    )
    match = pattern.search(text)
    return match.group(1) if match else None


def _sign_and_verify(manifest_path: pathlib.Path, key_path: str, key_id: str | None) -> bool:
    _normalize_lf(manifest_path)
    sign_cmd = [sys.executable, str(SIGN_SCRIPT), str(manifest_path), "--key", key_path, "--no-bump"]
    if key_id:
        sign_cmd.extend(["--key-id", key_id])
    sign_proc = subprocess.run(sign_cmd, cwd=str(ROOT), capture_output=True, text=True)
    if sign_proc.stdout:
        print(sign_proc.stdout.rstrip())
    if sign_proc.stderr:
        print(sign_proc.stderr.rstrip(), file=sys.stderr)
    if sign_proc.returncode != 0:
        print(f"Error: sign_manifest.py failed with exit code {sign_proc.returncode}", file=sys.stderr)
        return False

    sig_path = manifest_path.with_suffix(".json.sig")
    _normalize_lf(manifest_path)
    _normalize_lf(sig_path)

    resolved_key_id = key_id
    if not resolved_key_id and sig_path.exists():
        try:
            resolved_key_id = json.loads(sig_path.read_text(encoding="utf-8")).get("keyId")
        except Exception:
            resolved_key_id = None

    pub_b64 = _lookup_trusted_pub(resolved_key_id) or ""
    verify_cmd = [
        sys.executable,
        str(VERIFY_SCRIPT),
        str(manifest_path),
        "--pub",
        pub_b64,
        "--sig",
        str(sig_path),
    ]
    verify_proc = subprocess.run(verify_cmd, cwd=str(ROOT), capture_output=True, text=True)
    if verify_proc.stdout:
        print(verify_proc.stdout.rstrip())
    if verify_proc.stderr:
        print(verify_proc.stderr.rstrip(), file=sys.stderr)
    if verify_proc.returncode != 0:
        print(f"Error: verify_manifest.py failed with exit code {verify_proc.returncode}", file=sys.stderr)
        return False
    return True


def _count_routes_by_opcode(raw_bytes: bytes) -> dict[str, int]:
    decoded = json.loads(gzip.decompress(raw_bytes).decode("utf-8"))
    if not isinstance(decoded, dict):
        raise ValueError("route_geometries.bin root is not a JSON object")
    counts: dict[str, int] = {}
    for key in decoded:
        op = str(key).split("|", 1)[0]
        counts[op] = counts.get(op, 0) + 1
    return counts


def _check_route_geom_coverage(
    old_bytes: bytes,
    new_bytes: bytes,
    max_drop_ratio: float = 0.05,
) -> list[str]:
    old_counts = _count_routes_by_opcode(old_bytes)
    new_counts = _count_routes_by_opcode(new_bytes)
    failures: list[str] = []
    for op in sorted(old_counts, key=lambda x: (int(x) if x.isdigit() else 999999, x)):
        old_n = old_counts[op]
        new_n = new_counts.get(op, 0)
        if old_n <= 0:
            continue
        if new_n == 0:
            failures.append(f"opCode {op}: old={old_n}, new=0 (disappeared)")
        elif (old_n - new_n) / old_n > max_drop_ratio:
            drop_pct = (old_n - new_n) / old_n * 100.0
            failures.append(f"opCode {op}: old={old_n}, new={new_n} (dropped {drop_pct:.1f}%)")
    return failures


def _run_publish(
    seed_from: pathlib.Path | None = None,
    min_versions: list[str] | None = None,
    only: str | None = None,
    route_geometries: pathlib.Path | None = None,
) -> int:
    cmd = [sys.executable, str(PUBLISH_SCRIPT)]
    if seed_from is not None:
        cmd.extend(["--seed-from", str(seed_from)])
    if only is not None:
        cmd.extend(["--only", only])
    if route_geometries is not None:
        cmd.extend(["--route-geometries", str(route_geometries)])
    for spec in min_versions or []:
        cmd.extend(["--min-version", spec])
    proc = subprocess.run(
        cmd,
        cwd=str(ROOT),
        capture_output=True,
        text=True,
    )
    if proc.stdout:
        print(proc.stdout.rstrip())
    if proc.stderr:
        print(proc.stderr.rstrip(), file=sys.stderr)
    if proc.returncode != 0:
        raise RuntimeError(f"publish_remote_data.py failed with exit code {proc.returncode}")

    for line in proc.stdout.splitlines():
        if line.startswith("Removed:"):
            val = line.split(":", 1)[1].strip()
            if val != "none":
                raise RuntimeError(f"Aborting: publish_remote_data.py reported removed files: {val}")

    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    return int(manifest["dataVersion"])


def _make_askpass_script(tmpdir: pathlib.Path) -> pathlib.Path:
    script = tmpdir / "git_askpass.sh"
    script.write_text(
        "#!/bin/sh\n"
        "case \"$1\" in\n"
        "  *Username*) echo \"x-access-token\" ;;\n"
        "  *Password*) echo \"$GITHUB_TOKEN\" ;;\n"
        "  *) echo \"\" ;;\n"
        "esac\n",
        encoding="utf-8",
    )
    script.chmod(stat.S_IRWXU)
    return script


def _git(args: list[str], cwd: pathlib.Path, env: dict[str, str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )


def _poll_live_manifest(expected_version: int) -> bool:
    deadline = time.monotonic() + POLL_TIMEOUT_SEC
    attempt = 0
    while time.monotonic() < deadline:
        attempt += 1
        url = f"{LIVE_MANIFEST_URL}?t={int(time.time())}"
        req = urllib.request.Request(url, headers={"Cache-Control": "no-cache"})
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                live_ver = data.get("dataVersion")
                if live_ver == expected_version:
                    print(f"Live manifest.json verified: dataVersion={live_ver} (attempt {attempt})")
                    return True
                print(f"Polling live manifest.json (attempt {attempt}): dataVersion={live_ver}, waiting for {expected_version}...")
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
            print(f"Polling live manifest.json (attempt {attempt}): {exc}")
        time.sleep(POLL_INTERVAL_SEC)
    return False


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _docs_data_matches(docs_dir: pathlib.Path, out_dir: pathlib.Path) -> bool:
    docs_manifest_path = docs_dir / "manifest.json"
    local_manifest_path = out_dir / "manifest.json"
    if not docs_manifest_path.exists() or not local_manifest_path.exists():
        return False

    remote_manifest = json.loads(docs_manifest_path.read_text(encoding="utf-8"))
    local_manifest = json.loads(local_manifest_path.read_text(encoding="utf-8"))
    remote_files = {
        k: (v.get("sha256"), v.get("version"))
        for k, v in remote_manifest.get("files", {}).items()
    }
    local_files = {
        k: (v.get("sha256"), v.get("version"))
        for k, v in local_manifest.get("files", {}).items()
    }
    if remote_files != local_files:
        return False

    for src in sorted(out_dir.iterdir()):
        if not src.is_file() or src.name == "manifest.json":
            continue
        dst = docs_dir / src.name
        if not dst.exists():
            return False
        if _sha256_bytes(dst.read_bytes()) != _sha256_bytes(src.read_bytes()):
            return False
    return True


def _verify_live_files() -> bool:
    url = f"{LIVE_MANIFEST_URL}?t={int(time.time())}"
    req = urllib.request.Request(url, headers={"Cache-Control": "no-cache"})
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            manifest = json.loads(resp.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        print(f"Error fetching live manifest.json: {exc}", file=sys.stderr)
        return False

    files = manifest.get("files", {})
    all_ok = True
    for name, meta in sorted(files.items()):
        expected_sha = meta.get("sha256", "")
        rel_url = meta.get("url", name)
        file_url = f"{LIVE_BASE_URL}/{rel_url}?t={int(time.time())}"
        file_req = urllib.request.Request(file_url, headers={"Cache-Control": "no-cache"})
        try:
            with urllib.request.urlopen(file_req, timeout=15) as fresp:
                actual_sha = _sha256_bytes(fresp.read())
        except (urllib.error.URLError, TimeoutError) as exc:
            print(f"MISMATCH {name}: fetch error ({exc})")
            all_ok = False
            continue
        if actual_sha == expected_sha:
            print(f"OK {name} ({actual_sha[:12]})")
        else:
            print(f"MISMATCH {name}: expected {expected_sha}, got {actual_sha}")
            all_ok = False
    return all_ok


def main() -> int:
    parser = argparse.ArgumentParser(description="Push remote data bundle to GitHub Pages docs/.")
    parser.add_argument("--dry-run", action="store_true", help="Do everything except push; print file list and diff.")
    parser.add_argument("--verify-live", action="store_true", help="Verify live site files against live manifest.json.")
    parser.add_argument(
        "--min-version",
        action="append",
        default=[],
        metavar="NAME=N",
        help="Repeatable floor version passed through unchanged to publish_remote_data.py.",
    )
    parser.add_argument("--key", default=None, help="Path to Ed25519 private key PEM for signing manifest.json.")
    parser.add_argument("--key-id", default=None, help="Key ID passed to sign_manifest.py.")
    parser.add_argument(
        "--route-geometries",
        type=pathlib.Path,
        default=None,
        help="Geometry-only mode: update only route_geometries.bin from PATH, leaving all other remote files untouched.",
    )
    args = parser.parse_args()

    if args.verify_live:
        return 0 if _verify_live_files() else 1

    geom_path: pathlib.Path | None = None
    if args.route_geometries is not None:
        geom_path = args.route_geometries.expanduser().resolve()
        if not geom_path.exists():
            print(f"Error: route_geometries.bin not found: {geom_path}", file=sys.stderr)
            return 1

    token = os.environ.get("GITHUB_TOKEN", "").strip()
    if not token and not args.dry_run:
        print("Error: GITHUB_TOKEN environment variable is not set.", file=sys.stderr)
        return 1

    tmpdir = pathlib.Path(tempfile.mkdtemp(prefix="hk_transit_push_"))
    try:
        git_env = os.environ.copy()
        git_env["GIT_TERMINAL_PROMPT"] = "0"
        if token:
            askpass = _make_askpass_script(tmpdir)
            git_env["GIT_ASKPASS"] = str(askpass)

        repo_dir = tmpdir / "repo"
        _git(["clone", "--depth", "1", REPO_URL, str(repo_dir)], cwd=tmpdir, env=git_env)

        docs_dir = repo_dir / "docs"
        docs_dir.mkdir(parents=True, exist_ok=True)

        if geom_path is not None:
            remote_geom_path = docs_dir / "route_geometries.bin"
            fallback_geom_path = ROOT / "assets" / "route_geometries.bin"
            if remote_geom_path.exists():
                base_geom_bytes = remote_geom_path.read_bytes()
            elif fallback_geom_path.exists():
                base_geom_bytes = fallback_geom_path.read_bytes()
            else:
                print(
                    f"Error: No baseline route_geometries.bin found in remote docs/ or {fallback_geom_path}.",
                    file=sys.stderr,
                )
                return 1
            try:
                guard_failures = _check_route_geom_coverage(base_geom_bytes, geom_path.read_bytes())
            except Exception as exc:
                print(f"Error: Coverage guard failed to parse route_geometries.bin: {exc}", file=sys.stderr)
                return 1
            if guard_failures:
                print("Error: Coverage guard aborted route_geometries.bin publish:", file=sys.stderr)
                for msg in guard_failures:
                    print(f"  {msg}", file=sys.stderr)
                return 1

        try:
            if geom_path is not None:
                data_version = _run_publish(
                    docs_dir,
                    args.min_version,
                    only="route_geometries.bin",
                    route_geometries=geom_path,
                )
            else:
                data_version = _run_publish(docs_dir, args.min_version)
        except Exception as exc:
            print(f"Error: {exc}", file=sys.stderr)
            return 1

        if _docs_data_matches(docs_dir, OUT_DIR):
            print("No data changes; nothing to push")
            return 0

        if not args.key:
            if not args.dry_run:
                print("Error: Data changed but no --key was provided for signing.", file=sys.stderr)
                return 1
        elif not _sign_and_verify(MANIFEST_PATH, args.key, args.key_id):
            return 1

        copied_files: list[str] = []
        if geom_path is not None:
            for name in ("route_geometries.bin", "manifest.json", "manifest.json.sig"):
                src = OUT_DIR / name
                if src.is_file():
                    shutil.copy2(src, docs_dir / name)
                    copied_files.append(f"docs/{name}")
        else:
            for src in sorted(OUT_DIR.iterdir()):
                if src.is_file():
                    shutil.copy2(src, docs_dir / src.name)
                    copied_files.append(f"docs/{src.name}")

        status = _git(["status", "--porcelain", "--", "docs/"], cwd=repo_dir, env=git_env)
        if not status.stdout.strip():
            print("No data changes; nothing to push")
            return 0

        if args.dry_run:
            print("[DRY-RUN] Files in docs/ to sync:")
            for f in copied_files:
                print(f"  {f}")
            print("[DRY-RUN] Git status (docs/):")
            print(status.stdout.rstrip())
            diff = _git(["diff", "--", "docs/"], cwd=repo_dir, env=git_env)
            if diff.stdout:
                print("[DRY-RUN] Git diff (docs/):")
                print(diff.stdout.rstrip())
            print(f"[DRY-RUN] Would commit: 'Update remote data v{data_version}' and push to main.")
            return 0

        _git(["config", "user.name", "hk-commute-bot"], cwd=repo_dir, env=git_env)
        _git(["config", "user.email", "noreply@github.com"], cwd=repo_dir, env=git_env)
        _git(["add", "--", "docs/"], cwd=repo_dir, env=git_env)
        _git(["commit", "-m", f"Update remote data v{data_version}"], cwd=repo_dir, env=git_env)
        _git(["push", "origin", "main"], cwd=repo_dir, env=git_env)
        print(f"Pushed 'Update remote data v{data_version}' to main.")

        if not _poll_live_manifest(data_version):
            print(f"Warning: Timed out after {POLL_TIMEOUT_SEC}s waiting for live dataVersion={data_version}.", file=sys.stderr)
            return 1
        if not _verify_live_files():
            print("Error: Live file sha256 verification failed.", file=sys.stderr)
            return 1
        return 0
    except subprocess.CalledProcessError as exc:
        print(f"Git command failed (exit {exc.returncode}): {exc.stderr.strip()}", file=sys.stderr)
        return 1
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
