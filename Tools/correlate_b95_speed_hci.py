#!/usr/bin/env python3
"""Align a Wireshark/TShark metadata export to a Trace stage on one operator-identified link."""
import argparse
import bisect
import collections
import json
import math
from pathlib import Path

from analyze_b94_speed import analyze

FIELDS = ("frame.number", "frame.time_epoch", "frame.interface_id", "bthci_acl.chandle",
          "bthci_acl.connect_in", "hci_h4.direction", "btl2cap.cid", "btl2cap.psm", "btatt.opcode")
MAX_RECORDS = 3_000_000


def finite(value, low, high):
    return type(value) in (int, float) and low <= value <= high and math.isfinite(value)


def number(cell, upper):
    if cell == "":
        return None
    if len(cell) > 12:
        raise ValueError("invalid numeric metadata")
    value = int(cell, 16 if cell.lower().startswith("0x") else 10)
    if not 0 <= value <= upper:
        raise ValueError("metadata integer out of range")
    return value


def clock_fit(anchors, uncertainty):
    if not isinstance(anchors, list) or not 2 <= len(anchors) <= 128 or not finite(uncertainty, 0, 2):
        raise ValueError("supply 2–128 clock pairs and uncertainty in seconds (0–2)")
    if any(not isinstance(p, list) or len(p) != 2 or not all(finite(x, 0, 5e9) for x in p) for p in anchors):
        raise ValueError("invalid [app uptime, external epoch] pair")
    points = sorted(anchors)
    if any(b[0] <= a[0] or b[1] <= a[1] for a, b in zip(points, points[1:])):
        raise ValueError("clock pair is repeated, reversed or crosses a clock reset")
    t0, e0 = points[0]
    xs = [x-t0 for x, _ in points]
    ys = [y-e0 for _, y in points]
    xbar, ybar = sum(xs)/len(xs), sum(ys)/len(ys)
    denom = sum((x-xbar)**2 for x in xs)
    if xs[-1] < 1 or denom <= 0:
        raise ValueError("insufficient clock baseline")
    slope = sum((x-xbar)*(y-ybar) for x,y in zip(xs,ys))/denom
    offset = ybar - slope*xbar
    residual = max(abs(y-(offset+slope*x)) for x,y in zip(xs,ys))
    if abs(slope-1) > .005 or residual > uncertainty + 1e-6:
        raise ValueError("clock drift or anchor residual exceeds accepted tolerance")
    def epoch(uptime):
        return e0 + offset + (uptime-t0)*slope
    return epoch, (t0, points[-1][0]), residual + uncertainty, (slope-1)*1e6, residual


def index_frames(path, interface, handle, generation):
    if not (finite(interface, 0, 65535) and finite(handle, 0, 4095) and finite(generation, 1, 2**32-1)):
        raise ValueError("invalid interface, ACL handle or connection frame")
    path = Path(path)
    before = path.stat()
    if not path.is_file() or path.is_symlink() or before.st_size > 384*1024**2:
        raise ValueError("invalid metadata file")
    times = collections.defaultdict(list)
    first = last = last_frame = bound_first = bound_last = None
    saw_generation_frame = False
    counters = collections.Counter()
    with path.open("rb") as stream:
        if stream.readline(1025).decode("ascii").strip().split("\t") != list(FIELDS):
            raise ValueError("unexpected TShark field header")
        while line := stream.readline(1025):
            counters["inputRows"] += 1
            if len(line) > 1024 or counters["inputRows"] > MAX_RECORDS:
                raise ValueError("metadata budget exceeded")
            cells = line.rstrip(b"\r\n").decode("ascii").split("\t")
            if len(cells) != len(FIELDS):
                raise ValueError("invalid metadata row")
            frame = number(cells[0], 2**32-1)
            epoch = float(cells[1])
            if not frame or (last_frame is not None and frame <= last_frame) or not finite(epoch, 0, 5e9):
                raise ValueError("invalid capture timeline")
            last_frame = frame
            if number(cells[2], 65535) != interface:
                continue
            if last is not None and epoch < last:
                raise ValueError("external clock stepped backward")
            first = epoch if first is None else first
            last = epoch
            if frame == generation:
                saw_generation_frame = True
            if number(cells[3], 4095) != handle or number(cells[4], 2**32-1) != generation:
                continue
            if frame <= generation:
                raise ValueError("invalid ACL connection generation")
            counters["boundAclRows"] += 1
            bound_first = epoch if bound_first is None else bound_first
            bound_last = epoch
            direction = number(cells[5], 255)
            cid, psm = number(cells[6], 65535), number(cells[7], 65535)
            op = number(cells[8], 255)
            if op is None:
                continue
            if direction not in (0,1):
                counters["unknownDirection"] += 1
                continue
            channel = "ATT" if cid == 4 else "EATT" if cid is not None and cid >= 64 and psm == 39 else None
            if channel is None:
                counters["unknownChannel"] += 1
                continue
            times[(channel, "tx" if direction == 0 else "rx", op)].append(epoch)
    after = path.stat()
    if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise ValueError("metadata file changed while reading")
    counters["generationFramePresent"] = saw_generation_frame
    return times, (bound_first, bound_last), dict(counters)


def correlate(groups, path, binding):
    if not isinstance(binding, dict):
        raise ValueError("binding must be a JSON object")
    for key in ("interface", "handle", "connectFrame"):
        if type(binding.get(key)) is not int:
            raise ValueError("binding requires integer interface, handle and connectFrame")
    link = binding.get("appLink")
    if not isinstance(link, str) or not 1 <= len(link) <= 128:
        raise ValueError("binding requires the app localLink for this connection")
    project, hull, margin, ppm, residual = clock_fit(binding.get("anchors"), binding.get("uncertaintySeconds"))
    index, extent, counts = index_frames(path, binding["interface"], binding["handle"], binding["connectFrame"])
    windows = []
    for group in groups:
        if group.get("localLink") != link:
            continue
        bounds = group.get("windowBoundsUptime")
        status = "available"
        if group.get("windowStatus") != "verified" or not isinstance(bounds, list) or len(bounds) != 2 or not all(finite(x,0,5e9) for x in bounds) or bounds[0] >= bounds[1]:
            status = "unverified_app_window"
        elif not hull[0] <= bounds[0] < bounds[1] <= hull[1]:
            status = "outside_clock_anchors"
        elif not counts.get("boundAclRows") or not counts.get("generationFramePresent"):
            status = "connection_not_observed"
        elif extent[0] is None or project(bounds[0])-margin < extent[0] or project(bounds[1])+margin > extent[1]:
            status = "insufficient_capture_extent"
        observed = inner = None
        if status == "available":
            start, end = map(project, bounds)
            def count(lo, hi):
                out = {}
                for (bearer, direction, op), seq in index.items():
                    n = bisect.bisect_left(seq, hi) - bisect.bisect_left(seq, lo)
                    if n > 0:
                        out[f"{bearer}/{direction}/0x{op:02x}"] = n
                return out
            observed = count(start-margin, end+margin)
            inner = count(start+margin, end-margin) if end-start > 2*margin else {}
        windows.append(dict(stageRunID=group.get("stageRunID"), status=status,
                            candidateObserved=observed, interiorObserved=inner))
    return dict(schema="trace-hci-binding-v1", clockAnchorCount=len(binding["anchors"]),
                fittedDriftPPM=ppm, maxResidualSeconds=residual, marginSeconds=margin,
                bindingBasis="operator_identified_interface_handle_connect_frame_and_app_link",
                rows=counts, windows=windows, vehicleRTT=None,
                note="Counts cover decoded events visible in the supplied log. Capture gaps and vehicle processing time remain unknown.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stream_folder", type=Path)
    parser.add_argument("fields_tsv", type=Path)
    parser.add_argument("binding_json", type=Path)
    args = parser.parse_args()
    try:
        if not args.binding_json.is_file() or args.binding_json.stat().st_size > 65536:
            raise ValueError("invalid binding file")
        result = correlate(analyze(args.stream_folder)["groups"], args.fields_tsv,
                           json.loads(args.binding_json.read_bytes()))
        print(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False))
    except (ValueError, OSError, TypeError, RecursionError) as exc:
        parser.exit(2, f"Correlation rejected: {exc}\n")


if __name__ == "__main__":
    main()
