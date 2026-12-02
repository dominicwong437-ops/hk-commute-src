# Local Place Data Sources (`tools/data/`)

To expand `assets/hk_places.json` to 5,000–30,000 records, place downloaded open-data extracts in `tools/data/` and run:

```bash
python3 tools/build_places.py
```

## Environment Note
In the build VM, `https://overpass-api.de/api/status` (OpenStreetMap Overpass API) was unreachable/blocked. Download the external extracts on a machine with full internet access and drop them into `tools/data/`.

## Expected Input Files

### 1. `tools/data/osm_hk_places.json` (OpenStreetMap HK Extract — ODbL)
- **Source**: Geofabrik Hong Kong PBF (`https://download.geofabrik.de/asia/china/hong-kong-latest.osm.pbf`) or Overpass API (`https://overpass-api.de/api/interpreter`)
- **Format**: JSON array of objects:
  ```json
  [
    {
      "id": "osm_node_123456",
      "zh": "時代廣場",
      "en": "Times Square",
      "lat": 22.2783,
      "lng": 114.1822,
      "type": "mall",
      "aliases": ["Times Square Causeway Bay"]
    }
  ]
  ```

### 2. `tools/data/datagovhk_places.json` (DATA.GOV.HK Open Datasets)
- **Sources**:
  - Hospital Authority Hospitals/Institutions: `https://www.ha.org.hk/opendata/facility-hosp.json`
  - Housing Authority Shopping Centres: `https://www.housingauthority.gov.hk/datagovhk/shopping-centres.json`
  - LCSD Sports Grounds: `https://www.lcsd.gov.hk/datagovhk/facility/facility-sg.json`
  - LCSD Public Libraries / Markets / Schools: `https://data.gov.hk/en-data/dataset`
- **Format**: Same JSON array schema as above (`id`, `zh`, `en`, `lat`, `lng`, `type`, optional `aliases`).

## Remote Update (`hk_transit_app` Data Repo)
To publish `assets/hk_places.json` via `RemoteDataService`:
1. Compute SHA-256: `sha256sum assets/hk_places.json`
2. Upload `hk_places.json` to the `hk_transit_app` data repo root.
3. Add an entry to `manifest.json` in `hk_transit_app`:
   ```json
   "hk_places.json": {
     "version": 1,
     "sha256": "<64-char-hex-sha256>"
   }
   ```

## Publishing `hk_transit_db.bin` Remote Updates

1. Validate and stage the updated bundle (also writes `tools/data/last_db_diff.md`):
   ```bash
   python3 tools/publish_remote_data.py
   ```
2. Copy `tools/out/remote_data/hk_transit_db.bin` into the data repo (`hk_transit_app/docs/hk_transit_db.bin`) and update `hk_transit_app/docs/manifest.json` with the generated `hk_transit_db.bin` entry (`url`, `sha256`, `size`, `version`, `minAppSchema`, `minAppVersion`).
3. Sign and verify the manifest:
   ```bash
   python3 tools/sign_manifest.py /path/to/hk_transit_app/docs/manifest.json --key ~/.hk_commute_signing/ed25519_private.pem
   python3 tools/verify_manifest.py /path/to/hk_transit_app/docs/manifest.json --pub <publicKeyBase64>
   ```
4. Commit and push `docs/hk_transit_db.bin`, `docs/manifest.json`, and `docs/manifest.json.sig` to `hk_transit_app`.

## Precomputing `assets/walk_matrix.bin` (OSM Walking Distances)

Requires Docker and internet access to download Geofabrik's Hong Kong PBF extract:
```bash
python3 tools/build_walk_matrix.py --workdir /tmp/hk_osrm_walk
```
