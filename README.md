# HK_Commute

Flutter Hong Kong transit app integrating real-time ETAs, fares and BBI discounts, offline-first place search, and nearby stop maps across MTR, KMB, Citybus, LWB, GMB, ferry, and tram.

## 1. Overview

`HK_Commute` is a Flutter application for Hong Kong public transit route planning and live arrival tracking, backed by bundled offline datasets that can be updated remotely via a signed manifest pipeline.

## 2. Features

- **Local-first place search**: `assets/hk_places.json` (v8, 16,669 entries) with relevance ranking, deduplication, and place type chips.
- **Online GeoData fallback**: falls back to online GeoData search when needed, filtering non-place infrastructure entries via `assets/search_denylist.json` (with keyword bypass when the user explicitly searches for filtered terms).
- **Settings diagnostics**: displays remote data status, last search query and scoring details, and filtered online results deduplicated with `×N` counts.

## 3. Remote Data Updates

- **Signed manifest**: `docs/manifest.json` (in `hk_transit_app`) is verified with an Ed25519 detached signature (`docs/manifest.json.sig`) using `keyId` `key-20261129-124457`.
- **Schema rules**:
  - Top-level `schemaVersion` must stay `1`.
  - Per-entry `minAppSchema` / `maxAppSchema` control client compatibility.
  - The app sets `kDataSchemaVersion = 2`.
  - `hk_transit_db.bin` has `minAppSchema: 2`, so older APKs (`supportedSchemaVersion == 1`) skip it silently without failing.

## 4. Publishing Steps

1. Edit the data file, bump its `version`, and recompute its `sha256`.
2. Update the corresponding entry in `docs/manifest.json` and bump `dataVersion`.
3. Sign the manifest (this bumps `dataVersion` by default unless `--no-bump` is passed):
   ```bash
   python3 tools/sign_manifest.py --key <path> --key-id <id> [--no-bump] <manifest>
   ```
   This writes `<manifest>.sig` (`manifest.json.sig`).
4. Push the data repo (`hk_transit_app/docs/`).

## 5. Build and CI

Run local CI checks before committing:

```bash
./tools/ci_check.sh
```

Check that GitHub Actions are green before installing an APK.

## 6. Security

- Never commit tokens or private keys; keep the signing private key offline.
- When handling tokens in shell commands, read them without echoing:
  ```bash
  read -s -p "Token: " TOKEN && echo
  ```

## 7. Known Limitations

- Racecourse routes are missing.
- About 220 official routes lack stop data.

## 8. Roadmap

- Precomputed normalized keys for faster place matching.
- Ferry journey overrides.
- Periodic data rebuilds.
- Trimming restaurant/café entries from place data.
