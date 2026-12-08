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
   python3 tools/build_transit_db.py --hb <path/to/routeFareList.min.json> --base assets/hk_transit_db.bin --out /tmp/hk_transit_db.bin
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
