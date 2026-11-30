# HK Commute

香港公共交通行程規劃應用程式，整合即時到站時間（ETA）、車費與轉乘優惠（BBI）、離線地點搜尋及附近車站地圖。  
支援港鐵、九巴、城巴、龍運、專線小巴、渡輪及電車，並可透過已簽署的遠端資料管線更新車費、地點及路線資料庫。

## 專案結構

- `lib/` — 應用程式原始碼（`config/`、`controllers/`、`data/`、`l10n/`、`models/`、`screens/`、`services/`、`theme/`、`widgets/`）
- `assets/` — 內置離線資料庫（`hk_transit_db.bin`、`hk_places.json`、車費/BBI 設定及版本清單 `bundled_data_versions.json`）
- `tools/` — 資料建置、比對、簽署、發佈及 CI 檢查腳本（如 `build_places.py`、`publish_remote_data.py`、`sign_manifest.py`、`ci_check.sh`）
- `test/` — 單元、Widget 及整合測試套件
- `docs/` — 遠端資料簽署與二進位資料更新設計文件

## 開發

環境需求：Flutter `3.50.0`（Dart SDK `^3.14.0`）、Java 17、Python 3（測試需安裝 `openpyxl==3.1.5`）。

```bash
flutter pub get
flutter run
```

提交前請執行本地 CI 檢查（與 GitHub Actions 步驟一致；**任何 warning 均會令 CI 失敗**）：

```bash
./tools/ci_check.sh
```

隨機排序測試範例（檢查測試隔離性）：

```bash
flutter test --test-randomize-ordering-seed=1137
```

## CI

建置流程定義於 [.github/workflows/build-apk.yml](.github/workflows/build-apk.yml)：

- **手動觸發**：於 GitHub Actions 頁面執行 `workflow_dispatch`，建置完成後於該次執行的 Artifacts 下載 `hk-commute-release-apks`（保留 14 天）。
- **標籤發佈**：推送 `v*` tag（如 `git tag v1.0.1 && git push --tags`），建置完成後自動上傳 split-per-abi Release APK 至 GitHub Release。

## 遠端資料

- Manifest 位置：`hk_transit_app` 儲存庫內的 `docs/manifest.json`（配對簽章 `docs/manifest.json.sig`）。
- 簽署方式：Ed25519 分離簽章，App 內置信任公鑰 `keyId` 定義於 [lib/config/trusted_keys.dart](lib/config/trusted_keys.dart)。
- 發佈與簽署指引：
  - [docs/remote_data_signing.md](docs/remote_data_signing.md)（金鑰產生、簽署、輪換與防回滾）
  - [docs/remote_binary_data.md](docs/remote_binary_data.md)（`hk_transit_db.bin` 驗證、LKG 備援與省電模式規則）
  - [tools/data/README.md](tools/data/README.md)（資料更新與發佈步驟）

> **注意**：切勿直接將 `tools/out/remote_data/manifest.json` 覆蓋至正式 `docs/manifest.json`；私鑰必須保存在儲存庫以外（預設 `~/.hk_commute_signing/`），切勿提交至 Git。

## 資料來源與授權

詳見 [tools/data/SOURCES.md](tools/data/SOURCES.md)（包含 `© OpenStreetMap contributors (ODbL)` 授權聲明及政府開放資料來源）。

## 診斷

於 App 內開啟 **設定 > 診斷 / 上次錯誤**，可檢視並複製最近未捕捉錯誤紀錄、遠端資料檔案狀態（來源、版本、SHA-256 前綴、上次檢查時間及拒絕原因），以及上次搜尋查詢與前 8 筆結果評分詳情。

## 已知限制

- 賽馬日馬場特別路線資料缺失。
- 約 220 條官方路線缺少車站序列資料。
- 舊版 APK 在遠端 `manifest.json` 包含 `.bin` 項目時可能顯示更新失敗（不影響離線使用）。
- 部分渡輪航程時間覆寫設定維護於 [tools/ferry_journey_overrides.json](tools/ferry_journey_overrides.json)。
- 以下地標尚待補齊座標（可手動加入 `tools/data/place_extras.json`）：恒生銀行總行大廈、渣打銀行大廈、環球貿易廣場。
