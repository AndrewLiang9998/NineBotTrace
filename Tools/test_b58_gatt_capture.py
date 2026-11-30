#!/usr/bin/env python3
import base64, hashlib, json, subprocess, sys, tempfile, unittest
from pathlib import Path
import analyze_gatt_observation as gatt_an

ROOT = Path(__file__).resolve().parents[1]

def b64(hex_str: str) -> str:
    return base64.b64encode(bytes.fromhex(hex_str)).decode("ascii")

def build_valid_lines(extra_notifs=None):
    lines = [
        {"type": "session_start", "deviceName": "MMAX2", "elapsedSeconds": 0.0},
        {"type": "subscription", "charInstanceId": "6E400001/6E400003#1", "subscribed": True, "elapsedSeconds": 0.5},
        {"type": "baseline_start", "elapsedSeconds": 1.0, "plannedSeconds": 20},
        {"type": "baseline_done", "elapsedSeconds": 21.0, "actualSeconds": 20},
    ]
    if extra_notifs is not None:
        lines.extend(extra_notifs)
    else:
        for i, t0 in enumerate((25.0, 29.0, 33.0), start=1):
            lines.append({"type": "window_open", "windowId": i, "groupId": "g1", "attempt": i, "keyTag": "上", "elapsedSeconds": t0})
            lines.append({"type": "notification", "sequence": i, "charInstanceId": "6E400001/6E400003#1", "hex": "5A A5 01", "base64": b64("5A A5 01"), "byteCount": 3, "keyTag": "上", "groupId": "g1", "windowId": i, "attempt": i, "elapsedSeconds": t0 + 0.5})
            lines.append({"type": "window_close", "windowId": i, "groupId": "g1", "attempt": i, "keyTag": "上", "elapsedSeconds": t0 + 2.5})
        lines.append({"type": "group_confirmed", "groupId": "g1", "keyTag": "上", "elapsedSeconds": 36.0})
    notif_count = sum(1 for x in lines if isinstance(x, dict) and x.get("type") == "notification")
    lines.append({"type": "session_end", "elapsedSeconds": 37.0, "complete": True, "writeErrors": 0, "totalNotifications": notif_count, "expectedLines": len(lines) + 1})
    return lines

class B62ClosedLoopAnd12AdversarialTests(unittest.TestCase):
    def analyze(self, lines, filename="capture.jsonl", with_sidecar=True):
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / filename
            p.write_text("\n".join(x if isinstance(x, str) else json.dumps(x) for x in lines) + "\n", encoding="utf-8")
            if with_sidecar:
                digest = hashlib.sha256(p.read_bytes()).hexdigest()
                Path(str(p) + ".sha256.json").write_text(json.dumps({
                    "expectedSHA256": digest, "expectedLines": len(lines), "writeErrors": 0, "verifiedAfterSync": True
                }), encoding="utf-8")
            return gatt_an.analyze_gatt_jsonl(p)

    def test_00_valid_closed_loop_with_sidecar(self):
        res = self.analyze(build_valid_lines(), with_sidecar=True)
        self.assertTrue(res["fileComplete"])
        self.assertTrue(res["sha256SidecarVerified"])
        item = res["perKeyCandidates"]["上"][0]
        self.assertTrue(item["repeatable3x"])
        self.assertEqual(item["evidenceLevel"], "single_session_3x_exclusive_candidate")
        # Full timeline includes session_start, subscription, baseline, windows, notifications, group_confirmed, session_end
        stages = {e["stage"] for e in res["timelineEvents"]}
        self.assertTrue({"gatt_session_start", "gatt_subscription", "gatt_baseline_start", "gatt_baseline_done", "gatt_window_open", "gatt_notification", "gatt_session_end"}.issubset(stages))

    # --- ALL 12 NEW ADVERSARIAL COUNTEREXAMPLES ---
    def test_01_missing_sidecar_not_complete(self):
        res = self.analyze(build_valid_lines(), with_sidecar=False)
        self.assertFalse(res["sha256SidecarVerified"])
        self.assertFalse(res["fileComplete"])
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_02_incomplete_tmp_filename_never_complete(self):
        res = self.analyze(build_valid_lines(), filename="capture.jsonl.incomplete.tmp", with_sidecar=False)
        self.assertTrue(res["isTempFile"])
        self.assertFalse(res["fileComplete"])

    def test_03_confirm_before_window_close_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "group_confirmed":
                x["elapsedSeconds"] = 20.0
        res = self.analyze(lines)
        self.assertEqual(res["perKeyCandidates"], {})

    def test_04_baseline_done_earlier_than_start_invalid(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "baseline_done":
                x["elapsedSeconds"] = 0.5
        res = self.analyze(lines)
        self.assertFalse(res["hasValidBaseline"])
        self.assertEqual(res["perKeyCandidates"], {})

    def test_05_attempt_mismatch_with_window_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "notification" and x.get("windowId") == 2:
                x["attempt"] = 3
        res = self.analyze(lines)
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_06_sequence_gap_detected_and_blocks_complete(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "notification" and x.get("sequence") == 3:
                x["sequence"] = 5
        res = self.analyze(lines)
        self.assertGreater(res["sequenceGaps"], 0)
        self.assertFalse(res["fileComplete"])

    def test_07_session_end_count_mismatch_blocks_complete(self):
        lines = build_valid_lines()
        lines[-1]["totalNotifications"] = 99
        res = self.analyze(lines)
        self.assertFalse(res["notificationCountMatchesEnd"])
        self.assertFalse(res["fileComplete"])

    def test_08_missing_base64_field_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "notification":
                x.pop("base64", None)
        res = self.analyze(lines)
        self.assertEqual(res["corruptedPayloads"], 3)
        self.assertFalse(res["fileComplete"])

    def test_09_bytecount_mismatch_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "notification" and x.get("sequence") == 1:
                x["byteCount"] = 99
        res = self.analyze(lines)
        self.assertEqual(res["corruptedPayloads"], 1)
        self.assertFalse(res["fileComplete"])

    def test_10_session_end_before_other_records_not_complete(self):
        lines = build_valid_lines()
        end_rec = lines.pop()
        lines.insert(2, end_rec)
        res = self.analyze(lines)
        self.assertFalse(res["sessionEndIsLast"])
        self.assertFalse(res["fileComplete"])

    def test_11_char_instance_wrong_type_never_crashes(self):
        lines = build_valid_lines()
        lines[1]["charInstanceId"] = ["bad", "type"]
        res = self.analyze(lines)
        self.assertGreater(res["typeAnomalies"], 0)
        self.assertFalse(res["fileComplete"])

    def test_12_other_corrupted_notification_blocks_file_complete(self):
        lines = build_valid_lines()
        lines.insert(-1, {"type": "notification", "sequence": 4, "charInstanceId": "6E400001/6E400003#1", "hex": "ZZ", "base64": "!!", "keyTag": "静置基线", "inBaseline": True, "elapsedSeconds": 36.5})
        lines[-1]["totalNotifications"] = 4
        lines[-1]["expectedLines"] = len(lines)
        res = self.analyze(lines)
        self.assertGreater(res["corruptedPayloads"], 0)
        self.assertFalse(res["fileComplete"])

    def test_13_cli_merge_gatt_full_timeline_and_b62_capabilities(self):
        with tempfile.TemporaryDirectory() as td:
            gp = Path(td) / "gatt.jsonl"
            lines = build_valid_lines()
            gp.write_text("\n".join(json.dumps(x) for x in lines) + "\n", encoding="utf-8")
            digest = hashlib.sha256(gp.read_bytes()).hexdigest()
            Path(str(gp) + ".sha256.json").write_text(json.dumps({
                "expectedSHA256": digest, "expectedLines": len(lines), "writeErrors": 0, "verifiedAfterSync": True
            }), encoding="utf-8")
            proc = subprocess.run(
                [sys.executable, str(ROOT / "Tools/desktop_diagnostics_companion.py"), "--merge-gatt", str(gp)],
                capture_output=True, text=True, check=False
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            out = json.loads(proc.stdout)
            self.assertGreaterEqual(len(out["multiSource"]["timeline"]), 10)
        probe = (ROOT / "App/GATTObservationProbe.swift").read_text(encoding="utf-8")
        self.assertIn("ShareLink(items: controller.exportBundleURLs)", probe)
        self.assertIn("CBCentralManagerOptionRestoreIdentifierKey", probe)
        self.assertIn("willRestoreState", probe)
        self.assertIn("ingestNotification(", probe)
        eng = (ROOT / "App/UnifiedCaptureEngine.swift").read_text(encoding="utf-8")
        self.assertIn("GCMouseDidConnect", eng)
        self.assertIn("GCMouse.mice()", eng)
        sums = (ROOT / "SOURCE_SHA256SUMS.txt").read_text(encoding="utf-8").splitlines()
        self.assertGreater(len(sums), 80)
        for line in sums:
            if not line.strip(): continue
            d, rel = line.split("  ", 1)
            self.assertEqual(hashlib.sha256((ROOT / rel).read_bytes()).hexdigest(), d, f"SHA mismatch: {rel}")

    # --- ALL 8 NEW B63 ADVERSARIAL COUNTEREXAMPLES + 5115-EVENT TRUNCATION TEST ---
    def test_14_baseline_after_windows_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "baseline_start": x["elapsedSeconds"] = 40.0
            if x.get("type") == "baseline_done": x["elapsedSeconds"] = 60.0
        res = self.analyze(lines)
        self.assertEqual(res["perKeyCandidates"], {})

    def test_15_missing_sequence_blocks_complete(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "notification": x.pop("sequence", None)
        res = self.analyze(lines)
        self.assertEqual(res["sequenceAnomalies"], 3)
        self.assertFalse(res["fileComplete"])

    def test_16_sequence_starting_at_101_detects_100_gap(self):
        lines = build_valid_lines()
        for idx, x in enumerate([r for r in lines if r.get("type") == "notification"], start=101):
            x["sequence"] = idx
        res = self.analyze(lines)
        self.assertEqual(res["sequenceGaps"], 100)
        self.assertFalse(res["fileComplete"])

    def test_17_missing_group_attempt_or_bytecount_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "notification":
                x.pop("groupId", None); x.pop("attempt", None); x.pop("byteCount", None)
        res = self.analyze(lines)
        self.assertEqual(res["corruptedPayloads"], 3)
        self.assertFalse(res["fileComplete"])

    def test_18_window_close_wrong_group_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "window_close" and x.get("windowId") == 2:
                x["groupId"] = "other_group"
        res = self.analyze(lines)
        self.assertGreater(res["typeAnomalies"], 0)
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_19_two_session_start_records_not_complete(self):
        lines = build_valid_lines()
        lines.insert(1, {"type": "session_start", "deviceName": "MMAX2", "elapsedSeconds": 0.1})
        lines[-1]["expectedLines"] = len(lines)
        res = self.analyze(lines)
        self.assertEqual(res["sessionStartCount"], 2)
        self.assertFalse(res["fileComplete"])

    def test_20_late_subscription_during_baseline_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "subscription":
                x["elapsedSeconds"] = 10.0  # after baseline_start (1.0)
        res = self.analyze(lines)
        self.assertEqual(res["rejectedLateSubscription"], 3)
        self.assertEqual(res["perKeyCandidates"], {})

    def test_21_confirm_keytag_mismatch_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "group_confirmed":
                x["keyTag"] = "下"
        res = self.analyze(lines)
        self.assertEqual(res["perKeyCandidates"], {})

    def test_22_over_5000_gatt_events_propagates_omission_to_merger(self):
        lines = [
            {"type": "session_start", "deviceName": "MMAX2", "elapsedSeconds": 0.0},
            {"type": "subscription", "charInstanceId": "6E400001/6E400003#1", "subscribed": True, "elapsedSeconds": 0.5},
            {"type": "baseline_start", "elapsedSeconds": 1.0, "plannedSeconds": 20},
            {"type": "baseline_done", "elapsedSeconds": 21.0, "actualSeconds": 20},
        ]
        for seq in range(1, 5111):
            lines.append({"type": "notification", "sequence": seq, "charInstanceId": "6E400001/6E400003#1", "hex": "01", "base64": b64("01"), "byteCount": 1, "keyTag": "静置基线", "inBaseline": True, "elapsedSeconds": 2.0 + seq * 0.001})
        lines.append({"type": "session_end", "elapsedSeconds": 30.0, "complete": True, "writeErrors": 0, "totalNotifications": 5110, "expectedLines": len(lines) + 1})
        with tempfile.TemporaryDirectory() as td:
            gp = Path(td) / "big.jsonl"
            gp.write_text("\n".join(json.dumps(x) for x in lines) + "\n", encoding="utf-8")
            digest = hashlib.sha256(gp.read_bytes()).hexdigest()
            Path(str(gp) + ".sha256.json").write_text(json.dumps({
                "expectedSHA256": digest, "expectedLines": len(lines), "writeErrors": 0, "verifiedAfterSync": True
            }), encoding="utf-8")
            import desktop_diagnostics_companion as comp
            merged = comp.merge_multi_source(None, None, None, gatt_jsonl_path=gp)
        self.assertGreater(merged["omittedTimelineCount"], 100)
        self.assertFalse(merged["metadataCompleteWithinLimits"])

    def test_23_launch_restoration_stop_barrier_and_multi_mouse(self):
        app = (ROOT / "App/NineBotTraceApp.swift").read_text(encoding="utf-8")
        self.assertIn("GATTObservationController.shared.activateRestorationCentralIfNeeded()", app)
        probe = (ROOT / "App/GATTObservationProbe.swift").read_text(encoding="utf-8")
        self.assertIn("restoration_gap", probe)
        self.assertIn("ninebot-gatt-restored", probe)
        eng = (ROOT / "App/UnifiedCaptureEngine.swift").read_text(encoding="utf-8")
        self.assertIn("GCMouse.mice()", eng)
        self.assertIn("GCMouseDidBecomeCurrent", eng)
        self.assertIn("auxiliaryButtons", eng)
        self.assertIn("input.scroll", eng)

    # --- ALL 9 NEW B64 ADVERSARIAL BOUNDARY CASES + MULTI-BASELINE + MOUSE/SCROLL + LIFECYCLE TESTS ---

    def test_24_session_start_not_at_file_head_rejected(self):
        lines = build_valid_lines()
        # Move subscription before session_start
        sub = lines.pop(1)
        lines.insert(0, sub)
        res = self.analyze(lines)
        self.assertFalse(res["sessionStartIsFirst"])
        self.assertFalse(res["fileComplete"])
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_25_notification_before_window_open_rejected(self):
        lines = build_valid_lines()
        # Move first key notification (seq=2) before window_open(windowId=1)
        idx_open = next(i for i, x in enumerate(lines) if x.get("type") == "window_open" and x.get("windowId") == 1)
        idx_notif = next(i for i, x in enumerate(lines) if x.get("type") == "notification" and x.get("windowId") == 1)
        notif = lines.pop(idx_notif)
        lines.insert(idx_open, notif)
        res = self.analyze(lines)
        self.assertGreater(res["rejectedInvalidWindow"], 0)
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_26_window_close_missing_identity_fields_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "window_close" and x.get("windowId") == 2:
                x.pop("groupId", None)
                x.pop("keyTag", None)
                x.pop("attempt", None)
        res = self.analyze(lines)
        self.assertGreater(res["typeAnomalies"], 0)
        self.assertFalse(res["fileComplete"])
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_27_unsubscribe_before_baseline_resubscribe_after_rejected(self):
        lines = build_valid_lines()
        # Insert unsubscribe right before baseline_start, then re-subscribe right after baseline_done
        idx_bs = next(i for i, x in enumerate(lines) if x.get("type") == "baseline_start")
        lines.insert(idx_bs, {"type": "subscription", "charInstanceId": "6E400001/6E400003#1", "subscribed": False, "elapsedSeconds": 0.9})
        idx_bd = next(i for i, x in enumerate(lines) if x.get("type") == "baseline_done")
        lines.insert(idx_bd + 1, {"type": "subscription", "charInstanceId": "6E400001/6E400003#1", "subscribed": True, "elapsedSeconds": 21.5})
        lines[-1]["expectedLines"] = len(lines)
        res = self.analyze(lines)
        self.assertEqual(res["rejectedLateSubscription"], 3)
        self.assertEqual(res["perKeyCandidates"], {})

    def test_28_session_end_time_before_windows_rejected(self):
        lines = build_valid_lines()
        lines[-1]["elapsedSeconds"] = 10.0  # earlier than windows at 25..40s
        res = self.analyze(lines)
        self.assertFalse(res["sessionEndTimeValid"])
        self.assertFalse(res["fileComplete"])
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_29_duplicate_window_close_rejected(self):
        lines = build_valid_lines()
        idx_c1 = next(i for i, x in enumerate(lines) if x.get("type") == "window_close" and x.get("windowId") == 1)
        dup = dict(lines[idx_c1])
        dup["elapsedSeconds"] = 27.6
        lines.insert(idx_c1 + 1, dup)
        lines[-1]["expectedLines"] = len(lines)
        res = self.analyze(lines)
        self.assertGreater(res["typeAnomalies"], 0)
        self.assertFalse(res["fileComplete"])
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_30_zero_length_window_rejected(self):
        lines = build_valid_lines()
        for x in lines:
            if x.get("type") == "window_close" and x.get("windowId") == 1:
                x["elapsedSeconds"] = 25.0  # equal to window_open 25.0
            if x.get("type") == "notification" and x.get("windowId") == 1:
                x["elapsedSeconds"] = 25.0
        res = self.analyze(lines)
        self.assertGreater(res["typeAnomalies"], 0)
        self.assertFalse(res["fileComplete"])
        self.assertFalse(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_31_reversed_attempt_order_rejected(self):
        lines = build_valid_lines()
        # Swap attempt numbers 1 and 3 so order is 3, 2, 1
        for x in lines:
            if x.get("windowId") == 1 and "attempt" in x:
                x["attempt"] = 3
            elif x.get("windowId") == 3 and "attempt" in x:
                x["attempt"] = 1
        res = self.analyze(lines)
        self.assertEqual(res["perKeyCandidates"], {})

    def test_32_remeasured_second_baseline_preserves_prior_valid_candidates(self):
        lines = build_valid_lines()
        # Append a second 20s idle baseline AFTER the valid key group completed and was confirmed
        end = lines.pop()
        lines.extend([
            {"type": "baseline_start", "elapsedSeconds": 50.0, "plannedSeconds": 20},
            {"type": "notification", "sequence": 4, "charInstanceId": "6E400001/6E400003#1", "hex": "00 01", "base64": b64("00 01"), "byteCount": 2, "keyTag": "静置基线", "inBaseline": True, "elapsedSeconds": 55.0},
            {"type": "baseline_done", "elapsedSeconds": 70.0, "actualSeconds": 20},
        ])
        end["elapsedSeconds"] = 75.0
        end["totalNotifications"] = 4
        end["expectedLines"] = len(lines) + 1
        lines.append(end)
        res = self.analyze(lines)
        self.assertTrue(res["fileComplete"])
        self.assertEqual(res["validBaselineCount"], 2)
        self.assertTrue(res["perKeyCandidates"]["上"][0]["repeatable3x"])
        self.assertEqual(res["perKeyCandidates"]["上"][0]["evidenceLevel"], "single_session_3x_exclusive_candidate")

    def test_33_mouse_partial_occupancy_and_unbounded_scroll_channel(self):
        import desktop_diagnostics_companion as comp
        # Verify partial occupancy (1 button occupied, 3 available + 4 scroll = 7 bound, 1 occupied, 8 total)
        cap = {
            "schemaVersion": 1,
            "totalEvents": 2,
            "omittedEvents": 0,
            "omittedSources": 0,
            "omittedIntervals": 0,
            "sources": [{
                "id": 1,
                "channel": "gcMouse",
                "elements": ["mouse.left", "mouse.right", "mouse.auxiliary.0", "mouse.scroll.up", "mouse.scroll.down", "mouse.scroll.left", "mouse.scroll.right"],
                "availableElements": 8,
                "occupiedElements": 1,
                "remappings": [],
            }],
            "events": [
                {"sequence": 1, "sourceID": 1, "channel": "gcMouse", "element": "mouse.scroll.up", "phase": "down", "elapsedSeconds": 1.0, "processedElapsedSeconds": 1.01, "value": 18.5},
                {"sequence": 2, "sourceID": 1, "channel": "gcMouse", "element": "mouse.scroll.down", "phase": "down", "elapsedSeconds": 1.2, "processedElapsedSeconds": 1.21, "value": -12.25},
            ],
            "lastEvent": {"sequence": 2, "sourceID": 1, "channel": "gcMouse", "element": "mouse.scroll.down", "phase": "down", "elapsedSeconds": 1.2, "processedElapsedSeconds": 1.21, "value": -12.25},
            "intervals": [],
        }
        san = comp.sanitize_input_capture(cap)
        self.assertEqual(san["events"][0]["value"], 18.5)
        self.assertEqual(san["events"][1]["value"], -12.25)
        # Non-scroll mouse button still enforces [0, 1]
        bad_btn = json.loads(json.dumps(cap))
        bad_btn["events"][0]["element"] = "mouse.left"
        with self.assertRaises(ValueError):
            comp.sanitize_input_capture(bad_btn)
        # Verify Swift engine passes totalAvailable = candidates.count + scrollElements.count
        eng = (ROOT / "App/UnifiedCaptureEngine.swift").read_text(encoding="utf-8")
        self.assertIn("let totalAvailable = candidates.count + scrollElements.count", eng)
        self.assertIn("channel: .gcMouse, elements: elemNames, available: totalAvailable, occupied: totalOccupied", eng)

    def test_34_restoration_timeout_delegate_order_and_cancel_isolation(self):
        probe = (ROOT / "App/GATTObservationProbe.swift").read_text(encoding="utf-8")
        # Delegate must be bound AFTER stateBox sessionActive=true and session_start in willRestoreState
        restore_idx = probe.index("willRestoreState dict:")
        restore_block = probe[restore_idx:probe.index("centralManagerDidUpdateState", restore_idx)]
        self.assertLess(restore_block.index('s.sessionActive = true'), restore_block.index('\n        peripheral.delegate = self\n'))
        self.assertLess(restore_block.index('"type": "session_start"'), restore_block.index('\n        peripheral.delegate = self\n'))
        self.assertIn("self.armSessionTimeout(sessionID: sid)", restore_block)
        self.assertIn("self.armConnectTimeout(sessionID: sid)", restore_block)
        self.assertIn("self.armDiscoveryTimeout(sessionID: sid)", restore_block)
        # Cancel catch branch must verify sessionID + groupID + windowID before clearing
        self.assertIn("if s.sessionID == sid && s.groupID == gidStr && s.windowID == wid", probe)

    # --- ALL 3 B65 FINAL P1 REGRESSION TESTS ---

    def test_35_high_frequency_noise_does_not_mask_3x_repeatable_key(self):
        # 10 noise patterns x 4 hits = 40 hits in window 1, plus 1 true 3x key (1 hit per window 1/2/3 = 3 hits)
        extra = []
        seq = 0
        for i, t0 in enumerate((25.0, 29.0, 33.0), start=1):
            extra.append({"type": "window_open", "windowId": i, "groupId": "g1", "attempt": i, "keyTag": "上", "elapsedSeconds": t0})
            if i == 1:
                for n in range(10):
                    hx = f"EE {n:02X}"
                    for k in range(4):
                        seq += 1
                        extra.append({"type": "notification", "sequence": seq, "charInstanceId": "6E400001/6E400003#1", "hex": hx, "base64": b64(hx), "byteCount": 2, "keyTag": "上", "groupId": "g1", "windowId": 1, "attempt": 1, "elapsedSeconds": t0 + 0.05 + (n * 4 + k) * 0.01})
            seq += 1
            extra.append({"type": "notification", "sequence": seq, "charInstanceId": "6E400001/6E400003#1", "hex": "5A A5 01", "base64": b64("5A A5 01"), "byteCount": 3, "keyTag": "上", "groupId": "g1", "windowId": i, "attempt": i, "elapsedSeconds": t0 + 1.5})
            extra.append({"type": "window_close", "windowId": i, "groupId": "g1", "attempt": i, "keyTag": "上", "elapsedSeconds": t0 + 2.5})
        extra.append({"type": "group_confirmed", "groupId": "g1", "keyTag": "上", "elapsedSeconds": 36.0})
        lines = build_valid_lines(extra_notifs=extra)
        res = self.analyze(lines)
        self.assertTrue(res["fileComplete"])
        self.assertEqual(res["totalNotifications"], 43)
        top = res["perKeyCandidates"]["上"][0]
        self.assertEqual(top["pattern"], "6E400001/6E400003#1 => 5A A5 01")
        self.assertTrue(top["repeatable3x"])
        self.assertEqual(top["evidenceLevel"], "single_session_3x_exclusive_candidate")
        self.assertLessEqual(len(res["perKeyCandidates"]["上"]), 10)

    def test_36_redundant_subscribed_true_during_baseline_does_not_reject_valid_key(self):
        lines = build_valid_lines()
        idx_bs = next(i for i, x in enumerate(lines) if x.get("type") == "baseline_start")
        # Extra redundant subscribed=True during baseline without any unsubscribe interruption
        lines.insert(idx_bs + 1, {"type": "subscription", "charInstanceId": "6E400001/6E400003#1", "subscribed": True, "elapsedSeconds": 10.0})
        lines[-1]["expectedLines"] = len(lines)
        res = self.analyze(lines)
        self.assertTrue(res["fileComplete"])
        self.assertEqual(res["rejectedLateSubscription"], 0)
        self.assertTrue(res["perKeyCandidates"]["上"][0]["repeatable3x"])

    def test_37_sidecar_failure_preserves_actual_file_path_and_warning_copy(self):
        probe = (ROOT / "App/GATTObservationProbe.swift").read_text(encoding="utf-8")
        # Only a path owned by this session may be returned after failure.
        # Target existence alone can identify an unrelated pre-existing log.
        self.assertIn("fm.fileExists(atPath: ownedURL.path) ? ownedURL : nil", probe)
        self.assertNotIn("fm.fileExists(atPath: target.path) ? target : (fm.fileExists(atPath: staging.path) ? staging : nil)", probe)
        self.assertIn("原始数据已保留，但完整性校验失败", probe)

if __name__ == "__main__":
    unittest.main()
