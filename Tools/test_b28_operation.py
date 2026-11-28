from source_layout import app_source
import json, tempfile, unittest
from pathlib import Path
import desktop_diagnostics_companion as c
ROOT=Path(__file__).resolve().parents[1]
class OperationB28Tests(unittest.TestCase):
    def sample(self):
        keys={k:0 for k in ('up','down','left','right','enter','escape','space')}
        return dict(foregroundCallbacks=8,backgroundCallbacks=2,foregroundScanStarts=1,backgroundScanStarts=1,radioUnavailableEvents=0,pathUpdates=3,wifiPathUpdates=2,resumedSegments=1,limitReached=False,controllerAvailability='observing',controllerInputs={**keys,'up':1},focusedInputs=keys,simulated=False,inputEvents=[dict(origin='standardController',kind='up',elapsedSeconds=12)],omittedInputEvents=0)
    def test_valid_fields_only(self):
        e=self.sample(); e['untrusted']='private';e['inputEvents'][0]['raw']='private'
        result,errors=c.sanitize_operation_evidence({'operationEvidence':e})
        self.assertEqual(errors,0);self.assertEqual(result['backgroundCallbacks'],2)
        self.assertNotIn('private',json.dumps(result))
    def test_old_report_unknown(self):
        self.assertEqual(c.sanitize_operation_evidence({}),(None,0))
    def test_malformed_counts_and_mode(self):
        for field,value in [('backgroundScanStarts',0),('wifiPathUpdates',4),('foregroundCallbacks',True),('simulated',True),('controllerAvailability','PRIVATE')]:
            e=self.sample();e[field]=value
            self.assertEqual(c.sanitize_operation_evidence({'operationEvidence':e}),(None,1))
    def test_invalid_input_origin_and_time_and_count(self):
        for field,value in [('kind','down'),('origin','focusedKeyboard'),('elapsedSeconds',900),('elapsedSeconds',float('nan'))]:
            e=self.sample();e['inputEvents'][0][field]=value
            self.assertEqual(c.sanitize_operation_evidence({'operationEvidence':e}),(None,1))
    def test_merger_retains_operation_evidence(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'wizard.json';p.write_text(json.dumps({'clockValid':True,'timeline':[],'operationEvidence':self.sample()}),encoding='utf-8')
            result=c.merge_multi_source(p,None,None)
            self.assertEqual(result['wizardOperationEvidence']['controllerInputs']['up'],1)
            self.assertEqual(result['rejectedEventCount'],0)
    def test_unified_monitor_and_private_export_wiring(self):
        app=app_source()
        for snippet in ['self.beginOperationMonitor()','endOperationMonitor()','operationMonitor?.setBackground(true)','WizardOperationBudget.permits','pressedChangedHandler == nil','phase: pressed ? .down : .up','drainInputInbox','guard result.success, canContinue(request), phase == .active else','wizard.originalTransfer']:
            self.assertIn(snippet,app)
        self.assertIn('WizardMetadataBudget.report(for: self)', (ROOT/'Core/WizardEvidence.swift').read_text())
        self.assertIn('operationEvidence:draft.operationEvidence', (ROOT/'Core/WizardMetadataBudget.swift').read_text())
        self.assertIn('bluetooth-central',(ROOT/'App/Info.plist').read_text())
        self.assertNotIn('MPRemoteCommandCenter',(ROOT/'App/UnifiedCaptureEngine.swift').read_text(encoding='utf-8'))
    def test_cancelled_scanner_is_drained_before_restart(self):
        app=app_source()
        self.assertIn('await oldTask.value',app)
        self.assertIn('operationMonitor == nil, !saveError, !cancelling',app)
        self.assertIn('viewVisible = false; focusedInputAvailable = false; cancelActive(); endOperationMonitor(reason: .notVisible)',app)
        self.assertIn('!engine.cancelling && (!engine.saveError || (pending.action.allowsRecovery && engine.recoveryNeedsChoice))',app)
