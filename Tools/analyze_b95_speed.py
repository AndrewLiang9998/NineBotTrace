#!/usr/bin/env python3
"""Analyze local SpeedStreams-v2/v3 archives, with explicit evidence tiers.

All manifest-declared streams and physical segments are independently hashed.
The public frequency and latency fields use strictly eligible observations.
Historical captures without independent packet or window evidence retain
semantic-only measurements under semanticObservations. No key material is read.
"""
import argparse
from contextlib import contextmanager
from array import array
from collections import Counter, defaultdict
import hashlib
from itertools import groupby
import json
import math
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import tempfile
from speed_reference_audit import ReferenceAudit, SOURCES
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "MultiEndpoint" / "tools"))
from trace_file_identity import path_stat, fd_stat, open_read_fd, fingerprint

MAX_LINE = 65_536
MAX_RECORDS = 100_000  # per physical segment, includes malformed and trailing lines
MAX_BYTES = 256 * 1024**2
MAX_SESSION = 1024**3
MAX_UPTIME = 1e10
MAX_COUNT = 100_000_000
MAX_RID = 2**53 - 1
STREAMS = set("VehicleSpeed VehicleBLEPackets VehicleAuxiliary BluetoothTiming RSSI GPS RawAccelerometer RawGyroscope DeviceMotion Barometer ClockSynchronization MotionPhases ExternalReferenceCSC SensorEvents".split())
PROFILE = "mmax2-two-wheeler-dis-v1"
LEGACY_PROFILE = "ninebot-legacy-uart-v2v3-candidate"
LEGACY_SPEED = dict(register=38, board=1, phone=62, commands=(1, 4), scale=.1)

class AnalysisError(ValueError):
    """Machine-readable category plus non-sensitive context."""
    def __init__(self, code, context=""):
        super().__init__(code + (": " + context if context else ""))
        self.code = code


def finite(x):
    try:
        return type(x) in (int, float) and math.isfinite(x)
    except OverflowError:
        return False


def clock(x):
    return finite(x) and 0 <= x <= MAX_UPTIME


def integer(x, low, high):
    return type(x) is int and low <= x <= high


def label(x):
    return isinstance(x, str) and 0 < len(x) <= 128 and x.isprintable()


def ratio(n, d):
    if not finite(d) or d <= 0:
        return None
    value = n / d
    return value if finite(value) else None


def percentile(values):
    vals = sorted(v for v in values if finite(v))
    return {f'p{p}': vals[math.ceil(len(vals)*p/100)-1] if vals else None for p in (50, 95, 99)}


def strict_obj(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise AnalysisError("duplicate_json_field")
        result[key] = value
    return result


def parse(data):
    def invalid_constant(_):
        raise AnalysisError("nonfinite_literal")
    def json_float(value):
        number = float(value)
        if not math.isfinite(number):
            raise AnalysisError("nonfinite_number")
        return number
    return json.loads(data, object_pairs_hook=strict_obj, parse_constant=invalid_constant, parse_float=json_float)


@contextmanager
def archive_file(path, limit):
    before = path_stat(path)
    if not stat.S_ISREG(before.st_mode) or before.st_size > limit:
        raise AnalysisError("file_type_or_limit", path.name)
    fd = open_read_fd(path)
    with os.fdopen(fd, "rb") as file:
        if fingerprint(fd_stat(file.fileno())) != fingerprint(before):
            raise AnalysisError("stream_changed", path.name)
        yield file
        if fingerprint(fd_stat(file.fileno())) != fingerprint(before) or fingerprint(path_stat(path)) != fingerprint(before):
            raise AnalysisError("stream_changed", path.name)


def manifest(folder):
    with archive_file(folder / "Manifest.json", 1024**2) as file:
        try:
            m = parse(file.read(1024**2+1))
        except (ValueError, RecursionError) as err:
            raise AnalysisError("manifest_json") from err
    if not isinstance(m, dict) or m.get("schema") not in ("SpeedStreams-v2", "SpeedStreams-v3"):
        raise AnalysisError("manifest_schema")
    if not label(m.get("sessionID")) or type(m.get("complete")) is not bool:
        raise AnalysisError("manifest_header")
    if "recovered" in m and type(m["recovered"]) is not bool:
        raise AnalysisError("manifest_recovered")
    entries = m.get("entries")
    if not isinstance(entries, list) or not 1 <= len(entries) <= 1024:
        raise AnalysisError("manifest_entries")
    segmented = m["schema"] == "SpeedStreams-v3"
    indexed = defaultdict(dict)
    total = 0
    for e in entries:
        if not isinstance(e, dict) or not isinstance(e.get("name"), str) or e["name"] not in STREAMS:
            raise AnalysisError("manifest_entry")
        name, filename = e["name"], e.get("file")
        if not isinstance(filename, str):
            raise AnalysisError("segment_name", name)
        match = re.fullmatch(re.escape(name) + r"(?:\.part([0-9]{6}))?\.jsonl", filename)
        if not match or (match[1] and (not segmented or int(match[1]) == 0)):
            raise AnalysisError("segment_name", name)
        index = int(match[1] or 0)
        if index in indexed[name]:
            raise AnalysisError("duplicate_segment", name)
        for field, maximum in (("bytes", MAX_BYTES), ("records", MAX_RECORDS), ("invalidLines", MAX_RECORDS), ("trailingBytes", MAX_LINE)):
            if not integer(e.get(field), 0, maximum):
                raise AnalysisError("entry_" + field, name)
        if e["records"] + e["invalidLines"] + bool(e["trailingBytes"]) > MAX_RECORDS:
            raise AnalysisError("record_limit", name)
        if not isinstance(e.get("sha256"), str) or not re.fullmatch(r"[0-9a-fA-F]{64}", e["sha256"]):
            raise AnalysisError("entry_digest", name)
        total += e["bytes"]
        indexed[name][index] = e
    if total > (MAX_SESSION if segmented else MAX_BYTES):
        raise AnalysisError("session_byte_limit")
    for name, parts in indexed.items():
        if sorted(parts) != list(range(len(parts))):
            raise AnalysisError("segment_gap", name)
    if "VehicleSpeed" not in indexed:
        raise AnalysisError("missing_speed_stream")
    validate_metrics(m, indexed, total)
    return m, indexed


def validate_metrics(m, indexed, total):
    if "metrics" not in m:  # Some historical tools exported selected streams only.
        return
    metrics = m["metrics"]
    if not isinstance(metrics, dict):
        raise AnalysisError("metrics_schema")
    actual = {name: sum(e["records"] for e in segments.values()) for name, segments in indexed.items()}
    for field in ("accepted", "durable", "dropped"):
        if not integer(metrics.get(field), 0, MAX_COUNT):
            raise AnalysisError("metrics_" + field)
    for field in ("errors", "pending", "written"):
        if field in metrics and not integer(metrics[field], 0, MAX_COUNT):
            raise AnalysisError("metrics_" + field)
    counts = metrics.get("durableCounts")
    if not isinstance(counts, dict) or any(k not in actual or not integer(v, 0, actual[k]) for k,v in counts.items()):
        raise AnalysisError("metrics_durable_counts")
    if sum(counts.values()) != metrics["durable"] or metrics["durable"] > metrics["accepted"]:
        raise AnalysisError("metrics_totals")
    if "counts" in metrics:
        c = metrics["counts"]
        if not isinstance(c, dict) or any(not integer(v, 0, MAX_COUNT) for v in c.values()) or c != actual:
            raise AnalysisError("metrics_counts")
    if "written" in metrics and not (metrics["durable"] <= metrics["written"] == sum(actual.values()) <= metrics["accepted"]):
        raise AnalysisError("metrics_written_totals")
    if "bytes" in metrics and (not integer(metrics["bytes"], 0, MAX_SESSION) or metrics["bytes"] != total):
        raise AnalysisError("metrics_bytes")
    if "lastError" in metrics and not (metrics["lastError"] is None or isinstance(metrics["lastError"], str)):
        raise AnalysisError("metrics_last_error")


def read_stream(folder, indexed, name, visitor, segmented):
    if name not in indexed:
        return None
    stats = Counter(records=0, malformed=0, trailingBytes=0, segments=len(indexed[name]))
    last_sequence = 0
    for index, entry in sorted(indexed[name].items()):
        digest = hashlib.sha256()
        valid = invalid = trailing = lines = total = 0
        with archive_file(folder / entry["file"], entry["bytes"]) as file:
            while line := file.readline(MAX_LINE+2):
                lines += 1
                total += len(line)
                if lines > MAX_RECORDS or total > entry["bytes"] or len(line) > MAX_LINE+1:
                    raise AnalysisError("stream_limit", name)
                digest.update(line)
                if not line.endswith(b"\n"):
                    trailing = len(line)
                    break
                try:
                    row = parse(line)
                    if not isinstance(row, dict):
                        raise ValueError("record object required")
                except (ValueError, UnicodeError, RecursionError):
                    invalid += 1
                    continue
                valid += 1
                if segmented or "_traceSequence" in row:
                    seq = row.get("_traceSequence")
                    if not integer(seq, last_sequence+1, MAX_RID):
                        raise AnalysisError("segment_sequence", name)
                    last_sequence = seq
                visitor(row)
        if (total, digest.hexdigest(), valid, invalid, trailing) != (entry["bytes"], entry["sha256"].lower(), entry["records"], entry["invalidLines"], entry["trailingBytes"]):
            raise AnalysisError("stream_integrity", name)
        stats.update(records=valid, malformed=invalid, trailingBytes=trailing)
    return dict(stats)


def semantic(r):
    if r.get("result") != "accepted":
        return "notAccepted"
    q, s, t = (r.get(k) for k in ("queuedUptime", "submittedUptime", "receivedUptime"))
    if not all(map(clock, (q, s, t))) or not q <= s <= t:
        return "invalidClock"
    for key, low, high in (("firstSubmittedUptime", q, s), ("firstNotificationUptime", s, t),
                           ("handledUptime", t, MAX_UPTIME), ("writeAcknowledgedUptime", s, MAX_UPTIME)):
        value = r.get(key)
        if value is not None and (not clock(value) or not low <= value <= high):
            return "invalidClock"
    v, raw = r.get("value"), r.get("raw")
    if not finite(v) or not 0 <= v <= 300:
        return "invalidSpeed"
    if "profileID" in r and r["profileID"] not in (PROFILE, LEGACY_PROFILE):
        return "unknownProfile"
    if (r.get("profileID") == PROFILE or "unit" in r) and r.get("unit") != "km/h":
        return "invalidUnit"
    if raw is None or any(r.get(k) is None for k in ("source", "destination", "command")):
        return "unverifiedRaw"
    if not isinstance(raw, list) or len(raw) != 2 or not all(integer(x, 0, 255) for x in raw):
        return "invalidRaw"
    profile = LEGACY_SPEED
    if (not all(integer(r.get(k), 0, 255) for k in ("source", "destination", "command")) or
        (r["source"], r["destination"]) != (profile["board"], profile["phone"]) or r["command"] not in profile["commands"]):
        return "invalidEnvelope"
    if not math.isclose((raw[0]+256*raw[1])*profile["scale"], v, rel_tol=0, abs_tol=1e-8):
        return "rawValueMismatch"
    return "validated"


def raw_match(row, p):
    if not p or p["count"] != 1:
        return False
    plain = p.get("plaintext")
    if not isinstance(plain, list) or len(plain) != 9 or not all(integer(x,0,255) for x in plain):
        return False
    expected = [90,165,2,row["source"],row["destination"],row["command"],row["register"],*row["raw"]]
    if plain != expected or not clock(p.get("uptime")) or p["uptime"] != row["receivedUptime"]:
        return False
    if row.get("profileID") != p.get("profileID"):
        return False
    if "command" in p and (not integer(p["command"], 0, 255) or p["command"] != row["command"]):
        return False
    if p.get("firstReceiptUptime") is not None and (not clock(p["firstReceiptUptime"]) or not row["submittedUptime"] <= p["firstReceiptUptime"] <= p["uptime"] or
        (row.get("firstNotificationUptime") is not None and p["firstReceiptUptime"] != row["firstNotificationUptime"])):
        return False
    if p.get("wireCounter") is not None and p["wireCounter"] != row.get("wireCounter"):
        return False
    return True


def tx_match(row, packet):
    if not packet or packet[1] != 1:
        return False
    tx = json.loads(packet[0])
    expected = [90,165,1,row["destination"],row["source"],1,row["register"],2]
    plain = tx.get("plaintext")
    return (isinstance(plain,list) and all(integer(b,0,255) for b in plain) and plain == expected
            and integer(tx.get("command"),0,255) and tx["command"] == 1
            and tx.get("profileID") == row.get("profileID") and clock(tx.get("uptime"))
            and row["queuedUptime"] <= tx["uptime"] <= row["submittedUptime"])


def queued_tx_match(row, packet):
    if not packet or packet[1] != 1:
        return False
    tx = json.loads(packet[0]); plain = tx.get("plaintext")
    expected = [90,165,1,LEGACY_SPEED["phone"],LEGACY_SPEED["board"],1,row["register"],2]
    return (plain == expected and isinstance(plain,list) and all(integer(b,0,255) for b in plain)
        and tx.get("profileID") == row.get("profileID") and clock(tx.get("uptime"))
        and row["queuedUptime"] <= tx["uptime"] <= row["submittedUptime"])


def fragment_evidence(packet, wire):
    """Check recorded callback fragments against the associated app-level wire image."""
    parts = packet.get("fragments")
    if not isinstance(parts, list) or not 0 < len(parts) <= len(wire):
        return False
    first = previous = notification = None
    cursor = 0
    for part in parts:
        if not isinstance(part, dict):
            return False
        ts, key, offset = (part.get(k) for k in ("receivedUptime", "notification", "offset"))
        blob = part.get("bytes")
        if (not clock(ts) or not integer(key,1,MAX_RID) or not integer(offset,0,65_536)
            or not isinstance(blob,list) or not blob or not all(integer(b,0,255) for b in blob)
            or offset+len(blob)>65_536 or wire[cursor:cursor+len(blob)] != blob):
            return False
        if notification is not None and (key <= notification or ts < previous):
            return False
        if first is None:
            first = ts
        notification, previous = key, ts
        cursor += len(blob)
    return (cursor == len(wire) and first == packet.get("firstReceiptUptime")
            and previous == packet.get("uptime") and clock(packet.get("decodedUptime"))
            and packet["decodedUptime"] >= previous)


def group_key(row):
    link = row.get("linkID", "unknown")
    wid = row.get("stageRunID", "legacy-unknown")
    values = (row.get("stage"), row.get("targetHz"), link, wid)
    if not all(label(v) for v in (values[0], link, wid)) or not integer(values[1], 0, 50):
        return None
    return values


def duration_valid(window):
    return ("start" in window and "end" in window and window["end"] > window["start"])


class Windows:
    def __init__(self):
        self.data = {}
        self.errors = Counter()

    def observe(self, r):
        event = r.get("event")
        if event not in ("speedWindowBegin", "speedWindowEnd", "speedWindowInterrupted", "speedWindowFailed"):
            return
        key = group_key(dict(r, stageRunID=r.get("windowID"), linkID=r.get("linkID")))
        t = r.get("uptime")
        if not key or not clock(t):
            self.errors["invalid"] += 1
            return
        wid = key[-1]
        if wid not in self.data and len(self.data) >= 8192:
            raise AnalysisError("window_limit")
        w = self.data.setdefault(wid, {"key": key, "invalid": False})
        bound = "start" if event == "speedWindowBegin" else "end"
        if key != w["key"] or bound in w:
            w["invalid"] = True
            self.errors["duplicateOrMismatch"] += 1
            return
        w[bound] = t
        if bound == "end":
            outcome = r.get("outcome", event)
            if outcome not in ("completed", "interrupted", "failed", "speedWindowEnd", "speedWindowInterrupted", "speedWindowFailed"):
                w["invalid"] = True
                self.errors["invalidTerminal"] += 1
                outcome = "invalid"
            # The production writer uses End with an explicit terminal outcome.
            # Dedicated failed/interrupted events cannot assert completion.
            if ((event == "speedWindowFailed" and outcome not in ("failed", "speedWindowFailed")) or
                (event == "speedWindowInterrupted" and outcome not in ("interrupted", "speedWindowInterrupted"))):
                w["invalid"] = True
                self.errors["contradictoryTerminal"] += 1
            w["terminal"] = outcome

    def check_overlaps(self):
        by_link = defaultdict(list)
        for w in self.data.values():
            if duration_valid(w):
                by_link[w["key"][2]].append(w)
        for windows in by_link.values():
            furthest = None
            for w in sorted(windows, key=lambda v:(v["start"], v["end"], v["key"])):
                if furthest and w["start"] < furthest["end"]:
                    w["overlap"] = furthest["overlap"] = True
                if furthest is None or furthest["end"] < w["end"]:
                    furthest = w
        self.errors["overlappingWindows"] = sum(bool(w.get("overlap")) for w in self.data.values())
        # A phone reference has no vehicle link ID. Even independently valid BLE
        # windows cannot both claim the same GPS interval as unique attribution.
        rides = sorted((w for w in self.data.values() if duration_valid(w) and w["key"][0] == "ride"),
                       key=lambda w:(w["start"],w["end"],w["key"]))
        furthest = None
        for w in rides:
            if furthest and w["start"] < furthest["end"]:
                w["referenceOverlap"] = furthest["referenceOverlap"] = True
            if furthest is None or furthest["end"] < w["end"]:
                furthest = w
        self.errors["overlappingReferenceWindows"] = sum(bool(w.get("referenceOverlap")) for w in rides)


class Totals:
    def __init__(self):
        self.requests = self.submitted = self.duplicates = self.conflicts = self.resolved = 0
        self.raw = self.unconfirmed = 0
        self.submitted_without_queue = 0
        self.outcomes = Counter()
        self.profiles = set()
        self.min_time = self.max_time = None

    def observed(self, t):
        if clock(t):
            self.min_time = t if self.min_time is None else min(self.min_time, t)
            self.max_time = t if self.max_time is None else max(self.max_time, t)


def make_index(db):
    # Temporary disk-backed joins bound resident memory as session duration grows.
    db.executescript("""
        PRAGMA temp_store=FILE;
        PRAGMA cache_size=-8192;
        CREATE TABLE observations (rid INTEGER, signature BLOB, row TEXT, copies INTEGER DEFAULT 1,
            PRIMARY KEY(rid,signature)) WITHOUT ROWID;
        CREATE TABLE packets (link TEXT, rid INTEGER, direction TEXT, info TEXT, copies INTEGER DEFAULT 1,
            PRIMARY KEY(link,rid,direction)) WITHOUT ROWID;
        CREATE TABLE sequences(seq INTEGER PRIMARY KEY);
        CREATE TABLE observed_request_links(link TEXT, rid INTEGER, PRIMARY KEY(link,rid)) WITHOUT ROWID;
        CREATE TABLE fragments(link TEXT, notification INTEGER, start INTEGER, finish INTEGER, receipt REAL, rid INTEGER);
        CREATE TABLE replies (gid INTEGER, rid INTEGER, t REAL, v REAL, queue REAL, rtt REAL,
            handled REAL, raw INTEGER, eligible INTEGER, link TEXT, wire INTEGER, generation INTEGER, submit REAL);
        CREATE INDEX reply_order ON replies(gid,t,rid);
    """)


def analyze(folder):
    folder = Path(folder)
    if not stat.S_ISDIR(path_stat(folder).st_mode):
        raise AnalysisError("archive_directory_type")
    manifest_before = fingerprint(path_stat(folder / "Manifest.json"))
    m, indexed = manifest(folder)
    snapshots = {folder/e["file"]: fingerprint(path_stat(folder/e["file"])) for parts in indexed.values() for e in parts.values()}
    snapshots[folder/"Manifest.json"] = manifest_before
    segmented = m["schema"] == "SpeedStreams-v3"
    with tempfile.TemporaryDirectory(prefix="trace-analysis-") as tmp:
        db = sqlite3.connect(Path(tmp)/"index.sqlite")
        try:
            make_index(db)
            result = analyze_streams(db, folder, m, indexed, segmented)
            if any(fingerprint(path_stat(p)) != expected for p,expected in snapshots.items()):
                raise AnalysisError("archive_changed_during_analysis")
            return result
        finally:
            db.close()


def analyze_streams(db, folder, m, indexed, segmented):
    windows, rejects = Windows(), Counter()
    reference = ReferenceAudit(db)
    stats = {}
    seen_sequence = seen_unsequenced = False
    def visit(name, callback):
        def consume(r):
            nonlocal seen_sequence, seen_unsequenced
            if "_traceSequence" in r:
                seen_sequence = True
                try:
                    db.execute("INSERT INTO sequences VALUES(?)",(r["_traceSequence"],))
                except sqlite3.IntegrityError as err:
                    raise AnalysisError("reused_sequence",name) from err
            else:
                seen_unsequenced = True
            if seen_sequence and seen_unsequenced:
                raise AnalysisError("inconsistent_sequence_presence",name)
            callback(r)
        return read_stream(folder,indexed,name,consume,segmented)
    stats["BluetoothTiming"] = visit("BluetoothTiming", windows.observe)
    windows.check_overlaps()

    def add_packet(p):
        if (p.get("direction"),p.get("event")) not in (("rx","telemetryFrame"),("tx","telemetryRequest")):
            return
        if not label(p.get("linkID")) or not integer(p.get("requestID"), 1, MAX_RID):
            return
        # Count every RX telemetry candidate against this association, including
        # a contradictory register or malformed plaintext. Never pick one packet
        # from multiple callbacks sharing the same host request hint.
        info = {k:p[k] for k in ("uptime", "firstReceiptUptime", "command", "profileID", "register") if k in p}
        plain = p.get("plaintext")
        if integer(p.get("register"),0,255) and p["register"] == LEGACY_SPEED["register"] and isinstance(plain,list) and len(plain)==(9 if p["direction"]=="rx" else 8):
            info["plaintext"] = plain
        wire = p.get("wire")
        if wire is not None and p["direction"] == "rx":
            if isinstance(wire,list) and len(wire)==15 and all(integer(x,0,255) for x in wire) and wire[:3]==[90,165,2] and p.get("byteCount",15)==15:
                info["wireCounter"] = wire[-2]*256 + wire[-1]
                info["fragmentEvidence"] = fragment_evidence(p,wire)
                if info["fragmentEvidence"]:
                    db.executemany("INSERT INTO fragments VALUES(?,?,?,?,?,?)", (
                        (p["linkID"], f["notification"], f["offset"], f["offset"]+len(f["bytes"]),
                         f["receivedUptime"], p["requestID"]) for f in p["fragments"]))
            else:
                info["plaintext"] = None
        db.execute("""INSERT INTO packets(link,rid,direction,info) VALUES(?,?,?,?) ON CONFLICT(link,rid,direction)
                      DO UPDATE SET copies=copies+1""", (p["linkID"],p["requestID"],p["direction"],json.dumps(info)))

    stats["VehicleBLEPackets"] = visit("VehicleBLEPackets", add_packet)
    # A callback can contain two legitimate frames at different byte offsets.
    # Its receipt clock and its byte at any one offset belong to one callback.
    db.executescript("""
        CREATE TABLE conflicting_origins(link TEXT,rid INTEGER,PRIMARY KEY(link,rid)) WITHOUT ROWID;
        INSERT OR IGNORE INTO conflicting_origins
            SELECT link,rid FROM (
                SELECT *,
                    min(receipt) OVER cb AS first_clock,
                    max(receipt) OVER cb AS last_clock,
                    max(finish) OVER (cb ORDER BY start,finish,rid,rowid ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS earlier_end,
                    lead(start) OVER (cb ORDER BY start,finish,rid,rowid) AS next_offset
                FROM fragments WINDOW cb AS (PARTITION BY link,notification)
            ) WHERE first_clock!=last_clock OR start<earlier_end OR next_offset<finish;
    """)

    def add_observation(r):
        if not integer(r.get("register"),0,255) or r["register"] != LEGACY_SPEED["register"]:
            rejects["invalidSpeedRegister"] += 1
            return
        if not integer(r.get("id"),1,MAX_RID) or not group_key(r):
            rejects["invalidIdentity"] += 1
            return
        # The capture ordinal belongs to the file, not to the recorded response.
        db.execute("INSERT OR IGNORE INTO observed_request_links VALUES(?,?)",(group_key(r)[2],r["id"]))
        r.pop("_traceSequence", None)
        canonical = json.dumps(r, sort_keys=True, separators=(",", ":"))
        signature = hashlib.sha256(canonical.encode()).digest()
        db.execute("""INSERT INTO observations(rid,signature,row) VALUES(?,?,?) ON CONFLICT(rid,signature)
                      DO UPDATE SET copies=copies+1""", (r["id"],signature,canonical))

    stats["VehicleSpeed"] = visit("VehicleSpeed", add_observation)
    # Verify all original sensor files, even when the current analysis does not
    # decode their semantics. The session-wide durability claim needs this.
    for name in sorted(indexed):
        if name in stats:
            continue
        reference.present.add(name)
        stats[name] = visit(name, lambda r, name=name: reference.observe(name,r))
    # The writer assigns an admission sequence starting at one. Gaps are
    # observable missing admitted rows, even if all remaining hashes agree.
    sequence_count, sequence_last = db.execute("SELECT count(*), max(seq) FROM sequences").fetchone()
    sequence_missing = sequence_last-sequence_count if sequence_last is not None else None
    sequence_accounting = dict(present=seen_sequence, observed=sequence_count, last=sequence_last,
        missingBeforeLast=sequence_missing, basis="admitted record sequence; cannot detect unknown tail loss")
    clock_quality = reference.clock_report()
    sensor_quality = reference.summary()
    totals, ids = {}, {}
    def group(key):
        if key not in ids:
            if len(ids) >= 8192:
                raise AnalysisError("group_limit")
            ids[key] = len(ids)
            totals[key] = Totals()
        return totals[key]

    for window in windows.data.values():
        group(window["key"])
    link_profiles = defaultdict(set)
    unique = conflicts = resolved = exact_duplicates = 0
    cursor = db.execute("SELECT rid,row,copies FROM observations ORDER BY rid,signature")
    for rid, variants in groupby(cursor, lambda item:item[0]):
        unique += 1
        # An unbounded ambiguous group is streamed and never promoted to strict.
        keys, num, copies, winners = set(), 0, 0, 0
        chosen = first = None
        verified_wire = False
        conflicting_origin = False
        for _, row_json, count in variants:
            r = json.loads(row_json)
            key = group_key(r)
            keys.add(key)
            g = group(key)
            num += 1
            copies += count
            g.duplicates += count-1
            exact_duplicates += count-1
            if num == 1:
                first = r
            if semantic(r) != "validated":
                continue
            packet = db.execute("SELECT info,copies FROM packets WHERE link=? AND rid=? AND direction='rx'", (key[2],rid)).fetchone()
            if packet and packet[1] == 1:
                evidence = json.loads(packet[0])
                if raw_match(r,dict(evidence,count=1)):
                    if db.execute("SELECT 1 FROM conflicting_origins WHERE link=? AND rid=?", (key[2],rid)).fetchone():
                        conflicting_origin = True
                        continue
                    chosen = r
                    winners += 1
                    verified_wire = evidence.get("fragmentEvidence") is True
        if num > 1:
            conflicts += 1
            for key in keys:
                group(key).conflicts += 1
            # Competing rows for different links or stages cannot be attributed
            # by a local request hint alone. Within one stage the RX time and
            # payload may resolve exactly one variant.
            if winners != 1 or len(keys) != 1:
                if len(keys)==1:
                    group(next(iter(keys))).requests += 1
                rejects["unresolvedConflictingID"] += 1
                continue
            resolved += 1
            group(group_key(chosen)).resolved += 1
        else:
            chosen = first
        g = group(group_key(chosen))
        g.requests += 1
        s, t = chosen.get("submittedUptime"), chosen.get("receivedUptime")
        queued = chosen.get("queuedUptime")
        if clock(queued) and clock(s) and queued <= s:
            g.submitted += 1
            g.observed(s)
            packet = db.execute("SELECT info,copies FROM packets WHERE link=? AND rid=? AND direction='tx'",(group_key(chosen)[2],rid)).fetchone()
            # The full telemetryRequest is logged before transport pump; this
            # corroborates an APP queue entry, not a radio transmission.
            if not queued_tx_match(chosen,packet):
                g.submitted_without_queue += 1
        reason = semantic(chosen)
        result = chosen.get("result")
        # A successful response without a submission clock, or an unknown
        # outcome, cannot supply a reliable denominator. Genuine pre-submit
        # cancellations/timeouts are not counted as submitted requests.
        known_outcomes = ("accepted", "invalidReply", "sendTimeout", "replyTimeout", "linkRecovery", "linkLost", "cancelled", "disconnected", "checkpointPending")
        if (result not in known_outcomes or not clock(queued) or
            (s is not None and (not clock(s) or s < queued)) or
            (result in ("accepted", "invalidReply", "replyTimeout") and not clock(s)) or
            (result == "accepted" and reason != "validated")):
            rejects["invalidResultRows"] += 1
        g.outcomes[reason] += 1
        if reason != "validated":
            continue
        g.observed(t)
        profile = chosen.get("profileID") or "legacyEnvelopeWithoutModelBinding"
        g.profiles.add(profile)
        link_profiles[group_key(chosen)[2]].add(profile)
        raw = winners == 1
        g.raw += int(raw)
        g.unconfirmed += int(not raw)
        wire = chosen.get("wireCounter")
        generation = chosen.get("wireGeneration")
        wire_ok = integer(wire,0,65535) and (generation is None or integer(generation,0,MAX_RID))
        confidence = chosen.get("associationConfidence")
        tx = db.execute("SELECT info,copies FROM packets WHERE link=? AND rid=? AND direction='tx'", (group_key(chosen)[2],rid)).fetchone()
        submitted_packet = tx_match(chosen,tx)
        profile_bound = chosen.get("profileID") == PROFILE
        eligible = (raw and verified_wire and submitted_packet and wire_ok and confidence == "localUnconfirmed"
                    and profile_bound and group_key(chosen)[2] != "unknown")
        if conflicting_origin:
            g.outcomes["conflictingNotificationOrigin"] += 1
        if not profile_bound:
            g.outcomes["missingVerifiedProfile"] += 1
        if raw and not verified_wire:
            g.outcomes["missingOrInconsistentWireFragments"] += 1
        if raw and not submitted_packet:
            g.outcomes["missingOrConflictingTransmit"] += 1
        if not raw:
            g.outcomes["packetCorrelationUnconfirmed"] += 1
        elif not eligible:
            g.outcomes["uncertainAssociation"] += 1
        def latency(a,b):
            return (b-a)*1000 if clock(a) and clock(b) and b>=a else None
        db.execute("INSERT INTO replies VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)", (
            ids[group_key(chosen)],rid,t,chosen["value"],latency(queued,chosen.get("firstSubmittedUptime")),
            latency(s,t),latency(t,chosen.get("handledUptime")),int(raw),int(eligible),group_key(chosen)[2],
            wire if wire_ok else None,generation if integer(generation,0,MAX_RID) else -1,s))
    # A repeated low counter is ambiguous in either order. B95 may provide an
    # explicitly recorded counter generation; a legacy unmarked wrap stays ambiguous.
    db.executescript("""
        CREATE TABLE repeats AS SELECT link,generation,wire FROM replies WHERE wire IS NOT NULL
            GROUP BY link,generation,wire HAVING count(*)>1;
        CREATE UNIQUE INDEX repeats_key ON repeats(link,generation,wire);
        CREATE TABLE association_flags (rid INTEGER, reason TEXT, PRIMARY KEY(rid,reason)) WITHOUT ROWID;
        -- On a single-pending-request protocol, two in-flight intervals on one
        -- connection cannot both provide uniquely attributable response latency.
        INSERT INTO association_flags
            SELECT rid,'overlappingInFlightRequests' FROM (
                SELECT rid,t,submit,
                       max(t) OVER (PARTITION BY link ORDER BY submit,rid ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS preceding_end,
                       lead(submit) OVER (PARTITION BY link ORDER BY submit,rid) AS next_start FROM replies
            ) WHERE submit < preceding_end OR next_start < t;
        -- Check explicit wrap claims for adjacent request IDs. Missing IDs may
        -- contain unseen counter progress and provide no independent wrap proof.
        CREATE TEMP TABLE invalid_pairs AS
            SELECT rid,last_id FROM (
                SELECT rid,wire,generation,lag(rid) OVER w AS last_id,
                       lag(wire) OVER w AS last_wire,lag(generation) OVER w AS last_gen
                FROM replies WHERE generation>=0 AND wire IS NOT NULL
                WINDOW w AS (PARTITION BY link ORDER BY rid)
            ) WHERE last_id=rid-1 AND (
                generation!=last_gen+(wire<last_wire)
                OR ((wire-last_wire+65536)%65536) NOT BETWEEN 1 AND 32767
            );
        INSERT OR IGNORE INTO association_flags SELECT rid,'counterSequenceInconsistent' FROM invalid_pairs;
        INSERT OR IGNORE INTO association_flags SELECT last_id,'counterSequenceInconsistent' FROM invalid_pairs;
    """)
    # Reconcile queue events even when no completed VehicleSpeed row exists.
    # Missing results must never silently inflate response success.
    # packets includes auxiliary reads; only speed-register queue entries enter this audit.
    queue_rows = db.execute("""SELECT count(*),coalesce(sum(p.copies!=1),0),
        coalesce(sum(NOT EXISTS(SELECT 1 FROM observed_request_links o WHERE o.link=p.link AND o.rid=p.rid)),0)
        FROM packets p WHERE direction='tx' AND json_extract(info,'$.register')=38""").fetchone()
    queue_count, queue_conflicts, orphan_queue = queue_rows
    missing_queue = sum(g.submitted_without_queue for g in totals.values())
    submitted_total = sum(g.submitted for g in totals.values())
    # Unknown when archive dropped records, has malformed/trailing lines, or
    # unassigned conflicting IDs. Valid observations still describe the retained subset.
    metrics = m.get("metrics", {})
    recovered = m.get("recovered") is True or "unwritten_queue_unknown" in (metrics.get("lastError") or "")
    integrity_issues = any(x is not None and (x["malformed"] or x["trailingBytes"]) for x in stats.values())
    incomplete_writer = bool(metrics and (metrics.get("errors",0) or metrics.get("pending",0) or metrics["durable"]<metrics["accepted"] or metrics.get("dropped",0)))
    invalid_result_rows = sum(rejects.get(k,0) for k in ("invalidIdentity","invalidSpeedRegister","invalidResultRows"))
    accounting_complete = (m["complete"] and not recovered and not integrity_issues and not incomplete_writer
        and not sequence_missing and not invalid_result_rows
        and not (orphan_queue or queue_conflicts or missing_queue or rejects.get("unresolvedConflictingID",0)) and stats["VehicleBLEPackets"] is not None)
    request_accounting = dict(queueEventsUnique=queue_count,conflictingQueueEvents=queue_conflicts,
        queueEventsWithoutResultRow=orphan_queue,observedSubmittedRows=submitted_total,
        submittedRowsWithoutCorroboratingQueue=missing_queue,invalidResultRows=invalid_result_rows,complete=accounting_complete,
        basis="app queue and submitted observation reconciliation; no vehicle-echoed request ID")
    groups = []
    for key in sorted(ids):
        g = totals[key]
        window = windows.data.get(key[-1], {})
        valid_window = (duration_valid(window) and window["key"] == key and not window.get("invalid")
                        and not window.get("overlap") and window.get("terminal") in ("speedWindowEnd", "completed")
                        and (g.min_time is None or window["start"] <= g.min_time <= g.max_time <= window["end"]))
        bounds = [window["start"],window["end"]] if valid_window else None
        semantic_stats = summarize(db, ids[key], False, bounds)
        profile_consistent = len(link_profiles[key[2]]) <= 1
        strict = summarize(db, ids[key], True, bounds, valid_window and profile_consistent)
        if not profile_consistent:
            g.outcomes["mixedProfilesOnLink"] += 1
        repeat = db.execute("""SELECT COUNT(*) FROM replies r JOIN repeats x USING(link,generation,wire)
                               WHERE r.gid=?""",(ids[key],)).fetchone()[0]
        if repeat:
            g.outcomes["duplicateWireCounter"] = repeat
        for reason,count in db.execute("""SELECT f.reason,count(*) FROM replies r JOIN association_flags f USING(rid)
                                          WHERE r.gid=? GROUP BY f.reason""",(ids[key],)):
            g.outcomes[reason] = count
        duration = bounds[1]-bounds[0] if bounds else None
        groups.append(dict(stage=key[0],targetHz=key[1],localLink=key[2],stageRunID=key[3],requests=g.requests,
            profileIDs=sorted(g.profiles),speedUnit="km/h" if g.profiles else None,
            rawPacketStreamPresent=stats["VehicleBLEPackets"] is not None,
            submitted=g.submitted,duplicateRequestRecords=g.duplicates,conflictRequestIDs=g.conflicts,
            rawResolvedConflicts=g.resolved,outcomes=dict(g.outcomes),semanticValid=semantic_stats["accepted"],
            rawCorroborated=g.raw,strictlyEligible=strict["accepted"],rawPacketCorrelated=g.raw,
            rawPacketUnconfirmed=g.unconfirmed,windowStatus="verified" if valid_window else (
                "overlapping" if window.get("overlap") else "unavailable_or_inconsistent"),
            windowTerminal=window.get("terminal"),windowBoundsUptime=bounds,windowSeconds=duration,
            fullWindowRequestHz=ratio(g.submitted,duration),requestRateBasis="retained submitted observations; lower bound if evidence incomplete",
            uniqueRequestResponseRatio=ratio(strict["accepted"],g.submitted) if accounting_complete and valid_window and profile_consistent else None,
            retainedObservationResponseRatio=ratio(strict["accepted"],g.submitted) if valid_window and profile_consistent else None,
            gpsComparison=reference.compare_gps(ids[key],bounds if profile_consistent else None,clock_quality,
                ambiguous_window=bool(window.get("referenceOverlap"))) if key[0]=="ride" else None,
            sensorWindowQuality={name:reference.stream_report(name,bounds) for name in SOURCES if name in reference.present} if key[0]=="ride" and bounds else None,
            semanticObservations=semantic_stats,rttBasis="host_association_only_not_vehicle_echo",preciseVehicleRTT=None,**strict))
    metrics = m.get("metrics", {})
    recovered = m.get("recovered") is True or "unwritten_queue_unknown" in (metrics.get("lastError") or "")
    drops = metrics.get("dropped")
    durable = metrics.get("durable")
    known_drops = None if recovered else drops
    # A failed writer or pending/unknown loss cannot certify a 100% capture.
    unknown_loss = (recovered or not m["complete"] or integrity_issues or bool(sequence_missing)
        or bool(metrics and (metrics.get("errors",0) or metrics.get("pending",0) or metrics["durable"]<metrics["accepted"])))
    durability_ratio = None if unknown_loss or durable is None else ratio(durable,metrics["accepted"]+drops)
    return dict(analysisSchema="TraceSpeedAnalysis-v3",sessionID=m["sessionID"],
        integrity="all manifest-declared stream bytes and physical segment counts checked",streamComplete=m["complete"],
        analysisRevision="B97-R4-SpeedEvidence", declaredStreamCount=len(indexed), missingKnownStreams=sorted(STREAMS-set(indexed)),
        requestAccounting=request_accounting, sequenceAccounting=sequence_accounting, sensorQuality=sensor_quality, clockQuality=clock_quality,
        wholeSessionPhysicalAccuracy=None,
        fullCaptureDurabilityVerified=bool(m["complete"] and not unknown_loss and not incomplete_writer and metrics and durability_ratio==1 and set(indexed)==STREAMS),
        **stats["VehicleSpeed"],verifiedStreams=stats,rejectedRecords=dict(rejects),windowErrors=dict(windows.errors),
        uniqueRequestIDs=unique,conflictingRequestIDs=conflicts,rawResolvedConflicts=resolved,exactDuplicates=exact_duplicates,
        durabilityRatio=durability_ratio,durabilityBasis="unknown_precrash_queue" if recovered else "incomplete_writer_or_malformed" if unknown_loss else "manifest_counters_all_declared_streams_verified",
        recoveredRecords=sum(s["records"] for s in stats.values() if s is not None) if recovered else None,
        recoveredRecordScope="independently_verified_manifest_streams" if recovered else None,
        manifestDeclaredRecoveredRecords=sum(e["records"] for parts in indexed.values() for e in parts.values()) if recovered else None,
        confirmedDropped=(drops if recovered and drops else known_drops),
        confirmedDroppedLowerBound=(drops or 0) if recovered else known_drops,
        unknownLostRecords=None if unknown_loss or not metrics else 0,unknownLoss=True if unknown_loss else None if not metrics else False,
        groups=groups,warning="Rates and RTT use host observations. Missing evidence can reduce strictly eligible counts to zero. Vehicle clock, processing latency and internal refresh rate remain unknown.")


def summarize(db, gid, strict, bounds, enabled=True):
    query = "SELECT t,v,queue,rtt,handled FROM replies r WHERE gid=?"
    if strict:
        query += " AND eligible=1 AND NOT EXISTS (SELECT 1 FROM repeats x WHERE x.link=r.link AND x.generation=r.generation AND x.wire=r.wire) AND NOT EXISTS (SELECT 1 FROM association_flags f WHERE f.rid=r.rid)"
    query += " ORDER BY t,rid"
    latencies = [array("d") for _ in range(3)]
    gaps = array("d")
    first = previous = last_value = None
    n = points = changes = batches = batched = mixed = comparisons = 0
    rows = db.execute(query, (gid,)) if enabled else ()
    for t, group in groupby(rows, lambda r:r[0]):
        count = 0
        value = None
        disagreement = False
        for _, v, *lat in group:
            if count:
                disagreement |= v != value
            else:
                value = v
            count += 1
            for values, item in zip(latencies,lat):
                if item is not None:
                    values.append(item)
        n += count
        points += 1
        if previous is None:
            first = t
        else:
            gaps.append((t-previous)*1000)
        if count>1:
            batches += 1
            batched += count
        if disagreement:
            mixed += 1
        if not disagreement and last_value is not None:
            comparisons += 1
            changes += int(value != last_value)
        last_value = None if disagreement else value
        previous = t
    duration = bounds[1]-bounds[0] if bounds else None
    span = previous-first if points>1 else None
    longest = None
    if bounds:
        longest = max(first-bounds[0],bounds[1]-previous,max(gaps,default=0)/1000) if points else duration
    return dict(accepted=n,receiptEvents=n,distinctReceiptTimes=points,batchedReceiptTimes=batches,
        eventsAtBatchedTimes=batched,ambiguousValueTimestamps=mixed,orderedValueComparisons=comparisons,
        valueOrder="ambiguous_within_timestamp" if mixed else "host_receipt_order",
        fullWindowReplyHz=ratio(n,duration),longestNoReplySeconds=longest,observedReplyHz=ratio(points-1,span),
        valueChanges=changes if not mixed else None,confirmedAdjacentChanges=changes,
        observedValueChangeHz=ratio(changes,span) if not mixed else None,
        fullWindowValueChangeHz=ratio(changes,duration) if not mixed else None,
        unchangedAdjacentRatio=1-changes/comparisons if comparisons and not mixed else None,
        replyIntervalMS=percentile(gaps),queueToFirstWriteMS=percentile(latencies[0]),
        lastWriteToReplyMS=percentile(latencies[1]),replyToHandledMS=percentile(latencies[2]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    try:
        print(json.dumps(analyze(args.folder), ensure_ascii=False, indent=2, allow_nan=False))
    except (OSError, ValueError, sqlite3.Error, RecursionError) as err:
        print(json.dumps(dict(error=getattr(err,"code","analysis_rejected"),detail=str(err)),ensure_ascii=True),file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
