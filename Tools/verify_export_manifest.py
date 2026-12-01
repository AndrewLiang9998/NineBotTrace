#!/usr/bin/env python3
"""Verify explicitly exported local files against the metadata-only export manifest.
No network requests, content parsing, decompression or output of file contents.
"""
import argparse
import hashlib
import json
import os
import re
import stat
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "MultiEndpoint" / "tools"))
from trace_file_identity import path_stat, fd_stat

MAX_FILE = 2 * 1024**3
ORIGINAL = re.compile(r"original-[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\.(?:tar\.gz|tar|pklg|zip|logarchive|json|nbtsdk)\Z")
SHA = re.compile(r"[0-9a-f]{64}\Z")


def regular(path):
    value = path_stat(path)
    if not stat.S_ISREG(value.st_mode) or path.is_symlink():
        raise ValueError("not_regular_file")
    return value


def fingerprint(value):
    return value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns, value.st_ctime_ns


def unique_object(pairs):
    result = {}
    for name, value in pairs:
        if name in result:
            raise ValueError("duplicate_json_key")
        result[name] = value
    return result


def invalid_constant(_value):
    raise ValueError("nonfinite_json_constant")


def managed_names(root):
    return {p.name for p in root.iterdir()
            if ORIGINAL.fullmatch(p.name.lower()) or p.name.casefold() in
            ("diagnostic-summary.json", "integrity-manifest.json")}


def read_manifest_snapshot(root):
    path = root / "integrity-manifest.json"
    before = regular(path)
    if not 0 < before.st_size <= 1_000_000:
        raise ValueError("manifest_size")
    with path.open("rb") as source:
        if fingerprint(fd_stat(source.fileno())) != fingerprint(before):
            raise ValueError("manifest_changed")
        raw = source.read(1_000_001)
        if fingerprint(fd_stat(source.fileno())) != fingerprint(before):
            raise ValueError("manifest_changed")
    if len(raw) != before.st_size or fingerprint(regular(path)) != fingerprint(before):
        raise ValueError("manifest_changed")
    try:
        obj = json.loads(raw, object_pairs_hook=unique_object, parse_constant=invalid_constant)
    except RecursionError as exc:
        raise ValueError("manifest_nesting") from exc
    if not isinstance(obj, dict) or type(obj.get("schemaVersion")) is not int or obj["schemaVersion"] != 1 or obj.get("scope") != "local_pre_export":
        raise ValueError("manifest_schema")
    entries = obj.get("files")
    if not isinstance(entries, list) or not 1 <= len(entries) <= 17:
        raise ValueError("entry_count")
    seen = set()
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("entry_schema")
        name, size, digest = entry.get("fileID"), entry.get("bytes"), entry.get("sha256")
        if (not isinstance(name, str) or not (name == "diagnostic-summary.json" or ORIGINAL.fullmatch(name))
                or name.casefold() in seen or type(size) is not int or not 0 < size <= MAX_FILE
                or (name == "diagnostic-summary.json" and size >= 1_000_000)
                or not isinstance(digest, str) or not SHA.fullmatch(digest) or entry.get("verification") != "verified_local"):
            raise ValueError("entry_invalid")
        seen.add(name.casefold())
    if "diagnostic-summary.json" not in seen:
        raise ValueError("missing_summary_entry")
    return entries, (fingerprint(before), hashlib.sha256(raw).hexdigest())


def read_manifest(root):
    return read_manifest_snapshot(root)[0]


def verify(root):
    root = Path(root)
    entries, manifest_snapshot = read_manifest_snapshot(root)
    initial_names = managed_names(root)
    result = []
    verified_snapshots = {}
    for entry in entries:
        path = root / entry["fileID"]
        try:
            before = regular(path)
            if before.st_size != entry["bytes"]:
                status = "size_mismatch"
            else:
                digest = hashlib.sha256()
                total = 0
                with path.open("rb") as source:
                    if fingerprint(fd_stat(source.fileno())) != fingerprint(before):
                        raise ValueError("file_changed_before_read")
                    while True:
                        part = source.read(1024**2)
                        if not part:
                            break
                        total += len(part)
                        if total > entry["bytes"]:
                            break
                        digest.update(part)
                    open_after = fd_stat(source.fileno())
                after = regular(path)
                if (total != entry["bytes"] or fingerprint(after) != fingerprint(before)
                        or fingerprint(open_after) != fingerprint(before)):
                    status = "changed_during_read"
                elif digest.hexdigest() != entry["sha256"]:
                    status = "sha256_mismatch"
                else:
                    status = "verified"
                    verified_snapshots[entry["fileID"]] = fingerprint(before)
        except FileNotFoundError:
            status = "missing"
        except (OSError, ValueError):
            status = "unreadable_or_not_regular"
        result.append({"fileID": entry["fileID"], "status": status})
    # Warn about managed originals not listed by this export (e.g. a mixed
    # destination folder). Never print unrelated names or inspect their bytes.
    listed = {entry["fileID"] for entry in entries} | {"integrity-manifest.json"}
    # Check managed directory membership at both ends. Case variants and files
    # added or removed during verification cannot be silently accepted.
    # A previously verified file may change while a later file is being read.
    # Recheck its filesystem identity at the end; this is not a guarantee that
    # an external provider will keep files unchanged after verification returns.
    for item in result:
        if item["status"] != "verified":
            continue
        try:
            if fingerprint(regular(root / item["fileID"])) != verified_snapshots[item["fileID"]]:
                item["status"] = "changed_after_read"
        except (OSError, ValueError):
            item["status"] = "changed_after_read"
    try:
        _, final_snapshot = read_manifest_snapshot(root)
        manifest_unchanged = manifest_snapshot == final_snapshot
    except (OSError, ValueError, UnicodeError):
        manifest_unchanged = False
    final_names = managed_names(root)
    unlisted = len(final_names - listed)
    directory_unchanged = initial_names == final_names
    return {"verified": all(e["status"] == "verified" for e in result) and unlisted == 0 and manifest_unchanged and directory_unchanged, "files": result,
            "unlistedManagedFiles": unlisted, "manifestUnchanged": manifest_unchanged, "managedDirectoryUnchanged": directory_unchanged,
            "scope": "local_destination_verification_only"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    try:
        result = verify(args.directory)
    except (OSError, ValueError, UnicodeError):
        print(json.dumps({"verified": False, "status": "invalid_or_unreadable_manifest"}))
        return 2
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if result["verified"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
