# Transit Data Update Runbook (`hk-commute-src` -> `hk_transit_app`)

## Prerequisites
- Python 3.12+
- Local clone of `hk-commute-src` and data repo `C:\Users\Ycwon\hk_transit_app` (or `/home/antigravity/dominicwong437-ops/hk_transit_app`).
- Ed25519 signing key `key-20261203-1730` (generated/managed outside repo via `tools/gen_signing_key.py`, default `~/.hk_commute_signing`).
- Inputs: `routeFareList.min.json` (hkbus), `tools/official/official_routes.csv` (TD), `tools/stale_routes.json`, and LandsD 3D Pedestrian Network `/tmp/ped_net/PedestrianRoute.geojson` (only if `walk_matrix.bin` needs rebuild).

## Refresh Command Order
Run from `hk-commute-src` root:

1. **Rebuild transit database (`assets/hk_transit_db.bin`)**
   ```bash
   python3 tools/build_transit_db.py --hb <path/to/routeFareList.min.json> --base assets/hk_transit_db.bin --kaito tools/kaito_ferry.json --nlb-fares tools/nlb_holiday_fares.json --out /tmp/hk_transit_db.bin
   ```
2. **Rebuild route flags (`assets/route_flags.json`)**
   ```bash
   python3 tools/build_route_flags.py --stale tools/stale_routes.json --hb <path/to/routeFareList.min.json>
   ```
3. **Compare DB & fares against baseline / TD official CSV**
   ```bash
   python3 tools/compare_transit_db.py --normalize assets/hk_transit_db.bin /tmp/hk_transit_db.bin
   python3 tools/compare_fares.py
   ```
   Verify `non-allowlisted=0` in `compare_fares.py`, then copy `/tmp/hk_transit_db.bin` to `assets/hk_transit_db.bin`.
4. **Rebuild walk matrix (only if new stops/exits were added)**
   ```bash
   nohup python3 tools/build_walk_matrix_gov.py --geojson /tmp/ped_net/PedestrianRoute.geojson --merge-old assets/walk_matrix.bin --out /tmp/walk_matrix.bin > /tmp/build_wmb.log 2>&1 &
   ```
   Verify `/tmp/walk_matrix.bin` before copying to `assets/walk_matrix.bin`.
5. **Stage remote data bundle & bump versions**
   ```bash
   python3 tools/publish_remote_data.py --seed-from <path/to/hk_transit_app/docs> --out-dir <path/to/hk_transit_app/docs>
   ```
   - **Version-bump rules**:
     - `manifest.json` `dataVersion` must be strictly greater than current live (`13` -> `>= 14`).
     - Per-file remote version in `manifest.json` must be **strictly greater** (`remoteVersion > bundledVersion`, see `lib/services/remote_data_service.dart:674`) than `assets/bundled_data_versions.json`: e.g. `walk_matrix.bin` bundled `11` -> remote must be `>= 12`.
6. **Sign & verify `docs/manifest.json`**
   ```bash
   python3 tools/sign_manifest.py --key <path/to/key-20261203-1730.pem> --key-id key-20261203-1730 <path/to/hk_transit_app/docs/manifest.json>
   python3 tools/verify_manifest.py --pub <base64_pub> <path/to/hk_transit_app/docs/manifest.json>
   ```

## Windows Publish Notes (`hk_transit_app`)
- `.gitattributes` must contain `docs/* -text` so binary/signature files are not LF-rewritten.
- Signature files use CRLF; always stage with explicit-path `git add docs/...` (never `git add -A`).
- Verify `git show :docs/manifest.json` byte length (`2090` / CRLF `65` lines) before pushing.
- Dry-run & post-publish verification:
  ```bash
  python3 tools/push_remote_data.py --dry-run
  curl -fsSL https://dominicwong437-ops.github.io/hk_transit_app/manifest.json | head -n 20
  ```

## Rollback
- In `hk_transit_app`: `git revert <commit>` and push, or restore previous `docs/` files + re-sign with bumped `dataVersion`.

## Publishing `walk_matrix.bin` (WMB2) & Version Floor Flow (Windows)
1. **Sync tools**: The Windows publisher folder is not a git clone; copy updated `tools/publish_remote_data.py`, `tools/sign_manifest.py`, and `tools/verify_manifest.py` from `hk-commute-src/tools/` before running.
2. **Publish (with `--min-version`)**:
   ```powershell
   python tools\publish_remote_data.py --seed-from C:\Users\Ycwon\hk_transit_app\docs --only walk_matrix.bin --min-version walk_matrix.bin=12 --out-dir tools\out\remote_data
   ```
   (`publish_remote_data.py` fails if any updated file's remote version `<= assets/bundled_data_versions.json` unless `--allow-stale-remote` is passed.)
3. **Sign (`key-20261203-1730`, `<key>.keyid` sidecar)**:
   ```powershell
   python tools\sign_manifest.py tools\out\remote_data\manifest.json --key C:\path\to\key-20261203-1730.pem --no-bump
   ```
   Note: `sign_manifest.py` rewrites `manifest.json` using platform text newlines (CRLF on Windows, LF on Linux); `hk_transit_app/.gitattributes` sets `docs/* -text` so `git` preserves exact signed bytes.
4. **Verify**:
   ```powershell
   python tools\verify_manifest.py tools\out\remote_data\manifest.json --pub-key VLyaLJ+r52fVW/iEcAQJQyv3cZ3eAxvgChWysoSmfA8=
   ```
5. **Copy ONLY changed files, explicit `git add`, verify bytes, push, verify live**:
   ```powershell
   copy tools\out\remote_data\walk_matrix.bin C:\Users\Ycwon\hk_transit_app\docs\walk_matrix.bin
   copy tools\out\remote_data\manifest.json C:\Users\Ycwon\hk_transit_app\docs\manifest.json
   copy tools\out\remote_data\manifest.json.sig C:\Users\Ycwon\hk_transit_app\docs\manifest.json.sig
   git -C C:\Users\Ycwon\hk_transit_app add docs\walk_matrix.bin docs\manifest.json docs\manifest.json.sig
   git -C C:\Users\Ycwon\hk_transit_app show :docs/manifest.json | python -c "import sys; b=sys.stdin.buffer.read(); print('len=', len(b), 'CRLF=', b.count(b'\r\n'))"
   git -C C:\Users\Ycwon\hk_transit_app commit -m "data: publish walk_matrix.bin v12"
   git -C C:\Users\Ycwon\hk_transit_app push
   curl -fsSL https://dominicwong437-ops.github.io/hk_transit_app/manifest.json | head -n 20
   ```
