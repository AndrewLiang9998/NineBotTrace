#!/usr/bin/env python3
"""Verify a B72 EvidenceBundle directory or ZIP, with optional bounded analyzers.

Original archives are hashed without extracting their contents. The SHA-256
manifest describes local snapshot integrity, not capture completeness, device
identity, authenticity, or proof of a physical button press.
"""
import argparse
import collections
import contextlib
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "MultiEndpoint" / "tools"))
from trace_file_identity import path_stat, fd_stat, open_read_fd, open_windows_member
import re
import stat
import struct
import tempfile
import unicodedata
import zipfile

SCHEMA = "EvidenceBundle-v1"
MANIFEST = "evidence-manifest.json"
SOURCES = {"WizardDiagnostics", "ReturnKeyLab-v2", "GATTObservations", "NineBotTraceGATT", "NineBotTrace-LocalCaptures",
           "NineBotTrace", "RadioSurvey-v1", "ProjectionSurvey-v1", "EvidenceImports-v1", "SessionDiagnostics-v1"}
MAX_FILE = 2 * 1024**3
MAX_TOTAL = 4 * 1024**3
MAX_MANIFEST = 8 * 1024**2
MAX_MEMBERS = 16_384
MAX_ENTRIES = 4096
MAX_DEPTH = 32
MAX_RATIO = 1000
CHUNK = 1024**2
SHA = re.compile(r"[0-9a-f]{64}\Z")


def _pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate JSON key")
        result[key] = value
    return result


def _finite(token):
    value = float(token)
    if not math.isfinite(value):
        raise ValueError("non-finite JSON value")
    return value


def finite_number(value):
    if type(value) not in (int, float):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:
        return False


def strict_json(data):
    def reject(_):
        raise ValueError("non-standard JSON number")
    try:
        result = json.loads(data, object_pairs_hook=_pairs, parse_constant=reject, parse_float=_finite)
    except (UnicodeError, RecursionError) as error:
        raise ValueError("invalid JSON encoding or nesting") from error
    nodes = 0
    def check(value, depth=0):
        nonlocal nodes
        nodes += 1
        if depth > 64 or nodes > 500_000:
            raise ValueError("JSON structure limit")
        if isinstance(value, dict):
            for item in value.values():
                check(item, depth + 1)
        elif isinstance(value, list):
            for item in value:
                check(item, depth + 1)
    check(result)
    return result


def path_parts(name):
    if (not isinstance(name, str) or not name or len(name.encode("utf-8")) > 4096 or
            name.startswith("/") or "\\" in name or any(ord(c) < 32 or ord(c) == 127 for c in name)):
        raise ValueError("unsafe relative path")
    parts = name.split("/")
    if len(parts) > MAX_DEPTH or any(p in ("", ".", "..") for p in parts) or any(":" in part for part in parts):
        raise ValueError("unsafe relative path")
    return parts


def canonical_name(name):
    path_parts(name)
    return unicodedata.normalize("NFC", name).casefold()


def snapshot(info):
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


@contextlib.contextmanager
def open_relative(root, name):
    parts = path_parts(name)
    if os.name == "nt":
        with open_windows_member(root, parts) as member:
            yield member
        return
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0))
    try:
        for part in parts[:-1]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0), dir_fd=fd)
            os.close(fd); fd = child
        leaf = os.open(parts[-1], os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0), dir_fd=fd)
    finally:
        os.close(fd)
    with os.fdopen(leaf, "rb") as stream:
        info = fd_stat(stream.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise ValueError("non-regular bundle member")
        yield stream, info
        if snapshot(fd_stat(stream.fileno())) != snapshot(info):
            raise ValueError("bundle member changed during read")


class BundleReader:
    def __init__(self, path):
        self.path = Path(path)
        self.zip = None
        self.zip_stream = None
        self.members = {}
        self.initial_members = None
        self.zip_snapshot = None
        if self.path.is_symlink():
            raise ValueError("bundle root cannot be a symbolic link")
        # Reject Windows junction/reparse roots before resolve() can follow them.
        if os.name == "nt":
            path_stat(self.path)
        if self.path.is_dir():
            self.path = self.path.resolve()
            self.members = self._directory_members()
            if MANIFEST not in self.members:
                raise ValueError("missing evidence manifest")
            self.initial_members = dict(self.members)
        else:
            try:
                fd = open_read_fd(self.path)
                self.zip_stream = os.fdopen(fd, "rb")
                info = fd_stat(self.zip_stream.fileno())
                if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_TOTAL + MAX_MANIFEST + 16 * 1024**2:
                    raise ValueError("ZIP container limit or type")
                self.zip_snapshot = snapshot(info)
                self._check_zip_directory_budget(info.st_size)
                self.zip = zipfile.ZipFile(self.zip_stream)
                self._zip_members()
            except BaseException:
                self.close()
                raise

    def _check_zip_directory_budget(self, size):
        # ZipFile reads the central directory into memory before infolist().
        # Bound that metadata before constructing it, including ZIP64 bundles.
        length = min(size, 65_557)
        self.zip_stream.seek(size - length)
        tail = self.zip_stream.read(length)
        offset = tail.rfind(b"PK\x05\x06")
        if offset < 0 or len(tail) - offset < 22:
            raise ValueError("missing ZIP end directory")
        _, disk, first_disk, local_count, count, central_size, central_offset, comment = struct.unpack_from("<4s4H2IH", tail, offset)
        if len(tail) - offset != 22 + comment or disk or first_disk or local_count != count:
            raise ValueError("unsupported ZIP disk or trailing data")
        eocd = size - length + offset
        if count == 0xFFFF or central_size == 0xFFFFFFFF or central_offset == 0xFFFFFFFF:
            if eocd < 20:
                raise ValueError("invalid ZIP64 locator")
            self.zip_stream.seek(eocd - 20)
            locator = self.zip_stream.read(20)
            magic, locator_disk, position, disks = struct.unpack("<4sIQI", locator)
            if magic != b"PK\x06\x07" or locator_disk or disks != 1 or position > eocd - 76:
                raise ValueError("invalid ZIP64 locator")
            self.zip_stream.seek(position)
            record = self.zip_stream.read(56)
            if len(record) != 56:
                raise ValueError("truncated ZIP64 record")
            magic, record_size, _, _, disk, first_disk, local_count, count, central_size, central_offset = struct.unpack("<4sQ2H2I4Q", record)
            if (magic != b"PK\x06\x06" or not 44 <= record_size <= 1024 or disk or first_disk or
                    local_count != count or position + record_size + 12 != eocd - 20):
                raise ValueError("invalid ZIP64 directory")
        if count > MAX_MEMBERS or central_size > 32 * 1024**2 or central_offset + central_size > eocd:
            raise ValueError("ZIP central directory budget")
        self.zip_stream.seek(central_offset)
        remaining = central_size
        actual_count = 0
        while remaining:
            header = self.zip_stream.read(46)
            if len(header) != 46 or header[:4] != b"PK\x01\x02":
                raise ValueError("invalid ZIP central directory record")
            name_length, extra_length, comment_length = struct.unpack_from("<3H", header, 28)
            record_length = 46 + name_length + extra_length + comment_length
            actual_count += 1
            if record_length > remaining or name_length > 4096 or actual_count > MAX_MEMBERS:
                raise ValueError("ZIP central directory entry budget")
            self.zip_stream.seek(record_length - 46, os.SEEK_CUR)
            remaining -= record_length
        if actual_count != count:
            raise ValueError("ZIP directory count mismatch")
        self.zip_stream.seek(0)

    def _directory_members(self):
        result = {}; seen = set(); visited = 0; total = 0
        for directory, directories, files in os.walk(self.path, followlinks=False):
            rel = Path(directory).relative_to(self.path)
            if len(rel.parts) > MAX_DEPTH:
                raise ValueError("bundle directory depth limit")
            for name in directories + files:
                visited += 1
                if visited > MAX_MEMBERS:
                    raise ValueError("bundle directory entry limit")
                child = Path(directory) / name
                info = path_stat(child)
                relative = child.relative_to(self.path).as_posix()
                normalized = canonical_name(relative)
                if normalized in seen:
                    raise ValueError("ambiguous case or Unicode bundle path")
                seen.add(normalized)
                if stat.S_ISLNK(info.st_mode):
                    raise ValueError("symbolic link in bundle")
                if stat.S_ISDIR(info.st_mode):
                    continue
                if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_FILE:
                    raise ValueError("non-regular or oversized bundle file")
                result[relative] = snapshot(info)
                total += info.st_size
                if total > MAX_TOTAL + MAX_MANIFEST:
                    raise ValueError("bundle total size limit")
        return result

    def _zip_members(self):
        infos = self.zip.infolist()
        if len(infos) > MAX_MEMBERS:
            raise ValueError("ZIP member count limit")
        seen = set(); files = {}; total = 0
        for item in infos:
            name = item.filename[:-1] if item.is_dir() else item.filename
            normalized = canonical_name(name)
            if normalized in seen:
                raise ValueError("duplicate or ambiguous ZIP member")
            seen.add(normalized)
            mode = (item.external_attr >> 16) & 0xFFFF
            if stat.S_ISLNK(mode) or (stat.S_IFMT(mode) and not (stat.S_ISREG(mode) or stat.S_ISDIR(mode))):
                raise ValueError("non-regular ZIP member")
            if item.flag_bits & 1:
                raise ValueError("encrypted ZIP member unsupported")
            if item.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
                raise ValueError("unsupported ZIP compression")
            if item.is_dir():
                if item.file_size:
                    raise ValueError("ZIP directory contains data")
                continue
            if item.file_size > MAX_FILE or (item.file_size and
                    (not item.compress_size or item.file_size > item.compress_size * MAX_RATIO)):
                raise ValueError("ZIP expansion limit")
            total += item.file_size
            if total > MAX_TOTAL + MAX_MANIFEST:
                raise ValueError("ZIP total uncompressed size limit")
            files[item.filename] = item
        candidates = [name for name in files if name == MANIFEST or
                      (len(path_parts(name)) == 2 and name.endswith("/" + MANIFEST))]
        if len(candidates) != 1:
            raise ValueError("ZIP must contain one top-level or singly wrapped evidence manifest")
        prefix = candidates[0][:-len(MANIFEST)]
        for name, item in files.items():
            if not name.startswith(prefix):
                raise ValueError("unindexed file outside ZIP bundle root")
            self.members[name[len(prefix):]] = item

    @contextlib.contextmanager
    def open(self, name):
        path_parts(name)
        if name not in self.members:
            raise ValueError("missing bundle member: " + name)
        if self.zip:
            with self.zip.open(self.members[name]) as stream:
                yield stream, self.members[name].file_size
        else:
            with open_relative(self.path, name) as (stream, info):
                if snapshot(info) != self.members[name]:
                    raise ValueError("bundle member replaced since inventory")
                yield stream, info.st_size

    def read_small(self, name, limit=MAX_MANIFEST):
        with self.open(name) as (stream, size):
            if size > limit:
                raise ValueError("small-input size limit")
            data = stream.read(limit + 1)
            if len(data) != size or len(data) > limit:
                raise ValueError("member size changed")
            return data

    def check_unchanged(self):
        if self.zip:
            if snapshot(fd_stat(self.zip_stream.fileno())) != self.zip_snapshot or snapshot(path_stat(self.path)) != self.zip_snapshot:
                raise ValueError("ZIP changed during verification")
        elif self._directory_members() != self.initial_members:
            raise ValueError("bundle changed during verification")

    def close(self):
        if self.zip:
            self.zip.close()
        if self.zip_stream:
            self.zip_stream.close()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


def validate_manifest(value):
    if (not isinstance(value, dict) or value.get("schema") != SCHEMA or
            value.get("physicalKeyConfirmed") is not False or
            value.get("integrityScope") != "local_snapshot_sha256" or
            value.get("associationPolicy") != "independent_sources_no_automatic_device_or_session_association"):
        raise ValueError("invalid evidence manifest contract")
    created = value.get("createdEpoch")
    if not finite_number(created) or created < 0:
        raise ValueError("invalid manifest timestamp")
    if (type(value.get("omittedRecords")) is not int or value["omittedRecords"] < 0 or
            type(value.get("inventoryKnownRecords")) is not int or value["inventoryKnownRecords"] < 0 or
            type(value.get("omittedRecordsIsLowerBound")) is not bool or
            not isinstance(value.get("warnings"), list) or len(value["warnings"]) > 256 or
            not all(isinstance(w, str) and len(w) <= 8192 for w in value["warnings"])):
        raise ValueError("invalid manifest inventory accounting")
    entries = value.get("entries")
    if not isinstance(entries, list) or not 1 <= len(entries) <= MAX_ENTRIES:
        raise ValueError("manifest entry count limit")
    seen = set(); total = 0
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("invalid manifest entry")
        name, original = entry.get("relativePath"), entry.get("originalRelativePath")
        normalized = canonical_name(name)
        parts = path_parts(original)
        if (normalized in seen or name != "evidence/" + original or
                entry.get("source") not in SOURCES or entry["source"] != parts[0] or
                type(entry.get("bytes")) is not int or not 0 <= entry["bytes"] <= MAX_FILE or
                not isinstance(entry.get("sha256"), str) or not SHA.fullmatch(entry["sha256"]) or
                type(entry.get("incomplete")) is not bool or
                not isinstance(entry.get("parseStatus"), str) or len(entry["parseStatus"]) > 80 or
                not isinstance(entry.get("category"), str) or len(entry["category"]) > 80):
            raise ValueError("invalid manifest entry fields")
        if entry["source"] == "NineBotTraceGATT" and entry["category"] == "gatt":
            raise ValueError("legacy GATT source cannot claim modern GATT semantics")
        seen.add(normalized)
        total += entry["bytes"]
        if total > MAX_TOTAL:
            raise ValueError("declared export total limit")
        for field in ("eventCount", "omittedEvents"):
            if entry.get(field) is not None and (type(entry[field]) is not int or not 0 <= entry[field] <= 2**53 - 1):
                raise ValueError("invalid optional record count")
        for field in ("modifiedEpoch", "startEpoch", "endEpoch"):
            if entry.get(field) is not None and not finite_number(entry[field]):
                raise ValueError("invalid entry timestamp")
        if entry.get("eventCount") is not None and (not isinstance(entry.get("countBasis"), str) or not 1 <= len(entry["countBasis"]) <= 80):
            raise ValueError("count without a count basis")
    return entries


def _hash(reader, name, expected, destination=None):
    digest = hashlib.sha256(); total = 0
    with reader.open(name) as (stream, size):
        if size != expected["bytes"]:
            raise ValueError("member byte count mismatch: " + name)
        while True:
            data = stream.read(CHUNK)
            if not data:
                break
            total += len(data)
            if total > size:
                raise ValueError("member expansion exceeded declared size")
            digest.update(data)
            if destination:
                destination.write(data)
    if total != expected["bytes"] or digest.hexdigest() != expected["sha256"]:
        raise ValueError("member SHA-256 or size mismatch: " + name)


def analyze_bundle(path, analyze_return_lab=False, analyze_gatt=False):
    with BundleReader(path) as reader:
        manifest_bytes = reader.read_small(MANIFEST)
        manifest = strict_json(manifest_bytes)
        entries = validate_manifest(manifest)
        by_path = {e["relativePath"]: e for e in entries}
        if set(reader.members) != set(by_path) | {MANIFEST}:
            raise ValueError("bundle contains missing or unindexed files")
        for entry in entries:
            _hash(reader, entry["relativePath"], entry)
        reader.check_unchanged()
        stats = {}
        for entry in entries:
            row = stats.setdefault(entry["source"], dict(records=0, bytes=0, incompleteRecords=0,
                unknownCountRecords=0, knownCountRecords=0, countsByBasis={}, parseStatuses={}))
            row["records"] += 1; row["bytes"] += entry["bytes"]
            row["incompleteRecords"] += int(entry["incomplete"])
            status = entry["parseStatus"]
            row["parseStatuses"][status] = row["parseStatuses"].get(status, 0) + 1
            if entry.get("eventCount") is None:
                row["unknownCountRecords"] += 1
            else:
                row["knownCountRecords"] += 1
                basis = entry["countBasis"]
                row["countsByBasis"][basis] = row["countsByBasis"].get(basis, 0) + entry["eventCount"]
        analyses = []; warnings = list(manifest["warnings"])
        with tempfile.TemporaryDirectory(prefix="ninebot-evidence-analysis-") as directory:
            for index, entry in enumerate(entries):
                name = entry["relativePath"]
                if analyze_return_lab and entry["category"] == "returnLab":
                    try:
                        from analyze_return_key import analyze_lab
                        raw = reader.read_small(name)
                        if hashlib.sha256(raw).hexdigest() != entry["sha256"]:
                            raise ValueError("source changed before analysis")
                        result = analyze_lab(strict_json(raw))
                        analyses.append(dict(relativePath=name, analyzer="ReturnKeyLab", status="analyzed", result=result))
                    except (OSError, ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError) as error:
                        analyses.append(dict(relativePath=name, analyzer="ReturnKeyLab", status="rejected", error=str(error)))
                if analyze_gatt and entry["category"] == "gatt":
                    try:
                        from analyze_gatt_observation import analyze_gatt_jsonl, MAX_FILE_BYTES
                        if entry["bytes"] > MAX_FILE_BYTES:
                            raise ValueError("GATT analyzer byte limit; original verified but not analyzed")
                        tmp = Path(directory) / (str(index) + (".jsonl.tmp" if name.endswith(".tmp") else ".jsonl"))
                        with tmp.open("xb") as output:
                            _hash(reader, name, entry, output)
                        sidecar = by_path.get(name + ".sha256.json")
                        if sidecar:
                            if sidecar["bytes"] > 1024**2:
                                raise ValueError("GATT sidecar size limit")
                            with Path(str(tmp) + ".sha256.json").open("xb") as output:
                                _hash(reader, sidecar["relativePath"], sidecar, output)
                        result = analyze_gatt_jsonl(tmp)
                        analyses.append(dict(relativePath=name, analyzer="GATT", status="analyzed", result=result))
                    except (OSError, ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError) as error:
                        analyses.append(dict(relativePath=name, analyzer="GATT", status="rejected", error=str(error)))
        reader.check_unchanged()
        if reader.read_small(MANIFEST) != manifest_bytes:
            raise ValueError("manifest changed during analysis")
        return dict(schema="EvidenceBundleAnalysis-v1", bundleSchema=SCHEMA, verified=True,
                    integrityScope="local_snapshot_sha256", verifiedFiles=len(entries),
                    verifiedBytes=sum(e["bytes"] for e in entries), sources=stats,
                    omittedRecords=manifest["omittedRecords"], omittedRecordsIsLowerBound=manifest["omittedRecordsIsLowerBound"],
                    physicalKeyConfirmed=False, automaticDeviceOrSessionAssociation=False,
                    countSource="catalog_metadata; optional analyzers independently inspect supported selected records",
                    analyses=analyses, warnings=warnings,
                    interpretation="Counts refer to retained records or explicitly labelled parsed prefixes. Missing or unparsed evidence is unknown; zero callbacks does not mean no radio signal. Hash verification does not prove capture completeness or physical-key origin.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path, help="EvidenceBundle directory or ZIP")
    parser.add_argument("--analyze-return-lab", action="store_true")
    parser.add_argument("--analyze-gatt", action="store_true")
    parser.add_argument("--output", type=Path, help="Write JSON report to a new file outside the bundle")
    args = parser.parse_args(argv)
    try:
        if args.output:
            source = args.bundle.resolve(); output = args.output.resolve()
            if output == source or (source.is_dir() and source in output.parents):
                raise ValueError("output must not overwrite or add files to the input bundle")
        result = analyze_bundle(args.bundle, args.analyze_return_lab, args.analyze_gatt)
        encoded = json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False) + "\n"
        if args.output:
            try:
                # Exclusive creation also rejects hard-link aliases and dangling
                # symlinks, which path.resolve() cannot safely distinguish.
                with args.output.open("x", encoding="utf-8") as output:
                    output.write(encoded)
            except FileExistsError as error:
                raise ValueError("output already exists; choose a new path (existing files are never overwritten)") from error
        else:
            print(encoded, end="")
    except (OSError, ValueError, zipfile.BadZipFile, RuntimeError) as error:
        parser.error(str(error))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
