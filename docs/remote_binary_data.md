# Remote Binary Data (`hk_transit_db.bin`) Design

## 1. Current DB Format (`assets/hk_transit_db.bin`)
- **Encoding**: Standard gzip-compressed UTF-8 JSON (magic bytes `1f 8b 08 08`, ~877 KB).
- **Top-level keys**: `stops` (14,885), `routes` (3,591), `mtrFares` (13,482), `kmbBbi` (1,307), `holidays` (51).
- **Operators (`opCode`)**: `0..11` (KMB, CTB, MTR, LWB, GMB, Ferry, etc.).
- **Embedded version**: None in the binary today.

## 2. Bundled Version Source (No Hard-Coded Constants)
- Binary assets record their bundled version in `assets/bundled_data_versions.json` (e.g. `{"hk_transit_db.bin": 1}`), maintained by `tools/publish_remote_data.py` and loaded at runtime by `RemoteDataService`.
- JSON assets with a top-level `"version"` field (like `hk_places.json`) continue reading `"version"` from their own JSON.
- Adding future `.bin` assets (`route_geometries.bin`, `kmb_bbi_rules.bin`, `hkbus_wiki_bbi.bin`) only requires adding their entry to `assets/bundled_data_versions.json` and calling `RemoteDataService.instance.loadBytes(...)`.

## 3. Manifest Compatibility Rules
Each manifest entry under `files` supports:
- `url`, `sha256`, `version` (int)
- `minAppSchema` (int, required): ignored if `minAppSchema > kDataSchemaVersion`
- `maxAppSchema` (int, optional): ignored if `maxAppSchema < kDataSchemaVersion`
- `minAppVersion` (semver string, optional): ignored if `appVersion < minAppVersion`

Incompatible entries are skipped and logged to `ErrorDiagnosticsService`.

### Backwards Compatibility with Released APKs
Current released APKs call `utf8.decode` + `jsonDecode` in `RemoteDataService._validate`; a `.bin` gzip payload fails `utf8.decode`/`jsonDecode` and is silently ignored (`continue`), so publishing `hk_transit_db.bin` in `manifest.json` does not break older APKs.

## 4. Download, Validation & Atomic Cache
- **Signature first**: Ed25519 signature (`manifest.json.sig`) and anti-rollback (`dataVersion`) are verified before any file is fetched.
- **Size cap & timeout**: 20 MB max (`maxBinarySizeBytes`), 5s HTTP timeout, streamed/checked before writing.
- **Atomic write**: Write to `<name>.tmp`, verify SHA-256 and binary validator, promote current valid cache to `<name>.lkg` (last-known-good), then atomically rename `<name>.tmp` -> `<name>`. Partial files are deleted in `finally`.
- **Eco / Data-Saver Mode**: Automatic background checks skip `.bin` files (> 500 KB) while `AppPrefs.instance.ecoDataSaver` is enabled; manual **立即檢查資料更新** always downloads.

## 5. Sanity Checks, Fallback & Rollback
Before `TransitDatabase` uses a cached `.bin`, it parses the gzip JSON in a `try` block and checks:
1. `stops`, `routes`, `mtrFares` non-empty and within ±50% of the bundled baseline counts.
2. No `NaN` or negative fares in routes or `mtrFares`.
3. Required core operators present (e.g. KMB `0`, CTB `1`, MTR `2`).

On any failure:
1. Delete the bad cache file.
2. Persist its `sha256` under `remote_data_bad_sha_<name>` so the same bad payload is not re-downloaded until `version`/`sha256` changes in the manifest.
3. Log the exact failed check to `ErrorDiagnosticsService`.
4. Fall back to `<name>.lkg` (last-known-good); if missing or invalid, fall back to the bundled `assets/hk_transit_db.bin`.

## 6. Apply Timing
- `TransitDatabase.initDatabase()` loads the validated cached DB at cold start.
- Downloads during an active session are cached on disk and take effect on the next app restart (toast: `"已下載新路線資料（重啟後生效，X.X MB）"`).
