"""B49 metadata round trips and real desktop recorder failure paths.

Synthetic inputs only. These exercise the Python implementation, not iOS APIs.
"""
import json
import copy
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import desktop_diagnostics_companion as comp
import test_b28_operation


class B49CompanionTests(unittest.TestCase):
    def merge(self, value):
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "wizard.json"
            path.write_text(json.dumps(value), encoding="utf-8")
            return comp.merge_multi_source(path, None, None)

    def window(self):
        return dict(offsetSeconds=0, records=20, confirmedHID=2, candidateHID=0,
                    foregroundHID=2, backgroundHID=0, unknownHID=0, boundarySamples=False,
                    listeningHID=1, pausedHID=1, unknownCoverageHID=0)

    def protocol(self):
        return dict(acl=dict(complete=4,reassembled=1,fragmentStarts=1,continuations=1,
                             discarded=0,malformed=0,limitDrops=0,pending=0),
            hidSamples=[dict(recordIndex=3,sourceAlias=1,channelAlias=1,patternAlias=1,
                confirmed=True,payloadBytes=3,changed=True,relativeSeconds=1.5,
                windows=[dict(offsetSeconds=0,elapsedSeconds=2,captureState="paused")])],
            omittedHIDSamples=1,sourceCount=1,channelCount=1,patternCount=1,
            markChecks=[dict(markIndex=0,offsetSeconds=0,matchedReports=1,nearestDeltaSeconds=.2,
                             sourceAliases=[1],omittedSourceAliases=0)])

    def direct(self):
        return dict(structure="validRecords", records=20, fileBytes=1000, bytesInspected=1000,
                    classicHID=dict(confirmed=2,candidates=0), sessionChecks=[self.window()],
                    protocolEvidence=self.protocol())

    def archive(self):
        return dict(structure="archiveChecked", records=None, fileBytes=1000,
                    archiveFormat="zip", archiveMembers=2,
                    archiveHID=dict(members=[dict(records=20,hid=dict(confirmed=2,candidates=0),
                    sessionChecks=[self.window()],protocolEvidence=self.protocol())],unreadable=0))

    def sdk(self):
        filename = "original-00000000-0000-0000-0000-000000000001.nbtsdk"
        return dict(id="00000000-0000-0000-0000-000000000002", filename=filename,
                    sha256="0"*64, bytes=40, importedAtUnix=1000, rawKeyCount=2,
                    powerPercent=80, currentSpeed=1.5, parserSchemaVersion=1,
                    sourceValidation="userProvidedUnverified", recognizedFieldCount=2,
                    unrecognizedFieldCount=0,
                    originalReceipt=dict(filename=filename,bytes=40,sha256="0"*64))

    def capture(self):
        event = dict(sequence=1,elapsedSeconds=1,processedElapsedSeconds=1.2,
                     channel="gameController",sourceID=1,element="button.x",phase="down",value=1)
        release = {**event,"sequence":2,"elapsedSeconds":2,"processedElapsedSeconds":2.2,"phase":"up","value":0}
        return dict(schemaVersion=1,totalEvents=2,omittedEvents=0,events=[event,release],lastEvent=release,
                    sources=[dict(id=1,channel="gameController",elements=["button.x"],availableElements=2,
                        occupiedElements=1,remapped=True,remappings=[dict(physical="button.a",logical="button.x")])],
                    omittedSources=0, intervals=[dict(startSeconds=0,endSeconds=.5,state="paused",reason="baseline"),
                        dict(startSeconds=.5,endSeconds=3,state="listening",reason="active")], omittedIntervals=0)

    def health(self):
        return dict(status="partial_capture",endReason="deadline",durationSeconds=1,
                    totalLinesObserved=12,matchedRelevantLines=10,reconnectAttempts=0,
                    backendExits=0,stallDetections=0,droppedOrUndrainedLines=2,
                    lastReturnCode=None,lastErrorCategory=None,hostClockValid=True,hadGap=True,readerIncomplete=False)

    def test_session_and_protocol_fields_survive_both_import_routes(self):
        direct, archive = self.direct(), self.archive()
        result = self.merge(dict(clockValid=True,timeline=[],logChecks=[direct,archive]))
        self.assertEqual(result["wizardLogChecks"],[direct,archive])
        self.assertEqual(result["rejectedEventCount"],0)
        self.assertTrue(result["metadataCompleteWithinLimits"])
        self.assertEqual(result["sourceIntegrity"]["originalByteVerification"],"notPerformedByMerger")

    def test_invalid_window_counts_and_offsets_are_reported(self):
        for mutation in (lambda w:w.update(offsetSeconds=True),lambda w:w.update(confirmedHID=3),
                         lambda w:w.update(listeningHID=2),lambda w:w.pop("pausedHID")):
            item = self.direct(); mutation(item["sessionChecks"][0])
            result = self.merge(dict(clockValid=True,timeline=[],logChecks=[item]))
            self.assertEqual(result["wizardLogChecks"],[])
            self.assertEqual(result["rejectedEventCount"],1)
            self.assertFalse(result["metadataCompleteWithinLimits"])
        item=self.direct(); item["sessionChecks"]*=2
        self.assertEqual(comp.sanitize_wizard_quality({"logChecks":[item]})[2],1)

    def test_invalid_protocol_counts_aliases_and_mark_data_are_rejected(self):
        for mutation in (lambda p:p.update(omittedHIDSamples=0),lambda p:p["acl"].update(reassembled=5),
                         lambda p:p["hidSamples"][0].update(sourceAlias=2),
                         lambda p:p["hidSamples"][0]["windows"][0].update(elapsedSeconds=900),
                         lambda p:p["markChecks"][0].update(matchedReports=0),
                         lambda p:p["markChecks"][0].update(nearestDeltaSeconds=3),
                         lambda p:p["markChecks"][0].pop("nearestDeltaSeconds"),
                         lambda p:(p["hidSamples"].append(copy.deepcopy(p["hidSamples"][0])),p.update(omittedHIDSamples=0))):
            item=self.archive(); mutation(item["archiveHID"]["members"][0]["protocolEvidence"])
            self.assertEqual(comp.sanitize_wizard_quality({"logChecks":[item]})[2],1)

    def test_partial_log_prefix_cannot_carry_session_associations(self):
        item=self.direct(); item.pop("sessionChecks")
        item.update(structure="limited",bytesInspected=500)
        self.assertEqual(comp.sanitize_wizard_quality({"logChecks":[item]})[2],1)
        item["protocolEvidence"].pop("markChecks")
        self.assertEqual(comp.sanitize_wizard_quality({"logChecks":[item]})[2],1)
        item["protocolEvidence"]["hidSamples"][0].pop("windows")
        self.assertEqual(comp.sanitize_wizard_quality({"logChecks":[item]})[2],0)
        item["protocolEvidence"]["markChecks"]=[]
        self.assertEqual(comp.sanitize_wizard_quality({"logChecks":[item]})[2],1)

    def test_new_mobile_metadata_roundtrip_and_unknown_strings_stay_out(self):
        vehicle=dict(series="MMAX",dashboardSize="5inch",supportsProjection=True,modelNote="MMAX2",firmwareNote="5.1")
        stats=dict(totalCallbacks=3,connectableCount=1,nonConnectableCount=1,unknownConnectableCount=1,
                   localNameHits=1,manufacturerDataHits=2,serviceUUIDHits=1,serviceDataHits=0,rssiMin=-80,rssiMax=-50)
        interface=dict(wifiEn0Present=True,wifiEn0Prefix="192.168.1.x",hotspotBridgePresent=False,activeIPv4Interfaces=["en0"])
        result=self.merge(dict(clockValid=True,timeline=[],vehicleProfile={**vehicle,"unknown":"DO_NOT_EXPORT"},
            bleBroadcastStats=stats,sdkEvidence=[self.sdk()],before=dict(interfaces=interface),unknown="DO_NOT_EXPORT"))
        self.assertEqual(result["wizardVehicleProfile"],vehicle)
        self.assertEqual(result["wizardBLEBroadcastStats"],stats)
        self.assertEqual(result["wizardInterfaceSnapshots"]["before"],interface)
        self.assertEqual(result["wizardSDKEvidence"],[self.sdk()])
        self.assertNotIn("DO_NOT_EXPORT",json.dumps(result))
        self.assertEqual(result["metadataMergeCompleteness"]["ignoredUnknownTopLevelFields"],1)

    def test_invalid_typed_new_fields_cannot_disappear_as_success(self):
        cases=[dict(vehicleProfile=dict(series="mmax")),
               dict(bleBroadcastStats=dict(totalCallbacks=True)),
               dict(before=dict(interfaces=dict(wifiEn0Present=True,hotspotBridgePresent=False,activeIPv4Interfaces=["PRIVATE TEXT"])))]
        for case in cases:
            result=self.merge(dict(clockValid=True,timeline=[],**case))
            self.assertEqual(len(result["metadataFieldErrors"]),1)
            self.assertFalse(result["metadataCompleteWithinLimits"])

    def test_budget_reduction_is_preserved_and_not_full_detail_claim(self):
        budget=dict(protocolSamplesRemoved=400,markChecksRemoved=3,inputEventsRemoved=0,legacyInputEventsRemoved=0,inputSourcesRemoved=0)
        result=self.merge(dict(clockValid=True,timeline=[],metadataBudget=budget))
        self.assertEqual(result["wizardMetadataBudget"],budget)
        self.assertTrue(result["metadataCompleteWithinLimits"])
        self.assertEqual(result["metadataMergeCompleteness"]["detailRetention"],"budgetReduced")
        for invalid in ({k:0 for k in budget},{**budget,"protocolSamplesRemoved":True},{**budget,"markChecksRemoved":-1},
                        {**budget,"inputSourcesRemoved":1_000_000_001}):
            result=self.merge(dict(clockValid=True,timeline=[],metadataBudget=invalid))
            self.assertFalse(result["metadataCompleteWithinLimits"])
            self.assertEqual(result["metadataFieldErrors"],["metadataBudget_invalid"])

    def test_sdk_source_flags_and_receipt_relationships(self):
        for mutation in (lambda s:s.update(powerPercent=True),lambda s:s.update(powerPercent=101),
                         lambda s:s.update(currentSpeed=float("nan")),lambda s:s.update(sourceValidation="official"),
                         lambda s:s.update(recognizedFieldCount=1),lambda s:s["originalReceipt"].update(sha256="1"*64),
                         lambda s:s["originalReceipt"].update(bytes=41),lambda s:s.update(filename="../input.json")):
            item=self.sdk(); mutation(item)
            with self.assertRaises(ValueError): comp.sanitize_sdk_evidence([item])
        old=self.sdk()
        for field in ("parserSchemaVersion","sourceValidation","recognizedFieldCount","unrecognizedFieldCount","originalReceipt"):
            old.pop(field)
        self.assertEqual(comp.sanitize_sdk_evidence([old]),[old])
        self.assertNotIn("sourceValidation",comp.sanitize_sdk_evidence([old])[0])

    def test_public_down_release_sources_and_intervals_roundtrip(self):
        operation=test_b28_operation.OperationB28Tests().sample(); operation["inputCapture"]=self.capture(); operation["controllerAvailability"]="paused"
        result, errors=comp.sanitize_operation_evidence({"operationEvidence":operation})
        self.assertEqual(errors,0)
        self.assertEqual(result["inputCapture"],self.capture())
        self.assertEqual(result["controllerAvailability"],"paused")
        self.assertEqual(result["controllerInputs"],operation["controllerInputs"])

    def test_public_input_rejects_text_bad_sequences_and_false_coverage(self):
        for mutation in (lambda c:c["events"][0].update(element="key.a"),
                         lambda c:c["events"][0].update(sequence=2),
                         lambda c:c["events"][0].update(sourceID=500),
                         lambda c:c["events"][0].update(compatibilityKind="enter"),
                         lambda c:c["intervals"][1].update(startSeconds=.1),
                         lambda c:c["intervals"][0].update(state="listening"),
                         lambda c:c["sources"][0].update(occupiedElements=2)):
            value=self.capture(); mutation(value)
            with self.assertRaises(ValueError): comp.sanitize_input_capture(value)

    def test_bounded_input_detail_keeps_latest_event_and_explicit_omissions(self):
        value=self.capture(); event=value["events"][0]
        value["events"]=[{**event,"sequence":i+1,"elapsedSeconds":i/100,"processedElapsedSeconds":i/100+.01} for i in range(2048)]
        value["sources"]=[{**copy.deepcopy(value["sources"][0]),"id":i+1} for i in range(64)]
        value.update(totalEvents=2050,omittedEvents=2,omittedSources=2,omittedIntervals=1,
                     lastEvent={**event,"sequence":2050,"sourceID":66,"elapsedSeconds":21,"processedElapsedSeconds":21.01})
        result=comp.sanitize_input_capture(value)
        self.assertEqual(len(result["events"]),2048)
        self.assertEqual(result["lastEvent"]["sequence"],2050)
        self.assertEqual(result["lastEvent"]["sourceID"],66)
        self.assertEqual(result["omittedEvents"],2)
        self.assertEqual(result["omittedIntervals"],1)
        value["lastEvent"]["sourceID"]=67
        with self.assertRaises(ValueError): comp.sanitize_input_capture(value)

    def test_late_and_cross_source_entries_keep_times_and_queue_loss(self):
        value=self.capture()
        value["events"][0].update(elapsedSeconds=2,processedElapsedSeconds=1200)
        value["events"][1].update(elapsedSeconds=1,processedElapsedSeconds=1201)
        value["lastEvent"]=copy.deepcopy(value["events"][1])
        value["queueDroppedEvents"]=3
        result=comp.sanitize_input_capture(value)
        self.assertEqual(result,value)
        operation=test_b28_operation.OperationB28Tests().sample();operation["inputCapture"]=value
        merged=self.merge(dict(clockValid=True,timeline=[],operationEvidence=operation))
        self.assertIn("inputCapture_queueDroppedEvents",merged["captureHealth"]["mobile"]["reasons"])
        value["queueDroppedEvents"]=True
        with self.assertRaises(ValueError):comp.sanitize_input_capture(value)

    def test_only_focused_view_delivered_repeats_are_accepted(self):
        capture=self.capture()
        event=dict(sequence=1,elapsedSeconds=1,processedElapsedSeconds=1.1,channel="focusedView",sourceID=1,
                   element="key.upArrow",phase="down",value=1,compatibilityKind="up")
        events=[event,{**event,"sequence":2,"phase":"repeat","elapsedSeconds":1.1,"processedElapsedSeconds":1.2},
                {**event,"sequence":3,"phase":"up","value":0,"elapsedSeconds":1.2,"processedElapsedSeconds":1.3}]
        capture.update(totalEvents=3,events=events,lastEvent=events[-1],sources=[dict(id=1,channel="focusedView",elements=["key.upArrow"],
            availableElements=1,occupiedElements=0,remappings=[])])
        self.assertEqual(comp.sanitize_input_capture(capture),capture)
        for channel in ("gameController","gcKeyboard"):
            invalid={**events[1],"channel":channel}
            with self.assertRaises(ValueError):comp.sanitize_public_input_event(invalid)
        with self.assertRaises(ValueError):comp.sanitize_public_input_event({**events[1],"value":0})

    def test_legacy_absence_is_unknown_not_zero_or_complete_capture(self):
        result=self.merge(dict(clockValid=True,timeline=[]))
        for field in ("wizardVehicleProfile","wizardBLEBroadcastStats","wizardSDKEvidence","wizardInterfaceSnapshots"):
            self.assertNotIn(field,result)
        self.assertEqual(result["captureHealth"]["mobile"]["status"],"unknown")
        old=self.direct()
        old.pop("sessionChecks");old.pop("protocolEvidence")
        self.assertEqual(comp.sanitize_wizard_quality({"logChecks":[old]})[1],[old])

    def test_real_backend_failure_survives_jsonl_merge(self):
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/"live.jsonl"
            live=comp.run_live_session(path,1,max_reconnects=0,command_override=[sys.executable,"-S","-u","-c",
                'import sys; print("bluetoothd synthetic"); sys.exit(7)'])
            result=comp.merge_multi_source(None,path,None)
            self.assertEqual(live["status"],"partial_capture")
            desktop=result["captureHealth"]["desktop"]
            self.assertEqual(desktop["status"],"partial")
            self.assertEqual(desktop["recorderSummary"]["lastReturnCode"],7)
            self.assertIn("backendExited",desktop["reasons"])
            self.assertTrue(result["metadataCompleteWithinLimits"])
            self.assertEqual(result["captureHealth"]["radioCoverage"],"unverified")
            exited=next(e for e in result["timeline"] if e["stage"]=="backend_exited")
            self.assertEqual(exited["returnCode"],7)
            self.assertEqual(exited["attempt"],1)
            report=Path(td)/"merged.json"
            cli=subprocess.run([sys.executable,str(Path(comp.__file__)),"--merge-desktop",str(path),"--report-out",str(report)],
                               capture_output=True,text=True,timeout=10)
            self.assertEqual(cli.returncode,2)
            self.assertEqual(json.loads(report.read_text())["multiSource"]["captureHealth"]["desktop"]["status"],"partial")

    def test_dropped_cancelled_and_absent_final_summaries_stay_distinct(self):
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/"live.jsonl"
            event=dict(epoch=1000,timeBasis="host-receive-clock",source="desktop-session",stage="capture_summary",category="session_health",health=self.health())
            path.write_text(json.dumps(event)+"\n")
            result=comp.merge_multi_source(None,path,None)
            self.assertIn("droppedLines",result["captureHealth"]["desktop"]["reasons"])
            self.assertEqual(result["captureHealth"]["desktop"]["recorderSummary"]["droppedOrUndrainedLines"],2)
            event["health"].update(status="cancelled",endReason="cancelled")
            path.write_text(json.dumps(event)+"\n")
            self.assertEqual(comp.merge_multi_source(None,path,None)["captureHealth"]["desktop"]["status"],"cancelled")
            path.write_text(json.dumps(dict(epoch=1000,timeBasis="host-receive-clock",source="desktop-custom",stage="syslog_match",categories=["wifi"]))+"\n")
            result=comp.merge_multi_source(None,path,None)
            self.assertTrue(result["metadataCompleteWithinLimits"])
            self.assertEqual(result["captureHealth"]["desktop"]["status"],"unknown")
            self.assertIn("finalSummaryMissing",result["captureHealth"]["desktop"]["reasons"])

    def test_completed_summary_cannot_hide_drop_counter_or_duplicate_finish(self):
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/"live.jsonl"
            event=dict(epoch=1000,timeBasis="host-receive-clock",source="desktop-session",stage="capture_summary",category="session_health",health=self.health())
            event["health"]["status"]="completed"
            path.write_text(json.dumps(event)+"\n")
            result=comp.merge_multi_source(None,path,None)
            self.assertFalse(result["metadataCompleteWithinLimits"])
            self.assertEqual(result["rejectedEventCount"],1)
            event["health"]["status"]="partial_capture"
            path.write_text((json.dumps(event)+"\n")*2)
            result=comp.merge_multi_source(None,path,None)
            self.assertFalse(result["metadataCompleteWithinLimits"])
            self.assertIn("multipleFinalSummaries",result["captureHealth"]["desktop"]["reasons"])

    def test_final_health_summary_detects_removed_records(self):
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/"live.jsonl"
            health=self.health()
            health.update(status="completed",totalLinesObserved=2,matchedRelevantLines=2,
                          droppedOrUndrainedLines=0,hadGap=False)
            sample=dict(epoch=1000,timeBasis="host-receive-clock",source="desktop-custom",stage="syslog_match",categories=["wifi"])
            final=dict(epoch=1001,timeBasis="host-receive-clock",source="desktop-session",stage="capture_summary",category="session_health",health=health)
            path.write_text("\n".join(json.dumps(e) for e in (sample,sample,final))+"\n")
            healthy=comp.merge_multi_source(None,path,None)
            self.assertTrue(healthy["sourceIntegrity"]["desktopSummaryMatchesRecords"])
            self.assertEqual(healthy["captureHealth"]["desktop"]["status"],"noLocalGapDetected")
            path.write_text("\n".join(json.dumps(e) for e in (sample,final))+"\n")
            truncated=comp.merge_multi_source(None,path,None)
            self.assertFalse(truncated["metadataCompleteWithinLimits"])
            self.assertIn("desktop_summary_records_mismatch",truncated["inputErrors"])
            self.assertEqual(truncated["captureHealth"]["desktop"]["status"],"partial")


if __name__ == "__main__":
    unittest.main()
