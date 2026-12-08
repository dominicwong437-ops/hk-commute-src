#!/usr/bin/env python3
"""Build assets/walk_matrix.bin from HK LandsD 3D Pedestrian Network GeoJSON.

Data source: CSDI 3D Pedestrian Network (landsd_rcd_1637222018065_52265,
metadata modified 2026-11-04). Reuses place/stop/candidate selection from
tools/build_walk_matrix.py and replaces OSRM with 3D graph Dijkstra.
"""

from __future__ import annotations

import argparse
import json
import math
import pathlib
import sys
import time
from collections import Counter

import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components, dijkstra
from scipy.spatial import cKDTree

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import build_walk_matrix as bwm  # noqa: E402

DEFAULT_GEOJSON = pathlib.Path("/tmp/ped_net/PedestrianRoute.geojson")
DEFAULT_OUT = bwm.DEFAULT_OUT
SNAP_MAX_M = 60.0
DENSIFY_STEP_M = 5.0
DIJKSTRA_LIMIT_M = 10000.0


def build_3d_graph(
    geojson_path: pathlib.Path,
    *,
    exclude_access_time: bool = False,
):
    t0 = time.time()
    gj = json.loads(geojson_path.read_text(encoding="utf-8"))
    feats = gj["features"]

    m_per_lat = 111320.0
    m_per_lng = 111320.0 * math.cos(math.radians(22.35))

    ft_counts: Counter[str] = Counter()
    access_restricted = 0
    one_way = 0

    node_map: dict[tuple[int, int, int], int] = {}
    nodes: list[tuple[float, float, float]] = []

    def get_node(lat: float, lng: float, z: float) -> int:
        gx = int(round(lat * m_per_lat / 0.5))
        gy = int(round(lng * m_per_lng / 0.5))
        gz = int(round(z / 1.0))
        key = (gx, gy, gz)
        idx = node_map.get(key)
        if idx is None:
            idx = len(nodes)
            nodes.append((lat, lng, z))
            node_map[key] = idx
        return idx

    rows: list[int] = []
    cols: list[int] = []
    weights: list[float] = []

    # Densified snap points: (x_m, y_m, node_idx, dist_to_u, dist_to_v, u, v)
    snap_xy: list[tuple[float, float]] = []
    snap_meta: list[tuple[int, int, float, float]] = []

    for f in feats:
        props = f.get("properties") or {}
        ft = str(props.get("FeatureType") or "Unknown")
        ft_counts[ft] += 1
        has_at = props.get("AccessTimeID") is not None
        if has_at:
            access_restricted += 1
        if str(props.get("Direction") or "") not in ("Both Ways", "", "None"):
            one_way += 1
        if exclude_access_time and has_at:
            continue

        g = f.get("geometry") or {}
        if g.get("type") != "LineString":
            continue
        coords = g.get("coordinates") or []
        if len(coords) < 2:
            continue

        c0, c1 = coords[0], coords[-1]
        z0 = float(c0[2]) if len(c0) > 2 and c0[2] is not None else 0.0
        z1 = float(c1[2]) if len(c1) > 2 and c1[2] is not None else 0.0
        u = get_node(float(c0[1]), float(c0[0]), z0)
        v = get_node(float(c1[1]), float(c1[0]), z1)

        seg_lens: list[float] = []
        total_len = 0.0
        for i in range(len(coords) - 1):
            a, b = coords[i], coords[i + 1]
            za = float(a[2]) if len(a) > 2 and a[2] is not None else 0.0
            zb = float(b[2]) if len(b) > 2 and b[2] is not None else 0.0
            dx = (float(b[0]) - float(a[0])) * m_per_lng
            dy = (float(b[1]) - float(a[1])) * m_per_lat
            dz = zb - za
            sl = math.sqrt(dx * dx + dy * dy + dz * dz)
            seg_lens.append(sl)
            total_len += sl

        if u != v and total_len > 0:
            rows.extend([u, v])
            cols.extend([v, u])
            weights.extend([total_len, total_len])

        # Densify polyline every <= DENSIFY_STEP_M for edge-projection snapping
        cum = 0.0
        for i, sl in enumerate(seg_lens):
            a, b = coords[i], coords[i + 1]
            n_sub = max(1, int(math.ceil(sl / DENSIFY_STEP_M)))
            for k in range(n_sub + (1 if i == len(seg_lens) - 1 else 0)):
                t = k / n_sub
                lng = float(a[0]) + t * (float(b[0]) - float(a[0]))
                lat = float(a[1]) + t * (float(b[1]) - float(a[1]))
                d_u = cum + t * sl
                d_v = max(0.0, total_len - d_u)
                snap_xy.append((lng * m_per_lng, lat * m_per_lat))
                snap_meta.append((u, v, d_u, d_v))
            cum += sl

    graph = csr_matrix((weights, (rows, cols)), shape=(len(nodes), len(nodes)))
    tree = cKDTree(np.asarray(snap_xy, dtype=np.float64))
    print(
        f"Graph: nodes={len(nodes)} edges={len(rows)//2} snap_pts={len(snap_xy)} "
        f"access_restricted={access_restricted} one_way={one_way} build_s={time.time()-t0:.1f}"
    )
    print("Top FeatureTypes:", ft_counts.most_common(12))
    _, comp_labels = connected_components(graph, directed=False, return_labels=True)
    comp_sizes = Counter(comp_labels)
    return graph, tree, snap_meta, m_per_lat, m_per_lng, comp_labels, comp_sizes


def snap_point(
    lat: float,
    lng: float,
    tree,
    snap_meta,
    m_per_lat: float,
    m_per_lng: float,
    comp_labels=None,
    comp_sizes: Counter | None = None,
    min_comp_size: int = 50,
    snap_max_m: float = SNAP_MAX_M,
    target_comp: int | None = None,
):
    if comp_labels is None or comp_sizes is None:
        d, idx = tree.query([lng * m_per_lng, lat * m_per_lat])
        if d > snap_max_m:
            return None, float(d)
        u, v, d_u, d_v = snap_meta[int(idx)]
        return (u, v, d_u, d_v), float(d)
    dists, idxs = tree.query([lng * m_per_lng, lat * m_per_lat], k=50)
    for d, idx in zip(dists, idxs):
        if d > snap_max_m:
            break
        u, v, d_u, d_v = snap_meta[int(idx)]
        c = comp_labels[u]
        if target_comp is not None:
            if c == target_comp:
                return (u, v, d_u, d_v), float(d)
        elif comp_sizes[c] >= min_comp_size:
            return (u, v, d_u, d_v), float(d)
    return None, float(dists[0])


def build_matrix(geojson_path: pathlib.Path, out_path: pathlib.Path, merge_old_path: pathlib.Path | None = None) -> None:
    graph, tree, snap_meta, m_per_lat, m_per_lng, comp_labels, comp_sizes = build_3d_graph(geojson_path)

    places = bwm.load_places(bwm.DEFAULT_PLACES)
    wide_ids = bwm.find_wide_access_place_ids(places, bwm.load_wide_access_zh(bwm.DEFAULT_WIDE_ACCESS))
    stops = bwm.load_stops_and_exits(bwm.DEFAULT_DB, bwm.DEFAULT_EXITS)
    places = [*places, *bwm.load_station_origins(bwm.DEFAULT_DB, bwm.DEFAULT_EXITS), *bwm.load_cuhk_origins()]
    grid = bwm.build_stop_grid(stops)

    place_candidates = [
        bwm.candidates_for_origin(
            p,
            stops,
            grid,
            limit=None if p["id"] in wide_ids else bwm.MAX_CANDIDATES_PER_PLACE,
        )
        for p in places
    ]

    # Snap all stops
    stop_snaps = [snap_point(s["lat"], s["lng"], tree, snap_meta, m_per_lat, m_per_lng, comp_labels, comp_sizes) for s in stops]
    unsnapped_stops = sum(1 for sp, _ in stop_snaps if sp is None)
    print(f"Stops: total={len(stops)} unsnapped={unsnapped_stops} ({unsnapped_stops/len(stops)*100:.1f}%)")

    # Snap all places
    largest_comp = comp_sizes.most_common(1)[0][0]
    # Anchor node for cuhk:* multi-candidate snap: cuhk centroid (22.4196, 114.2068)
    cuhk_anchor_sp, _ = snap_point(
        22.4196, 114.2068, tree, snap_meta, m_per_lat, m_per_lng,
        comp_labels, comp_sizes, snap_max_m=120.0, target_comp=largest_comp,
    )
    cuhk_anchor_dists = (
        dijkstra(graph, directed=False, indices=cuhk_anchor_sp[0], limit=5000.0)
        if cuhk_anchor_sp is not None else None
    )

    def snap_cuhk_best(lat: float, lng: float, pid: str):
        orig_sp, orig_d = snap_point(
            lat, lng, tree, snap_meta, m_per_lat, m_per_lng,
            comp_labels, comp_sizes, snap_max_m=120.0, target_comp=largest_comp,
        )
        if orig_sp is None or cuhk_anchor_dists is None:
            return orig_sp, orig_d
        ou, ov, odu, odv = orig_sp
        orig_score = orig_d + min(odu + cuhk_anchor_dists[ou], odv + cuhk_anchor_dists[ov])
        qx, qy = lng * m_per_lng, lat * m_per_lat
        idxs = tree.query_ball_point([qx, qy], 60.0)
        best_score = orig_score
        best_res = (orig_sp, orig_d)
        seen_edges = set()
        for idx in idxs:
            u, v, d_u, d_v = snap_meta[int(idx)]
            if comp_labels[u] != largest_comp:
                continue
            ek = (min(u, v), max(u, v))
            if ek in seen_edges:
                continue
            seen_edges.add(ek)
            px, py = tree.data[int(idx)]
            d = math.hypot(px - qx, py - qy)
            if d > 60.0:
                continue
            score = d + min(d_u + cuhk_anchor_dists[u], d_v + cuhk_anchor_dists[v])
            if score < best_score:
                best_score = score
                best_res = ((u, v, d_u, d_v), float(d))
        if orig_score - best_score >= 150.0:
            print(f"CUHK_SNAP {pid}: orig=(d={orig_d:.1f},score={orig_score:.1f}) -> chosen=(d={best_res[1]:.1f},score={best_score:.1f})")
            return best_res
        print(f"CUHK_SNAP {pid}: kept orig=(d={orig_d:.1f},score={orig_score:.1f}), best_cand_score={best_score:.1f}")
        return orig_sp, orig_d

    place_snaps = [
        snap_cuhk_best(p["lat"], p["lng"], p["id"])
        if p.get("kind") == "cuhk"
        else snap_point(
            p["lat"],
            p["lng"],
            tree,
            snap_meta,
            m_per_lat,
            m_per_lng,
            comp_labels,
            comp_sizes,
        )
        for p in places
    ]
    unsnapped_places = sum(1 for sp, _ in place_snaps if sp is None)
    print(f"Places/origins: total={len(places)} unsnapped={unsnapped_places} ({unsnapped_places/len(places)*100:.1f}%)")

    far_mtr = [(p["id"], round(d, 1)) for p, (_, d) in zip(places, place_snaps) if p["id"].startswith("mtr:") and d > 40.0]
    print(f"MTR stations with snap > 40m ({len(far_mtr)}): {far_mtr[:15]}")

    stops_out = [s["id"] for s in stops]
    places_out: dict[str, list[list[int]]] = {}
    guarded_fallback: dict[tuple[str, int], float] = {}
    t_q = time.time()
    total_pairs = 0

    for p, cands, (p_snap, p_d) in zip(places, place_candidates, place_snaps):
        if p_snap is None or not cands:
            continue
        pu, pv, p_du, p_dv = p_snap
        # Run Dijkstra from pu (and pv if different)
        dist_u = dijkstra(graph, directed=False, indices=pu, limit=DIJKSTRA_LIMIT_M)
        dist_v = dijkstra(graph, directed=False, indices=pv, limit=DIJKSTRA_LIMIT_M) if pv != pu else dist_u

        is_mtr_or_exit = p["id"].startswith("mtr:") or p["id"].startswith("exit:")
        kept: list[list[int]] = []
        for s_idx, straight_m in cands:
            s_snap, s_d = stop_snaps[s_idx]
            if s_snap is None:
                continue
            su, sv, s_du, s_dv = s_snap
            # Best path across (pu/pv) -> (su/sv)
            best = min(
                p_du + dist_u[su] + s_du,
                p_du + dist_u[sv] + s_dv,
                p_dv + dist_v[su] + s_du,
                p_dv + dist_v[sv] + s_dv,
            )
            if math.isinf(best):
                continue
            road_m = best + p_d + s_d
            if bwm.is_station_origin(p) and road_m > bwm.STATION_ORIGIN_MAX_ROAD_M:
                continue
            if p.get("kind") == "cuhk" and road_m > bwm.CUHK_ORIGIN_MAX_ROAD_M:
                continue
            is_exit_cuhk = p.get("kind") == "cuhk" and stops[s_idx]["id"].startswith("MTR_EXIT_")
            if (straight_m <= 150.0 or is_exit_cuhk or (is_mtr_or_exit and straight_m <= 400.0)) and road_m > 2.0 * straight_m + 150.0:
                if is_exit_cuhk or (is_mtr_or_exit and straight_m <= 400.0):
                    guarded_fallback[(p["id"], s_idx)] = straight_m
                continue
            kept.append([s_idx, max(1, int(round(road_m)))])
        if kept:
            places_out[p["id"]] = kept
            total_pairs += len(kept)

    print(f"Dijkstra+filter done in {time.time()-t_q:.1f}s: places_out={len(places_out)} gov_pairs={total_pairs} guarded={len(guarded_fallback)}")
    fallback_pairs = 0
    if merge_old_path is not None and merge_old_path.exists():
        import gzip, struct
        old_raw = gzip.decompress(merge_old_path.read_bytes())
        if old_raw.startswith(b"WMB2"):
            json_len = struct.unpack_from("<I", old_raw, 4)[0]
            old_m = json.loads(old_raw[8 : 8 + json_len].decode("utf-8"))
        else:
            old_m = json.loads(old_raw.decode("utf-8"))
        old_stops = old_m["stops"]
        stop_id_to_idx = {sid: idx for idx, sid in enumerate(stops_out)}
        for pid, old_list in old_m["places"].items():
            existing = {s_idx: d for s_idx, d in places_out.get(pid, [])}
            added = 0
            for old_s_idx, old_d in old_list:
                sid = old_stops[old_s_idx]
                new_s_idx = stop_id_to_idx.get(sid)
                if new_s_idx is None:
                    continue
                if new_s_idx not in existing:
                    gf_st = guarded_fallback.get((pid, new_s_idx))
                    if gf_st is not None and int(old_d) > 2.0 * gf_st + 150.0:
                        continue
                    existing[new_s_idx] = int(old_d)
                    fallback_pairs += 1
                    added += 1
            if added > 0:
                places_out[pid] = sorted([[s_idx, d] for s_idx, d in existing.items()])
        print(f"Merged old fallback: gov_pairs={total_pairs}, fallback_pairs={fallback_pairs}, total={total_pairs + fallback_pairs}")
        pathlib.Path("/tmp/walk_matrix_merge_report.json").write_text(
            json.dumps({"gov_pairs": total_pairs, "fallback_pairs": fallback_pairs, "total_pairs": total_pairs + fallback_pairs}),
            encoding="utf-8",
        )

    # Apply fallback for guarded mtr/exit/cuhk pairs not filled by valid old_d:
    # - For mtr:<STA> -> stop: nearest official exit -> stop + 90 m (fitted on 33 PedRoute pairs: median 43.6%->14.9%)
    # - For non-MTR (exit:/cuhk:): 1.3 * straight
    exits_by_sta: dict[str, list[dict]] = {}
    for p in places:
        if p["id"].startswith("exit:MTR_EXIT_"):
            parts = p["id"].split("_")
            if len(parts) >= 4:
                exits_by_sta.setdefault(parts[2], []).append(p)

    gf_applied = 0
    for (pid, s_idx), st_m in guarded_fallback.items():
        existing = {si: d for si, d in places_out.get(pid, [])}
        if s_idx not in existing:
            est_m = st_m * 1.3
            if pid.startswith("mtr:"):
                sta = pid[4:]
                ex_list = exits_by_sta.get(sta)
                sid_target = stops_out[s_idx]
                if ex_list and len(sid_target) == 3 and sid_target.isalpha() and sid_target.isupper() and sid_target in exits_by_sta:
                    ex2_list = exits_by_sta[sid_target]
                    best_e1, best_e2, best_d = min(
                        (
                            (e1, e2, math.hypot((e1["lat"] - e2["lat"]) * m_per_lat, (e1["lng"] - e2["lng"]) * m_per_lng))
                            for e1 in ex_list
                            for e2 in ex2_list
                        ),
                        key=lambda x: x[2],
                    )
                    e2_stop_idx = next((idx for idx, s in enumerate(stops_out) if s == best_e2["id"][5:]), None)
                    e1_pairs = dict(places_out.get(best_e1["id"], []))
                    if e2_stop_idx is not None and e2_stop_idx in e1_pairs:
                        est_m = e1_pairs[e2_stop_idx] + 180.0
                    else:
                        est_m = best_d * 1.3 + 180.0
                elif ex_list:
                    slat, slng = stops[s_idx]["lat"], stops[s_idx]["lng"]
                    best_ex = min(
                        ex_list,
                        key=lambda e: math.hypot((e["lat"] - slat) * m_per_lat, (e["lng"] - slng) * m_per_lng),
                    )
                    ex_pairs = dict(places_out.get(best_ex["id"], []))
                    if s_idx in ex_pairs:
                        est_m = ex_pairs[s_idx] + 90.0
                    else:
                        ex_st = math.hypot((best_ex["lat"] - slat) * m_per_lat, (best_ex["lng"] - slng) * m_per_lng)
                        est_m = ex_st * 1.3 + 90.0
            existing[s_idx] = max(1, int(round(est_m)))
            places_out[pid] = sorted([[si, d] for si, d in existing.items()])
            gf_applied += 1
    print(f"Guarded fallback applied: {gf_applied}")

    # Stop->stop pairs (straight <= 800 m, |dz| > 20 m or gov/straight > 1.5)
    t_ss = time.time()
    stop_xy = np.array([[s["lng"] * m_per_lng, s["lat"] * m_per_lat] for s in stops])
    stop_tree = cKDTree(stop_xy)
    raw_ss_pairs = sorted(stop_tree.query_pairs(r=800.0))
    # Group by i < j
    adj_ss: dict[int, list[tuple[int, float]]] = {}
    for i, j in raw_ss_pairs:
        if stop_snaps[i][0] is None or stop_snaps[j][0] is None:
            continue
        st_m = float(math.hypot(stop_xy[i, 0] - stop_xy[j, 0], stop_xy[i, 1] - stop_xy[j, 1]))
        adj_ss.setdefault(i, []).append((j, st_m))

    # Extract node z from geojson_path build or use 0 if unavailable; build_3d_graph
    # doesn't return node_z, so we compute node_z lightly or use road_m / straight_m > 1.5
    # (and check if |dz|>20 from stops' elevation if needed; actually gov/straight>1.5 already
    # captures steep detours, and we can also check elevation.bin if present).
    def _is_mtr_stop(sid: str) -> bool:
        return sid.startswith("MTR_EXIT_") or (len(sid) == 3 and sid.isalpha() and sid.isupper())

    stop_pairs_out: list[list[int]] = []
    src_indices = sorted(adj_ss.keys())
    batch_sz = 64
    for b_start in range(0, len(src_indices), batch_sz):
        batch = src_indices[b_start : b_start + batch_sz]
        unique_nodes = sorted({stop_snaps[i][0][0] for i in batch} | {stop_snaps[i][0][1] for i in batch})
        node_to_row = {u: idx for idx, u in enumerate(unique_nodes)}
        dists = dijkstra(graph, directed=False, indices=unique_nodes, limit=4000.0)
        for i in batch:
            (iu, iv, idu, idv), id_snap = stop_snaps[i]
            row_u = dists[node_to_row[iu]]
            row_v = dists[node_to_row[iv]]
            i_mtr = _is_mtr_stop(stops_out[i])
            for j, st_m in adj_ss[i]:
                (ju, jv, jdu, jdv), jd_snap = stop_snaps[j]
                best = min(
                    idu + float(row_u[ju]) + jdu,
                    idu + float(row_u[jv]) + jdv,
                    idv + float(row_v[ju]) + jdu,
                    idv + float(row_v[jv]) + jdv,
                )
                if math.isinf(best):
                    continue
                road_m = best + id_snap + jd_snap
                if st_m <= 150.0 and road_m > 2.0 * st_m + 150.0:
                    continue
                if (i_mtr or _is_mtr_stop(stops_out[j])) and st_m <= 400.0 and road_m > 2.0 * st_m + 150.0:
                    continue
                if st_m > 0 and road_m / st_m > 1.5:
                    stop_pairs_out.append([i, j, max(1, int(round(road_m)))])
    print(f"Stop->stop pairs done in {time.time()-t_ss:.1f}s: kept={len(stop_pairs_out)} / {len(raw_ss_pairs)}")

    import gzip, struct

    origins_out = {
        p["id"]: [round(p["lat"], 6), round(p["lng"], 6)]
        for p in places
        if bwm.is_station_origin(p) and p["id"] in places_out
    }
    payload = {
        "v": 1,
        "osm": "2026-11-04-landsd-3d",
        "stops": stops_out,
        "places": places_out,
        "origins": origins_out,
    }
    json_bytes = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    packed_pairs = sorted(
        (((min(a, b) << 15) | max(a, b)), min(65535, max(0, m)))
        for a, b, m in stop_pairs_out
    )
    keys_arr = np.array([k for k, _ in packed_pairs], dtype="<i4")
    meters_arr = np.array([m for _, m in packed_pairs], dtype="<u2")
    raw_bytes = (
        b"WMB2"
        + struct.pack("<I", len(json_bytes))
        + json_bytes
        + struct.pack("<I", len(packed_pairs))
        + keys_arr.tobytes()
        + meters_arr.tobytes()
    )
    out_bytes = gzip.compress(raw_bytes, compresslevel=9)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(out_bytes)
    print(f"Wrote {out_path} ({len(out_bytes)} bytes / {len(out_bytes)/1024:.1f} KB)")


def main() -> None:
    parser = argparse.ArgumentParser(description="Build walk_matrix.bin from LandsD 3D Pedestrian Network.")
    parser.add_argument("--geojson", type=pathlib.Path, default=DEFAULT_GEOJSON)
    parser.add_argument("--out", type=pathlib.Path, default=DEFAULT_OUT)
    parser.add_argument("--merge-old", type=pathlib.Path, default=None)
    args = parser.parse_args()
    build_matrix(args.geojson, args.out, merge_old_path=args.merge_old)


if __name__ == "__main__":
    main()
