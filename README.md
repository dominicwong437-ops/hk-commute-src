
## GitHub Actions APK Build & Release

### 1. Create a Private Repository & Push Source
```bash
gh repo create <owner>/hk-commute --private --source=. --remote=origin --push
```

### 2. Create an Android Release Keystore & Base64-Encode It
```bash
keytool -genkey -v -keystore release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias hk_commute
base64 -w 0 release.jks > release.jks.b64   # macOS: base64 -i release.jks -o release.jks.b64
```
> Keep `release.jks` and `key.properties` out of git (both are in `.gitignore`).

### 3. Add Repository Secrets
In GitHub **Settings → Secrets and variables → Actions → New repository secret**, add:
- `ANDROID_KEYSTORE_BASE64`: contents of `release.jks.b64`
- `KEYSTORE_PASSWORD`: keystore password
- `KEY_ALIAS`: `hk_commute`
- `KEY_PASSWORD`: key password

*(If these secrets are omitted, the workflow falls back to debug signing.)*

### 4. Trigger the Build & Download APKs
- **Manual (`workflow_dispatch`)**: Go to **Actions → Build Release APK → Run workflow**. Download `hk-commute-release-apks` from the run's **Artifacts** section (14-day retention).
- **Tag push (`v*`)**:
  ```bash
  git tag v1.0.0 && git push origin v1.0.0
  ```
  The three ABI APKs (`arm64-v8a`, `armeabi-v7a`, `x86_64`) are published to the GitHub **Release** for that tag.
