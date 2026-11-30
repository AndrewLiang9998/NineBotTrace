#!/usr/bin/env python3
from source_layout import app_source
import json, plistlib, struct, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import desktop_diagnostics_companion as comp

ROOT = Path(__file__).resolve().parents[1]

class TestV083Diagnostics(unittest.TestCase):
    def test_optional_game_controller_configuration(self):
        p = plistlib.loads((ROOT / "App/Info.plist").read_bytes())
        self.assertIs(p["GCSupportsControllerUserInteraction"], True)
        self.assertEqual(p["GCSupportedGameControllers"], [
            {"ProfileName": "ExtendedGamepad"},
            {"ProfileName": "MicroGamepad"},
            {"ProfileName": "DirectionalGamepad"},
        ])
        self.assertNotIn("GCRequiresControllerUserInteraction", p)
        self.assertNotIn("game-controller", p.get("UIRequiredDeviceCapabilities", []))

    def test_version_consistency(self):
        p = plistlib.loads((ROOT / "App/Info.plist").read_bytes())
        version, build = p["CFBundleShortVersionString"], p["CFBundleVersion"]
        self.assertRegex(version, r"^[0-9]+\.[0-9]+\.[0-9]+$")
        self.assertRegex(build, r"^[1-9][0-9]*$")
        for doc in ("README.md", "MMAX2_手机采集与Mac分析.md"):
            self.assertIn(f"{version} / Build {build}", (ROOT / doc).read_text(encoding="utf-8"))
        from verify_app_product import archive_name
        self.assertEqual(archive_name(), f"NineBotTrace-{version}-B{build}-unsigned.ipa")
        self.assertIn("bash Tools/verify_macos_release.sh", (ROOT / ".github/workflows/build.yml").read_text(encoding="utf-8"))

    def test_home_simplification_and_network_identity_and_passive_default(self):
        src = app_source() + (ROOT / "Core/WizardEvidence.swift").read_text(encoding="utf-8")
        self.assertIn("按键与媒体", src)
        self.assertIn("CaptureStudioView()", src)
        self.assertIn("旧版按键时间线", src)
        self.assertIn("高级工具", src)
        self.assertIn("home.tools", src)
        self.assertIn("enum NetworkIdentityStatus", src)
        self.assertIn("当前网络身份未知", src)
        self.assertEqual(src.count("NWConnection("), 1)
        self.assertIn("home.pklgFilter",src)
        self.assertIn("home.lanProbe",src)
        self.assertIn("ExperimentalEndpoint.permits",src)
        self.assertNotIn("conn.send(",src)
        self.assertNotIn("NWBrowser(", src)
        self.assertIn(".suspectedDashboard", src)
        self.assertIn("closeSheet(item.id)", src)
        self.assertNotIn("scanCommonSubnetHosts", src)
        # Survey history reads bounded app-owned JSON on its utility queue;
        # the interactive capture/import paths still must not read whole files.
        radio = (ROOT / "App/BluetoothSurveyProbe.swift").read_text(encoding="utf-8")
        self.assertNotIn("Data(contentsOf: url)", src.replace(radio, ""))
        self.assertIn("bytes <= fileLimit", radio)
        self.assertIn('DispatchQueue(label: "ninebottrace.radio-survey.files", qos: .utility)', radio)

    def test_live_session_backend_immediate_failure_not_completed(self):
        with tempfile.TemporaryDirectory() as td:
            out = Path(td) / "fail.jsonl"
            res = comp.run_live_session(
                out,
                duration_s=1.0,
                max_reconnects=1,
                command_override=[sys.executable, "-S", "-c", "import sys; sys.stderr.write('permission denied'); sys.exit(1)"],
            )
            self.assertEqual(res["status"], "backend_failed")
            self.assertEqual(res["totalLinesObserved"], 0)
            self.assertEqual(res["lastErrorCategory"], "permission_or_trust_required")

    def test_live_session_no_relevant_data_and_allowlist_output(self):
        with tempfile.TemporaryDirectory() as td:
            out1 = Path(td) / "irrelevant.jsonl"
            res1 = comp.run_live_session(
                out1,
                duration_s=0.6,
                max_reconnects=0,
                command_override=[sys.executable, "-S", "-c", "print('unrelated springboard tick')"],
            )
            self.assertEqual(res1["status"], "no_relevant_data")
            self.assertEqual(res1["matchedRelevantLines"], 0)

            out2 = Path(td) / "matched.jsonl"
            res2 = comp.run_live_session(
                out2,
                duration_s=0.6,
                max_reconnects=0,
                command_override=[sys.executable, "-S", "-c", "print('bluetoothd secret_token=TOPSECRET123 ip=192.168.1.44')"],
            )
            self.assertEqual(res2["status"], "partial_capture")
            self.assertEqual(res2["matchedRelevantLines"], 1)
            raw_written = out2.read_text(encoding="utf-8")
            self.assertNotIn("TOPSECRET123", raw_written)
            self.assertNotIn("192.168.1.44", raw_written)

    def test_pklg_four_corruption_cases(self):
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            f_empty = d / "empty.pklg"; f_empty.write_bytes(b"")
            self.assertEqual(comp.stream_pklg_summary(f_empty)["integrityStatus"], "empty_file")

            f_hdr = d / "bad_hdr.pklg"; f_hdr.write_bytes(b"\x00\x00\x00\x10\x01\x02")
            self.assertEqual(comp.stream_pklg_summary(f_hdr)["integrityStatus"], "truncated_header")

            f_len = d / "bad_len.pklg"; f_len.write_bytes(struct.pack(">IQB", 3, 0, 0x02))
            self.assertEqual(comp.stream_pklg_summary(f_len)["integrityStatus"], "invalid_record_length")

            f_pay = d / "bad_payload.pklg"; f_pay.write_bytes(struct.pack(">IQB", 29, 0, 0x02) + b"\x01\x02\x03\x04\x05")
            self.assertEqual(comp.stream_pklg_summary(f_pay)["integrityStatus"], "truncated_payload")

    def test_three_source_unified_timeline_includes_pklg_events(self):
        def make_rec(ts_sec, ptype, val):
            l2cap_len = 3 + len(val)
            acl = struct.pack("<HHHHBH", 0x0040, 4 + l2cap_len, l2cap_len, 0x0004, 0x12, 0x0015) + val
            rec_len = 9 + len(acl)
            return struct.pack(">IIIB", rec_len, ts_sec, 500000, ptype) + acl
        raw = make_rec(100, 0x02, b"\x5a\xa5\x01\x02\x03") + make_rec(101, 0x03, b"\x01\x02\x03\x04")
        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            p = d / "valid.pklg"; p.write_bytes(raw)
            w = d / "wizard.json"; w.write_text(json.dumps({"timeline": [{"epochSeconds": 100.0, "stage": "step1.start"}]}))
            dl = d / "desktop.jsonl"; dl.write_text(json.dumps({"epoch": 100.8, "timeBasis": "host-receive-clock", "source": "desktop-pymobiledevice3", "stage": "syslog_match", "categories": ["ble_daemon"], "byteLength": 42}) + "\n")
            merged = comp.merge_multi_source(w, dl, p)
            self.assertEqual(merged["sourcesPresent"], ["mobile-wizard", "desktop-syslog", "packetlogger-pklg"])
            self.assertEqual(merged["mergedTimelineCount"], 4)
            self.assertEqual([e["source"] for e in merged["timeline"]], ["mobile-wizard", "desktop-pymobiledevice3", "packetlogger-pklg", "packetlogger-pklg"])
            self.assertEqual(merged["timeline"][2]["timeBasis"], "hci-record-timestamp")
            self.assertEqual(merged["clockAlignment"], "unverified_separate_time_bases")

    def test_live_stall_partial(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/"stall.jsonl"
            r=comp.run_live_session(p,.65,stall_s=.15,max_reconnects=0,command_override=[sys.executable,"-S","-u","-c","import time; print('wifi ready'); time.sleep(2)"])
            self.assertEqual(r["status"],"partial_capture")
            self.assertGreaterEqual(r["stallDetections"],1)
            self.assertEqual(r["matchedRelevantLines"],1)

    def test_live_healthy_duration(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/"healthy.jsonl"
            r=comp.run_live_session(p,.75,stall_s=.4,max_reconnects=0,command_override=[sys.executable,"-S","-u","-c","import time; [ (print('wifi ready'),time.sleep(.08)) for _ in range(30)]"])
            self.assertEqual(r["status"],"completed",r)
            self.assertGreater(r["matchedRelevantLines"],1)

    def test_live_nonzero_after_data(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/"failure.jsonl"
            r=comp.run_live_session(p,.6,max_reconnects=0,command_override=[sys.executable,"-S","-u","-c","import sys; print('wifi ready'); sys.stderr.write('permission denied'); sys.exit(3)"])
            self.assertEqual(r["status"],"partial_capture")
            self.assertEqual(r["lastReturnCode"],3)

    def test_live_no_overwrite(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/"prior.jsonl"; p.write_text("previous")
            with self.assertRaises(FileExistsError):
                comp.run_live_session(p,.2,command_override=[sys.executable,"-S","-c","pass"])
            self.assertEqual(p.read_text(),"previous")

    def test_merge_501_and_explicit_limit(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/"w.json";p.write_text(json.dumps({"clockValid":True,"timeline":[{"epochSeconds":100+i,"stage":"baselineStart"} for i in range(501)]}))
            r=comp.merge_multi_source(p,None,None)
            self.assertEqual(len(r["timeline"]),501);self.assertEqual(r["omittedTimelineCount"],0)
            r=comp.merge_multi_source(p,None,None,max_events=500)
            self.assertEqual(r["mergedTimelineCount"],501);self.assertEqual(r["emittedTimelineCount"],500);self.assertEqual(r["omittedTimelineCount"],1)

    def test_merge_missing_timestamps_and_untrusted_strings(self):
        with tempfile.TemporaryDirectory() as td:
            d=Path(td);w=d/"wizard.json";p=d/"desktop.jsonl"
            w.write_text(json.dumps({"clockValid":False,"timeline":[{"stage":"baselineStart","detail":"PRIVATE_DATA"},{"stage":"PRIVATE_DATA","epochSeconds":100}]}))
            good={"source":"desktop-session","stage":"log_stall_detected","timeBasis":"host-receive-clock","category":"session_health","epoch":False,"secret":"PRIVATE_DATA"}
            p.write_text("\n".join(json.dumps(x) for x in [good,{**good,"category":"PRIVATE_DATA"},{**good,"source":"PRIVATE_DATA"},{**good,"timeBasis":"PRIVATE_DATA"}])+"\n{bad json}\n")
            r=comp.merge_multi_source(w,p,None)
            self.assertEqual(r["rejectedEventCount"],5)
            self.assertEqual(r["untimedEventCount"],2)
            self.assertEqual([x["epoch"] for x in r["timeline"]],[None,None])
            self.assertNotIn("PRIVATE_DATA",json.dumps(r))
            self.assertFalse(r["wizardClockValid"])

    def test_merge_preserves_source_omission_and_missing_inputs(self):
        with tempfile.TemporaryDirectory() as td:
            d=Path(td);w=d/"w.json"
            w.write_text(json.dumps({"omittedEvents":7,"timeline":[{"stage":"baselineStart","epochSeconds":10**200}]}))
            r=comp.merge_multi_source(w,d/"missing.jsonl",None)
            self.assertEqual(r["wizardPreviouslyOmittedEvents"],7)
            self.assertEqual(r["untimedEventCount"],1)
            self.assertIn("desktop_missing",r["inputErrors"])
            self.assertFalse(r["metadataCompleteWithinLimits"])

    def test_pklg_timestamp_and_boundary(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/"sample.pklg";p.write_bytes(struct.pack(">IIIB",9,100,1000000,1))
            self.assertEqual(comp.stream_pklg_summary(p)["integrityStatus"],"invalid_timestamp")
            p.write_bytes(struct.pack(">IIIB",11,100,0,1)+b"ab")
            r=comp.stream_pklg_summary(p,max_bytes=14)
            self.assertEqual(r["integrityStatus"],"truncated_at_limit")
            self.assertFalse(r["fileFullyInspected"])
            r=comp.stream_pklg_summary(p,max_timeline_events=1)
            self.assertEqual(r["timelineOmittedCount"],1)
            self.assertNotIn("fileName",r)

    def test_scope_and_wizard_static_guards(self):
        src=app_source()
        self.assertNotIn("afterNetStatus",src)
        self.assertIn("self.draft.before = value",src)
        self.assertIn("self.draft.after = value",src)
        self.assertIn("operationID == id",src)
        self.assertIn(".atomic, .completeFileProtectionUntilFirstUserAuthentication",src)
        self.assertIn("retained_unverified", (ROOT / "Core/WizardMetadataBudget.swift").read_text())
        self.assertIn("WizardMetadataBudget.compact(saved)",src)
        self.assertIn("wizard.missing",src)
        self.assertNotIn("RawUploadView(",(ROOT/"App/CaptureGuide.swift").read_text())

if __name__ == "__main__":
    unittest.main()
