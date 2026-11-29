#!/usr/bin/env python3
"""Choose an available iPhone matching the selected SDK; never mutate devices."""
import argparse
import json
import re
import sys


def parse_version(value):
    if not isinstance(value, str):
        return None
    match = re.fullmatch(r"([0-9]+)(?:\.([0-9]+))?(?:\.([0-9]+))?", value)
    return tuple(int(part or 0) for part in match.groups()) if match else None


def validate_sdk_pair(device_sdk, simulator_sdk):
    device, simulator = parse_version(device_sdk), parse_version(simulator_sdk)
    if not device or not simulator or min(device[0], simulator[0]) < 17:
        raise ValueError("A full Xcode with iPhoneOS and iOS Simulator SDKs >= 17 is required.")
    if device[:2] != simulator[:2]:
        raise ValueError("iPhoneOS and iOS Simulator SDK major/minor versions must match.")
    return device, simulator


def _candidates(data, sdk, require_type=False):
    expected = parse_version(sdk)
    if not expected or expected[0] < 17 or not isinstance(data, dict):
        return []
    runtimes = data.get("devices")
    if not isinstance(runtimes, dict):
        return []
    candidates = []
    for runtime, devices in runtimes.items():
        if not isinstance(runtime, str) or not isinstance(devices, list):
            continue
        match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-([0-9]+)(?:-([0-9]+))?(?:-([0-9]+))?", runtime)
        if not match:
            continue
        version = tuple(int(part or 0) for part in match.groups())
        if version[:2] != expected[:2]:
            continue
        for device in devices:
            if not isinstance(device, dict) or device.get("isAvailable") is not True:
                continue
            name, udid, kind = device.get("name"), device.get("udid"), device.get("deviceTypeIdentifier")
            has_iphone_type = isinstance(kind, str) and re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\.iPhone[-A-Za-z0-9]+", kind) is not None
            # A valid type also recognizes user-renamed iPhone simulators. A
            # conflicting iPad type must not be accepted because of its name.
            is_iphone = has_iphone_type if kind is not None else isinstance(name, str) and name.startswith("iPhone")
            if require_type and not has_iphone_type:
                continue
            if (not is_iphone or not isinstance(name, str) or not isinstance(udid, str)
                    or re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}", udid) is None):
                continue
            candidates.append((version, name, udid, runtime, kind))
    return candidates


def select(data, sdk):
    candidates = _candidates(data, sdk)
    return max(candidates)[2] if candidates else None


def select_template(data, sdk):
    candidates = _candidates(data, sdk, require_type=True)
    if not candidates:
        return None
    _, _, _, runtime, kind = max(candidates)
    return {"sdkVersion": sdk, "deviceType": kind, "runtime": runtime}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sdk", nargs="?", help="Selected iOS Simulator SDK version")
    parser.add_argument("--template", action="store_true", help="Print a JSON type/runtime template for a new test device")
    parser.add_argument("--validate-sdk", nargs=2, metavar=("IPHONEOS", "SIMULATOR"))
    args = parser.parse_args(argv)
    try:
        if args.validate_sdk:
            if args.sdk or args.template:
                parser.error("--validate-sdk cannot be combined with simulator selection")
            validate_sdk_pair(*args.validate_sdk)
            print("PASS: compatible iPhoneOS and Simulator SDKs >= 17")
            return 0
        if not args.sdk:
            parser.error("the selected Simulator SDK version is required")
        data = json.load(sys.stdin)
        result = select_template(data, args.sdk) if args.template else select(data, args.sdk)
        if result is None:
            raise ValueError("No available iPhone has a runtime matching the selected SDK major/minor. Install that runtime and create one iPhone simulator in Xcode.")
        print(json.dumps(result, indent=2) if args.template else result)
        return 0
    except (ValueError, TypeError) as error:
        print(str(error), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
