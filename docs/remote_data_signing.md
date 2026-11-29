# Remote Data Manifest Signing (Ed25519)

## 1. Overview
`RemoteDataService` fetches static JSON datasets (`hk_places.json`, `holidays.json`, `elderly_concession_exclusions.json`, `mtr_first_last_train.json`, `hk_island_polygon.json`, `bbi_rules_config.json`, `ferry_fares.json`) from `hk_transit_app`.
SHA-256 hashes in `manifest.json` only detect accidental corruption; an Ed25519 detached signature over the exact bytes of `manifest.json` prevents a compromised data repository or MITM from pushing malicious data.

## 2. Format
- **`manifest.json`**:
  - `schemaVersion` (`int`, currently `1`)
  - `manifestVersion` (`int`, monotonically increasing)
  - `expiresAt` (`string?`, optional ISO-8601 UTC timestamp)
  - `files` (`Map<String, {version, sha256, ...}>`)
- **`manifest.json.sig`** (detached signature over the exact UTF-8 bytes of `manifest.json`):
  ```json
  {
    "keyId": "key-2026-11",
    "signature": "<base64-encoded-64-byte-Ed25519-signature>"
  }
  ```

## 3. Trusted Keys & Rotation
- The app embeds `List<TrustedPublicKey>` (`{keyId, publicKeyBase64}`) in `lib/config/trusted_keys.dart`.
- Multiple keys can be listed simultaneously to support zero-downtime key rotation.
- If `trusted_keys.dart` contains a `TODO_REPLACE_WITH_REAL_KEY` placeholder, remote updates are **disabled** and logged (unless the debug-only `allowUnsignedForDebug` switch is enabled in non-release builds).

## 4. Verification Order & Anti-Rollback
1. Fetch `manifest.json` and `manifest.json.sig`.
2. Verify Ed25519 signature against `trustedKeys` matching `keyId`.
3. Check `manifestVersion >= highestAcceptedManifestVersion` (persisted in `SharedPreferences`; strictly monotonic on updates) and `expiresAt` (if present, must be in the future).
4. Fetch updated files and verify each file's `sha256` against `manifest.json` + schema validator.

## 5. Failure Behaviour
- Any signature, `manifestVersion` rollback, or expiry failure rejects **all** remote data, logs to `ErrorDiagnosticsService`, and falls back to previously verified cache (or bundled assets).
- Pre-signing cached files (from before `manifestVersion` tracking was introduced) are discarded once.

## 6. Pure-Dart Library Choice
- **`cryptography`** (`package:cryptography/cryptography.dart`, `Ed25519()`): pure Dart, works on Android/iOS/Linux release builds with zero native/FFI setup, tree-shakes to ~150 KB in release APKs.

## 7. User Guide: Key Generation, Signing & Rotation

### Generate a signing keypair (outside the repo)
```bash
python3 tools/gen_signing_key.py
# Writes private key to ~/.hk_commute_signing/ed25519_private.pem (chmod 600)
# Prints keyId and publicKeyBase64
```

### Add the public key to the app
Paste the printed `keyId` and `publicKeyBase64` into `lib/config/trusted_keys.dart`, replacing the `TODO_REPLACE_WITH_REAL_KEY` placeholder.

### Sign and publish `manifest.json`
```bash
python3 tools/sign_manifest.py /path/to/hk_transit_app/manifest.json --key ~/.hk_commute_signing/ed25519_private.pem --key-id <keyId>
python3 tools/verify_manifest.py /path/to/hk_transit_app/manifest.json --pub <publicKeyBase64>
# Push manifest.json + manifest.json.sig to hk_transit_app
```

### Key Rotation & Leak Response
- **Rotation**: Generate a new key, add it alongside the old key in `trusted_keys.dart`, ship an app update, then sign new manifests with the new key.
- **Key Leak**: Immediately remove the compromised `keyId` from `trusted_keys.dart`, ship an emergency app update, generate a new key, and re-sign `manifest.json` with a higher `manifestVersion`.
