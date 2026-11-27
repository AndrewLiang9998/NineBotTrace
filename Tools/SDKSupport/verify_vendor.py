#!/usr/bin/env python3
"""Verify the unmodified upstream SDK bytes; does not build or run the SDK."""
import hashlib
import json
from pathlib import Path
import stat
import sys

COMMIT = "f4be8f3a41bd8cb930a8555eb3faefbef102e232"
BINARY_SHA256 = "6d45189e778ab05192eb70307bd8e9f05e82609f58f7195c87fafdf374de1de2"


def verify(root):
    root = Path(root)
    manifest = json.loads((root / "provenance.json").read_text())
    if manifest.get("schema") != 1 or manifest.get("commit") != COMMIT or manifest.get("version") != "1.1.2":
        raise ValueError("unexpected SDK provenance")
    expected = set()
    for entry in manifest["files"]:
        relative = Path(entry["path"])
        if relative.is_absolute() or ".." in relative.parts or str(relative) in expected:
            raise ValueError("invalid manifest path")
        expected.add(str(relative))
        path = root / relative
        if path.is_symlink() or not stat.S_ISREG(path.stat().st_mode):
            raise ValueError("SDK file is not a regular file: " + str(relative))
        data = path.read_bytes()
        blob = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
        sha256 = hashlib.sha256(data).hexdigest()
        if len(data) != entry["bytes"] or blob != entry["git_blob_sha1"] or sha256 != entry["sha256"]:
            raise ValueError("SDK bytes differ from upstream: " + str(relative))
        if str(relative) == "NBIoTBleKit.framework/NBIoTBleKit" and sha256 != BINARY_SHA256:
            raise ValueError("unexpected SDK binary")
    actual_framework = {str(p.relative_to(root)) for p in (root / "NBIoTBleKit.framework").rglob("*") if p.is_file() or p.is_symlink()}
    expected_framework = {p for p in expected if p.startswith("NBIoTBleKit.framework/")}
    if actual_framework != expected_framework or "LICENSE" not in expected or len(expected) != 20:
        raise ValueError("incomplete SDK distribution")
    return {"sdk": "NBIoTBleKit", "version": "1.1.2", "commit": COMMIT,
            "verified_files": len(expected), "binary_sha256": BINARY_SHA256,
            "built": False, "device_connected": False}


if __name__ == "__main__":
    try:
        print(json.dumps(verify(Path(__file__).resolve().parent / "vendor"), sort_keys=True))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print("FAIL: " + str(exc), file=sys.stderr)
        sys.exit(2)
