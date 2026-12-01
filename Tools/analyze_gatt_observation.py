#!/usr/bin/env python3
"""Analyze exported NineBotTrace B66 GATT JSONL files with multi-baseline and strict adversarial evidence verification."""
import argparse, base64, collections, hashlib, json, math, os, stat
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "MultiEndpoint" / "tools"))
from trace_file_identity import path_stat, fd_stat, open_read_fd


def _is_int(v) -> bool:
    return isinstance(v, int) and not isinstance(v, bool)


def _is_num(v) -> bool:
    if not isinstance(v, (int, float)) or isinstance(v, bool):
        return False
    try:
        return math.isfinite(v)
    except (OverflowError, ValueError):
        return False


MAX_FILE_BYTES = 128 * 1024 * 1024
MAX_RECORDS = 100_000
MAX_LINE_BYTES = 1024 * 1024


def _unique_pairs(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise ValueError("duplicate JSON key")
        value[key] = item
    return value


def _finite_json_float(token):
    value = float(token)
    if not math.isfinite(value):
        raise ValueError("non-finite JSON number")
    return value


def _strict_json(raw):
    def reject_constant(_):
        raise ValueError("non-standard JSON number")
    result = json.loads(raw, object_pairs_hook=_unique_pairs,
                        parse_constant=reject_constant, parse_float=_finite_json_float)
    visited = 0
    def bounded(value, depth=0):
        nonlocal visited
        visited += 1
        if depth > 64 or visited > 8192:
            raise ValueError("JSON record structure limit")
        if isinstance(value, dict):
            for item in value.values():
                bounded(item, depth + 1)
        elif isinstance(value, list):
            for item in value:
                bounded(item, depth + 1)
    bounded(result)
    return result


def _snapshot(value):
    return (value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns, value.st_ctime_ns)


def _open_regular(path, max_bytes):
    descriptor = open_read_fd(path)
    try:
        info = fd_stat(descriptor)
        if not stat.S_ISREG(info.st_mode) or info.st_size > max_bytes:
            raise ValueError("input must be a bounded regular file")
        return os.fdopen(descriptor, "rb"), info
    except BaseException:
        os.close(descriptor)
        raise


def _extract_instance_id(obj: dict):
    inst = obj.get("charInstanceId")
    if inst is not None:
        if isinstance(inst, str) and inst.strip():
            return inst.strip()
        return None
    svc = obj.get("serviceUUID")
    ch = obj.get("characteristicUUID")
    if isinstance(svc, str) and svc.strip() and isinstance(ch, str) and ch.strip():
        return f"{svc.strip()}/{ch.strip()}#1"
    return None


def _validate_payload(obj: dict) -> tuple:
    hex_val = obj.get("hex")
    b64_val = obj.get("base64")
    bc_val = obj.get("byteCount")
    if not isinstance(hex_val, str) or not hex_val.strip():
        return False, None
    if not isinstance(b64_val, str) or not b64_val.strip():
        return False, None
    if not _is_int(bc_val) or bc_val <= 0:
        return False, None
    try:
        raw_hex = bytes.fromhex(hex_val)
        raw_b64 = base64.b64decode(b64_val, validate=True)
    except Exception:
        return False, None
    if not raw_hex or raw_hex != raw_b64 or bc_val != len(raw_hex):
        return False, None
    canonical_hex = " ".join(f"{b:02X}" for b in raw_hex)
    return True, canonical_hex


def analyze_gatt_jsonl(path: Path, max_timeline_events: int = 5000) -> dict:
    path = Path(path)
    if not _is_int(max_timeline_events) or not 0 <= max_timeline_events <= 100_000:
        raise ValueError("invalid timeline limit")
    is_temp_file = path.name.endswith(".tmp")
    records = []
    corrupted_lines = 0
    digest = hashlib.sha256()
    stream, initial = _open_regular(path, MAX_FILE_BYTES)
    with stream:
        consumed = 0
        physical_lines = 0
        while True:
            line = stream.readline(MAX_LINE_BYTES + 1)
            if not line:
                break
            consumed += len(line)
            physical_lines += 1
            if len(line) > MAX_LINE_BYTES or consumed > MAX_FILE_BYTES or physical_lines > MAX_RECORDS:
                raise ValueError("GATT input parsing limit exceeded")
            digest.update(line)
            if not line.strip():
                continue
            try:
                obj = _strict_json(line.decode("utf-8", errors="strict"))
            except (ValueError, UnicodeError, RecursionError):
                corrupted_lines += 1
                continue
            if not isinstance(obj, dict):
                corrupted_lines += 1
                continue
            records.append(obj)
        if consumed != initial.st_size or _snapshot(fd_stat(stream.fileno())) != _snapshot(initial):
            raise ValueError("GATT source changed while reading")
    if _snapshot(path_stat(path)) != _snapshot(initial):
        raise ValueError("GATT source was replaced while reading")
    actual_sha256 = digest.hexdigest()

    sidecar_path = Path(str(path) + ".sha256.json")
    sha256_verified = False
    sidecar_present = sidecar_path.is_file()
    if sidecar_present:
        try:
            sidecar, initial_sc = _open_regular(sidecar_path, MAX_LINE_BYTES)
            with sidecar:
                raw_sc = sidecar.read(MAX_LINE_BYTES + 1)
                if len(raw_sc) != initial_sc.st_size or _snapshot(fd_stat(sidecar.fileno())) != _snapshot(initial_sc):
                    raise ValueError("sidecar changed while reading")
                sc = _strict_json(raw_sc.decode("utf-8", errors="strict"))
            sha256_verified = (
                isinstance(sc, dict)
                and sc.get("verifiedAfterSync") is True
                and sc.get("expectedSHA256") == actual_sha256
                and _is_int(sc.get("expectedLines"))
                and sc.get("expectedLines") == len(records)
                and _is_int(sc.get("writeErrors"))
                and sc.get("writeErrors") == 0
                and _snapshot(path_stat(sidecar_path)) == _snapshot(initial_sc)
            )
        except Exception:
            sha256_verified = False

    session_meta = None
    session_start_count = 0
    session_start_indices = []
    session_end = None
    session_end_indices = []
    pending_baseline = None
    valid_baselines = []
    windows = {}
    duplicate_closed_windows = set()
    cancelled_groups = set()
    confirmed_groups = {}
    subscription_events = collections.defaultdict(list)
    type_anomalies = 0
    max_event_elapsed = 0.0

    for idx, obj in enumerate(records):
        etype = obj.get("type")
        t_raw = obj.get("elapsedSeconds")
        if etype != "session_end" and _is_num(t_raw):
            if float(t_raw) > max_event_elapsed:
                max_event_elapsed = float(t_raw)

        if etype == "session_start":
            session_start_count += 1
            session_start_indices.append(idx)
            session_meta = obj
            if "epochSeconds" in obj and (not _is_num(obj["epochSeconds"]) or obj["epochSeconds"] < 0):
                type_anomalies += 1
        elif etype == "session_end":
            session_end = obj
            session_end_indices.append(idx)
        elif etype == "subscription":
            inst = _extract_instance_id(obj)
            t = obj.get("elapsedSeconds")
            sub = obj.get("subscribed")
            if inst is not None and isinstance(sub, bool) and _is_num(t):
                subscription_events[inst].append((idx, float(t), sub))
        elif etype == "baseline_start":
            t = obj.get("elapsedSeconds")
            if _is_num(t):
                pending_baseline = {"start_idx": idx, "start_t": float(t)}
            else:
                type_anomalies += 1
        elif etype == "baseline_done":
            t = obj.get("elapsedSeconds")
            sec = obj.get("actualSeconds", obj.get("seconds", 5))
            if _is_num(t) and _is_num(sec):
                if pending_baseline is not None:
                    b_start_idx = pending_baseline["start_idx"]
                    b_start_t = pending_baseline["start_t"]
                    b_done_t = float(t)
                    b_sec = float(sec)
                    if idx > b_start_idx and b_done_t > b_start_t and (b_done_t - b_start_t) >= 5.0 and b_sec >= 5.0:
                        valid_baselines.append({
                            "start_idx": b_start_idx,
                            "done_idx": idx,
                            "start_t": b_start_t,
                            "done_t": b_done_t,
                            "seconds": b_sec,
                        })
                    pending_baseline = None
            else:
                type_anomalies += 1
        elif etype == "window_open":
            wid = obj.get("windowId")
            t = obj.get("elapsedSeconds")
            att = obj.get("attempt")
            gid = obj.get("groupId")
            tag = obj.get("keyTag")
            if not (_is_int(wid) and wid > 0 and _is_num(t) and _is_int(att) and att in (1, 2, 3) and isinstance(gid, str) and gid and isinstance(tag, str) and tag):
                type_anomalies += 1
                continue
            if wid in windows:
                type_anomalies += 1
                continue
            windows[wid] = {
                "keyTag": tag,
                "groupId": gid,
                "attempt": att,
                "start": float(t),
                "end": None,
                "open_idx": idx,
                "close_idx": None,
                "closed": False,
            }
        elif etype == "window_close":
            wid = obj.get("windowId")
            t = obj.get("elapsedSeconds")
            close_gid = obj.get("groupId")
            close_tag = obj.get("keyTag")
            close_att = obj.get("attempt")
            if not (_is_int(wid) and wid in windows and _is_num(t)):
                type_anomalies += 1
                continue
            w = windows[wid]
            if w["closed"]:
                type_anomalies += 1
                duplicate_closed_windows.add(wid)
                continue
            if float(t) <= w["start"] or idx <= w["open_idx"]:
                type_anomalies += 1
                continue
            if (
                not isinstance(close_gid, str) or close_gid != w["groupId"]
                or not isinstance(close_tag, str) or close_tag != w["keyTag"]
                or not _is_int(close_att) or close_att != w["attempt"]
            ):
                type_anomalies += 1
                continue
            w["end"] = float(t)
            w["close_idx"] = idx
            w["closed"] = True
        elif etype == "group_cancelled":
            gid = obj.get("groupId")
            if isinstance(gid, str) and gid:
                cancelled_groups.add(gid)
        elif etype == "group_confirmed":
            gid = obj.get("groupId")
            t = obj.get("elapsedSeconds")
            tag = obj.get("keyTag")
            if isinstance(gid, str) and gid and _is_num(t) and isinstance(tag, str) and tag:
                confirmed_groups[gid] = (float(t), tag, idx)
            else:
                type_anomalies += 1

    overlapping_windows = set()
    invalid_order_groups = set()
    by_group = collections.defaultdict(list)
    group_max_end = {}
    group_max_close_idx = {}
    group_min_start = {}
    group_min_open_idx = {}
    group_tags = collections.defaultdict(set)
    for wid, w in windows.items():
        gid = w["groupId"]
        group_tags[gid].add(w["keyTag"])
        if wid in duplicate_closed_windows:
            continue
        if w["closed"] and w["end"] is not None and w["close_idx"] is not None:
            by_group[gid].append(w)
            if gid not in group_max_end or w["end"] > group_max_end[gid]:
                group_max_end[gid] = w["end"]
            if gid not in group_max_close_idx or w["close_idx"] > group_max_close_idx[gid]:
                group_max_close_idx[gid] = w["close_idx"]
            if gid not in group_min_start or w["start"] < group_min_start[gid]:
                group_min_start[gid] = w["start"]
            if gid not in group_min_open_idx or w["open_idx"] < group_min_open_idx[gid]:
                group_min_open_idx[gid] = w["open_idx"]

    for gid, wlist in by_group.items():
        # Check overlapping time spans
        spans = sorted([(w["start"], w["end"], w["open_idx"], wid) for wid, w in windows.items() if w["groupId"] == gid and w["closed"] and wid not in duplicate_closed_windows], key=lambda x: (x[0], x[1], x[2]))
        for prev, curr in zip(spans, spans[1:]):
            if curr[0] < prev[1]:
                overlapping_windows.add(prev[3])
                overlapping_windows.add(curr[3])
        # Check duplicate attempts & strictly increasing attempt order (1 -> 2 -> 3)
        seen_attempts = set()
        for w in wlist:
            if w["attempt"] in seen_attempts:
                invalid_order_groups.add(gid)
            seen_attempts.add(w["attempt"])
        ordered_by_att = sorted(wlist, key=lambda w: w["attempt"])
        for prev_w, curr_w in zip(ordered_by_att, ordered_by_att[1:]):
            if curr_w["open_idx"] <= prev_w["close_idx"] or curr_w["start"] < prev_w["end"]:
                invalid_order_groups.add(gid)

    # Determine governing baseline for each group (supports multiple baselines / re-measured baseline)
    group_governing_baseline = {}
    for gid in by_group:
        g_open_idx = group_min_open_idx[gid]
        g_start_t = group_min_start[gid]
        candidates = [b for b in valid_baselines if b["done_idx"] < g_open_idx and b["done_t"] <= g_start_t]
        if candidates:
            group_governing_baseline[gid] = candidates[-1]

    valid_confirmed_groups = {
        gid for gid, (ct, ctag, cidx) in confirmed_groups.items()
        if gid not in cancelled_groups
        and gid not in invalid_order_groups
        and gid in group_max_end
        and gid in group_governing_baseline
        and ct >= group_max_end[gid]
        and cidx > group_max_close_idx[gid]
        and group_tags.get(gid) == {ctag}
    }

    has_valid_baseline = len(valid_baselines) >= 1
    baseline_seconds = valid_baselines[-1]["seconds"] if valid_baselines else 0.0

    def _was_continuously_subscribed(inst: str, baseline_start_idx: int, baseline_start_t: float, notif_idx: int) -> bool:
        evs = subscription_events.get(inst, [])
        prior = [e for e in evs if e[0] < baseline_start_idx and e[1] <= baseline_start_t]
        if not prior or prior[-1][2] is not True:
            return False
        interrupted = [
            e for e in evs
            if (baseline_start_idx <= e[0] <= notif_idx or (e[0] < baseline_start_idx and e[1] > baseline_start_t))
            and e[2] is False
        ]
        if interrupted:
            return False
        return True

    idle_instances = set()
    idle_payloads = collections.defaultdict(set)
    for obj in records:
        if obj.get("type") != "notification":
            continue
        inst = _extract_instance_id(obj)
        if inst is None:
            continue
        ok_pay, canonical_hex = _validate_payload(obj)
        if not ok_pay:
            continue
        wid = obj.get("windowId")
        in_base = bool(obj.get("inBaseline")) or obj.get("keyTag") == "静置基线" or wid is None
        if in_base:
            idle_instances.add(inst)
            idle_payloads[inst].add(canonical_hex)

    active_subscriptions = set()
    ever_subscribed = set()
    per_key_group_attempts = collections.defaultdict(lambda: collections.defaultdict(lambda: collections.defaultdict(set)))
    per_key_total_hits = collections.defaultdict(collections.Counter)
    pattern_keys = collections.defaultdict(set)
    total_notifications = 0
    candidate_notifications = 0
    rejected_unsubscribed = 0
    rejected_late_subscription = 0
    rejected_invalid_window = 0
    corrupted_payloads = 0
    sequence_anomalies = 0
    sequence_gaps = 0
    last_seq = 0
    timeline_events = []
    timeline_omitted = 0

    def emit_timeline(ev: dict):
        nonlocal timeline_omitted
        if len(timeline_events) < max_timeline_events:
            timeline_events.append(ev)
        else:
            timeline_omitted += 1

    for idx, obj in enumerate(records):
        etype = obj.get("type")
        t_ev = obj.get("elapsedSeconds")
        if etype in ("session_start", "baseline_start", "baseline_done", "window_open", "window_close", "group_confirmed", "group_cancelled", "restoration_gap", "session_end"):
            emit_timeline({
                "source": "gatt-jsonl",
                "timeBasis": "gatt-session-clock",
                "elapsedSeconds": float(t_ev) if _is_num(t_ev) else None,
                "stage": f"gatt_{etype}",
                "keyTag": obj.get("keyTag"),
                "windowId": obj.get("windowId"),
            })
        elif etype == "subscription":
            inst = _extract_instance_id(obj)
            if inst is None:
                type_anomalies += 1
                continue
            if obj.get("subscribed") is True:
                active_subscriptions.add(inst)
                ever_subscribed.add(inst)
            elif obj.get("subscribed") is False:
                active_subscriptions.discard(inst)
            emit_timeline({
                "source": "gatt-jsonl",
                "timeBasis": "gatt-session-clock",
                "elapsedSeconds": float(t_ev) if _is_num(t_ev) else None,
                "stage": "gatt_subscription",
                "charInstanceId": inst,
                "subscribed": bool(obj.get("subscribed")),
            })
        elif etype == "notification":
            total_notifications += 1
            inst = _extract_instance_id(obj)
            if inst is None:
                type_anomalies += 1
                continue
            seq = obj.get("sequence")
            if not _is_int(seq) or seq <= 0 or seq <= last_seq:
                sequence_anomalies += 1
            else:
                if last_seq == 0 and seq > 1:
                    sequence_gaps += (seq - 1)
                elif last_seq > 0 and seq != last_seq + 1:
                    sequence_gaps += (seq - last_seq - 1)
                last_seq = seq

            ok_pay, canonical_hex = _validate_payload(obj)
            if not ok_pay:
                corrupted_payloads += 1
                continue

            wid = obj.get("windowId")
            in_base = bool(obj.get("inBaseline")) or obj.get("keyTag") == "静置基线" or wid is None
            emit_timeline({
                "source": "gatt-jsonl",
                "timeBasis": "gatt-session-clock",
                "elapsedSeconds": float(t_ev) if _is_num(t_ev) else None,
                "stage": "gatt_notification",
                "inBaseline": in_base,
                "keyTag": obj.get("keyTag"),
                "windowId": wid if _is_int(wid) else None,
                "charInstanceId": inst,
                "hex": canonical_hex,
            })
            if in_base:
                continue
            if inst not in active_subscriptions:
                rejected_unsubscribed += 1
                continue
            if not (_is_int(wid) and wid in windows) or wid in overlapping_windows or wid in duplicate_closed_windows:
                rejected_invalid_window += 1
                continue
            w = windows[wid]
            gid = w["groupId"]
            gov_base = group_governing_baseline.get(gid)
            if gov_base is None:
                rejected_invalid_window += 1
                continue
            if not _was_continuously_subscribed(inst, gov_base["start_idx"], gov_base["start_t"], idx):
                rejected_late_subscription += 1
                continue
            notif_gid = obj.get("groupId")
            notif_att = obj.get("attempt")
            if (
                not w["closed"]
                or w["close_idx"] is None
                or not (w["open_idx"] < idx < w["close_idx"])
                or gid not in valid_confirmed_groups
                or not isinstance(notif_gid, str) or notif_gid != gid
                or not _is_int(notif_att) or notif_att != w["attempt"]
                or not _is_num(t_ev)
                or not (w["start"] <= float(t_ev) <= w["end"])
            ):
                rejected_invalid_window += 1
                continue
            tag = str(obj.get("keyTag", ""))
            if tag != w["keyTag"]:
                rejected_invalid_window += 1
                continue

            pat = f"{inst} => {canonical_hex}"
            seen_in_idle = canonical_hex in idle_payloads.get(inst, set())
            if not seen_in_idle:
                candidate_notifications += 1
            per_key_total_hits[tag][pat] += 1
            pattern_keys[pat].add(tag)
            if not seen_in_idle:
                per_key_group_attempts[tag][pat][gid].add(w["attempt"])

    write_errors = 0
    write_errors_valid = False
    expected_lines_ok = True
    notif_count_ok = True
    session_start_is_first = (session_start_count == 1 and len(session_start_indices) == 1 and session_start_indices[0] == 0)
    session_end_is_last = (len(session_end_indices) == 1 and session_end_indices[0] == len(records) - 1)
    session_end_time_ok = False
    if isinstance(session_end, dict):
        we = session_end.get("writeErrors", 0)
        if _is_int(we) and we >= 0:
            write_errors = we
            write_errors_valid = True
        else:
            type_anomalies += 1
        el = session_end.get("expectedLines")
        if el is not None and (not _is_int(el) or el != len(records)):
            expected_lines_ok = False
        end_total = session_end.get("totalNotifications")
        if end_total is not None and (not _is_int(end_total) or end_total != total_notifications):
            notif_count_ok = False
        end_t = session_end.get("elapsedSeconds")
        if _is_num(end_t) and float(end_t) >= max_event_elapsed:
            session_end_time_ok = True

    file_complete = (
        not is_temp_file
        and session_start_count == 1
        and session_start_is_first
        and session_meta is not None
        and isinstance(session_end, dict)
        and session_end_is_last
        and session_end_time_ok
        and session_end.get("complete") is True
        and write_errors_valid
        and write_errors == 0
        and corrupted_lines == 0
        and corrupted_payloads == 0
        and type_anomalies == 0
        and sequence_anomalies == 0
        and sequence_gaps == 0
        and expected_lines_ok
        and notif_count_ok
        and sha256_verified is True
    )

    # Free observation markers are operator intent, never confirmed key events.
    # Group/baseline/restoration boundaries terminate a free observation range.
    free_markers = []
    free_marker_anomalies = 0
    for idx, obj in enumerate(records):
        if obj.get("type") != "operator_marker":
            continue
        t = obj.get("elapsedSeconds")
        if (obj.get("marker") not in ("baseline", "knownKey", "physicalBack", "observationChange")
                or obj.get("meaning") != "operatorIntentionOnly"
                or not _is_num(t) or t < 0
                or not _is_int(obj.get("notificationCountAtMarker"))
                or obj["notificationCountAtMarker"] < 0
                or len(free_markers) >= 256):
            free_marker_anomalies += 1
            continue
        if free_markers and t < free_markers[-1][1]:
            free_marker_anomalies += 1
            continue
        free_markers.append((idx, float(t), obj["marker"], obj.get("dashboardMode", "unknown")))
    ranges = []
    reference = None
    previous_mode = None
    previous_end_idx = None
    bounds = {"operator_marker", "baseline_start", "group_start", "restoration_gap", "session_end", "subscription_coverage_lost", "gatt_services_invalidated"}
    for idx, lo, tag, mode in free_markers:
        if mode not in ("unknown", "home", "settings", "music", "officialProjection", "ninebotPlay", "carplay", "projectionEnded"):
            free_marker_anomalies += 1
            mode = "unknown"
        if tag == "observationChange" or mode != previous_mode:
            reference = None
        if previous_end_idx is not None and any(o.get("type") in ("baseline_start", "group_start", "restoration_gap", "subscription_coverage_lost", "gatt_services_invalidated") for o in records[previous_end_idx:idx]):
            reference = None
        previous_mode = mode
        if tag == "observationChange":
            continue
        patterns = collections.Counter()
        end_t = None
        count = 0
        for j, obj in enumerate(records[idx + 1:], idx + 1):
            typ = obj.get("type")
            t = obj.get("elapsedSeconds")
            if typ in bounds:
                end_t = float(t) if _is_num(t) and t >= lo else None
                previous_end_idx = j
                break
            if typ != "notification" or not _is_num(t) or t < lo:
                continue
            inst = _extract_instance_id(obj)
            ok, canonical = _validate_payload(obj)
            if inst is not None and ok:
                count += 1
                patterns[(inst, canonical)] += 1
        keys = set(patterns)
        novel = len(keys - reference) if reference is not None and file_complete and end_t is not None else None
        if tag == "baseline":
            reference = keys if file_complete and end_t is not None else None
            novel = None
        ranges.append({"marker": tag, "dashboardMode": mode, "startElapsed": lo, "endElapsed": end_t,
                       "validPayloadRecords": count, "distinctPatterns": len(keys),
                       "newVsLastMarkedBaseline": novel,
                       "markerIsPhysicalInputProof": False, "physicalBackConfirmed": False,
                       "subscriptionAndIdentityVerified": False,
                       "interpretation": "Free markers show raw payload activity only; no confirmed attempts."})
    repeatable = {}
    for tag in sorted(per_key_total_hits.keys()):
        items = []
        for pat, cnt in per_key_total_hits[tag].items():
            inst_part, hex_part = pat.split(" => ", 1)
            seen_in_idle = hex_part in idle_payloads.get(inst_part, set())
            gmap = per_key_group_attempts[tag].get(pat, {})
            best_group_attempts = max((len(atts) for atts in gmap.values()), default=0)
            full_groups_3x = sum(1 for atts in gmap.values() if atts == {1, 2, 3})
            other_keys = sorted(k for k in pattern_keys[pat] if k != tag)
            is_rep = file_complete and has_valid_baseline and (not seen_in_idle) and full_groups_3x >= 1
            is_excl = (not seen_in_idle) and len(other_keys) == 0
            evidence_level = (
                "single_session_3x_exclusive_candidate" if (is_rep and is_excl)
                else "single_session_3x_shared_candidate" if is_rep
                else "single_session_unverified_candidate"
            )
            items.append({
                "pattern": pat,
                "count": cnt,
                "bestGroupDistinctAttempts": best_group_attempts,
                "confirmedGroups3x": full_groups_3x,
                "seenInIdleOrGap": seen_in_idle,
                "repeatable3x": is_rep,
                "exclusiveToKey": is_excl,
                "evidenceLevel": evidence_level,
                "alsoSeenInKeys": other_keys,
            })
        items.sort(key=lambda x: (-int(x["repeatable3x"]), -int(x["exclusiveToKey"]), -x["bestGroupDistinctAttempts"], -x["confirmedGroups3x"], -x["count"], x["pattern"]))
        repeatable[tag] = items[:10]

    return {
        "tool": "NineBotTrace-GATTAnalyzer-0.9.38-B66",
        "device": session_meta.get("deviceName", "unknown") if isinstance(session_meta, dict) else "unknown",
        "isTempFile": is_temp_file,
        "sessionStartCount": session_start_count,
        "sessionStartIsFirst": session_start_is_first,
        "fileComplete": file_complete,
        "hasValidBaseline": has_valid_baseline,
        "validBaselineCount": len(valid_baselines),
        "baselineSeconds": baseline_seconds,
        "sha256": actual_sha256,
        "sha256SidecarPresent": sidecar_present,
        "sha256SidecarVerified": sha256_verified,
        "sessionEndIsLast": session_end_is_last,
        "sessionEndTimeValid": session_end_time_ok,
        "notificationCountMatchesEnd": notif_count_ok,
        "corruptedLines": corrupted_lines,
        "corruptedPayloads": corrupted_payloads,
        "typeAnomalies": type_anomalies,
        "sequenceAnomalies": sequence_anomalies,
        "sequenceGaps": sequence_gaps,
        "writeErrors": write_errors,
        "subscribedCount": len(ever_subscribed),
        "totalNotifications": total_notifications,
        "candidateButtonNotifications": candidate_notifications,
        "rejectedUnsubscribed": rejected_unsubscribed,
        "rejectedLateSubscription": rejected_late_subscription,
        "rejectedInvalidWindow": rejected_invalid_window,
        "idleNoiseCharacteristics": sorted(idle_instances),
        "perKeyCandidates": repeatable,
        "freeCaptureRanges": ranges,
        "freeMarkerAnomalies": free_marker_anomalies,
        "physicalBackConfirmed": False,
        "timelineEvents": timeline_events,
        "timelineOmittedCount": timeline_omitted,
    }


def main():
    ap = argparse.ArgumentParser(description="Analyze NineBotTrace B66 GATT JSONL capture")
    ap.add_argument("jsonl", type=Path, help="Path to exported ninebot-gatt-*.jsonl")
    args = ap.parse_args()
    try:
        result = analyze_gatt_jsonl(args.jsonl)
    except (OSError, ValueError) as error:
        ap.error(str(error))
    print(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
