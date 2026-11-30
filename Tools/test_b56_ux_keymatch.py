#!/usr/bin/env python3
import unittest
import plistlib
from pathlib import Path
from desktop_diagnostics_companion import sanitize_extended_wizard_metadata

ROOT = Path(__file__).resolve().parents[1]
IDENTITY = plistlib.loads((ROOT / 'App/Info.plist').read_bytes())
CURRENT_CAPTURE_BUILD = IDENTITY['CFBundleShortVersionString'] + '-B' + IDENTITY['CFBundleVersion']

class B56UXAndKeyMatchTests(unittest.TestCase):
    def test_media_probe_exclusive_playback_and_passive_volume(self):
        media = (ROOT / "App/MediaInputProbe.swift").read_text(encoding="utf-8")
        # Exclusive playback (no .mixWithOthers) is mandatory for MPRemoteCommandCenter on iOS
        self.assertNotIn("options:[.mixWithOthers]", media)
        self.assertNotIn("options: [.mixWithOthers]", media)
        self.assertIn("try audio.setCategory(.playback,mode:.default,options:[])", media)
        # Passive ambient activation for outputVolume KVO
        self.assertIn("ensurePassiveAudioSession", media)
        self.assertIn("endTest(restorePassive: false)", media)
        # Do not kill active media test on newDeviceAvailable or AVRCP stop
        self.assertNotIn("newDeviceAvailable.rawValue { self.endTest() }", media)
        self.assertIn("case .stop: player.pause()", media)
        self.assertIn("var testRemainingSeconds: Double", media)

    def test_engine_live_signal_and_published_media_state(self):
        eng = (ROOT / "App/UnifiedCaptureEngine.swift").read_text(encoding="utf-8")
        self.assertIn("struct WizardLiveSignal", eng)
        self.assertIn("@Published private(set) var mediaTestActive = false", eng)
        self.assertIn("@Published private(set) var mediaTestEndsAt: Date? = nil", eng)
        self.assertIn("@Published private(set) var lastLiveSignal: WizardLiveSignal? = nil", eng)
        self.assertIn('draft.captureBuild == "' + CURRENT_CAPTURE_BUILD + '"', eng)

    def test_view_focus_handled_haptics_and_live_card(self):
        view = (ROOT / "App/UnifiedCaptureView.swift").read_text(encoding="utf-8")
        self.assertIn("return .handled", view)
        self.assertIn("liveKeyMatchCard(op)", view)
        # R9 centralizes optional feedback; assert the production route, not an obsolete inline generator.
        self.assertIn("TraceUXFeedback.data()", view)
        feedback = (ROOT / "App/NineBotTraceApp.swift").read_text(encoding="utf-8")
        self.assertIn("guard dataEnabled", feedback)
        self.assertIn("UIImpactFeedbackGenerator(style: .light)", feedback)
        self.assertIn("UISelectionFeedbackGenerator().selectionChanged()", feedback)
        self.assertIn("controllerStatusLabel", view)
        self.assertIn("keyboardStatusLabel", view)
        self.assertIn("guidedPhaseLabel", view)
        self.assertIn('engine.draft.captureBuild != "' + CURRENT_CAPTURE_BUILD + '"', view)

    def test_current_capture_build_accepted_by_companion(self):
        res, err = sanitize_extended_wizard_metadata({"captureBuild": CURRENT_CAPTURE_BUILD})
        self.assertEqual(err, [])
        self.assertEqual(res["wizardCaptureBuild"], CURRENT_CAPTURE_BUILD)

    def test_prior_b73_build_remains_accepted(self):
        res, err = sanitize_extended_wizard_metadata({"captureBuild": "0.9.45-B73"})
        self.assertEqual(err, [])
        self.assertEqual(res["wizardCaptureBuild"], "0.9.45-B73")

    def test_prior_b71_build_remains_accepted(self):
        res, err = sanitize_extended_wizard_metadata({"captureBuild": "0.9.43-B71"})
        self.assertEqual(err, [])
        self.assertEqual(res["wizardCaptureBuild"], "0.9.43-B71")

    def test_prior_b70_build_remains_accepted(self):
        res, err = sanitize_extended_wizard_metadata({"captureBuild": "0.9.42-B70"})
        self.assertEqual(err, [])
        self.assertEqual(res["wizardCaptureBuild"], "0.9.42-B70")

    def test_prior_b69_build_remains_accepted(self):
        res, err = sanitize_extended_wizard_metadata({"captureBuild": "0.9.41-B69"})
        self.assertEqual(err, [])
        self.assertEqual(res["wizardCaptureBuild"], "0.9.41-B69")

    def test_view_label_switches_are_exhaustive(self):
        view = (ROOT / "App/UnifiedCaptureView.swift").read_text(encoding="utf-8")
        ctrl = view.split("private func controllerStatusLabel", 1)[1].split("private func keyboardStatusLabel", 1)[0]
        for c in (".notChecked", ".noneOrAmbiguous", ".unsupported", ".observing", ".handlerOccupied", ".paused"):
            self.assertIn(c, ctrl)
        kbd = view.split("private func keyboardStatusLabel", 1)[1].split("private func guidedPhaseLabel", 1)[0]
        for c in (".absent", ".observing", ".handlerOccupied", ".focusFallback", ".paused"):
            self.assertIn(c, kbd)
        gd = view.split("private func guidedPhaseLabel", 1)[1].split("private func liveKeyMatchCard", 1)[0]
        for c in (".preparing", ".pressing", ".gap", ".awaitingConfirmation", ".confirmed", ".cancelled", ".interrupted"):
            self.assertIn(c, gd)

    def test_b66_extended_remote_commands_audio_cues_and_renew(self):
        media = (ROOT / "App/MediaInputProbe.swift").read_text(encoding="utf-8")
        diag = (ROOT / "Core/MediaDiagnostics.swift").read_text(encoding="utf-8")
        eng = (ROOT / "App/UnifiedCaptureEngine.swift").read_text(encoding="utf-8")
        view = (ROOT / "App/UnifiedCaptureView.swift").read_text(encoding="utf-8")
        for cmd in ("likeCommand", "dislikeCommand", "bookmarkCommand",
                    "changeRepeatModeCommand", "changeShuffleModeCommand",
                    "changePlaybackRateCommand", "changePlaybackPositionCommand"):
            self.assertIn(cmd, media)
        for kind in ("interruptionEnded", "secondaryAudioSilenced", "like", "dislike",
                     "bookmark", "changeRepeatMode", "changeShuffleMode",
                     "changePlaybackRate", "changePlaybackPosition"):
            self.assertIn(kind, diag)
        self.assertIn("silenceSecondaryAudioHintNotification", media)
        self.assertIn("func renewTest()", media)
        self.assertIn("func renewMediaTest()", eng)
        self.assertIn('wizard.mediaRenew', view)
        self.assertIn("audio.currentRoute.inputs", media)

    def test_b66_python_media_accepts_extended_kinds(self):
        from b50_media import sanitize_media_capture, correlate_marks
        events = [
            {"sequence": 1, "elapsedSeconds": 1.0, "kind": "bookmark"},
            {"sequence": 2, "elapsedSeconds": 2.0, "kind": "secondaryAudioSilenced"},
            {"sequence": 3, "elapsedSeconds": 3.0, "kind": "interruptionEnded"},
        ]
        m = {
            "total": 3,
            "omitted": 0,
            "counts": {"bookmark": 1, "secondaryAudioSilenced": 1, "interruptionEnded": 1},
            "events": events,
            "last": events[-1],
        }
        self.assertEqual(sanitize_media_capture(m), m)
        corr = correlate_marks([{"elapsedSeconds": 2.0, "expected": "escape"}], m, None, 0)
        self.assertEqual(len(corr["marks"][0]["nearbyLive"]), 3)

if __name__ == "__main__":
    unittest.main()
