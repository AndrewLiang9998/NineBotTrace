#!/usr/bin/env python3
"""Select a usable iOS 27 iPhone simulator from simctl JSON; no device access."""
import json
import re
import sys

def select(data, sdk=None):
    candidates = []
    expected_minor = None
    if sdk is not None:
        match = re.fullmatch(r"27(?:\.(\d+))?(?:\.\d+)?", sdk)
        if not match:
            return None
        expected_minor = int(match.group(1) or 0)
    for runtime, devices in data.get("devices", {}).items():
        match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-27(?:-(\d+))?(?:-(\d+))?", runtime)
        if not match or not isinstance(devices, list):
            continue
        version = tuple(int(part or 0) for part in match.groups())
        if expected_minor is not None and version[0] != expected_minor:
            continue
        for device in devices:
            if not isinstance(device, dict):
                continue
            udid = device.get("udid")
            if (device.get("isAvailable") is True and isinstance(device.get("name"), str)
                    and device["name"].startswith("iPhone") and isinstance(udid, str)
                    and re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}", udid)):
                candidates.append((version, device["name"], udid))
    return max(candidates)[2] if candidates else None

if __name__ == "__main__":
    result = select(json.load(sys.stdin), sys.argv[1] if len(sys.argv) > 1 else None)
    if not result:
        sys.exit("No matching available iOS 27 iPhone simulator; do not count older runtime as iOS 27 validation.")
    print(result)
