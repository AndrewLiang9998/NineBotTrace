"""Static integration checks; iOS presentation is separately verified by the simulator UI suite."""
from source_layout import app_source
import unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
class B30UnifiedCircleTests(unittest.TestCase):
    def setUp(self):
        self.app=app_source()
        self.view=self.app.split('struct OneButtonWizardView: View',1)[1].split('struct PKLGQuickFilterView: View',1)[0]
    def test_one_centered_primary_action(self):
        main=self.view.split('private var wizardLayout: some View {',1)[1].split('private var wizardPresentation: some View {',1)[0]
        self.assertIn('wizardEngineLifecycle\n        .onChange',self.view)
        self.assertIn('wizardPresentation\n        .onAppear',self.view)
        self.assertIn('wizardLayout\n        .disabled',self.view)
        self.assertEqual(main.count('primaryCircle(diameter:'),1)
        self.assertIn('minHeight: geometry.size.height',main)
        self.assertIn('if studioMode && !mediaFocused { StudioPathIllustration(kind: .overview) }',main)
        self.assertIn('else if !studioMode { returnRecommendation }',main)
        self.assertIn('if engine.step == .done && !studioMode { returnRecommendation }',main)
        self.assertEqual(self.view.count('ReturnLabLaunchButton(enabled:'),1)
        self.assertEqual(main.count('Text("历史采集记录")'),1)
        self.assertIn('DisclosureGroup("其他设置（可选）")', main)
        self.assertIn('Circle().fill(LinearGradient',self.view)
        self.assertIn('contentShape(Circle())',self.view)
        self.assertIn('accessibilityLabel(action == .retry && engine.recoveryNeedsChoice ? "恢复记录" : batchMode && action == .export ? "返回任务清单" : action == .export && onOpenRecords != nil ? "前往记录" : action.accessibilityTitle)',self.view)
        self.assertIn('case .export: if batchMode { dismiss() } else if let onOpenRecords { onOpenRecords(engine.draft.id) } else { openSheet(.choice(.export)) }',self.view)
    def test_export_is_deferred_until_choice_dismissal(self):
        self.assertIn('.sheet(item: $activeSheet, onDismiss: sheetDismissed)',self.view)
        self.assertIn('followup = PendingFollowup(action: action, sessionID: engine.draft.id, step: engine.step)',self.view)
        self.assertIn('pending.sessionID == engine.draft.id',self.view)
        self.assertIn('pending.step == engine.step',self.view)
        self.assertIn('phase == .active && !engine.importing',self.view)
        self.assertIn('exportFeedback = ""; present(.importLogs)',self.view)
        self.assertIn('guard result.success, canContinue(request), phase == .active else',self.view)
        self.assertIn('选择私有存储位置',self.view)
    def test_presentation_handoff_disables_reentrant_taps(self):
        self.assertIn('guard !presentingOrTransitioning else { return }',self.view)
        self.assertIn('.disabled(!action.enabled || presentingOrTransitioning)',self.view)
        self.assertIn('guard presentedSheetID == sheetID, presentation.stage == .presented, followup == nil else { return }',self.view)
        self.assertIn('本次操作未继续，记录仍保留',self.view)
    def test_observers_and_tools_are_preserved(self):
        for marker in ['engine.startStep1(buttonOnly:mediaFocused)', 'engine.startStep2(visible: visible)', 'engine.observeFocusedKey(element, phase: press.phase == .up ? .up : press.phase == .repeat ? .repeated : .down)', 'engine.retainedFilesForLocalTransfer()', 'engine.attachLocal(urls)', 'UnifiedAdvancedTools', 'engine.sceneChanged(value)']:
            self.assertIn(marker,self.view)
        self.assertIn('WizardPrimaryAction',self.view)
        self.assertNotIn('MPRemoteCommandCenter',(ROOT/'App/UnifiedCaptureEngine.swift').read_text(encoding='utf-8'))
        self.assertIn('guard engine.step == .done',self.view)
if __name__=='__main__':unittest.main()
