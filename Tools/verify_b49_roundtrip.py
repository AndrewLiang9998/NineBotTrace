#!/usr/bin/env python3
"""Verify the real Swift IntegrationB49Tests export through the desktop pipeline.

Generate a fixture with NBT_FIXTURE_DIRECTORY=/absolute/fresh/directory swift test,
then pass that directory here. Only synthetic test files are required.
"""
import argparse
import json
from pathlib import Path

from desktop_diagnostics_companion import merge_multi_source
from verify_export_manifest import verify


def compare_report(path):
    report = json.loads(path.read_text(encoding="utf-8"))
    merged = merge_multi_source(path, None, None)
    failures = []
    groups = {}
    for source, target in (
        ("logChecks", "wizardLogChecks"),
        ("operationEvidence", "wizardOperationEvidence"),
        ("vehicleProfile", "wizardVehicleProfile"),
        ("bleBroadcastStats", "wizardBLEBroadcastStats"),
        ("sdkEvidence", "wizardSDKEvidence"),
        ("metadataBudget", "wizardMetadataBudget"),
        ("captureBuild", "wizardCaptureBuild"),
        ("buttonOnly", "wizardButtonOnly"),
    ):
        if source in report:
            groups[source] = report[source] == merged.get(target)
            if not groups[source]:
                failures.append(source + "_changed")
        elif target in merged:
            failures.append(source + "_invented")
    for phase in ("before", "after"):
        interfaces = report.get(phase, {}).get("interfaces")
        if interfaces is not None:
            key = phase + ".interfaces"
            groups[key] = interfaces == merged.get("wizardInterfaceSnapshots", {}).get(phase)
            if not groups[key]:
                failures.append(key + "_changed")
    for key in ("inputErrors", "metadataFieldErrors"):
        if merged.get(key):
            failures.append(key)
    if merged.get("rejectedEventCount") != 0:
        failures.append("rejected_events")
    if not groups:
        failures.append("no_supported_metadata")
    retention = merged.get("metadataMergeCompleteness", {}).get("detailRetention")
    if "metadataBudget" in report and retention != "budgetReduced":
        failures.append("budget_reduction_not_reported")
    return {"verified": not failures, "groupsEqual": groups,
            "failures": failures, "detailRetention": retention}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture_directory", type=Path)
    parser.add_argument("--budget-report", type=Path)
    args = parser.parse_args()
    try:
        roundtrip = compare_report(args.fixture_directory / "diagnostic-summary.json")
        required = {"logChecks", "operationEvidence", "vehicleProfile", "bleBroadcastStats",
                    "sdkEvidence", "before.interfaces", "after.interfaces"}
        missing = sorted(required - roundtrip["groupsEqual"].keys())
        if missing:
            roundtrip["failures"].extend("fixture_missing_" + name for name in missing)
            roundtrip["verified"] = False
        originals = verify(args.fixture_directory)
        result = {"roundtrip": roundtrip, "originals": originals}
        passed = roundtrip["verified"] and originals["verified"]
        if args.budget_report:
            result["budgetRoundtrip"] = compare_report(args.budget_report)
            passed = passed and result["budgetRoundtrip"]["verified"]
        result["verified"] = passed
    except (OSError, ValueError, TypeError, KeyError) as error:
        result = {"verified": False, "errorType": type(error).__name__}
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if result["verified"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
