#!/usr/bin/env python3
"""Restore a downloaded/checked-out private raw-captures directory, byte for byte.
No network, credentials, vehicle commands or deletion. Output must be a new directory.
"""
import argparse
import base64
import hashlib
import json
import pathlib
import re

def sha(data):
    return hashlib.sha256(data).hexdigest()

def regular(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError("Not a regular local file: "+path.name)

def restore(source, output):
    source, output = pathlib.Path(source), pathlib.Path(output)
    meta = source / "manifest.json"
    regular(meta)
    if meta.stat().st_size > 8 * 1024 * 1024:
        raise ValueError("Manifest too large")
    encoded = meta.read_bytes()
    manifest = json.loads(encoded)
    if manifest.get("schemaVersion") != 1 or manifest.get("encoding") != "base64-chunks-v1":
        raise ValueError("Unsupported manifest")
    if re.fullmatch(r"[a-f0-9]{64}", source.name) and source.name != sha(encoded):
        raise ValueError("Manifest fingerprint does not match directory")
    if not manifest.get("files"):
        raise ValueError("No logs")
    seen = set()
    # Verify all blocks and file hashes before creating output.
    for log in manifest["files"]:
        if not re.fullmatch(r"bluetooth-[0-9]{3}\.pklg", log["name"]) or log["name"] in seen:
            raise ValueError("Invalid or duplicate log name")
        seen.add(log["name"])
        digest, count = hashlib.sha256(), 0
        if not log.get("chunks"):
            raise ValueError("Empty log")
        for chunk in log["chunks"]:
            path = chunk["path"]
            if not re.fullmatch(r"log-[0-9]{3}-part-[0-9]{5}\.b64", path) or path in seen:
                raise ValueError("Invalid or duplicate chunk")
            seen.add(path)
            file = source / path
            regular(file)
            if file.stat().st_size > 800_000:
                raise ValueError("Oversized chunk")
            text = file.read_bytes()
            if sha(text) != chunk["encodedSHA256"]:
                raise ValueError("Encoded hash mismatch: "+path)
            raw = base64.b64decode(text, validate=True)
            if len(raw) != chunk["bytes"] or sha(raw) != chunk["sha256"]:
                raise ValueError("Raw chunk hash mismatch: "+path)
            digest.update(raw)
            count += len(raw)
        if count != log["bytes"] or digest.hexdigest() != log["sha256"]:
            raise ValueError("Whole-log hash mismatch")
    output.mkdir(parents=False, exist_ok=False)
    for log in manifest["files"]:
        digest, count = hashlib.sha256(), 0
        with (output / log["name"]).open("xb") as target:
            for chunk in log["chunks"]:
                text = (source / chunk["path"]).read_bytes()
                raw = base64.b64decode(text, validate=True)
                if sha(text) != chunk["encodedSHA256"] or sha(raw) != chunk["sha256"]:
                    raise ValueError("Source changed while restoring")
                target.write(raw); digest.update(raw); count += len(raw)
        if count != log["bytes"] or digest.hexdigest() != log["sha256"]:
            raise ValueError("Source changed while restoring; partial output retained")
    (output / "manifest.json").write_bytes(encoded)
    return {"files":len(manifest["files"]), "manifestSHA256":sha(encoded),
            "bytes":sum(log["bytes"] for log in manifest["files"])}

if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=pathlib.Path)
    p.add_argument("output", type=pathlib.Path)
    args = p.parse_args()
    print(json.dumps(restore(args.source, args.output), indent=2))
