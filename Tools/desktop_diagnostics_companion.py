#!/usr/bin/env python3
"""NineBotTrace B49 desktop diagnostics: consented system-log metadata, strict local
record-framing checks, and allowlist-only reporting. No packet-payload extraction.
Independent clock bases are never treated as synchronized without evidence.
"""
import argparse, json, math, queue, re, shutil, stat, subprocess, struct, sys, threading, time, uuid
from pathlib import Path
from typing import Optional, Sequence
from b50_media import sanitize_media_capture, sanitize_media_wire
from b53_guided import sanitize_guided_keys

def strict_json(text):
    # Reject ambiguous keys and nonstandard non-finite JSON before classification.
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("duplicate_json_key")
            result[key] = value
        return result
    def invalid_constant(_value):
        raise ValueError("nonfinite_json_constant")
    return json.loads(text, object_pairs_hook=unique, parse_constant=invalid_constant)


CATEGORY_RULES = (
    ("bluetoothd", "ble_daemon"),
    ("carplay", "carplay"),
    ("airplay", "airplay"),
    ("ninebot", "ninebot_app"),
    ("hotspot", "wifi_hotspot"),
    ("wifi", "wifi"),
    ("ancs", "ancs"),
    ("gatt", "ble_gatt"),
)

def classify_line_allowlist(line: str) -> Optional[dict]:
    """Allowlist-only classification: returns structured metadata without raw text/secrets."""
    low = line.lower()
    matched = [cat for kw, cat in CATEGORY_RULES if kw in low]
    if not matched:
        return None
    severity = "error" if any(w in low for w in ("error", "fail", "denied", "timeout", "disconnect")) else "info"
    return {
        "categories": matched,
        "severity": severity,
        "lineByteLength": len(line.encode("utf-8", errors="ignore")),
    }

def classify_error_output(stderr_text: str) -> str:
    low = stderr_text.lower()
    if any(w in low for w in ("permission", "denied", "trust", "pair", "lockdown")):
        return "permission_or_trust_required"
    if any(w in low for w in ("no device", "not found", "mux", "no mux")):
        return "device_not_found"
    return "backend_nonzero_exit"

def stream_pklg_summary(path: Path, max_bytes: int = 128 * 1024 * 1024, max_timeline_events: int = 200) -> dict:
    """Inspect record framing only; expose aggregate metadata, never record contents or handles."""
    if not isinstance(max_bytes,int) or max_bytes < 13 or not isinstance(max_timeline_events,int) or max_timeline_events < 0: raise ValueError("Invalid inspection limit")
    initial = path.stat(); size = initial.st_size
    if path.is_symlink() or not stat.S_ISREG(initial.st_mode): raise ValueError("Regular local file required")
    offset = total = acl = 0
    integrity = "empty_file" if not size else "valid"
    corrupt = None
    first = last = None
    endian = None
    with path.open("rb") as f:
        while offset < size:
            if offset + 13 > max_bytes and size > max_bytes:
                integrity = "truncated_at_limit"; break
            hdr = f.read(13)
            if len(hdr) != 13:
                integrity = "truncated_header"; corrupt = offset; break
            be, le = struct.unpack(">I", hdr[:4])[0], struct.unpack("<I", hdr[:4])[0]
            if endian is None:
                endian = ">" if 9 <= be <= 65535 else "<" if 9 <= le <= 65535 else None
            if endian is None:
                integrity = "invalid_record_length"; corrupt = offset; break
            length, sec, usec = struct.unpack(endian + "III", hdr[:12])
            if not 9 <= length <= 65535:
                integrity = "invalid_record_length"; corrupt = offset; break
            if usec >= 1_000_000:
                integrity = "invalid_timestamp"; corrupt = offset; break
            end = offset + 4 + length
            if end > size:
                integrity = "truncated_payload"; corrupt = offset; break
            if end > max_bytes:
                integrity = "truncated_at_limit"; break
            # No payload parsing: only record type, size and interval are needed here.
            # Read only to verify the declared length is present; do not retain or parse payload.
            if len(f.read(length - 9)) != length - 9:
                integrity = "truncated_payload"; corrupt = offset; break
            epoch = sec + usec / 1_000_000
            first = epoch if first is None else min(first, epoch)
            last = epoch if last is None else max(last, epoch)
            total += 1; acl += int(hdr[12] in (2, 3)); offset = end
    try:
        end_stat = path.stat()
        if end_stat.st_size != size or end_stat.st_mtime_ns != initial.st_mtime_ns: integrity = "source_changed"
    except OSError:
        integrity = "source_changed"
    events = []
    if first is not None:
        for stage, epoch in (("log_interval_start", first), ("log_interval_end", last)):
            events.append({"epoch": epoch, "timeBasis": "hci-record-timestamp", "source": "packetlogger-pklg", "stage": stage, "category": "log_coverage"})
    return {"tool": "NineBotTrace-DesktopCompanion-0.9.80-B108", "fileBytes": size,
            "integrityStatus": integrity, "corruptOffset": corrupt, "totalRecords": total,
            "aclRecordCount": acl, "bytesInspected": offset, "fileFullyInspected": integrity == "valid",
            "timelineEvents": events[:max(0, max_timeline_events)],
            "timelineOmittedCount": max(0, len(events) - max(0, max_timeline_events)),
            "coverageNote": "Framing and interval metadata only; no claim of target ownership or protocol completeness."}

def detect_desktop_tools() -> dict:
    return {
        "platform": sys.platform,
        "pymobiledevice3": shutil.which("pymobiledevice3") is not None,
        "idevicesyslog": shutil.which("idevicesyslog") is not None,
        "idevice_id": shutil.which("idevice_id") is not None,
        "tshark": shutil.which("tshark") is not None,
    }

def list_connected_devices() -> dict:
    backend = "pymobiledevice3" if shutil.which("pymobiledevice3") else "libimobiledevice" if shutil.which("idevice_id") else "none"
    if backend == "none": return {"backend": backend, "ok": False, "count": None, "status": "unsupported"}
    try:
        cmd = ["pymobiledevice3", "usbmux", "list"] if backend == "pymobiledevice3" else ["idevice_id", "-l"]
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
        if result.returncode != 0: return {"backend": backend, "ok": False, "count": None, "status": "backend_failed"}
        if backend == "pymobiledevice3":
            data = json.loads(result.stdout)
            if isinstance(data, dict): data = data.get("devices")
            if not isinstance(data, list) or not all(isinstance(item, dict) for item in data): raise ValueError()
            count = len(data)
        else:
            lines = [line.strip() for line in result.stdout.splitlines() if line.strip()]
            if not all(8 <= len(line) <= 80 and all(c.isascii() and (c.isalnum() or c == "-") for c in line) for line in lines): raise ValueError()
            count = len(lines)
        return {"backend":backend,"ok":True,"count":count,"status":"observed"}
    except (OSError, subprocess.TimeoutExpired, ValueError, TypeError):
        return {"backend":backend,"ok":False,"count":None,"status":"unavailable"}

def resolve_live_command(udid: Optional[str] = None, command_override: Optional[Sequence[str]] = None):
    if command_override is not None:
        return list(command_override), "custom"
    if shutil.which("pymobiledevice3"):
        cmd = ["pymobiledevice3", "syslog", "live"]
        if udid:
            cmd += ["--udid", udid]
        return cmd, "pymobiledevice3"
    if shutil.which("idevicesyslog"):
        cmd = ["idevicesyslog"]
        if udid:
            cmd += ["-u", udid]
        return cmd, "idevicesyslog"
    return None, "none"

def run_live_session(out_jsonl: Path, duration_s: float, stall_s: float = 10.0,
                     max_reconnects: int = 3, udid: Optional[str] = None,
                     command_override: Optional[Sequence[str]] = None) -> dict:
    if not math.isfinite(duration_s) or not 0 < duration_s <= 3600 or not math.isfinite(stall_s) or stall_s <= 0 or not 0 <= max_reconnects <= 20:
        raise ValueError("Invalid session duration, stall threshold or retry limit")
    cmd, backend = resolve_live_command(udid=udid, command_override=command_override)
    if cmd is None:
        return {"status": "unsupported", "backend": "none", "reason": "No supported system diagnostics backend."}
    if command_override is None and not udid:
        return {"status": "target_required", "backend": backend, "reason": "Select your own iPhone explicitly with --udid."}
    started = time.monotonic(); started_wall = time.time(); deadline = started + duration_s
    total = matched = stalls = exits = retries = dropped = 0
    last_rc = None; error = None; end_reason = "deadline"; had_gap = False; cancelled = False; clock_valid = True; reader_incomplete = False
    # Use exclusive output to preserve prior sessions. Never write raw backend strings.
    with out_jsonl.open("x", encoding="utf-8") as wf:
        def emit(stage, **fields):
            wf.write(json.dumps({"epoch": time.time(), "timeBasis": "host-receive-clock", "source": "desktop-session", "stage": stage, **fields}, allow_nan=False) + "\n")
            wf.flush()
        while time.monotonic() < deadline:
            try:
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, errors="replace", bufsize=1)
            except OSError:
                error = "spawn_failed"; end_reason = "backend_failed"; had_gap = True; break
            q = queue.Queue(maxsize=4096); stop = threading.Event(); overflow = [0]; stderr_categories = set()
            def reader(stream, is_err):
                try:
                    while not stop.is_set():
                        line = stream.readline(65537)
                        if not line: break
                        if len(line) > 65536:
                            while line and not line.endswith("\n") and not stop.is_set(): line = stream.readline(65537)
                            overflow[0] += 1; continue
                        if is_err:
                            stderr_categories.add(classify_error_output(line)); continue
                        # Only accept lines received inside this capture window.
                        # A line arriving after the deadline is outside the session, not lost data.
                        received = time.monotonic()
                        if received >= deadline: break
                        stamp = time.time()
                        # Keep transient text in memory only; queue sanitized classification instead.
                        item = classify_line_allowlist(line)
                        try: q.put_nowait((stamp, item))
                        except queue.Full: overflow[0] += 1
                except (OSError, ValueError):
                    pass
            threads = [threading.Thread(target=reader,args=(proc.stdout,False),daemon=True), threading.Thread(target=reader,args=(proc.stderr,True),daemon=True)]
            for t in threads: t.start()
            def record_item(stamp, meta):
                nonlocal total, matched
                total += 1
                if meta:
                    matched += 1
                    wf.write(json.dumps({"epoch": stamp, "timeBasis": "host-receive-clock", "source": "desktop-"+backend, "stage": "syslog_match", "categories": meta["categories"], "severity": meta["severity"], "byteLength": meta["lineByteLength"]}, allow_nan=False) + "\n")
            last_line = time.monotonic(); in_stall = False; recorded_exit = False
            try:
                while time.monotonic() < deadline:
                    if clock_valid and abs((time.time()-started_wall)-(time.monotonic()-started)) > 5:
                        clock_valid = False; had_gap = True; emit("host_clock_changed", category="session_health")
                    try: stamp, meta = q.get(timeout=min(0.1, max(0.001, deadline-time.monotonic())))
                    except queue.Empty:
                        if proc.poll() is not None and not threads[0].is_alive() and q.empty():
                            threads[1].join(timeout=0.25)
                            last_rc = proc.returncode; exits += 1; recorded_exit = True; had_gap = True; end_reason = "early_eof" if last_rc == 0 else "backend_failed"
                            error = next((k for k in ("permission_or_trust_required", "device_not_found", "backend_nonzero_exit") if k in stderr_categories), None) if last_rc else None
                            if last_rc and error is None: error = "backend_nonzero_exit"
                            emit("backend_exited", category=error or "stream_eof", returnCode=last_rc, attempt=exits)
                            break
                        if not in_stall and time.monotonic()-last_line >= stall_s:
                            stalls += 1; had_gap = True; in_stall = True
                            emit("log_stall_detected", category="session_health")
                        continue
                    record_item(stamp, meta)
                    last_line = time.monotonic(); in_stall = False
            except KeyboardInterrupt:
                cancelled = True; had_gap = True; end_reason = "cancelled"
            finally:
                if proc.poll() is not None and not recorded_exit and not cancelled:
                    threads[1].join(timeout=0.25)
                    last_rc = proc.returncode; exits += 1; had_gap = True
                    end_reason = "early_eof" if last_rc == 0 else "backend_failed"
                    error = next((k for k in ("permission_or_trust_required", "device_not_found", "backend_nonzero_exit") if k in stderr_categories), "backend_nonzero_exit") if last_rc else None
                    emit("backend_exited", category=error or "stream_eof", returnCode=last_rc, attempt=exits)
                stop.set()
                if proc.poll() is None:
                    proc.terminate()
                    try: proc.wait(timeout=2)
                    except subprocess.TimeoutExpired: proc.kill(); proc.wait(timeout=2)
                for t in threads: t.join(timeout=1)
                # Drain every accepted, sanitized record even when the last queue get
                # and the deadline coincide. Do not count queued data as dropped.
                # If a reader cannot finish, conservatively retain partial status.
                if any(t.is_alive() for t in threads):
                    had_gap = True; reader_incomplete = True
                while True:
                    try: stamp, meta = q.get_nowait()
                    except queue.Empty: break
                    record_item(stamp, meta)
                for stream in (proc.stdout, proc.stderr):
                    if stream: stream.close()
                dropped += overflow[0] + q.qsize()
            if cancelled or time.monotonic() >= deadline: break
            if retries >= max_reconnects or error == "permission_or_trust_required": break
            retries += 1; time.sleep(min(0.25, max(0, deadline-time.monotonic())))
        if dropped: had_gap = True
        if cancelled: status = "cancelled"
        elif total == 0 and end_reason == "backend_failed": status = "backend_failed"
        elif matched == 0: status = "no_relevant_data"
        elif had_gap or end_reason != "deadline": status = "partial_capture"
        else: status = "completed"
        health = {"status": status, "endReason": end_reason,
                  "durationSeconds": round(time.monotonic()-started, 2), "totalLinesObserved": total,
                  "matchedRelevantLines": matched, "reconnectAttempts": retries, "backendExits": exits,
                  "stallDetections": stalls, "droppedOrUndrainedLines": dropped, "lastReturnCode": last_rc,
                  "lastErrorCategory": error, "hostClockValid": clock_valid, "hadGap": had_gap,
                  "readerIncomplete": reader_incomplete}
        # Persist the final health counters with the JSONL. A later merger must
        # not need the original terminal output to learn about lost lines/failure.
        emit("capture_summary", category="session_health", health=health)
        wf.flush()
    return {**health, "backend": backend, "targetDeviceSpecified": udid is not None,
            "allowlistSanitized": True,
            "evidenceNote": "Host receipt metadata only; completed does not mean all device events were captured."}

WIZARD_STAGES = {"baselineStart", "baselineDone", "userVisible", "userMissing", "userProjectionSkipped", "observationDone", "interrupted", "logRetained", "leftForeground", "returnedForeground", "reopenedAfterBackground", "step1.start", "step1.complete", "step2.start", "step2.complete"}
DESKTOP_STAGES = {"syslog_match", "backend_exited", "log_stall_detected", "host_clock_changed", "capture_summary"}
DESKTOP_SOURCES = {"desktop-pymobiledevice3", "desktop-idevicesyslog", "desktop-session", "desktop-custom", "desktop-syslog"}
CATEGORIES = {c for _, c in CATEGORY_RULES} | {"session_health", "stream_eof", "backend_nonzero_exit", "permission_or_trust_required", "device_not_found", "syslog"}

def valid_epoch(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)): return None
    if not 0 <= value <= 4102444800 or not math.isfinite(value): return None
    return float(value)

# B24 mobile metadata: strictly typed summary fields; never copy arbitrary strings or identifiers.
BLE_WINDOW_STATES = {"completed", "poweredOff", "unauthorized", "unsupported", "notReady", "interrupted", "simulated"}
WIZARD_LOG_STATES = {"validRecords", "archiveChecked", "empty", "corrupt", "limited", "notInspected", "readFailed"}

def bounded_int(value, lower=0, upper=1_000_000_000):
    return type(value) is int and lower <= value <= upper

def bounded_number(value, lower=0, upper=1_000_000_000):
    return type(value) in (int, float) and lower <= value <= upper and math.isfinite(value)

def bounded_text(value, maximum=256, allow_empty=True):
    # Never accept control characters in human-entered metadata or filenames.
    return (isinstance(value, str) and (allow_empty or bool(value)) and len(value) <= maximum
            and not any(ord(c) < 32 or 127 <= ord(c) < 160 for c in value))

def sanitize_session_checks(value, total, hid):
    """Validate the same bounded count relationships as WizardLogWindowCheck.

    These are clock hypotheses, not calibrated timestamps or proof of coverage.
    An absent legacy value is handled by the caller, never replaced by zeros.
    """
    if not isinstance(value, list) or not 1 <= len(value) <= 5:
        raise ValueError("session_checks_invalid")
    clean, offsets = [], set()
    counts = ("records", "confirmedHID", "candidateHID", "foregroundHID", "backgroundHID", "unknownHID")
    for item in value:
        if not isinstance(item, dict): raise ValueError("session_checks_invalid")
        offset = item.get("offsetSeconds")
        if (not bounded_int(offset, -50400, 50400) or offset in offsets
                or any(not bounded_int(item.get(k), 0, total) for k in counts)
                or type(item.get("boundarySamples")) is not bool):
            raise ValueError("session_checks_invalid")
        if (item["confirmedHID"] > hid["confirmed"] or item["candidateHID"] > hid["candidates"]
                or item["confirmedHID"] + item["candidateHID"] > item["records"]
                or sum(item[k] for k in ("foregroundHID", "backgroundHID", "unknownHID")) != item["confirmedHID"]
                or (item["boundarySamples"] and item["records"] == 0)):
            raise ValueError("session_checks_invalid")
        offsets.add(offset)
        record = {"offsetSeconds": offset, **{k: item[k] for k in counts}, "boundarySamples": item["boundarySamples"]}
        coverage = ("listeningHID", "pausedHID", "unknownCoverageHID")
        if any(k in item for k in coverage):
            if (any(not bounded_int(item.get(k), 0, item["confirmedHID"]) for k in coverage)
                    or sum(item[k] for k in coverage) != item["confirmedHID"]):
                raise ValueError("session_checks_invalid")
            record.update({k: item[k] for k in coverage})
        clean.append(record)
    if clean[0]["offsetSeconds"] != 0: raise ValueError("session_checks_invalid")
    return clean

def sanitize_vehicle_profile(value):
    if (not isinstance(value, dict) or value.get("series") not in ("MMAX", "M", "E", "N", "F", "Q", "other")
            or value.get("dashboardSize") not in ("5inch", "7inch", "4.3inch", "none", "other")
            or type(value.get("supportsProjection")) is not bool
            or not all(bounded_text(value.get(k)) for k in ("modelNote", "firmwareNote"))):
        raise ValueError("vehicle_profile_invalid")
    return {k: value[k] for k in ("series", "dashboardSize", "supportsProjection", "modelNote", "firmwareNote")}

def sanitize_broadcast_stats(value):
    fields = ("totalCallbacks", "connectableCount", "nonConnectableCount", "unknownConnectableCount",
              "localNameHits", "manufacturerDataHits", "serviceUUIDHits", "serviceDataHits")
    if not isinstance(value, dict) or any(not bounded_int(value.get(k)) for k in fields):
        raise ValueError("broadcast_stats_invalid")
    total = value["totalCallbacks"]
    if (sum(value[k] for k in fields[1:4]) != total or any(value[k] > total for k in fields[4:])):
        raise ValueError("broadcast_stats_invalid")
    result = {k: value[k] for k in fields}
    lo, hi = value.get("rssiMin"), value.get("rssiMax")
    if lo is not None or hi is not None:
        if not bounded_int(lo, -120, 0) or not bounded_int(hi, -120, 0) or lo > hi or total == 0:
            raise ValueError("broadcast_stats_invalid")
        result.update(rssiMin=lo, rssiMax=hi)
    return result

def sanitized_prefix(value):
    if not isinstance(value, str) or not re.fullmatch(r"(?:[0-9]{1,3}\.){3}x", value): return False
    return all(str(int(part)) == part and 0 <= int(part) <= 255 for part in value.split(".")[:3])

def sanitize_interfaces(value):
    if (not isinstance(value, dict) or any(type(value.get(k)) is not bool for k in ("wifiEn0Present", "hotspotBridgePresent"))
            or not isinstance(value.get("activeIPv4Interfaces"), list) or len(value["activeIPv4Interfaces"]) > 16
            or any(not isinstance(n, str) or not re.fullmatch(r"[A-Za-z][A-Za-z0-9_.-]{0,31}", n) for n in value["activeIPv4Interfaces"])
            or len(set(value["activeIPv4Interfaces"])) != len(value["activeIPv4Interfaces"])):
        raise ValueError("interface_snapshot_invalid")
    result = {k: value[k] for k in ("wifiEn0Present", "hotspotBridgePresent", "activeIPv4Interfaces")}
    for key, present in (("wifiEn0Prefix", "wifiEn0Present"), ("hotspotBridgePrefix", "hotspotBridgePresent")):
        if value.get(key) is not None:
            if not value[present] or not sanitized_prefix(value[key]): raise ValueError("interface_snapshot_invalid")
            result[key] = value[key]
    return result

def sanitize_sdk_evidence(value):
    if not isinstance(value, list) or len(value) > 8: raise ValueError("sdk_evidence_invalid")
    clean = []
    numeric = ("currentSpeed", "totalRange", "remainingRange")
    text_fields = ("speedMode", "firmwareVersion")
    for item in value:
        if not isinstance(item, dict): raise ValueError("sdk_evidence_invalid")
        identity, name, digest = item.get("id"), item.get("filename"), item.get("sha256")
        try:
            if not isinstance(identity, str) or str(uuid.UUID(identity)) != identity.lower(): raise ValueError()
        except (ValueError, AttributeError): raise ValueError("sdk_evidence_invalid")
        if (not bounded_text(name, 255, False) or "/" in name or "\\" in name or name in (".", "..")
                or not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest)
                or not bounded_int(item.get("bytes"), 1, 1_048_576)
                or not bounded_number(item.get("importedAtUnix"), -62135596800, 253402300799)
                or not bounded_int(item.get("rawKeyCount"), 0, 4096)):
            raise ValueError("sdk_evidence_invalid")
        result = {k: item[k] for k in ("id", "filename", "sha256", "bytes", "importedAtUnix", "rawKeyCount")}
        recognized = 0
        if item.get("powerPercent") is not None:
            if not bounded_int(item["powerPercent"], 0, 100): raise ValueError("sdk_evidence_invalid")
            result["powerPercent"] = item["powerPercent"]; recognized += 1
        for key in numeric:
            if item.get(key) is not None:
                if not bounded_number(item[key]): raise ValueError("sdk_evidence_invalid")
                result[key] = item[key]; recognized += 1
        for key in text_fields:
            if item.get(key) is not None:
                if not bounded_text(item[key], 64, False) or item[key] != item[key].strip(): raise ValueError("sdk_evidence_invalid")
                result[key] = item[key]; recognized += 1
        if "parserSchemaVersion" in item:
            if type(item["parserSchemaVersion"]) is not int or item["parserSchemaVersion"] != 1: raise ValueError("sdk_evidence_invalid")
            result["parserSchemaVersion"] = 1
        if "sourceValidation" in item:
            if item["sourceValidation"] != "userProvidedUnverified": raise ValueError("sdk_evidence_invalid")
            result["sourceValidation"] = item["sourceValidation"]
        if "recognizedFieldCount" in item:
            if not bounded_int(item["recognizedFieldCount"], 1, 6) or item["recognizedFieldCount"] != recognized: raise ValueError("sdk_evidence_invalid")
            result["recognizedFieldCount"] = recognized
        if "unrecognizedFieldCount" in item:
            if not bounded_int(item["unrecognizedFieldCount"], 0, item["rawKeyCount"]): raise ValueError("sdk_evidence_invalid")
            result["unrecognizedFieldCount"] = item["unrecognizedFieldCount"]
        if result.get("parserSchemaVersion") == 1 and (recognized == 0 or result.get("sourceValidation") != "userProvidedUnverified"
                                                       or "recognizedFieldCount" not in result or "unrecognizedFieldCount" not in result):
            raise ValueError("sdk_evidence_invalid")
        if result.get("parserSchemaVersion") == 1 and recognized + result["unrecognizedFieldCount"] > result["rawKeyCount"]:
            raise ValueError("sdk_evidence_invalid")
        if "parserSchemaVersion" not in result and any(k in item for k in ("sourceValidation", "recognizedFieldCount", "unrecognizedFieldCount", "originalReceipt")):
            raise ValueError("sdk_evidence_invalid")
        if "originalReceipt" in item:
            receipt = item["originalReceipt"]
            if (not isinstance(receipt, dict) or not isinstance(receipt.get("filename"), str)
                    or not re.fullmatch(r"original-[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\.(?:json|nbtsdk)", receipt["filename"])
                    or type(receipt.get("bytes")) is not int or receipt["bytes"] != result["bytes"]
                    or receipt.get("sha256") != digest or receipt["filename"] != result["filename"]):
                raise ValueError("sdk_evidence_invalid")
            result["originalReceipt"] = {k: receipt[k] for k in ("filename", "bytes", "sha256")}
        clean.append(result)
    if len({item["id"].lower() for item in clean}) != len(clean): raise ValueError("sdk_evidence_invalid")
    return clean

def sanitize_extended_wizard_metadata(wizard):
    """Typed support for newer mobile fields; no arbitrary dictionary pass-through."""
    result, failures = {}, []
    for field, output, validator in (("vehicleProfile", "wizardVehicleProfile", sanitize_vehicle_profile),
                                     ("bleBroadcastStats", "wizardBLEBroadcastStats", sanitize_broadcast_stats),
                                     ("sdkEvidence", "wizardSDKEvidence", sanitize_sdk_evidence),
                                     ("metadataBudget", "wizardMetadataBudget", sanitize_metadata_budget)):
        if field in wizard:
            try: result[output] = validator(wizard[field])
            except ValueError: failures.append(field + "_invalid")
    if "captureBuild" in wizard:
        if wizard["captureBuild"] in ("0.9.24-B52","0.9.25-B53","0.9.26-B54","0.9.27-B55","0.9.28-B56","0.9.29-B57","0.9.30-B58","0.9.31-B59","0.9.32-B60","0.9.33-B61","0.9.34-B62","0.9.35-B63","0.9.36-B64","0.9.37-B65","0.9.38-B66","0.9.39-B67","0.9.40-B68","0.9.41-B69","0.9.42-B70","0.9.43-B71","0.9.44-B72","0.9.45-B73","0.9.46-B74","0.9.47-B75","0.9.48-B76","0.9.49-B77","0.9.53-B81","0.9.54-B82","0.9.55-B83","0.9.56-B84","0.9.57-B85","0.9.58-B86","0.9.59-B87","0.9.60-B88","0.9.61-B89","0.9.62-B90","0.9.63-B91","0.9.64-B92","0.9.65-B93","0.9.66-B94","0.9.67-B95","0.9.68-B96","0.9.69-B97","0.9.70-B98","0.9.71-B99","0.9.72-B100","0.9.73-B101","0.9.74-B102","0.9.75-B103","0.9.76-B104","0.9.77-B105","0.9.78-B106","0.9.79-B107","0.9.80-B108"): result["wizardCaptureBuild"] = wizard["captureBuild"]
        else: failures.append("captureBuild_invalid")
    if "buttonOnly" in wizard:
        value=wizard["buttonOnly"];op=wizard.get("operationEvidence")
        if type(value) is not bool or (value and isinstance(op,dict) and (any(op.get(k,0) != 0 for k in ("foregroundCallbacks","backgroundCallbacks","foregroundScanStarts","backgroundScanStarts")) or op.get("activityObservation") is not None)):
            failures.append("buttonOnly_invalid")
        else: result["wizardButtonOnly"]=value
    interfaces = {}
    for phase in ("before", "after"):
        obs = wizard.get(phase)
        if isinstance(obs, dict) and "interfaces" in obs:
            try: interfaces[phase] = sanitize_interfaces(obs["interfaces"])
            except ValueError: failures.append(phase + "_interfaces_invalid")
    if interfaces: result["wizardInterfaceSnapshots"] = interfaces
    return result, failures

def sanitize_metadata_budget(value):
    fields = ("protocolSamplesRemoved", "markChecksRemoved", "inputEventsRemoved", "legacyInputEventsRemoved", "inputSourcesRemoved")
    if (not isinstance(value, dict) or any(not bounded_int(value.get(k), 0, 1_000_000_000) for k in fields)
            or not (any(value[k] for k in fields) or value.get("mediaDetailsRemoved",0))):
        raise ValueError("metadata_budget_invalid")
    if "mediaDetailsRemoved" in value:
        if not bounded_int(value["mediaDetailsRemoved"],0,1_000_000_000):raise ValueError("metadata_budget_invalid")
        fields += ("mediaDetailsRemoved",)
    return {k:value[k] for k in fields}

def sanitize_live_health(value):
    if not isinstance(value, dict): raise ValueError("capture_health_invalid")
    if (value.get("status") not in ("completed", "partial_capture", "cancelled", "backend_failed", "no_relevant_data")
            or value.get("endReason") not in ("deadline", "early_eof", "backend_failed", "cancelled")
            or not bounded_number(value.get("durationSeconds"), 0, 3660)):
        raise ValueError("capture_health_invalid")
    counts = ("totalLinesObserved", "matchedRelevantLines", "reconnectAttempts", "backendExits", "stallDetections", "droppedOrUndrainedLines")
    flags = ("hostClockValid", "hadGap", "readerIncomplete")
    if (any(not bounded_int(value.get(k)) for k in counts) or any(type(value.get(k)) is not bool for k in flags)
            or value["matchedRelevantLines"] > value["totalLinesObserved"] or value["reconnectAttempts"] > 20
            or value["backendExits"] > 21): raise ValueError("capture_health_invalid")
    rc, error = value.get("lastReturnCode"), value.get("lastErrorCategory")
    if rc is not None and not bounded_int(rc, -(2**31), 2**31-1): raise ValueError("capture_health_invalid")
    if error not in (None, "spawn_failed", "permission_or_trust_required", "device_not_found", "backend_nonzero_exit"):
        raise ValueError("capture_health_invalid")
    if value["status"] == "completed" and (value["endReason"] != "deadline" or value["hadGap"] or value["readerIncomplete"]
            or not value["hostClockValid"] or value["backendExits"] or value["stallDetections"] or value["droppedOrUndrainedLines"]
            or value["matchedRelevantLines"] == 0 or rc not in (None, 0) or error is not None): raise ValueError("capture_health_invalid")
    if (value["status"] == "cancelled") != (value["endReason"] == "cancelled"): raise ValueError("capture_health_invalid")
    if value["status"] == "no_relevant_data" and value["matchedRelevantLines"] != 0: raise ValueError("capture_health_invalid")
    return {k: value[k] for k in ("status", "endReason", "durationSeconds", *counts, *flags)} | {"lastReturnCode": rc, "lastErrorCategory": error}

def sanitize_protocol_evidence(value, records, hid):
    if not isinstance(value, dict): raise ValueError("protocol_evidence_invalid")
    acl = value.get("acl")
    counters = ("complete", "reassembled", "fragmentStarts", "continuations", "discarded", "malformed", "limitDrops", "pending")
    if (not isinstance(acl, dict) or any(not bounded_int(acl.get(k), 0, records) for k in counters)
            or acl["reassembled"] > acl["complete"] or acl["pending"] > 64):
        raise ValueError("protocol_evidence_invalid")
    counts = {"sourceCount":256, "channelCount":1024, "patternCount":512}
    if any(not bounded_int(value.get(k), 0, maximum) for k, maximum in counts.items()): raise ValueError("protocol_evidence_invalid")
    total = hid["confirmed"] + hid["candidates"]
    samples, omitted = value.get("hidSamples"), value.get("omittedHIDSamples")
    if (not isinstance(samples, list) or len(samples) > 512 or not bounded_int(omitted, 0, total)
            or len(samples) + omitted != total): raise ValueError("protocol_evidence_invalid")
    clean = []
    for item in samples:
        if (not isinstance(item, dict) or not bounded_int(item.get("recordIndex"), 1, records)
                or any(not bounded_int(item.get(key), 0, value[count]) for key, count in
                       (("sourceAlias", "sourceCount"), ("channelAlias", "channelCount"), ("patternAlias", "patternCount")))
                or type(item.get("confirmed")) is not bool or not bounded_int(item.get("payloadBytes"), 1, 65534)):
            raise ValueError("protocol_evidence_invalid")
        event = {k:item[k] for k in ("recordIndex", "sourceAlias", "channelAlias", "patternAlias", "confirmed", "payloadBytes")}
        if item.get("changed") is not None:
            if type(item["changed"]) is not bool: raise ValueError("protocol_evidence_invalid")
            event["changed"] = item["changed"]
        if item.get("relativeSeconds") is not None:
            if not bounded_number(item["relativeSeconds"], -604800, 604800): raise ValueError("protocol_evidence_invalid")
            event["relativeSeconds"] = item["relativeSeconds"]
        if "windows" in item:
            windows = item["windows"]
            if not isinstance(windows, list) or len(windows) > 5: raise ValueError("protocol_evidence_invalid")
            output, offsets = [], set()
            for window in windows:
                if (not isinstance(window, dict) or not bounded_int(window.get("offsetSeconds"), -50400, 50400)
                        or not bounded_number(window.get("elapsedSeconds"), 0, 900) or window["elapsedSeconds"] >= 900
                        or window["offsetSeconds"] in offsets): raise ValueError("protocol_evidence_invalid")
                offsets.add(window["offsetSeconds"])
                row = {k:window[k] for k in ("offsetSeconds", "elapsedSeconds")}
                if "captureState" in window:
                    if window["captureState"] not in ("listening", "paused", "unknown"): raise ValueError("protocol_evidence_invalid")
                    row["captureState"] = window["captureState"]
                output.append(row)
            event["windows"] = output
        clean.append(event)
    if (sum(s["confirmed"] for s in clean) > hid["confirmed"]
            or sum(not s["confirmed"] for s in clean) > hid["candidates"]): raise ValueError("protocol_evidence_invalid")
    if any(a["recordIndex"] >= b["recordIndex"] for a,b in zip(clean,clean[1:])):
        raise ValueError("protocol_evidence_invalid")
    result = {"acl":{k:acl[k] for k in counters}, "hidSamples":clean, "omittedHIDSamples":omitted,
              **{k:value[k] for k in counts}}
    if "markChecks" in value:
        marks = value["markChecks"]
        if not isinstance(marks, list) or len(marks) > 320: raise ValueError("protocol_evidence_invalid")
        output, seen = [], set()
        for mark in marks:
            if (not isinstance(mark, dict) or not bounded_int(mark.get("markIndex"), 0, 63)
                    or not bounded_int(mark.get("offsetSeconds"), -50400, 50400)
                    or not bounded_int(mark.get("matchedReports"), 0, total)
                    or not bounded_int(mark.get("omittedSourceAliases"), 0, 256)):
                raise ValueError("protocol_evidence_invalid")
            key = (mark["markIndex"], mark["offsetSeconds"])
            aliases = mark.get("sourceAliases")
            nearest = mark.get("nearestDeltaSeconds")
            if (key in seen or not isinstance(aliases, list) or len(aliases) > 16
                    or any(not bounded_int(a, 0, value["sourceCount"]) for a in aliases) or len(set(aliases)) != len(aliases)
                    or (nearest is not None and not bounded_number(nearest, -2, 2))
                    or (nearest is None and mark["matchedReports"] != 0)
                    or (mark["matchedReports"] == 0 and (nearest is not None or aliases or mark["omittedSourceAliases"]))):
                raise ValueError("protocol_evidence_invalid")
            seen.add(key)
            row = {k:mark[k] for k in ("markIndex", "offsetSeconds", "matchedReports", "sourceAliases", "omittedSourceAliases")}
            if nearest is not None: row["nearestDeltaSeconds"] = nearest
            output.append(row)
        result["markChecks"] = output
    if "mediaWire" in value:result["mediaWire"]=sanitize_media_wire(value["mediaWire"],records)
    return result

PUBLIC_CONTROLLER_ELEMENTS = frozenset(("dpad.up", "dpad.down", "dpad.left", "dpad.right", "button.a", "button.b", "button.x", "button.y",
    "button.menu", "button.options", "button.home", "button.leftShoulder", "button.rightShoulder", "button.leftTrigger", "button.rightTrigger",
    "button.leftThumbstick", "button.rightThumbstick"))
PUBLIC_KEYBOARD_ELEMENTS = frozenset("key." + k for k in ("upArrow", "downArrow", "leftArrow", "rightArrow", "returnOrEnter", "escape",
    "spacebar", "tab", "backspace", "deleteForward", "insert", "home", "end", "pageUp", "pageDown", "printScreen", "scrollLock", "pause",
    "numLock", "capsLock", "application", "keypadEnter", "mute", "volumeUp", "volumeDown", "leftControl", "leftShift", "leftAlt", "leftGUI",
    "rightControl", "rightShift", "rightAlt", "rightGUI")) | frozenset("key.f" + str(n) for n in range(1, 25))
PUBLIC_MOUSE_ELEMENTS = frozenset(("mouse.left", "mouse.right", "mouse.middle", "mouse.move", "mouse.scroll.up", "mouse.scroll.down", "mouse.scroll.left", "mouse.scroll.right"))
PUBLIC_INPUT_CHANNELS = ("gameController", "gcKeyboard", "focusedView", "gcMouse")
PUBLIC_COMPATIBILITY = {"dpad.up":"up", "key.upArrow":"up", "dpad.down":"down", "key.downArrow":"down", "dpad.left":"left", "key.leftArrow":"left",
    "dpad.right":"right", "key.rightArrow":"right", "button.a":"enter", "key.returnOrEnter":"enter", "key.keypadEnter":"enter",
    "button.b":"escape", "key.escape":"escape", "key.spacebar":"space"}

def public_element(name, channel):
    if not isinstance(name, str): return False
    if channel == "gcMouse":
        if name in PUBLIC_MOUSE_ELEMENTS: return True
        match = re.fullmatch(r"mouse\.auxiliary\.(0|[1-9][0-9]{0,2})", name)
        return match is not None and int(match[1]) <= 255
    if channel in ("gcKeyboard", "focusedView"): return name in PUBLIC_KEYBOARD_ELEMENTS
    if channel != "gameController": return False
    if name in PUBLIC_CONTROLLER_ELEMENTS: return True
    match = re.fullmatch(r"button\.other\.(0|[1-9][0-9]{0,2})", name)
    return match is not None and int(match[1]) <= 255

def sanitize_public_input_event(item):
    if (not isinstance(item, dict) or not bounded_int(item.get("sequence"), 1, 1_000_000)
            or not bounded_int(item.get("sourceID"), 1, 1_000_000) or item.get("channel") not in PUBLIC_INPUT_CHANNELS
            or item.get("phase") not in ("down", "up", "repeat", "move") or not public_element(item.get("element"), item["channel"])
            or not bounded_number(item.get("elapsedSeconds"), 0, 900) or item["elapsedSeconds"] >= 900
            or not bounded_number(item.get("processedElapsedSeconds"), item["elapsedSeconds"], sys.float_info.max)):
        raise ValueError("input_capture_invalid")
    if (item["phase"] == "move") != (item["channel"] == "gcMouse" and item["element"] == "mouse.move"):
        raise ValueError("input_capture_invalid")
    if item["phase"] == "move" and (not bounded_number(item.get("value"), 0, 1_000_000) or item["value"] <= 0):
        raise ValueError("input_capture_invalid")
    if item["phase"] == "repeat" and (item["channel"] != "focusedView" or item.get("value") != 1):
        raise ValueError("input_capture_invalid")
    result = {k:item[k] for k in ("sequence", "sourceID", "channel", "element", "phase", "elapsedSeconds", "processedElapsedSeconds")}
    if item.get("value") is not None:
        if item["phase"] == "move":
            pass  # validated positive, finite motion magnitude above
        elif item["channel"] == "gcMouse" and item["element"].startswith("mouse.scroll."):
            if not bounded_number(item["value"], -1_000_000, 1_000_000): raise ValueError("input_capture_invalid")
        else:
            if not bounded_number(item["value"], 0, 1): raise ValueError("input_capture_invalid")
        result["value"] = item["value"]
    expected = PUBLIC_COMPATIBILITY.get(item["element"])
    if item.get("compatibilityKind") != expected: raise ValueError("input_capture_invalid")
    if expected is not None: result["compatibilityKind"] = expected
    return result

def sanitize_input_capture(value):
    counters = ("totalEvents", "omittedEvents", "omittedSources", "omittedIntervals")
    if (not isinstance(value, dict) or type(value.get("schemaVersion")) is not int or value["schemaVersion"] != 1
            or any(not bounded_int(value.get(k), 0, 1_000_000) for k in counters)
            or any(not isinstance(value.get(k), list) or len(value[k]) > limit for k,limit in (("events",2048),("sources",64),("intervals",128)))
            or value["totalEvents"] != len(value["events"]) + value["omittedEvents"]):
        raise ValueError("input_capture_invalid")
    sources, source_map = [], {}
    for index, source in enumerate(value["sources"]):
        if (not isinstance(source, dict) or not bounded_int(source.get("id"), 1, 1_000_000) or source["id"] != index + 1
                or source.get("channel") not in PUBLIC_INPUT_CHANNELS or not isinstance(source.get("elements"), list) or len(source["elements"]) > 256
                or any(not public_element(e, source["channel"]) for e in source["elements"])
                or len(set(source["elements"])) != len(source["elements"])
                or not bounded_int(source.get("availableElements"), 0, 1_000_000)
                or not bounded_int(source.get("occupiedElements"), 0, source["availableElements"])
                or len(source["elements"]) + source["occupiedElements"] > source["availableElements"]
                or not isinstance(source.get("remappings"), list) or len(source["remappings"]) > 128):
            raise ValueError("input_capture_invalid")
        row = {k:source[k] for k in ("id", "channel", "elements", "availableElements", "occupiedElements")}
        remapped = source.get("remapped")
        if remapped is not None:
            if type(remapped) is not bool or source["channel"] != "gameController": raise ValueError("input_capture_invalid")
            row["remapped"] = remapped
        remappings = []
        for mapping in source["remappings"]:
            if (not isinstance(mapping, dict) or source["channel"] != "gameController" or remapped is not True
                    or not public_element(mapping.get("physical"), "gameController") or not public_element(mapping.get("logical"), "gameController")):
                raise ValueError("input_capture_invalid")
            remappings.append({k:mapping[k] for k in ("physical", "logical")})
        row["remappings"] = remappings
        sources.append(row); source_map[row["id"]] = row
    if len(sources) + value["omittedSources"] > 1_000_000: raise ValueError("input_capture_invalid")
    events = [sanitize_public_input_event(e) for e in value["events"]]
    if any(e["sequence"] != i + 1 for i,e in enumerate(events)): raise ValueError("input_capture_invalid")
    last = sanitize_public_input_event(value["lastEvent"]) if value.get("lastEvent") is not None else None
    if value["totalEvents"] == 0:
        if last is not None: raise ValueError("input_capture_invalid")
    elif last is None or last["sequence"] != value["totalEvents"]: raise ValueError("input_capture_invalid")
    if value["omittedEvents"] == 0 and last != (events[-1] if events else None): raise ValueError("input_capture_invalid")
    for event in events + ([last] if last else []):
        source = source_map.get(event["sourceID"])
        if source is not None:
            if source["channel"] != event["channel"]: raise ValueError("input_capture_invalid")
        elif not len(sources) < event["sourceID"] <= len(sources) + value["omittedSources"]:
            raise ValueError("input_capture_invalid")
    reasons = ("active", "baseline", "afterObservation", "inactive", "background", "notVisible", "sessionStopped", "expired", "storageError", "reconnecting")
    intervals, previous_end = [], 0
    for index, interval in enumerate(value["intervals"]):
        if (not isinstance(interval, dict) or not bounded_number(interval.get("startSeconds"), previous_end, 900)
                or interval["startSeconds"] >= 900 or interval.get("state") not in ("listening", "paused")
                or interval.get("reason") not in reasons or (interval["state"] == "listening") != (interval["reason"] == "active")):
            raise ValueError("input_capture_invalid")
        row = {k:interval[k] for k in ("startSeconds", "state", "reason")}
        end = interval.get("endSeconds")
        if end is None:
            if index != len(value["intervals"]) - 1: raise ValueError("input_capture_invalid")
        else:
            if not bounded_number(end, interval["startSeconds"], 900): raise ValueError("input_capture_invalid")
            row["endSeconds"] = end; previous_end = end
        intervals.append(row)
    result = {"schemaVersion":1, **{k:value[k] for k in counters}, "events":events, "sources":sources, "intervals":intervals}
    if "queueDroppedEvents" in value:
        if not bounded_int(value["queueDroppedEvents"], 0, 1_000_000): raise ValueError("input_capture_invalid")
        result["queueDroppedEvents"] = value["queueDroppedEvents"]
    if last is not None: result["lastEvent"] = last
    return result

def sanitize_wizard_quality(wizard):
    observations = {}
    invalid = 0
    for phase in ("before", "after"):
        observation = wizard.get(phase)
        if not isinstance(observation, dict) or "bleWindow" not in observation:
            continue  # legacy / absent is unknown, not zero
        value = observation["bleWindow"]
        if not isinstance(value, dict):
            invalid += 1; continue
        status, seconds = value.get("status"), value.get("activeSeconds")
        callbacks, distinct, candidates = (value.get(k) for k in ("callbacks", "distinctObserved", "likelyCandidates"))
        limited = value.get("distinctLimitReached")
        if (not isinstance(status, str) or status not in BLE_WINDOW_STATES or
            type(seconds) not in (int, float) or not 0 <= seconds <= 3600 or not math.isfinite(seconds) or
            any(type(n) is not int for n in (callbacks, distinct, candidates)) or
            not 0 <= candidates <= min(128, distinct) or not 0 <= distinct <= min(256, callbacks) or
            type(limited) is not bool):
            invalid += 1; continue
        if status == "simulated" and (seconds != 0 or callbacks != 0 or distinct != 0 or candidates != 0 or limited):
            invalid += 1; continue
        observations[phase] = {"status":status,"activeSeconds":float(seconds),"callbacks":callbacks,
                               "distinctObserved":distinct,"likelyCandidates":candidates,"distinctLimitReached":limited}
        if "signal" in value:
            signal = value["signal"]
            if not isinstance(signal, dict):
                invalid += 1; observations.pop(phase, None)
            else:
                valid, weak, unavailable = (signal.get(k) for k in ("validSamples", "weakSamples", "unavailableSamples"))
                if (any(type(n) is not int for n in (valid, weak, unavailable)) or
                    not 0 <= weak <= valid <= callbacks or unavailable != callbacks-valid):
                    invalid += 1; observations.pop(phase, None)
                else:
                    observations[phase]["signal"] = {"validSamples":valid,"weakSamples":weak,"unavailableSamples":unavailable}
    logs = []
    if "logChecks" in wizard:
        entries = wizard["logChecks"]
        if not isinstance(entries,list) or len(entries)>16: invalid += 1
        else:
            for entry in entries:
                if not isinstance(entry,dict): invalid += 1; continue
                state, records = entry.get("structure"), entry.get("records")
                if not isinstance(state,str) or state not in WIZARD_LOG_STATES or (records is not None and (type(records) is not int or records<0)):
                    invalid += 1; continue
                if (state == "validRecords" and (records is None or records <= 0)) or (state == "empty" and records not in (None, 0)):
                    invalid += 1; continue
                log = {"structure":state}
                if "records" in entry: log["records"] = records
                size, inspected = entry.get("fileBytes"), entry.get("bytesInspected")
                if "fileBytes" in entry:
                    if type(size) is not int or not 0 < size <= 2*1024*1024*1024:
                        invalid += 1; continue
                    log["fileBytes"] = size
                if "bytesInspected" in entry:
                    if type(inspected) is not int or type(size) is not int or not 0 <= inspected <= size or (state == "validRecords" and inspected != size):
                        invalid += 1; continue
                    log["bytesInspected"] = inspected
                if "archiveFormat" in entry or "archiveMembers" in entry or state == "archiveChecked":
                    fmt, members = entry.get("archiveFormat"), entry.get("archiveMembers")
                    if (not isinstance(fmt, str) or fmt not in {"tar", "tarGzip", "zip"}
                            or type(members) is not int or not 0 <= members <= 100000
                            or records is not None or "bytesInspected" in entry or "fileBytes" not in log
                            or state not in {"archiveChecked", "corrupt", "limited", "readFailed"}):
                        invalid += 1; continue
                    log.update(archiveFormat=fmt, archiveMembers=members)
                if "classicHID" in entry:
                    hid = entry["classicHID"]
                    if (not isinstance(hid, dict) or "archiveFormat" in log or type(records) is not int
                        or any(type(hid.get(k)) is not int or hid[k] < 0 for k in ("confirmed", "candidates"))
                        or hid["confirmed"] + hid["candidates"] > records):
                        invalid += 1; continue
                    log["classicHID"] = {k:hid[k] for k in ("confirmed", "candidates")}
                if "sessionChecks" in entry:
                    if state != "validRecords" or "classicHID" not in log:
                        invalid += 1; continue
                    try: log["sessionChecks"] = sanitize_session_checks(entry["sessionChecks"], records, log["classicHID"])
                    except ValueError:
                        invalid += 1; continue
                if "protocolEvidence" in entry:
                    if "classicHID" not in log:
                        invalid += 1; continue
                    try: log["protocolEvidence"] = sanitize_protocol_evidence(entry["protocolEvidence"], records, log["classicHID"])
                    except ValueError:
                        invalid += 1; continue
                    if state != "validRecords" and ("markChecks" in log["protocolEvidence"]
                            or any("windows" in sample for sample in log["protocolEvidence"]["hidSamples"])
                            or any("positions" in sample for sample in log["protocolEvidence"].get("mediaWire",{}).get("samples",[]))):
                        invalid += 1; continue
                if "archiveHID" in entry:
                    archive = entry["archiveHID"]
                    if (state != "archiveChecked" or log.get("archiveFormat") not in {"tar", "tarGzip", "zip"} or not isinstance(archive, dict)
                        or type(archive.get("unreadable")) is not int or not 0 <= archive["unreadable"] <= 8
                        or not isinstance(archive.get("members"), list) or len(archive["members"]) + archive["unreadable"] > min(8, log["archiveMembers"])):
                        invalid += 1; continue
                    members = []
                    for member in archive["members"]:
                        if not isinstance(member, dict) or type(member.get("records")) is not int or not 1 <= member["records"] <= 300000:
                            break
                        hid = member.get("hid")
                        if not isinstance(hid, dict) or any(type(hid.get(k)) is not int or hid[k] < 0 for k in ("confirmed", "candidates")) or hid["confirmed"] + hid["candidates"] > member["records"]:
                            break
                        clean_member = {"records":member["records"], "hid":{k:hid[k] for k in ("confirmed", "candidates")}}
                        if "sessionChecks" in member:
                            try: clean_member["sessionChecks"] = sanitize_session_checks(member["sessionChecks"], member["records"], clean_member["hid"])
                            except ValueError: break
                        if "protocolEvidence" in member:
                            try: clean_member["protocolEvidence"] = sanitize_protocol_evidence(member["protocolEvidence"], member["records"], clean_member["hid"])
                            except ValueError: break
                        members.append(clean_member)
                    if len(members) != len(archive["members"]):
                        invalid += 1; continue
                    log["archiveHID"] = {"members":members, "unreadable":archive["unreadable"]}
                logs.append(log)
    return observations, logs, invalid

WIZARD_NETWORK_STATES = {"疑似仪表网络（未确认归属）", "已连接 Wi-Fi（未确认是仪表）", "当前网络身份未知", "未观察到 Wi-Fi IPv4（热点状态未知）"}

def sanitize_wizard_extras(wizard):
    notes, networks, rejected = {}, {}, 0
    if "userNotes" in wizard:
        supplied = wizard["userNotes"]
        if not isinstance(supplied, dict): rejected += 1
        else:
            for field, allowed in (("buttons", {"notChecked", "responded", "noResponse"}), ("stability", {"notChecked", "remainedVisible", "interrupted"})):
                value = supplied.get(field)
                if not isinstance(value, str) or value not in allowed: rejected += 1
                else: notes[field] = value
    for phase in ("before", "after"):
        obs = wizard.get(phase)
        if not isinstance(obs, dict): continue
        status = obs.get("network")
        changed = obs.get("networkChangedDuringObservation")
        value = {}
        if "network" in obs:
            if isinstance(status, str) and status in WIZARD_NETWORK_STATES: value["network"] = status
            else: rejected += 1
        if "networkChangedDuringObservation" in obs:
            if type(changed) is bool: value["networkChangedDuringObservation"] = changed
            else: rejected += 1
        if changed is True and value.get("network") != "当前网络身份未知":
            rejected += 1; value["network"] = "当前网络身份未知"
        if value: networks[phase] = value
    return notes, networks, rejected

def observation_quality(observation):
    """Derived from allowed diagnostic metadata, not a claim of complete traffic capture."""
    if observation is None:
        return "unknown"
    status = observation["status"]
    seconds = observation["activeSeconds"]
    if status == "simulated": return "simulation"
    if status == "interrupted": return "partial"
    if status == "completed":
        if not 7.5 <= seconds <= 12: return "partial"
        return "callbacksObserved" if observation["callbacks"] > 0 else "noCallbacks"
    return "partial" if seconds > 0 else "unavailable"

def sanitize_operation_evidence(wizard):
    if "operationEvidence" not in wizard:
        return None, 0
    raw = wizard["operationEvidence"]
    if not isinstance(raw, dict): return None, 1
    counts = ("foregroundCallbacks", "backgroundCallbacks", "foregroundScanStarts", "backgroundScanStarts", "radioUnavailableEvents", "pathUpdates", "wifiPathUpdates", "resumedSegments", "omittedInputEvents")
    result = {}
    for key in counts:
        value = raw.get(key)
        if type(value) is not int or not 0 <= value <= 1000000: return None, 1
        result[key] = value
    if (result["wifiPathUpdates"] > result["pathUpdates"] or
        (result["foregroundCallbacks"] and not result["foregroundScanStarts"]) or
        (result["backgroundCallbacks"] and not result["backgroundScanStarts"])): return None, 1
    for key in ("limitReached", "simulated"):
        if type(raw.get(key)) is not bool: return None, 1
        result[key] = raw[key]
    availability = raw.get("controllerAvailability")
    if not isinstance(availability, str) or availability not in {"notChecked", "noneOrAmbiguous", "unsupported", "observing", "handlerOccupied", "paused"}: return None, 1
    result["controllerAvailability"] = availability
    kinds = ("up", "down", "left", "right", "enter", "escape", "space")
    for key in ("controllerInputs", "focusedInputs"):
        values = raw.get(key)
        if not isinstance(values, dict) or any(type(values.get(k)) is not int or not 0 <= values[k] <= 1000000 for k in kinds): return None, 1
        result[key] = {k:values[k] for k in kinds}
    events = raw.get("inputEvents")
    if not isinstance(events, list) or len(events)>256: return None, 1
    output = []
    for event in events:
        if not isinstance(event, dict): return None, 1
        elapsed, origin, kind = event.get("elapsedSeconds"), event.get("origin"), event.get("kind")
        if (type(elapsed) not in (int,float) or not 0 <= elapsed < 900 or not math.isfinite(elapsed) or
            not isinstance(origin,str) or origin not in ("standardController","focusedKeyboard") or not isinstance(kind,str) or kind not in kinds): return None, 1
        clean = {"elapsedSeconds":float(elapsed),"origin":origin,"kind":kind}
        if "channel" in event:
            channel = event["channel"]
            allowed = ("gameController",) if origin == "standardController" else ("gcKeyboard", "focusedView")
            if channel not in allowed: return None, 1
            clean["channel"] = channel
        output.append(clean)
    for origin, key in (("standardController","controllerInputs"),("focusedKeyboard","focusedInputs")):
        for kind in kinds:
            if sum(e["origin"] == origin and e["kind"] == kind for e in output) > result[key][kind]: return None, 1
    totals = [result[k][v] for k in ("controllerInputs", "focusedInputs") for v in kinds]
    saturated = result["omittedInputEvents"] == 1000000 or 1000000 in totals
    if not saturated and sum(totals) != len(output) + result["omittedInputEvents"]: return None, 1
    if result["simulated"] and (result["foregroundCallbacks"] or result["backgroundCallbacks"] or result["foregroundScanStarts"] or result["backgroundScanStarts"] or result["pathUpdates"] or result["omittedInputEvents"] or result["radioUnavailableEvents"] or availability != "notChecked" or any(totals)): return None, 1
    result["inputEvents"] = output
    if "guidedKeys" in raw:
        if result["simulated"]:return None,1
        try:result["guidedKeys"]=sanitize_guided_keys(raw["guidedKeys"],finished=True)
        except ValueError:return None,1
    if "mediaCapture" in raw:
        if result["simulated"]:return None,1
        try:result["mediaCapture"]=sanitize_media_capture(raw["mediaCapture"])
        except ValueError:return None,1
    if "inputCapture" in raw:
        if result["simulated"]: return None, 1
        try: result["inputCapture"] = sanitize_input_capture(raw["inputCapture"])
        except ValueError: return None, 1
    if "inputProbe" in raw:
        probe = raw["inputProbe"]
        if result["simulated"] or not isinstance(probe, dict): return None, 1
        count, status, marks = probe.get("controllerCount"), probe.get("keyboardStatus"), probe.get("marks")
        if type(count) is not int or not 0 <= count <= 256 or status not in ("absent", "observing", "handlerOccupied", "focusFallback", "paused") or not isinstance(marks, list) or len(marks) > 64: return None, 1
        clean_marks, last = [], -1
        for mark in marks:
            if not isinstance(mark, dict): return None, 1
            elapsed, kind = mark.get("elapsedSeconds"), mark.get("expected")
            if type(elapsed) not in (int, float) or not math.isfinite(elapsed) or not 0 <= elapsed < 900 or elapsed < last or kind not in kinds: return None, 1
            last = elapsed
            clean_marks.append({"elapsedSeconds":float(elapsed), "expected":kind})
        result["inputProbe"] = {"controllerCount":count, "keyboardStatus":status, "marks":clean_marks}
    if "pathHealth" in raw:
        health = raw["pathHealth"]
        keys = ("samples", "satisfied", "requiresConnection", "unsatisfied", "unknown")
        if not isinstance(health, dict) or any(type(health.get(k)) is not int or not 0 <= health[k] <= 1000000 for k in keys): return None, 1
        if health["samples"] > result["pathUpdates"] or health["samples"] != sum(health[k] for k in keys[1:]): return None, 1
        last = health.get("last")
        if last is None:
            if health["samples"] != 0: return None, 1
        elif not isinstance(last, str) or last not in keys[1:] or health[last] == 0: return None, 1
        result["pathHealth"] = {k:health[k] for k in keys}
        if last is not None: result["pathHealth"]["last"] = last
    if "activityObservation" in raw:
        activity = raw["activityObservation"]
        keys = ("confirmedScanStarts", "deliveredCallbacks")
        if not isinstance(activity, dict) or any(type(activity.get(k)) is not int or not 0 <= activity[k] <= 1000000 for k in keys): return None, 1
        if activity["confirmedScanStarts"] > result["backgroundScanStarts"] or activity["deliveredCallbacks"] > result["backgroundCallbacks"] or (activity["deliveredCallbacks"] and not activity["confirmedScanStarts"]): return None, 1
        result["activityObservation"] = {k: activity[k] for k in keys}
    if "guidedKeys" in result:
        attempts=[a for g in result["guidedKeys"]["groups"] for a in g["attempts"]]
        cap=result.get("inputCapture",{});media=result.get("mediaCapture",{});counts=media.get("counts",{})
        remote_kinds={"play","pause","toggle","next","previous","stop","skipForward","skipBackward","seekForward","seekBackward","like","dislike","bookmark","changeRepeatMode","changeShuffleMode","changePlaybackRate","changePlaybackPosition"}
        if (sum(a["down"]+a["up"]+a["repeated"] for a in attempts)>cap.get("totalEvents",0)
            or sum(a["media"] for a in attempts)>sum(counts.get(k,0) for k in remote_kinds)
            or sum(a["volume"] for a in attempts)>counts.get("volume",0)):return None,1
    return result, 0

def merge_multi_source(wizard_json: Optional[Path], desktop_jsonl: Optional[Path], pklg_path: Optional[Path], max_events: int = 100000, gatt_jsonl_path: Optional[Path] = None) -> dict:
    """Merge only allowlisted metadata. Keep independent clocks explicit; no inferred alignment."""
    if not 1 <= max_events <= 100000: raise ValueError("Invalid event limit")
    groups = {k: [] for k in ("device-wall-clock", "host-receive-clock", "hci-record-timestamp")}
    sources = []; rejected = 0; untimed = 0; omitted = 0; total = 0; input_errors = []
    def add(item, epoch, basis):
        nonlocal total, omitted, untimed
        total += 1
        v = valid_epoch(epoch)
        if v is None: untimed += 1
        if total-omitted-1 >= max_events: omitted += 1; return
        groups[basis].append({**item,"epoch":v,"timeBasis":basis})
    clock_valid = None; wizard_omitted = 0; wizard_quality = {}; wizard_log_checks = []; wizard_notes = {}; wizard_networks = {}; wizard_operation = None; wizard_outcome = None
    wizard_extended = {}; metadata_field_errors = []; ignored_root_fields = 0
    wizard_integrity = "notSupplied"; desktop_integrity = "notSupplied"
    live_health = None; live_health_count = 0; desktop_reasons = set()
    desktop_counts = {"syslog_match":0, "backend_exited":0, "log_stall_detected":0}
    last_desktop_stage = None; desktop_summary_matches = None
    if wizard_json:
        wizard_integrity = "unavailable"
        if not wizard_json.exists(): input_errors.append("wizard_missing")
        else:
            sources.append("mobile-wizard")
            before_rejected = rejected
            try:
                if wizard_json.stat().st_size > 16*1024*1024: raise ValueError()
                w = strict_json(wizard_json.read_text(encoding="utf-8")); events = w.get("timeline", [])
                if not isinstance(events,list): raise ValueError()
                if "outcome" in w:
                    if w["outcome"] in ("notRecorded","visible","missing","notTested"): wizard_outcome=w["outcome"]
                    else: input_errors.append("wizard_outcome_invalid")
                wizard_quality, wizard_log_checks, invalid_quality = sanitize_wizard_quality(w)
                wizard_notes, wizard_networks, invalid_extras = sanitize_wizard_extras(w)
                wizard_operation, invalid_operation = sanitize_operation_evidence(w)
                invalid_extras += invalid_operation
                wizard_extended, metadata_field_errors = sanitize_extended_wizard_metadata(w)
                invalid_extras += len(metadata_field_errors)
                known = {"tool", "modeClassification", "timeBasis", "clockValid", "omittedEvents", "before", "after", "outcome", "timeline", "localLogCount", "logEvidence",
                         "logChecks", "beforeQuality", "afterQuality", "userNotes", "operationEvidence", "vehicleProfile", "bleBroadcastStats", "sdkEvidence", "metadataBudget", "scopeDisclaimer", "captureBuild", "buttonOnly"}
                ignored_root_fields = len(set(w) - known)
                # Explicit simulated and real evidence may not be mixed. Missing
                # legacy fields are unknown and do not invent a simulation flag.
                flags = [item["status"] == "simulated" for item in wizard_quality.values()]
                if wizard_operation is not None: flags.append(wizard_operation["simulated"])
                if True in flags and False in flags:
                    invalid_quality += 1
                    wizard_quality = {}; wizard_operation = None
                    input_errors.append("wizard_mixed_simulation")
                rejected += invalid_quality + invalid_extras
                clock_valid = w.get("clockValid") if isinstance(w.get("clockValid"),bool) else None
                reported_omitted = w.get("omittedEvents", 0)
                if type(reported_omitted) is int and 0 <= reported_omitted <= 100000000: wizard_omitted = reported_omitted
                else: input_errors.append("wizard_omission_count_invalid")
                for ev in events:
                    if not isinstance(ev,dict) or not isinstance(ev.get("stage"),str) or ev["stage"] not in WIZARD_STAGES: rejected+=1; continue
                    add({"source":"mobile-wizard","stage":ev["stage"],"category":"user_operation"}, ev.get("epochSeconds"), "device-wall-clock")
                wizard_integrity = "acceptedMetadata" if rejected == before_rejected and not any(e.startswith("wizard_") for e in input_errors) else "partiallyRejectedMetadata"
            except (OSError, ValueError, TypeError, AttributeError, RecursionError): input_errors.append("wizard_invalid"); wizard_integrity = "invalidMetadata"
    if desktop_jsonl:
        desktop_integrity = "unavailable"
        if not desktop_jsonl.exists(): input_errors.append("desktop_missing")
        else:
            sources.append("desktop-syslog")
            before_rejected = rejected
            try:
                with desktop_jsonl.open(encoding="utf-8") as f:
                    while True:
                        raw = f.readline(65537)
                        if not raw: break
                        if len(raw) > 65536:
                            while raw and not raw.endswith("\n"): raw = f.readline(65537)
                            rejected += 1; continue
                        if not raw.strip(): continue
                        try:
                            if len(raw)>65536: raise ValueError()
                            ev=strict_json(raw)
                            if not isinstance(ev,dict): raise ValueError()
                            stage=ev.get("stage"); source=ev.get("source"); basis=ev.get("timeBasis")
                            if not all(isinstance(v,str) for v in (stage,source,basis)) or stage not in DESKTOP_STAGES or source not in DESKTOP_SOURCES or basis!="host-receive-clock": raise ValueError()
                            cats=ev.get("categories",[ev.get("category","syslog")])
                            if not isinstance(cats,list) or not cats or len(cats)>len(CATEGORIES) or not all(isinstance(c,str) and c in CATEGORIES for c in cats): raise ValueError()
                            item={"source":source,"stage":stage,"category":",".join(sorted(set(cats)))}
                            length=ev.get("byteLength")
                            if type(length) is int and 0<=length<=1_000_000: item["byteLength"]=length
                            if "severity" in ev:
                                if ev["severity"] not in ("info", "error"): raise ValueError()
                                item["severity"] = ev["severity"]
                            if stage == "backend_exited":
                                if source != "desktop-session": raise ValueError()
                                for key,lo,hi in (("returnCode",-(2**31),2**31-1),("attempt",1,21)):
                                    if key in ev:
                                        if not bounded_int(ev[key],lo,hi): raise ValueError()
                                        item[key] = ev[key]
                                desktop_reasons.add("backendExited")
                            elif stage in ("log_stall_detected", "host_clock_changed"):
                                if source != "desktop-session": raise ValueError()
                                desktop_reasons.add("logStall" if stage == "log_stall_detected" else "hostClockChanged")
                            elif stage == "capture_summary":
                                if source != "desktop-session" or cats != ["session_health"]: raise ValueError()
                                health = sanitize_live_health(ev.get("health"))
                                live_health_count += 1
                                if live_health_count > 1:
                                    desktop_reasons.add("multipleFinalSummaries"); raise ValueError()
                                live_health = health; item["health"] = health
                            if stage in desktop_counts: desktop_counts[stage] += 1
                            last_desktop_stage = stage
                            add(item,ev.get("epoch"),"host-receive-clock")
                        except (ValueError,TypeError,AttributeError,RecursionError): rejected+=1
                desktop_integrity = "acceptedMetadata" if rejected == before_rejected else "partiallyRejectedMetadata"
            except (OSError,UnicodeError): input_errors.append("desktop_invalid"); desktop_integrity = "invalidMetadata"
    summary = None
    if pklg_path:
        if not pklg_path.exists(): input_errors.append("pklg_missing")
        else:
            sources.append("packetlogger-pklg")
            try:
                summary=stream_pklg_summary(pklg_path)
                for ev in summary["timelineEvents"]:
                    add({"source":"packetlogger-pklg","stage":ev["stage"],"category":"log_coverage"},ev["epoch"],"hci-record-timestamp")
            except (OSError,ValueError): input_errors.append("pklg_invalid")
    for group in groups.values(): group.sort(key=lambda e:(e["epoch"] is None,e["epoch"] or 0))
    # Sorted within each independent clock; retain every accepted event up to the explicit limit.
    events=[e for group in groups.values() for e in group]
    if live_health is not None:
        desktop_summary_matches = (live_health_count == 1 and last_desktop_stage == "capture_summary"
            and live_health["matchedRelevantLines"] == desktop_counts["syslog_match"]
            and live_health["backendExits"] == desktop_counts["backend_exited"]
            and live_health["stallDetections"] == desktop_counts["log_stall_detected"])
        if not desktop_summary_matches:
            input_errors.append("desktop_summary_records_mismatch")
            desktop_reasons.add("finalSummaryRecordsMismatch"); desktop_integrity = "partiallyRejectedMetadata"
    gatt_summary = None
    if gatt_jsonl_path is not None:
        if gatt_jsonl_path.exists():
            import analyze_gatt_observation as _gatt_mod
            gatt_summary = _gatt_mod.analyze_gatt_jsonl(gatt_jsonl_path)
            sources.append("gatt-jsonl")
            if not gatt_summary.get("fileComplete", False):
                input_errors.append("gatt_incomplete")
            gatt_omitted = int(gatt_summary.get("timelineOmittedCount", 0))
            if gatt_omitted > 0:
                omitted += gatt_omitted
                total += gatt_omitted
            for ge in gatt_summary.get("timelineEvents", []):
                if len(events) < max_events:
                    events.append(ge)
                else:
                    omitted += 1
                total += 1
        else:
            input_errors.append("gatt_missing")
    complete = bool(sources) and not (omitted or rejected or untimed or wizard_omitted or input_errors or clock_valid is False or (summary and (not summary["fileFullyInspected"] or summary["timelineOmittedCount"])))
    if desktop_jsonl:
        if live_health is None: desktop_reasons.add("finalSummaryMissing")
        else:
            if live_health["droppedOrUndrainedLines"]: desktop_reasons.add("droppedLines")
            if live_health["readerIncomplete"]: desktop_reasons.add("readerIncomplete")
            if live_health["stallDetections"]: desktop_reasons.add("logStall")
            if live_health["backendExits"]: desktop_reasons.add("backendExited")
            if not live_health["hostClockValid"]: desktop_reasons.add("hostClockChanged")
            if live_health["endReason"] != "deadline": desktop_reasons.add(live_health["endReason"])
            if live_health["hadGap"]: desktop_reasons.add("recorderGap")
        if desktop_integrity != "acceptedMetadata": desktop_reasons.add("metadataUnavailableOrRejected")
        if live_health_count > 1: desktop_status = "partial"
        elif live_health and live_health["status"] == "cancelled": desktop_status = "cancelled"
        elif live_health and live_health["status"] == "backend_failed": desktop_status = "failed"
        elif live_health and live_health["status"] == "partial_capture": desktop_status = "partial"
        elif desktop_reasons - {"finalSummaryMissing"}: desktop_status = "partial"
        elif live_health and live_health["status"] == "completed": desktop_status = "noLocalGapDetected"
        elif live_health and live_health["status"] == "no_relevant_data": desktop_status = "noRelevantData"
        else: desktop_status = "unknown"
    else: desktop_status = "notSupplied"
    desktop_health = {"status":desktop_status, "reasons":sorted(desktop_reasons)}
    if live_health is not None: desktop_health["recorderSummary"] = live_health
    mobile_health = {"status":"unknown" if wizard_json else "notSupplied", "reasons":[]}
    if wizard_operation is not None:
        mobile_health["status"] = "simulated" if wizard_operation["simulated"] else "observedCallbacksOnly"
        if wizard_operation["limitReached"]: mobile_health["reasons"].append("observationLimitReached")
        if wizard_operation["omittedInputEvents"]: mobile_health["reasons"].append("legacyInputEventsOmitted")
        media=wizard_operation.get("mediaCapture")
        if media:
            unique_media={e['sequence'] for e in media.get('events',[])+media.get('recentEvents',[])+([media['last']] if 'last' in media else [])}
            if media['total']>len(unique_media):mobile_health["reasons"].append("mediaDetailsOmitted")
            if media["counts"].get("testFailed"):mobile_health["reasons"].append("mediaTestFailed")
            if media["counts"].get("testBlocked"):mobile_health["reasons"].append("mediaTestBlocked")
        capture = wizard_operation.get("inputCapture")
        if capture:
            for field in ("omittedEvents", "omittedSources", "omittedIntervals"):
                if capture[field]: mobile_health["reasons"].append("inputCapture_" + field)
            if capture.get("queueDroppedEvents", 0): mobile_health["reasons"].append("inputCapture_queueDroppedEvents")
            if any(i["state"] == "paused" for i in capture["intervals"]): mobile_health["reasons"].append("inputListeningPaused")
        if mobile_health["reasons"] and not wizard_operation["simulated"]: mobile_health["status"] = "partialObservation"
    return {"tool":"NineBotTrace-MultiSourceMerger-0.9.80-B108","allowlistSanitized":True,"gattObservation":gatt_summary,
            "sourcesPresent":sources,"mergedTimelineCount":total,"emittedTimelineCount":len(events),"omittedTimelineCount":omitted,"rejectedEventCount":rejected,
            "untimedEventCount":untimed,"wizardPreviouslyOmittedEvents":wizard_omitted,"timeline":events,"inputErrors":input_errors,"wizardClockValid":clock_valid,"wizardOutcome":wizard_outcome,
            "pklgIntegrityStatus":summary["integrityStatus"] if summary else None,
            "wizardBLEObservations":wizard_quality,"wizardBLEQuality":{phase:observation_quality(wizard_quality.get(phase)) for phase in ("before","after")} if "mobile-wizard" in sources else {},"wizardLogChecks":wizard_log_checks,"wizardUserNotes":wizard_notes,"wizardNetworkObservations":wizard_networks,"wizardOperationEvidence":wizard_operation,
            **wizard_extended, "metadataFieldErrors":metadata_field_errors,
            "metadataCompleteWithinLimits":complete,
            "metadataMergeCompleteness":{"status":"completeWithinDocumentedScope" if complete else "partialOrUnavailable", "ignoredUnknownTopLevelFields":ignored_root_fields,
                "detailRetention":"budgetReduced" if "wizardMetadataBudget" in wizard_extended else "notEstablished",
                "scope":"Typed allowlisted metadata only. Inspect detailRetention and omission counts: a complete merge may contain budget-reduced details. Unknown fields are omitted; no capture completeness, official provenance, or original-file integrity is established."},
            "sourceIntegrity":{"wizardMetadata":wizard_integrity,"desktopJSONLMetadata":desktop_integrity,
                "desktopSummaryMatchesRecords":desktop_summary_matches,
                "packetLoggerFraming":summary["integrityStatus"] if summary else "notInspected", "originalByteVerification":"notPerformedByMerger"},
            "captureHealth":{"mobile":mobile_health,"desktop":desktop_health,"radioCoverage":"unverified",
                "note":"Recorder health, public App callbacks, file framing, and metadata merge completeness are separate evidence. No status certifies all device traffic was captured."},
            "clockAlignment":"unverified_separate_time_bases","syncNote":"No cross-source clock calibration established. Events are sorted within each clock basis only; missing times remain null. Do not infer exact event ordering across sources."}

def main():
    ap = argparse.ArgumentParser(description="NineBotTrace v0.9.80 Cross-Platform Desktop Companion (Windows/macOS/Linux)")
    ap.add_argument("--check-env", action="store_true", help="Check installed desktop diagnostic backends")
    ap.add_argument("--devices", action="store_true", help="List connected iOS USB devices (anonymized count)")
    ap.add_argument("--udid", type=str, default=None, help="Target iPhone UDID for live session")
    ap.add_argument("--pklg", type=Path, help="Stream-analyze a PacketLogger .pklg file with corruption checks")
    ap.add_argument("--live", type=float, metavar="SECONDS", help="Run live USB syslog diagnostic session")
    ap.add_argument("--out", type=Path, default=Path("live-session-sanitized.jsonl"), help="Output allowlist JSONL path for --live")
    ap.add_argument("--merge-wizard", type=Path, help="Mobile wizard sanitized JSON to merge")
    ap.add_argument("--merge-desktop", type=Path, help="Desktop live JSONL to merge")
    ap.add_argument("--merge-gatt", type=Path, help="B61 GATT JSONL file to merge into unified multi-source report")
    ap.add_argument("--max-events",type=int,default=100000,help="Explicit maximum number of exported metadata events")
    ap.add_argument("--report-out",type=Path,help="Write sanitized JSON report to a new local file (never overwrite)")
    args = ap.parse_args()

    out = {}
    exit_code = 0
    if args.check_env or not (args.devices or args.pklg or args.live is not None or args.merge_wizard or args.merge_desktop or args.merge_gatt):
        out["environment"] = detect_desktop_tools()
    if args.devices:
        out["devices"] = list_connected_devices()
        if not out["devices"]["ok"]: exit_code = 2
    if args.live is not None:
        try: out["liveSession"] = run_live_session(args.out, duration_s=args.live, udid=args.udid)
        except (OSError, ValueError): out["liveSession"] = {"status":"output_or_argument_error"}
        if out["liveSession"]["status"] != "completed": exit_code = 2
    if args.merge_wizard or args.merge_desktop or args.merge_gatt:
        try: out["multiSource"] = merge_multi_source(args.merge_wizard, args.merge_desktop, args.pklg, max_events=args.max_events, gatt_jsonl_path=args.merge_gatt)
        except (OSError, ValueError): out["multiSource"] = {"metadataCompleteWithinLimits": False, "inputErrors": ["merge_argument_or_io_error"]}
        if not out["multiSource"]["metadataCompleteWithinLimits"]: exit_code = 2
        if out["multiSource"].get("captureHealth", {}).get("desktop", {}).get("status") in ("partial", "cancelled", "failed"):
            exit_code = 2
    elif args.pklg:
        try: out["pklgSummary"] = stream_pklg_summary(args.pklg)
        except (OSError,ValueError): out["pklgSummary"] = {"integrityStatus":"unavailable"}
        if out["pklgSummary"]["integrityStatus"] != "valid": exit_code = 2
    encoded = json.dumps(out, ensure_ascii=False, indent=2, allow_nan=False)
    if args.report_out:
        try:
            with args.report_out.open("x", encoding="utf-8") as f: f.write(encoded + "\n")
        except OSError:
            print("Cannot write new report file.", file=sys.stderr); return 2
    else: print(encoded)
    return exit_code

if __name__ == "__main__":
    sys.exit(main())
