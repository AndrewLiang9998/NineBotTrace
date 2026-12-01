import hashlib
from itertools import permutations
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from analyze_b95_speed import AnalysisError, PROFILE, analyze
from test_b94_speed_analysis import sample, marker, fixture


def observed(rid, queued, **extra):
    return sample(rid, queued, **dict(dict(wireCounter=rid%65536, wireGeneration=rid//65536,
        associationConfidence="localUnconfirmed",profileID=PROFILE,unit="km/h"), **extra))


def packets(row):
    base = dict(linkID=row["linkID"],requestID=row["id"],register=row["register"],profileID=PROFILE)
    counter = row["wireCounter"]
    # Synthetic bytes model framing, size and the capture counter only.
    wire = [90,165,2] + [0]*10 + [counter//256,counter%256]
    receipt = row["receivedUptime"]
    fragments = [dict(notification=row["id"],offset=0,bytes=wire,receivedUptime=receipt)]
    return [dict(base,direction="tx",event="telemetryRequest",command=1,uptime=row["queuedUptime"],
                 plaintext=[90,165,1,62,1,1,38,2]),
            dict(base,direction="rx",event="telemetryFrame",command=4,uptime=row["receivedUptime"],
                 plaintext=[90,165,2,1,62,4,38,*row["raw"]],wire=wire,fragments=fragments,
                 byteCount=len(wire),firstReceiptUptime=receipt,decodedUptime=receipt+.0001)]


def segmented(folder, streams, part_size):
    entries = []
    seq = 0
    for name, rows in streams:
        count = 0
        part = 0
        file = None
        def close_part():
            file.close()
            entries.append(dict(name=name,file=filename,bytes=size,records=count,invalidLines=0,trailingBytes=0,sha256=h.hexdigest()))
        for row in rows:
            if file is None or count==part_size:
                if file:
                    close_part()
                filename = name + (f".part{part:06d}" if part else "") + ".jsonl"
                file = (folder / filename).open("wb")
                part += 1
                count = size = 0
                h = hashlib.sha256()
            seq += 1
            data = json.dumps(dict(row,_traceSequence=seq),separators=(",",":")).encode()+b"\n"
            file.write(data)
            h.update(data)
            size += len(data)
            count += 1
        if file:
            close_part()
    (folder/"Manifest.json").write_text(json.dumps(dict(schema="SpeedStreams-v3",entries=entries,complete=True,sessionID="fixture")))


class VerifiedAnalysis(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.a, self.b = observed(1,101),observed(2,102)
        self.windows = [marker("Begin",100),marker("End",105)]

    def data(self, rows, timing=None, packet_rows=None):
        timing = self.windows if timing is None else timing
        packet_rows = (p for r in rows for p in packets(r)) if packet_rows is None else packet_rows
        fixture(self.folder, rows, timing, list(packet_rows))
        return analyze(self.folder)

    def manifest(self, fn):
        path = self.folder/"Manifest.json"
        m = json.loads(path.read_text())
        fn(m)
        path.write_text(json.dumps(m))

    def test_conflict_permutations_yield_identical_complete_report(self):
        alternate = dict(self.a,value=30,raw=[44,1])
        rows = [self.a,alternate,self.b]
        all_reports=[self.data(list(p),packet_rows=packets(self.b)) for p in permutations(rows)]
        self.assertTrue(all(r==all_reports[0] for r in all_reports))
        g=all_reports[0]["groups"][0]
        self.assertEqual((g["conflictRequestIDs"],g["accepted"],g["valueChanges"]),(1,1,0))

    def test_conflict_resolved_by_unique_receipt_and_value_and_duplicate_merges(self):
        alternate = dict(self.a,value=30,raw=[44,1])
        g=self.data([self.a,alternate,alternate,self.b],packet_rows=packets(alternate)+packets(self.b))["groups"][0]
        self.assertEqual((g["requests"],g["accepted"],g["rawResolvedConflicts"],g["duplicateRequestRecords"],g["valueChanges"]),(2,2,1,1,1))

    def test_conflicts_across_stages_always_remain_unassigned(self):
        duplicate = dict(self.a,stageRunID="Z")
        result=self.data([self.a,duplicate],packet_rows=packets(self.a))
        self.assertEqual((result["uniqueRequestIDs"],result["rawResolvedConflicts"]),(1,0))
        self.assertEqual(sum(g["accepted"] for g in result["groups"]),0)

    def test_mismatched_bytes_do_not_enter_any_strict_rate(self):
        p=packets(self.a);p[-1]["plaintext"][-2:]=[44,1]
        g=self.data([self.a],packet_rows=p)["groups"][0]
        self.assertEqual((g["semanticValid"],g["rawCorroborated"],g["strictlyEligible"],g["fullWindowReplyHz"]),(1,0,0,0))
        self.assertIsNone(g["lastWriteToReplyMS"]["p95"])

    def test_plain_rx_with_conflicting_or_missing_wire_fragments_is_not_strict(self):
        for mutate in [lambda p:p.update(fragments=[]),lambda p:p.update(decodedUptime=0),
                       lambda p:p["fragments"][0].update(bytes=[0]),lambda p:p.update(wire=None)]:
            p=packets(self.a)
            mutate(p[1])
            g=self.data([self.a],packet_rows=p)["groups"][0]
            self.assertEqual((g["rawCorroborated"],g["accepted"]),(1,0))

    def test_unbound_profile_preserves_lower_tiers_only(self):
        for profile in (None,"ninebot-legacy-uart-v2v3-candidate"):
            row=dict(self.a)
            p=packets(row)
            for evidence in [row,*p]:
                if profile is None:
                    del evidence["profileID"]
                else:
                    evidence["profileID"]=profile
            g=self.data([row],packet_rows=p)["groups"][0]
            self.assertEqual((g["semanticValid"],g["rawCorroborated"],g["accepted"]),(1,1,0))
            self.assertEqual(g["outcomes"]["missingVerifiedProfile"],1)

    def test_notification_byte_ranges_and_receipt_clock(self):
        a,b=self.a,observed(2,101)
        for offset,clock_shift,expected in [(0,0,0),(15,0,2),(15,1,0)]:
            b=dict(b,receivedUptime=a["receivedUptime"]+clock_shift)
            pa,pb=packets(a),packets(b)
            pb[-1]["fragments"][0].update(notification=1,offset=offset)
            g=self.data([a,b],packet_rows=pa+pb)["groups"][0]
            self.assertEqual(g["rawCorroborated"],expected)
            if expected==0:
                self.assertEqual(g["outcomes"]["conflictingNotificationOrigin"],2)

    def test_global_sequences_checked_across_selected_files_and_legacy_single_segments(self):
        for schema in ("SpeedStreams-v2","SpeedStreams-v3"):
            r=dict(self.a,_traceSequence=1)
            markers=[dict(m,_traceSequence=i+1) for i,m in enumerate(self.windows)]
            fixture(self.folder,[r],markers,None)
            self.manifest(lambda m:m.update(schema=schema))
            with self.assertRaisesRegex(AnalysisError,"reused_sequence"):
                analyze(self.folder)
        fixture(self.folder,[dict(self.a,_traceSequence=1)],self.windows,None)
        with self.assertRaisesRegex(AnalysisError,"inconsistent_sequence_presence"):
            analyze(self.folder)

    def test_rx_alone_cannot_prove_submission_or_host_rtt(self):
        g=self.data([self.a],packet_rows=packets(self.a)[1:])["groups"][0]
        self.assertEqual((g["semanticValid"],g["rawCorroborated"],g["strictlyEligible"]),(1,1,0))

    def test_wrong_direction_profile_timestamp_and_repeated_packets(self):
        for mutate in [lambda p:p[-1].update(direction="tx"),lambda p:p[-1].update(profileID="unknown"),
                       lambda p:p[-1].update(uptime=p[-1]["uptime"]+.0009),lambda p:p.extend(p[-1:])]:
            p=packets(self.a)
            mutate(p)
            self.assertEqual(self.data([self.a],packet_rows=p)["groups"][0]["rawCorroborated"],0)
        for change in [dict(unit="mph"),dict(profileID="unknown"),dict(register=38.0),dict(id=0)]:
            out=self.data([dict(self.a,**change)],packet_rows=packets(self.a))
            self.assertEqual(sum(g["accepted"] for g in out["groups"]),0)

    def test_overlapping_shared_link_windows_and_boundary_touch(self):
        windows=self.windows+[marker("Begin",104,"W2"),marker("End",106,"W2"),marker("Begin",106,"W3"),marker("End",107,"W3")]
        out=self.data([self.a],windows)
        self.assertEqual([g["windowStatus"] for g in out["groups"]],["overlapping","overlapping","verified"])
        self.assertEqual(out["groups"][0]["strictlyEligible"],0)
        self.assertIsNone(out["groups"][1]["fullWindowReplyHz"])

    def test_independent_links_can_overlap_and_zero_attempts_report_window_gap(self):
        other = [dict(marker(e,t,"W2"),linkID="L2") for e,t in [("Begin",102),("End",104)]]
        a,b=self.data([self.a],self.windows+other)["groups"]
        self.assertEqual((a["windowStatus"],b["windowStatus"] ),("verified","verified"))
        self.assertEqual((b["requests"],b["longestNoReplySeconds"]),(0,2))

    def test_interrupted_window_and_clock_outlier_exclude_strict_metrics(self):
        for timing in [[self.windows[0],dict(self.windows[1],outcome="interrupted")],
                       [marker("Begin",102),marker("End",105)], [self.windows[0], self.windows[0], self.windows[1]]]:
            group=self.data([self.a],timing)["groups"][0]
            self.assertEqual(group["strictlyEligible"],0)
            self.assertIsNone(group["windowBoundsUptime"])

    def test_tied_receipts_with_disagreeing_values_publish_no_change_rate(self):
        c=observed(3,102,raw=[44,1],value=30)
        groups=[self.data(rs)["groups"][0] for rs in ([self.a,self.b,c],[c,self.b,self.a])]
        self.assertEqual(groups[0],groups[1])
        self.assertEqual(groups[0]["strictlyEligible"],1)
        self.assertEqual(groups[0]["outcomes"]["overlappingInFlightRequests"],2)
        g=groups[0]["semanticObservations"]
        self.assertEqual((g["receiptEvents"],g["distinctReceiptTimes"],g["batchedReceiptTimes"],g["eventsAtBatchedTimes"]),(3,2,1,2))
        self.assertIsNone(g["observedValueChangeHz"])
        self.assertIsNone(g["valueChanges"])

    def test_modular_counter_scope_and_wrap(self):
        other=dict(self.b,wireCounter=self.a["wireCounter"])
        g=self.data([self.a,other])["groups"][0]
        self.assertEqual(g["accepted"],0)
        g=self.data([self.a,dict(other,wireGeneration=1)])["groups"][0]
        self.assertEqual((g["accepted"],g["outcomes"]["counterSequenceInconsistent"]),(0,2))
        g=self.data([dict(self.a,wireCounter=65535),dict(other,wireCounter=0,wireGeneration=1)])["groups"][0]
        self.assertEqual(g["accepted"],2)

    def test_recovered_counts_do_not_imply_complete_durability(self):
        self.data([self.a])
        def metrics(m):
            m["metrics"]=dict(accepted=5,durable=5,dropped=0,durableCounts={"VehicleSpeed":1,"VehicleBLEPackets":2,"BluetoothTiming":2})
        self.manifest(metrics)
        self.assertEqual(analyze(self.folder)["durabilityRatio"],1)
        self.manifest(lambda m:m.update(recovered=True))
        out=analyze(self.folder)
        self.assertIsNone(out["durabilityRatio"])
        self.assertIsNone(out["confirmedDropped"])
        self.assertTrue(out["unknownLoss"])
        self.assertEqual(out["recoveredRecords"],5)
        self.manifest(lambda m:(m.update(recovered=False),m["metrics"].update(lastError="recovered_after_interruption_unwritten_queue_unknown",dropped=1)))
        self.assertIsNone(analyze(self.folder)["durabilityRatio"])

    def test_json_container_types_and_cli_error_category(self):
        for bad in [[],None,1,{"schema":"SpeedStreams-v2","entries":[None]}]:
            (self.folder/"Manifest.json").write_text(json.dumps(bad))
            with self.assertRaises(AnalysisError):
                analyze(self.folder)
        (self.folder/"Manifest.json").write_text("[]")
        p=subprocess.run([sys.executable,str(Path(__file__).with_name("analyze_b95_speed.py")),str(self.folder)],capture_output=True,text=True)
        self.assertEqual(p.returncode,2)
        self.assertEqual(json.loads(p.stderr)["error"],"manifest_schema")
        self.data([self.a])
        self.manifest(lambda m:m.update(metrics={"accepted":False}))
        with self.assertRaisesRegex(AnalysisError,"metrics_accepted"):
            analyze(self.folder)

    def test_malformed_line_budget_includes_rejected_rows(self):
        fixture(self.folder,[],(),None)
        data=b"x\n"*4
        (self.folder/"VehicleSpeed.jsonl").write_bytes(data)
        self.manifest(lambda m:m["entries"][0].update(bytes=len(data),sha256=hashlib.sha256(data).hexdigest()))
        with patch("analyze_b95_speed.MAX_RECORDS",3), self.assertRaisesRegex(AnalysisError,"stream_limit"):
            analyze(self.folder)

    def test_segmented_reader_verifies_each_segment_and_rejects_gap(self):
        rows=[self.a,self.b]
        segmented(self.folder,[("VehicleSpeed",rows),("BluetoothTiming",self.windows),
                               ("VehicleBLEPackets",[p for row in rows for p in packets(row)])],1)
        self.assertEqual(analyze(self.folder)["groups"][0]["strictlyEligible"],2)
        f=self.folder/"VehicleSpeed.part000001.jsonl"
        original=f.read_bytes()
        f.write_bytes(original.replace(b'"value":20',b'"value":30'))
        with self.assertRaisesRegex(AnalysisError,"stream_integrity"):
            analyze(self.folder)
        f.write_bytes(original)
        self.manifest(lambda m:m["entries"][1].update(file="VehicleSpeed.part000002.jsonl"))
        with self.assertRaisesRegex(AnalysisError,"segment_gap"):
            analyze(self.folder)
