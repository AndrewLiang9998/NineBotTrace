import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class UniversalNoRootTests(unittest.TestCase):
    def test_universal_models_and_hardened_sdk_parser(self):
        ev = (ROOT / "Core/WizardEvidence.swift").read_text(encoding="utf-8")
        for sym in [
            "enum NinebotVehicleSeries",
            "enum NinebotDashboardSize",
            "struct WizardVehicleProfile",
            "struct WizardBLEBroadcastStats",
            "struct WizardSDKEvidence",
            "CFBooleanGetTypeID()",
            "n.isFinite",
            "guard !payload.isEmpty else { return nil }",
            "var vehicleProfile: WizardVehicleProfile? = nil",
            "var bleBroadcastStats: WizardBLEBroadcastStats? = nil",
            "var sdkEvidence: [WizardSDKEvidence]? = nil",
            "struct WizardInterfaceSnapshot",
            "var interfaces: WizardInterfaceSnapshot? = nil",
        ]:
            self.assertIn(sym, ev)

    def test_engine_preserves_profile_and_uses_safe_concurrency_and_bounded_io(self):
        eng = (ROOT / "App/UnifiedCaptureEngine.swift").read_text(encoding="utf-8")
        self.assertIn("var onBroadcastSample: (@MainActor @Sendable (Int, Bool?, Bool, Bool, Bool, Bool) -> Void)?", eng)
        self.assertIn("Task { @MainActor in cb(rssiVal, connectable, hasName, hasMfg, hasUUIDs, hasServiceData) }", eng)
        self.assertIn("let selectedProfile = draft.vehicleProfile; pendingBLEStats = nil; lastBLEStatsPublish = 0; draft = WizardDraft(startedUptime: wizardContinuousSeconds()); draft.vehicleProfile = selectedProfile", eng)
        store = (ROOT / "Core/LocalCaptureStore.swift").read_text(encoding="utf-8")
        self.assertIn("FileHandle(forReadingFrom: retained)", store)
        self.assertIn("store.retainSDKEvidence(url, for: id", eng)
        self.assertIn("func importSDKEvidence(from urls: [URL]) async -> String", eng)
        self.assertIn("guard step == .done, !saveError, !importing, !preparingTransfer else", eng)
        self.assertNotIn("saveCheckpoint(", eng)
        self.assertNotIn("Data(contentsOf: url)", eng)
        self.assertIn("flushPendingBLEStats()", eng)
        self.assertIn("now - lastBLEStatsPublish >= 0.5", eng)
        self.assertIn("if saveError {", eng)
        self.assertIn("static func currentInterfaceSnapshot() -> WizardInterfaceSnapshot", eng)
        self.assertIn("name == \"bridge100\"", eng)

    def test_ui_wires_vehicle_picker_live_stats_result_panel_and_sdk_sheet(self):
        view = (ROOT / "App/UnifiedCaptureView.swift").read_text(encoding="utf-8")
        for sym in [
            "车型与仪表规格（全系通用",
            r"BLE 广播 \(ble.totalCallbacks) 次 · RSSI \(ble.rssiSummary) · 可连接 \(ble.connectableCount)",
            "导入 .nbtsdk / JSON 查询数据",
            "case .importSDK:",
            "case .attachSDK(let urls):",
            "guard engine.step == .done, presentation.advance(ticket, from: .settling, to: .presented) else { presentation.finish(ticket); return }",
            "if let saved = engine.draft.vehicleProfile { vehicleProfile = saved }",
            "BLE 广播统计：共",
            "来源未经认证",
            ".onChange(of: engine.draft.vehicleProfile)",
            "if newSize == .none && vehicleProfile.supportsProjection",
            "热点/网卡快照（冷车 → 投屏后）",
        ]:
            self.assertIn(sym, view)

    def test_single_slot_and_empty_entitlements_preserved(self):
        pbx = (ROOT / "NineBotTrace.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        self.assertIn("buildPhases = (000000000000000000000014,000000000000000000000015,000000000000000000000016);", pbx)
        ent = (ROOT / "App/NineBotTrace.entitlements").read_text(encoding="utf-8")
        self.assertIn("<dict/>", ent)


if __name__ == "__main__":
    unittest.main()
