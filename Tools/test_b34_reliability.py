"""Synthetic B34 compatibility tests. No real device, traffic or credentials."""
from pathlib import Path
import unittest
import tempfile, hashlib, json
import verify_export_manifest as verify
import desktop_diagnostics_companion as comp
import test_b28_operation as old
ROOT=Path(__file__).resolve().parents[1]
class B34Tests(unittest.TestCase):
    def sample(self):
        raw=old.OperationB28Tests().sample()
        raw['pathHealth']={'samples':3,'satisfied':1,'requiresConnection':1,'unsatisfied':1,'unknown':0,'last':'unsatisfied','unrelated':'DO_NOT_EXPORT'}
        return raw
    def test_metadata_allowlist_and_old_version(self):
        raw=self.sample()
        result,errors=comp.sanitize_operation_evidence({'operationEvidence':raw})
        self.assertEqual(errors,0)
        self.assertNotIn('unrelated',result['pathHealth'])
        self.assertEqual(result['pathHealth']['last'],'unsatisfied')
        del raw['pathHealth']
        self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':raw})[1],0)
    def test_inconsistent_health_rejected(self):
        for changes in ({'samples':4},{'last':'unknown'},{'last':None},{'unsatisfied':True},{'satisfied':10**100}):
            raw=self.sample();raw['pathHealth'].update(changes)
            self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':raw}),(None,1))
    def test_mixed_destination_is_not_complete(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            names=['diagnostic-summary.json','original-00000000-0000-0000-0000-000000000001.pklg']
            entries=[]
            for name in names:
                data=b'synthetic'; (root/name).write_bytes(data)
                entries.append(dict(fileID=name,bytes=len(data),sha256=hashlib.sha256(data).hexdigest(),verification='verified_local'))
            (root/'integrity-manifest.json').write_text(json.dumps(dict(schemaVersion=1,scope='local_pre_export',files=entries)))
            self.assertTrue(verify.verify(root)['verified'])
            (root/'unrelated.txt').write_text('unrelated')
            self.assertTrue(verify.verify(root)['verified'])
            (root/'original-00000000-0000-0000-0000-000000000002.pklg').write_bytes(b'old')
            result=verify.verify(root)
            self.assertFalse(result['verified']); self.assertEqual(result['unlistedManagedFiles'],1)
    def test_system_event_and_recovery_wiring(self):
        code=(ROOT/'App/UnifiedCaptureEngine.swift').read_text(encoding='utf-8')
        for token in ('Notification.Name.GCControllerDidConnect','.GCControllerDidDisconnect','removeObserver(observer)','checkpointThrottle.shouldPublish','confirmScanState()','scanConfirmation.request(background: background)','central.state == .poweredOn, central.isScanning','recoveryPointer = loaded','WizardLocalFiles.preserveRecord(archive, root: root)'):
            self.assertIn(token,code)
        self.assertIn('WizardLocalFiles.checksMatchReceipts', (ROOT/'Core/WizardEvidence.swift').read_text())
        self.assertIn('saved.isValid(step: step)', code)
        self.assertNotIn('GCController.shouldMonitorBackgroundEvents =',code)
if __name__=='__main__':unittest.main()
