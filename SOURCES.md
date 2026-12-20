# Data Sources & Attribution

## Ferry Timetables & Fares

- **Kept ferry routes (Star Ferry & Sun Ferry)**: Official timetables and fares sourced from Transport Department Open Data (`hk-td-wcms_8-ferry-services-tt-ft`), Star Ferry, and Sun Ferry Services Company Limited.
- **Hidden non-Star / non-Sun ferry & kaito routes**: Hidden in app UI via `assets/route_flags.json` (`"hd": 1`) while preserving positional DB route indices.

## Bus Interchange (BBI) Data (`assets/hkbus_wiki_bbi.bin`)

- **Interchange concession rules**: Derived from [香港巴士大典 (hkbus.fandom.com)](https://hkbus.fandom.com/), used under **CC-BY-SA 3.0**.

## Walking Distance Matrix (`assets/walk_matrix.bin`)

- **OSM walking road network distances**: Derived from **© OpenStreetMap contributors** under **ODbL** (Geofabrik Hong Kong extract `2026-12-01`; matrix generated `2026-12-02`, 117,456 place–stop/exit pairs).

## Vector Map Tiles (`assets/map/hong-kong.pmtiles`)

- **OpenStreetMap-derived map tiles (default map)**: © OpenStreetMap contributors under **ODbL**. Source: Geofabrik Hong Kong extract built via `dominicwong437-ops/hk-pmtiles-generation` run `50575196908`; tiles produced by Protomaps basemaps. Lands Department CSDI raster tiles remain the automatic fallback and explicit raster mode (`--dart-define=MAP_ENGINE=raster`).

