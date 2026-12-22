"""Tests for tools/refresh_official_routes.py using mocked downloads."""

from __future__ import annotations

import csv
import io
import json
import sys
from pathlib import Path
from unittest import mock

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))


def _make_csv_bytes(rows: list[dict[str, str]], *, bom: bool = True, crlf: bool = True) -> bytes:
    fieldnames = [
        "routeId",
        "companyCode",
        "routeNameC",
        "routeSeq",
        "specialType",
        "serviceMode",
        "journeyTime",
        "locStartNameC",
        "locEndNameC",
        "fullFare",
        "lastUpdateDate",
        "stopCount",
        "firstStopId",
        "lastStopId",
    ]
    buf = io.StringIO()
    writer = csv.DictWriter(buf, fieldnames=fieldnames, lineterminator="\r\n" if crlf else "\n")
    writer.writeheader()
    for row in rows:
        writer.writerow(row)
    text = buf.getvalue()
    return text.encode("utf-8-sig" if bom else "utf-8")


def _sample_rows() -> list[dict[str, str]]:
    return [
        {
            "routeId": "1001",
            "companyCode": "GMB",
            "routeNameC": "1",
            "routeSeq": "1",
            "specialType": "0",
            "serviceMode": "R",
            "journeyTime": "25",
            "locStartNameC": "A",
            "locEndNameC": "B",
            "fullFare": "6.5",
            "lastUpdateDate": "2024-01-01T00:00:00",
            "stopCount": "10",
            "firstStopId": "1",
            "lastStopId": "10",
        },
        {
            "routeId": "1002",
            "companyCode": "GMB",
            "routeNameC": "2",
            "routeSeq": "1",
            "specialType": "0",
            "serviceMode": "R",
            "journeyTime": "20",
            "locStartNameC": "C",
            "locEndNameC": "D",
            "fullFare": "5.0",
            "lastUpdateDate": "2024-01-01T00:00:00",
            "stopCount": "8",
            "firstStopId": "1",
            "lastStopId": "8",
        },
        {
            "routeId": "1003",
            "companyCode": "GMB",
            "routeNameC": "3",
            "routeSeq": "1",
            "specialType": "0",
            "serviceMode": "R",
            "journeyTime": "30",
            "locStartNameC": "E",
            "locEndNameC": "F",
            "fullFare": "7.0",
            "lastUpdateDate": "2024-01-01T00:00:00",
            "stopCount": "12",
            "firstStopId": "1",
            "lastStopId": "12",
        },
    ]


def _feature(route_id: str, route_seq: str, special_type: str, fare: str, updated: str, company: str = "GMB") -> dict:
    return {
        "type": "Feature",
        "properties": {
            "routeId": int(route_id),
            "companyCode": company,
            "routeSeq": int(route_seq),
            "specialType": int(special_type),
            "fullFare": fare,
            "lastUpdateDate": updated,
        },
    }


def test_refresh_updates_only_fare_and_date_preserves_format(tmp_path: Path) -> None:
    from tools.refresh_official_routes import refresh_csv

    csv_path = tmp_path / "official_routes.csv"
    csv_path.write_bytes(_make_csv_bytes(_sample_rows(), bom=True, crlf=True))

    source_data = {
        "gmb": {
            "type": "FeatureCollection",
            "features": [
                # Matched & updated (multiple identical stop features should deduplicate)
                _feature("1001", "1", "0", "7.2", "2026-06-01T00:00:00"),
                _feature("1001", "1", "0", "7.2", "2026-06-01T00:00:00"),
                # Ambiguous: two different fares for same key
                _feature("1002", "1", "0", "5.0", "2026-06-01T00:00:00"),
                _feature("1002", "1", "0", "5.5", "2026-06-01T00:00:00"),
                # 1003 intentionally missing (unmatched)
                # New route not in CSV
                _feature("9999", "1", "0", "10.0", "2026-06-01T00:00:00"),
            ],
        }
    }

    report = refresh_csv(csv_path, source_data)

    raw = csv_path.read_bytes()
    assert raw.startswith(b"\xef\xbb\xbf"), "UTF-8 BOM must be preserved"
    assert raw.count(b"\r\n") == 4, "CRLF line endings and row count must be preserved"

    with open(csv_path, "r", encoding="utf-8-sig", newline="") as f:
        rows = list(csv.DictReader(f))

    assert [r["routeId"] for r in rows] == ["1001", "1002", "1003"]
    assert rows[0]["fullFare"] == "7.2"
    assert rows[0]["lastUpdateDate"] == "2026-06-01T00:00:00"
    assert rows[0]["journeyTime"] == "25"
    # Ambiguous and unmatched rows left untouched
    assert rows[1]["fullFare"] == "5.0"
    assert rows[2]["fullFare"] == "7.0"

    assert report["updated"] == 1
    assert report["ambiguous"] == 1
    assert report["unmatched"] == 1
    assert report["new"] == 1


def test_download_aborts_on_too_small_payload() -> None:
    from tools.refresh_official_routes import download_json

    small_body = json.dumps({"type": "FeatureCollection", "features": []}).encode("utf-8")
    fake_resp = mock.MagicMock()
    fake_resp.read.return_value = small_body
    fake_resp.__enter__.return_value = fake_resp
    fake_resp.__exit__.return_value = False

    with mock.patch("urllib.request.urlopen", return_value=fake_resp):
        with pytest.raises(RuntimeError, match="too small"):
            download_json("https://example.invalid/small.json", min_bytes=1024)


def test_download_aborts_on_http_error(tmp_path: Path) -> None:
    from tools.refresh_official_routes import main

    csv_path = tmp_path / "official_routes.csv"
    original = _make_csv_bytes(_sample_rows(), bom=True, crlf=True)
    csv_path.write_bytes(original)

    with mock.patch("urllib.request.urlopen", side_effect=OSError("network down")):
        rc = main(["--csv", str(csv_path), "--sources", "gmb"])

    assert rc != 0
    assert csv_path.read_bytes() == original
