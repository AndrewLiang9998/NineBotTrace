"""Source guards for tool navigation and visible safety/recovery controls."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
def read(path):return (ROOT/path).read_text(encoding='utf-8')
class AdvancedToolsContract(unittest.TestCase):
    def test_root_has_no_inlined_tool_details(self):
        root=read('App/NineBotTraceApp.swift').split('struct UnifiedAdvancedTools: View',1)[1].split('private struct TraceSpecialistTasks',1)[0]
        self.assertEqual(root.count('NavigationLink {'),7)
        self.assertNotIn('DisclosureGroup(',root)
        self.assertNotIn('Toggle(',root)
        for route in ('tools.capture','tools.analysis','tools.settings','tools.history','tools.mac','guide.directory','home.aboutSource'):
            self.assertIn('"'+route+'"',root)
    def test_pklg_current_result_and_visible_anomalies(self):
        p=read('App/AdvancedDiagnostics.swift');self.assertIn('summary = nil; statsExpanded = false; framesExpanded = false',p)
        self.assertLess(p.index('ForEach(s.anomalies'),p.index('DisclosureGroup("详细统计"'))
        self.assertIn('DisclosureGroup("帧元数据预览（最多 60 条）"',p)
        self.assertIn('pendingReport != nil && !saving',p)
    def test_network_phase_and_consent(self):
        p=read('App/AdvancedDiagnostics.swift').split('struct DashboardLANProbeView',1)[1];self.assertIn('if firstEndpoint == nil {',p);self.assertIn('Button("记录投屏后连通性")',p);self.assertIn('guard confirmed, !blocked',p);self.assertIn('running = true; confirmed = false',p);self.assertIn('parameters.requiredInterfaceType = .wifi',p)
    def test_capture_actions_retained(self):
        p=read('App/BluetoothSurveyView.swift');self.assertIn('if model.selected == nil {',p);self.assertIn('Button("重新选择设备") { model.startDiscovery() }',p);self.assertIn('DisclosureGroup("本机广播记录',p);self.assertIn('model.retrySave()',p)
        p=read('App/ProjectionSurveyView.swift');self.assertIn('DisclosureGroup("手机提供的线索")',p);self.assertIn('if !model.recording && !model.saving && !model.saveFailed {',p);self.assertIn('model.retry()',p)
        p=read('App/GATTObservationProbe.swift');self.assertIn('if [0, 8].contains(phaseStep) && !controller.savedHistoryFiles.isEmpty',p);self.assertIn('controller.confirmAndSubscribeSelected()',p);self.assertIn('controller.stopAll(reason: "user_stopped")',p)
    def test_old_build_still_readable(self):
        for path in ('Core/WizardEvidence.swift','Tools/desktop_diagnostics_companion.py'):
            self.assertIn('"0.9.76-B104","0.9.77-B105","0.9.78-B106"',read(path))
if __name__=='__main__':unittest.main()
