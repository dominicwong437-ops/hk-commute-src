import hashlib
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import build_route_geometries as brg


def _write_geojson(path: pathlib.Path, coords_lng_lat: list[list[float]]) -> None:
    payload = {
        "type": "FeatureCollection",
        "features": [
            {
                "type": "Feature",
                "properties": {},
                "geometry": {"type": "LineString", "coordinates": coords_lng_lat},
            }
        ],
    }
    path.write_text(json.dumps(payload), encoding="utf-8")


def test_parse_route_key_with_pipe_in_route_no():
    op, bound, svc, gtfs_id = brg.parse_route_key("10|香港仔|香港-蒲台島蒲台|O|1|7000031")
    assert (op, bound, svc, gtfs_id) == ("10", "O", "1", "7000031")


def test_overlay_fallback_and_add_new(tmp_path: pathlib.Path):
    up = tmp_path / "up"
    up.mkdir()
    # Matching route 1001-O
    _write_geojson(up / "1001-O.json", [[114.17000, 22.30000], [114.17100, 22.30001], [114.17200, 22.30000]])
    # New DB route 2002-I
    _write_geojson(up / "2002-I.json", [[114.18000, 22.31000], [114.18200, 22.31200]])

    base = {
        "0|1|O|1|1001": [[22.30000, 114.17000], [22.30050, 114.17100], [22.30000, 114.17200]],
        "10|香港仔|香港-蒲台島蒲台|O|1|7000031": [[22.24800, 114.15500], [22.16200, 114.26000]],
    }
    db = {
        "routes": [
            [0, "1", "O", "1", 0, 0, 0, 0, [], "1001"],
            [4, "99", "I", "1", 0, 0, 0, 0, [], "2002"],
        ]
    }
    result, stats = brg.build_route_geometries(up, base, db, simplify_tolerance_m=5.0)
    # Overlaid route simplified (middle point ~1m off)
    assert result["0|1|O|1|1001"] == [[22.3, 114.17], [22.3, 114.172]]
    # Fallback keeps ferry key with '|' in routeNo
    assert result["10|香港仔|香港-蒲台島蒲台|O|1|7000031"] == base["10|香港仔|香港-蒲台島蒲台|O|1|7000031"]
    # New DB route added
    assert "4|99|I|1|2002" in result
    assert stats["overlaid_count"] == 1
    assert stats["kept_base_count"] == 1
    assert stats["added_keys"] == ["4|99|I|1|2002"]


def test_endpoint_guard_keeps_base(tmp_path: pathlib.Path):
    up = tmp_path / "up"
    up.mkdir()
    # Shifted start by >500m (~1.1km north)
    _write_geojson(up / "1001-O.json", [[114.17000, 22.31000], [114.17200, 22.31000]])

    base = {"0|1|O|1|1001": [[22.30000, 114.17000], [22.30000, 114.17200]]}
    result, stats = brg.build_route_geometries(up, base, None, endpoint_guard_m=500.0)
    assert result["0|1|O|1|1001"] == base["0|1|O|1|1001"]
    assert stats["endpoint_guarded"] == ["0|1|O|1|1001"]


def test_deterministic_gzip_output(tmp_path: pathlib.Path):
    data_a = {"b": [[22.3, 114.17], [22.31, 114.18]], "a": [[22.2, 114.15], [22.21, 114.16]]}
    data_b = {"a": [[22.2, 114.15], [22.21, 114.16]], "b": [[22.3, 114.17], [22.31, 114.18]]}
    out1 = tmp_path / "out1.bin"
    out2 = tmp_path / "out2.bin"
    b1 = brg.write_deterministic_gzip_json(out1, data_a)
    b2 = brg.write_deterministic_gzip_json(out2, data_b)
    assert hashlib.sha256(b1).hexdigest() == hashlib.sha256(b2).hexdigest()


def test_length_ratio_guard_keeps_base(tmp_path: pathlib.Path):
    up = tmp_path / "up"
    up.mkdir()
    # Base goes straight then big detour (~600m); new goes straight (~200m), ratio < 0.8
    base = {
        "1|S56|O|2|8326": [
            [22.30000, 114.17000],
            [22.30200, 114.17000],
            [22.30200, 114.17200],
            [22.30000, 114.17200],
        ]
    }
    _write_geojson(up / "8326-O.json", [[114.17000, 22.30000], [114.17200, 22.30000]])
    result, stats = brg.build_route_geometries(up, base, None)
    assert result["1|S56|O|2|8326"] == base["1|S56|O|2|8326"]
    assert stats["length_guarded"] == ["1|S56|O|2|8326"]


def test_far_midpoint_guard_keeps_base(tmp_path: pathlib.Path):
    up = tmp_path / "up"
    up.mkdir()
    # Base bows north by ~100m over a ~500m east-west span; new cuts straight across (>200m seg, midpoint ~100m off)
    base = {
        "0|10|O|1|1010": [
            [22.30000, 114.17000],
            [22.30090, 114.17250],
            [22.30000, 114.17500],
        ]
    }
    _write_geojson(up / "1010-O.json", [[114.17000, 22.30000], [114.17500, 22.30000]])
    result, stats = brg.build_route_geometries(up, base, None)
    assert result["0|10|O|1|1010"] == base["0|10|O|1|1010"]
    assert stats["midpoint_guarded"] == ["0|10|O|1|1010"]


def test_long_straight_segment_on_base_passes(tmp_path: pathlib.Path):
    up = tmp_path / "up"
    up.mkdir()
    # Long straight segment (~500m) lying directly on base should NOT be guarded
    base = {
        "0|11|O|1|1011": [
            [22.30000, 114.17000],
            [22.30000, 114.17250],
            [22.30000, 114.17500],
        ]
    }
    _write_geojson(up / "1011-O.json", [[114.17000, 22.30000], [114.17500, 22.30000]])
    result, stats = brg.build_route_geometries(up, base, None)
    assert stats["overlaid_count"] == 1
    assert stats["endpoint_guarded"] == []
    assert stats["length_guarded"] == []
    assert stats["midpoint_guarded"] == []
    assert result["0|11|O|1|1011"] == [[22.3, 114.17], [22.3, 114.175]]
