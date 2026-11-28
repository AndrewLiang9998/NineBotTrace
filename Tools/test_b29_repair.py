"""Synthetic compatibility regressions; no live device, network or original logs."""
from source_layout import app_source
import unittest, json, tempfile
from pathlib import Path
import desktop_diagnostics_companion as comp
import test_b28_operation as old
ROOT = Path(__file__).resolve().parents[1]
class B29RepairTests(unittest.TestCase):
    def test_old_valid_operation_and_counter_mismatch(self):
        sample=old.OperationB28Tests().sample()
        self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':sample})[1],0)
        sample['controllerInputs']['up']=2
        self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':sample}),(None,1))
        sample['omittedInputEvents']=1
        self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':sample})[1],0)
    def test_large_elapsed_does_not_crash(self):
        sample=old.OperationB28Tests().sample()
        sample['inputEvents'][0]['elapsedSeconds']=10**1000
        self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':sample}),(None,1))
    def test_simulation_cannot_report_scan_start(self):
        sample=old.OperationB28Tests().sample()
        for k in ('foregroundCallbacks','backgroundCallbacks','pathUpdates','wifiPathUpdates'):sample[k]=0
        sample['controllerInputs']['up']=0;sample['inputEvents']=[];sample['simulated']=True
        self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':sample}),(None,1))
    def test_monitor_recovery_and_async_local_export_wiring(self):
        app=app_source()
        store=(ROOT/'Core/LocalCaptureStore.swift').read_text(encoding='utf-8')
        self.assertIn('case .pause: stop(reason: .sessionStopped); return false',app)
        self.assertIn('if !self.saveError { self.persist() }',app)
        self.assertIn('!monitor.isRunning { endOperationMonitor() }',app)
        self.assertIn('if let monitor = operationMonitor, monitor.isRunning',app)
        self.assertIn('await engine.retainedFilesForLocalTransfer()',app)
        self.assertIn('try store.verifiedOriginal($0, for: id)',app)
        self.assertIn('== receipt.sha256',store)
        self.assertIn('.disabled(engine.preparingTransfer)',app)
        self.assertIn('WizardExportReturn.matches(expectedNames: expectedNames, returned: urls)', (ROOT/'App/CaptureGuide.swift').read_text(encoding='utf-8'))
if __name__=='__main__':unittest.main()
