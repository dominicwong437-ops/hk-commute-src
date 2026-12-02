#!/usr/bin/env python3
"""
Download and normalize machine-readable ferry fare tables from:
1. data.gov.hk: hk-td-wcms_8-ferry-services-tt-ft (Transport Department)
2. data.gov.hk: hkkf-hkkfdata-hkkf-eta-data (Hong Kong & Kowloon Ferry)

Outputs:
- assets/ferry_fares.json (bundled in app)
- tools/out/star_ferry_manual.xlsx (manual template for Star Ferry)
"""
import csv
import gzip
import io
import json
import os
import re
import sys
import urllib.request
import openpyxl

ROOT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
OUT_DIR = os.path.join(os.path.dirname(__file__), "out")
os.makedirs(OUT_DIR, exist_ok=True)

DB_PATH = os.path.join(ROOT_DIR, "assets", "hk_transit_db.bin")
OFFICIAL_CSV = os.path.join(ROOT_DIR, "tools", "official", "official_routes.csv")
OUT_ASSET = os.path.join(ROOT_DIR, "assets", "ferry_fares.json")
STAR_FERRY_XLSX = os.path.join(OUT_DIR, "star_ferry_manual.xlsx")
JOURNEY_OVERRIDES_PATH = os.path.join(os.path.dirname(__file__), "ferry_journey_overrides.json")

SINGLE_JOURNEY_PAX_EXACT = {
    "Single Journey - Adult": "adult",
    "Single Journey- Adult": "adult",
    "Single Journey - Adult (for the evening special departure)": "adult_evening",
    "Single Journey - Child (aged 3 years old or above and under 12 years old)": "child",
    "Single Journey- Child (aged 3 years old or above and under 12 years old)": "child",
    "Single Journey - Child age 3 years old or above and under 12 years old": "child",
    "Single Journey - Child (aged 3 or above and under 12)": "child",
    "Single Journey - Child (aged 1 or above but under 12)": "child",
    "Single Journey - Child (aged 1 year old or above and under 12 years old)": "child",
    "Single Journey - Child (under 12 years old)": "child",
    "Single Journey - Child (under 12 years old / 90 cm tall or above)": "child",
    "Single Journey - Child aged between 3 to 11": "child",
    "Single Journey - Child": "child",
    "Single Journey - Child (for the evening special departure)": "child_evening",
    "Single Journey - Passenger aged 65 or above": "elderly",
    "Single Journey - Passenger aged 65 or above (Upon presentation of Hong Kong Identity Card or Senior Citizen Card)": "elderly",
    "Single Journey- Passenger aged 65 or above (Upon presentation of Hong Kong Identity Card or Senior Citizen Card)": "elderly",
    "Single Journey - Person aged 65 or above": "elderly",
    "Single Journey - Elderly (aged 65 or above)": "elderly",
    "Single Journey - Senior Citizen (aged 65 or above)": "elderly",
    "Single Journey - Elderly (for the evening special departure)": "elderly_evening",
    "Single Journey - Full-time student under 26 years old residing in Discovery Bay": "db_student",
    "Single Journey - Resident": "db_resident",
    "Single Journey - Visitor": "adult",
    "Single Journey - Passenger with disabilities": "disabled",
    "Single Journey - Passenger with disabilites": "disabled",
    "Single Journey - Passenger with disabilities (Upon presentation of Registration Card for People with Disabilities)": "disabled",
    "Single Journey- Passenger with disabilities (Upon presentation of Registration Card for People with Disabilities)": "disabled",
    "Single Journey - Person with disabilities": "disabled",
    "Single Journey - Disabled passenger": "disabled",
    "Single Journey - Eligible Person with Disabilities": "disabled",
    "Single Journey - Passenger with disabilities (for the evening special departure)": "disabled_evening",
    "Single Journey - Child under 3 years old (accompanied by adult)": "infant",
    "Single Journey -  Child under 3 years old (accompanied by adult)": "infant",
    "Single Journey- Child under 3 years old (accompanied by adult)": "infant",
    "Single Journey - Child under 3 years old (accompanied by an adult)": "infant",
    "Single Journey - Child under 3 year old (accompanied by an adult)": "infant",
    "Single Journey - Child under 3 years old / below 90 cm tall, accompanied by adult)": "infant",
    "Single Journey - Child (under 3 years old / below 90 cm tall, accompanied by adult)": "infant",
    "Single Journey - Child aged below 3": "infant",
    "Single Journey - Child under 1 year old (accompanied by adult)": "infant",
    "Single Journey - Child under 3 years old (accompanied by adult) (for the evening special departure)": "infant_evening",
    "Adult": "adult",
    "Child (aged 3 years old or above and under 12 years old)": "child",
    "Child (aged 3 or above and under 12)": "child",
    "Child (under 12 years old)": "child",
    "Passenger aged 65 or above": "elderly",
    "Person aged 65 or above": "elderly",
    "Passenger with disabilities": "disabled",
    "Child under 3 years old (accompanied by adult)": "infant",
}


def fetch_json(url: str) -> dict:
    req = urllib.request.Request(url, headers={"User-Agent": "HK_Commute/1.0"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def fetch_text(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "HK_Commute/1.0"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        raw = resp.read()
        for enc in ("utf-8-sig", "utf-8", "big5", "latin-1"):
            try:
                return raw.decode(enc)
            except UnicodeDecodeError:
                continue
        return raw.decode("utf-8", errors="replace")


def load_app_ferry_routes():
    with gzip.open(DB_PATH, "rt", encoding="utf-8") as f:
        db = json.load(f)
    ferries = []
    for r in db.get("routes", []):
        if r[0] in (9, 10):
            ferries.append({
                "opCode": r[0],
                "routeNo": r[1],
                "bound": r[2],
                "orig": r[4],
                "dest": r[5],
            })
    return ferries


def load_official_ferry_fares():
    official = {}
    if not os.path.exists(OFFICIAL_CSV):
        return official
    with open(OFFICIAL_CSV, "r", encoding="utf-8-sig") as f:
        reader = csv.DictReader(f)
        for row in reader:
            name = (row.get("routeNameC") or row.get("routeNameE") or "").strip()
            fare_str = (row.get("fullFare") or "").strip()
            try:
                fare = float(fare_str)
            except ValueError:
                continue
            if name:
                official[name] = fare
    return official


def parse_fare(val: str):
    if not val:
        return None
    m = re.search(r"(\d+(?:\.\d+)?)", val.replace(",", ""))
    return float(m.group(1)) if m else None


def normalize_day_type(s: str) -> str:
    low = s.strip().lower()
    if not low or low == "daily":
        return "daily"
    if "mondays to saturdays" in low:
        return "mon_sat"
    if "mondays to fridays" in low:
        return "mon_fri"
    if low.startswith("saturdays(except") or low.startswith("saturdays (except"):
        return "sat"
    if "saturdays, sundays" in low:
        return "sat_sun_ph"
    if "sundays and public holiday" in low:
        return "sun_ph"
    return "daily"


def normalize_class(s: str) -> str:
    low = s.lower()
    if "fast" in low:
        return "Fast"
    if "deluxe" in low:
        return "Deluxe"
    return "Ordinary"


def parse_ticket_type(pax_raw: str) -> str:
    low = pax_raw.lower()
    if low.startswith("single journey") or pax_raw in SINGLE_JOURNEY_PAX_EXACT:
        return "Single Journey"
    if "holiday return" in low:
        return "Holiday Return Ticket"
    if "monthly" in low:
        return "Monthly"
    return "other"


def build_star_ferry_xlsx():
    wb = openpyxl.Workbook()
    ws = wb.active
    ws.title = "Star Ferry Fares"
    ws.append([
        "Route",
        "Class (Upper/Lower Deck)",
        "Day Type (weekday / sun_ph)",
        "Adult (HK$)",
        "Child (HK$)",
        "Elderly (HK$)",
        "Source URL",
        "Date Checked",
    ])
    for route in ["Central - Tsim Sha Tsui (中環線)", "Wan Chai - Tsim Sha Tsui (灣仔線)"]:
        for deck in ["Upper Deck", "Lower Deck"]:
            for day in ["weekday", "sun_ph"]:
                ws.append([
                    route,
                    deck,
                    day,
                    "",
                    "",
                    "",
                    "https://www.starferry.com.hk/en/service",
                    "",
                ])
    wb.save(STAR_FERRY_XLSX)


def _parse_td_ampm_min(time_str: str, next_day: bool = False) -> int | None:
    s = (time_str or "").strip().lower()
    if not s:
        return None
    if "noon" in s:
        m = re.match(r"(\d{1,2})[:.](\d{2})", s)
        mins = (int(m.group(1)) % 12 + 12) * 60 + int(m.group(2)) if m else 720
        return mins + (1440 if next_day else 0)
    m = re.match(r"^(\d{1,2})[:.](\d{2})\s*([ap]\.?m\.?)?$", s)
    if not m:
        return None
    hh = int(m.group(1))
    mm = int(m.group(2))
    ampm = (m.group(3) or "").replace(".", "")
    if ampm == "am":
        if hh == 12:
            hh = 0
    elif ampm == "pm":
        if hh < 12:
            hh += 12
    mins = hh * 60 + mm
    if next_day:
        mins += 1440
    return mins


def _to_schedule_intervals(by_mask: dict[int, set[int]]) -> list[list]:
    intervals = []
    for mask in sorted(by_mask):
        deps = sorted(by_mask[mask])
        if not deps:
            continue
        day_gaps = [
            deps[i + 1] - deps[i]
            for i in range(len(deps) - 1)
            if deps[i] >= 360 and deps[i + 1] <= 1440 and (deps[i + 1] - deps[i]) <= 120
        ]
        hw = round(sorted(day_gaps)[len(day_gaps) // 2]) if day_gaps else None
        intervals.append([mask, deps[0], deps[-1], hw, deps])
    return intervals


def build_ferry_timetables(td_resources: list[dict]) -> dict[str, dict[str, list[list]]]:
    url_by_fname = {}
    for r in td_resources:
        u = r.get("url") or ""
        if "timetable_eng.csv" in u.lower():
            url_by_fname[u.split("/")[-1].lower()] = u

    out: dict[str, dict[str, list[list]]] = {}

    cc_url = url_by_fname.get("ferry_central_cc_timetable_eng.csv")
    if cc_url:
        cc_data: dict[str, dict[str, dict[int, set[int]]]] = {
            "10_民光街中環五-新興海傍街長_O": {"Ordinary": {}, "Fast": {}},
            "10_新興海傍街長-民光街中環五_I": {"Ordinary": {}, "Fast": {}},
        }
        rows = list(csv.DictReader(io.StringIO(fetch_text(cc_url))))
        for row in rows:
            low = {k.strip().lower(): (v or "").strip() for k, v in row.items() if k}
            direction = low.get("direction", "").lower()
            if "central to cheung chau" in direction:
                rkey = "10_民光街中環五-新興海傍街長_O"
            elif "cheung chau to central" in direction:
                rkey = "10_新興海傍街長-民光街中環五_I"
            else:
                continue
            remark = low.get("remark", "").strip()
            mins = _parse_td_ampm_min(low.get("service hour", ""), next_day=(remark == "6.0"))
            if mins is None:
                continue
            sd = low.get("service date", "").lower()
            is_ordinary = remark in ("1.0", "3.0", "4.0")
            boat = "Ordinary" if is_ordinary else "Fast"
            if "sunday" in sd:
                masks = [1]
            elif remark == "3.0":
                masks = [64]
            elif remark in ("2.0", "4.0", "5.0"):
                masks = [62]
            else:
                masks = [62, 64]
            for m in masks:
                cc_data[rkey][boat].setdefault(m, set()).add(mins)
        for rkey, boats in cc_data.items():
            out[rkey] = {b: _to_schedule_intervals(m) for b, m in boats.items() if m}

    tm_url = url_by_fname.get("ferry_tm_tc_slw_to_timetable_eng.csv")
    if tm_url:
        tm_data: dict[str, dict[str, dict[int, set[int]]]] = {
            "10_屯門Ｄ泊位-大嶼山大澳海_O": {"Ordinary": {}, "Fast": {}},
            "10_大嶼山大澳海-屯門Ｄ泊位_I": {"Ordinary": {}, "Fast": {}},
        }
        rows = list(csv.DictReader(io.StringIO(fetch_text(tm_url))))
        for row in rows:
            low = {k.strip().lower(): (v or "").strip() for k, v in row.items() if k}
            frm = low.get("from", "").lower()
            bnd = low.get("bound", "").lower()
            if frm == "tuen mun" and bnd == "tai o":
                rkey = "10_屯門Ｄ泊位-大嶼山大澳海_O"
            elif frm == "tai o" and bnd == "tuen mun":
                rkey = "10_大嶼山大澳海-屯門Ｄ泊位_I"
            else:
                continue
            remark = low.get("remarks", "").strip()
            if remark == "1":
                continue  # terminates at Tung Chung
            mins = _parse_td_ampm_min(low.get("time", ""))
            if mins is None:
                continue
            sd = low.get("service date", "").lower()
            mask = 65 if ("saturday" in sd or "sunday" in sd) else 62
            boat = "Ordinary" if "2" in remark else "Fast"
            tm_data[rkey][boat].setdefault(mask, set()).add(mins)
        for rkey, boats in tm_data.items():
            out[rkey] = {b: _to_schedule_intervals(m) for b, m in boats.items() if m}

    return out


def main():
    build_star_ferry_xlsx()
    app_routes = load_app_ferry_routes()
    official_fares = load_official_ferry_fares()

    td_pkg = fetch_json(
        "https://data.gov.hk/en-data/api/3/action/package_show?id=hk-td-wcms_8-ferry-services-tt-ft"
    )
    td_resources = [
        r for r in td_pkg.get("result", {}).get("resources", [])
        if r.get("format", "").upper() == "CSV" and "_eng.csv" in r.get("url", "").lower()
    ]

    STEM_TO_ROUTE = {
        "ferry_central_cc": "Central - Cheung Chau",
        "ferry_central_mw": "Central - Mui Wo",
        "ferry_central_pc": "Central - Peng Chau",
        "ferry_central_ysw": "Central - Yung Shue Wan",
        "ferry_central_skw": "Central - Sok Kwu Wan",
        "ferry_central_db": "Central - Discovery Bay",
        "ferry_c_hh": "Central - Hung Hom",
        "ferry_mawan_c": "Ma Wan - Central",
        "ferry_mawan_tw": "Ma Wan - Tsuen Wan",
        "ferry_np_hh": "North Point - Hung Hom",
        "ferry_np_kc": "North Point - Kowloon City",
        "ferry_np_kt": "North Point - Kwun Tong",
        "ferry_swh_kt": "Sai Wan Ho - Kwun Tong",
        "ferry_swh_skt": "Sai Wan Ho - Sam Ka Tsuen",
    }

    grouped = {}
    for r in td_resources:
        url = r["url"]
        if "faretable" not in url.lower():
            continue
        fname = url.split("/")[-1]
        if "npkt_mw" in fname or "np_kt" in fname:
            # Dangerous goods vehicle ferries
            continue
        stem = fname.replace("_faretable_eng.csv", "")
        text = fetch_text(url)
        rows = list(csv.DictReader(io.StringIO(text)))
        for idx, row in enumerate(rows, start=2):
            low = {k.strip().lower(): (v or "").strip() for k, v in row.items() if k}
            route_name = low.get("route") or STEM_TO_ROUTE.get(stem, stem)
            pax_raw = low.get("passenger") or low.get("passenger type") or ""
            if not pax_raw:
                continue
            fare = parse_fare(low.get("fare (hk$)") or low.get("fare") or "")
            if fare is None:
                continue
            ticket_type = parse_ticket_type(pax_raw)
            cls_name = normalize_class(low.get("ferry type") or "Ordinary")
            raw_sd = low.get("service date") or ""
            day_type = normalize_day_type(raw_sd)

            pax_role = None
            if ticket_type == "Single Journey":
                if pax_raw in SINGLE_JOURNEY_PAX_EXACT:
                    pax_role = SINGLE_JOURNEY_PAX_EXACT[pax_raw]
                elif pax_raw.lower().startswith("single journey - "):
                    # Only allow known non-passenger items to be skipped if freight/bicycle
                    if any(w in pax_raw.lower() for w in ("bicycle", "freight", "vehicle", "pet")):
                        ticket_type = "other"
                    else:
                        raise ValueError(f"Unknown Single Journey Passenger in {fname}:{idx}: {pax_raw!r}")

            r_entry = grouped.setdefault(route_name, {"single": {}, "all_rows": []})
            r_entry["all_rows"].append({
                "ticketType": ticket_type,
                "name": cls_name,
                "rawServiceDate": raw_sd,
                "dayType": day_type,
                "passengerRaw": pax_raw,
                "fare": fare,
                "csv": f"{fname}:{idx}",
            })
            if ticket_type == "Single Journey" and pax_role in ("adult", "child", "elderly"):
                c_key = (cls_name, day_type, raw_sd)
                c_entry = r_entry["single"].setdefault(c_key, {
                    "ticketType": "Single Journey",
                    "name": cls_name,
                    "rawServiceDate": raw_sd,
                    "dayType": day_type,
                    "adult": None,
                    "child": None,
                    "elderly": None,
                })
                if c_entry[pax_role] is None:
                    c_entry[pax_role] = fare

    keywords_map = {
        "Central": ["中環"],
        "Cheung Chau": ["長洲"],
        "Mui Wo": ["梅窩"],
        "Peng Chau": ["坪洲"],
        "Yung Shue Wan": ["榕樹灣"],
        "Sok Kwu Wan": ["索罟灣"],
        "Discovery Bay": ["愉景灣"],
        "Hung Hom": ["紅磡"],
        "Kowloon City": ["九龍城"],
        "Kwun Tong": ["觀塘"],
        "North Point": ["北角"],
        "Sai Wan Ho": ["西灣河"],
        "Sam Ka Tsuen": ["三家村"],
        "Ma Wan": ["珀麗灣"],
        "Tuen Mun": ["屯門"],
        "Tai O": ["大澳"],
        "Tsuen Wan": ["荃灣"],
        "Aberdeen": ["香港仔"],
    }

    mapped_routes = {}
    unmapped = []
    mismatches = []

    for ar in app_routes:
        key = f"{ar['opCode']}_{ar['routeNo']}_{ar['bound']}"
        if ar["opCode"] == 9:
            if ar["routeNo"] == "中環線":
                sf_classes = [
                    {"ticketType": "Single Journey", "name": "Upper Deck", "rawServiceDate": "Mon-Fri except PH", "dayType": "mon_fri", "adult": 5.0, "child": 2.9, "elderly": 2.9},
                    {"ticketType": "Single Journey", "name": "Upper Deck", "rawServiceDate": "Sat, Sun & PH", "dayType": "sat_sun_ph", "adult": 6.5, "child": 3.9, "elderly": 3.9},
                    {"ticketType": "Single Journey", "name": "Lower Deck", "rawServiceDate": "Mon-Fri except PH", "dayType": "mon_fri", "adult": 4.0, "child": 2.8, "elderly": 2.8},
                    {"ticketType": "Single Journey", "name": "Lower Deck", "rawServiceDate": "Sat, Sun & PH", "dayType": "sat_sun_ph", "adult": 5.6, "child": 3.7, "elderly": 3.7},
                ]
            elif ar["routeNo"] == "灣仔線":
                sf_classes = [
                    {"ticketType": "Single Journey", "name": "Ordinary", "rawServiceDate": "Mon-Fri except PH", "dayType": "mon_fri", "adult": 5.0, "child": 2.9, "elderly": 2.9},
                    {"ticketType": "Single Journey", "name": "Ordinary", "rawServiceDate": "Sat, Sun & PH", "dayType": "sat_sun_ph", "adult": 6.5, "child": 3.9, "elderly": 3.9},
                ]
            else:
                unmapped.append({"key": key, "routeNo": ar["routeNo"], "reason": "Star Ferry unknown route"})
                continue
            mapped_routes[key] = {
                "opCode": 9,
                "routeNo": ar["routeNo"],
                "bound": ar["bound"],
                "tdRouteName": f"Star Ferry - {ar['routeNo']}",
                "classes": sf_classes,
                "otherTickets": [
                    {"ticketType": "Monthly", "name": "Monthly Ticket", "fare": 190.0},
                    {"ticketType": "other", "name": "4-Day Tourist Ticket", "fare": 50.0},
                ],
                "source": "https://www.starferry.com.hk/en/service",
                "date": "2026-11-28",
            }
            continue
        matched_td = None
        for td_name, data in grouped.items():
            hits = 0
            for en_kw, zh_kws in keywords_map.items():
                if en_kw.lower() in td_name.lower():
                    if any(zk in ar["orig"] or zk in ar["dest"] or zk in ar["routeNo"] for zk in zh_kws):
                        hits += 1
            if hits >= 2:
                matched_td = (td_name, data)
                break
        if not matched_td:
            unmapped.append({"key": key, "routeNo": ar["routeNo"], "reason": "No matching TD CSV"})
            continue

        td_name, data = matched_td
        classes = [dict(c) for c in data["single"].values()]
        off_fare = official_fares.get(ar["routeNo"])
        adult_fares = [c["adult"] for c in classes if c["adult"] is not None]
        if off_fare is not None and adult_fares and not any(abs(af - off_fare) < 0.05 for af in adult_fares):
            mismatches.append({
                "key": key,
                "tdName": td_name,
                "officialFullFare": off_fare,
                "csvAdultFares": sorted(set(adult_fares)),
            })
            unmapped.append({"key": key, "routeNo": ar["routeNo"], "reason": f"fullFare {off_fare} not in {sorted(set(adult_fares))}"})
            continue

        mapped_routes[key] = {
            "opCode": ar["opCode"],
            "routeNo": ar["routeNo"],
            "bound": ar["bound"],
            "tdRouteName": td_name,
            "classes": classes,
            "otherTickets": [r for r in data["all_rows"] if r["ticketType"] != "Single Journey"],
            "source": "data.gov.hk hk-td-wcms_8-ferry-services-tt-ft",
            "date": "2025-08-22",
        }

    if os.path.exists(JOURNEY_OVERRIDES_PATH):
        with open(JOURNEY_OVERRIDES_PATH, "r", encoding="utf-8") as f:
            overrides = json.load(f)
        unmatched_routes = 0
        unmatched_classes = 0
        for route_key, class_map in overrides.items():
            if not isinstance(class_map, dict):
                continue
            if route_key not in mapped_routes:
                print(
                    f"WARN: ferry override routeId not found: {route_key}",
                    file=sys.stderr,
                )
                unmatched_routes += 1
                continue
            route_classes = mapped_routes[route_key]["classes"]
            available_classes = {c["name"] for c in route_classes}
            for cls_name in class_map:
                if cls_name not in available_classes:
                    print(
                        f"WARN: ferry override class not found: {route_key} -> {cls_name}",
                        file=sys.stderr,
                    )
                    unmatched_classes += 1
            for c in route_classes:
                jm = class_map.get(c["name"])
                if jm is not None:
                    c["journeyMin"] = int(jm)
        if unmatched_routes or unmatched_classes:
            print(
                f"WARN: unmatched ferry overrides: {unmatched_routes} route(s), {unmatched_classes} class(es)",
                file=sys.stderr,
            )

    timetables = build_ferry_timetables(td_resources)
    for route_key, tt_map in timetables.items():
        if route_key in mapped_routes and tt_map:
            mapped_routes[route_key]["timetables"] = tt_map

    asset_data = {
        "schemaVersion": 2,
        "license": "Hong Kong Government Open Data (data.gov.hk) — Transport Department & HKKF",
        "sources": [
            "https://data.gov.hk/en-data/dataset/hk-td-wcms_8-ferry-services-tt-ft",
            "https://data.gov.hk/en-data/dataset/hkkf-hkkfdata-hkkf-eta-data",
        ],
        "mappedCount": len(mapped_routes),
        "unmappedCount": len(unmapped),
        "routes": mapped_routes,
    }
    with open(OUT_ASSET, "w", encoding="utf-8") as f:
        json.dump(asset_data, f, ensure_ascii=False, indent=2)
    print(f"Saved {OUT_ASSET}: mapped={len(mapped_routes)}, unmapped={len(unmapped)}, mismatches={len(mismatches)}")
    for m in mismatches:
        print(f"  Mismatch: {m}")


if __name__ == "__main__":
    main()
