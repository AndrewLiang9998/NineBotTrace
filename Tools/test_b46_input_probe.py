import copy, unittest
from pathlib import Path
import test_b28_operation
from desktop_diagnostics_companion import sanitize_operation_evidence, sanitize_wizard_quality

ROOT = Path(__file__).resolve().parents[1]
class InputProbeTests(unittest.TestCase):
    def sample(self):
        sample=test_b28_operation.OperationB28Tests().sample()
        sample['inputEvents'][0]['channel']='gameController'
        sample['inputProbe']={'controllerCount':1,'keyboardStatus':'observing','marks':[{'elapsedSeconds':10.0,'expected':'up','private':'ignore'}]}
        return sample
    def test_channel_and_mark_preserved_without_private_fields(self):
        result, err = sanitize_operation_evidence({'operationEvidence':self.sample()})
        self.assertEqual(err,0)
        self.assertEqual(result['inputEvents'][0]['channel'],'gameController')
        self.assertEqual(result['inputProbe']['marks'],[{'elapsedSeconds':10.0,'expected':'up'}])
        self.assertEqual(result['controllerInputs']['up'],1)
    def test_invalid_channel_and_marks(self):
        for change in (lambda s:s['inputEvents'][0].update(channel='gcKeyboard'),lambda s:s['inputProbe'].update(controllerCount=True),lambda s:s['inputProbe']['marks'][0].update(elapsedSeconds=900),lambda s:s['inputProbe'].update(marks=s['inputProbe']['marks']*65),lambda s:s['inputProbe'].update(keyboardStatus='bogus'),lambda s:s['inputProbe'].update(marks=[{'elapsedSeconds':12,'expected':'up'},{'elapsedSeconds':11,'expected':'down'}])):
            sample=self.sample(); change(sample)
            self.assertEqual(sanitize_operation_evidence({'operationEvidence':sample}),(None,1))
    def test_public_foreground_routes_and_manual_marks(self):
        engine=(ROOT/'App/UnifiedCaptureEngine.swift').read_text()
        for token in ('controller.physicalInputProfile','let device = GCKeyboard.coalesced','profile.keyChangedHandler == nil','inputInbox.pauseAll()','inbox.offer(','keyboard == nil','markExpectedInput','keyboardInput.keyChangedHandler = nil','releaseKeyboard()'):
            self.assertIn(token,engine)
        mark=engine.split('func markExpectedInput(_ kind:',1)[1].split('func focusedInput',1)[0]
        self.assertNotIn('observeInput(',mark)
    def test_archive_hid_summary_allowlist_and_counts(self):
        item={"structure":"archiveChecked","records":None,"fileBytes":1000,"archiveFormat":"tarGzip","archiveMembers":3,
              "archiveHID":{"members":[{"records":20,"hid":{"confirmed":18,"candidates":2,"private":"ignore"}}],"unreadable":1}}
        _,logs,err=sanitize_wizard_quality({"logChecks":[item]})
        self.assertEqual(err,0)
        self.assertEqual(logs[0]["archiveHID"],{"members":[{"records":20,"hid":{"confirmed":18,"candidates":2}}],"unreadable":1})
        item["archiveHID"]["members"][0]["hid"]["candidates"]=3
        self.assertEqual(sanitize_wizard_quality({"logChecks":[item]})[2],1)
        item["archiveHID"]["members"][0]["hid"]["candidates"]=2
        item["archiveHID"]["unreadable"]=3
        self.assertEqual(sanitize_wizard_quality({"logChecks":[item]})[2],1)
    def test_old_summary_remains_compatible(self):
        self.assertEqual(sanitize_operation_evidence({'operationEvidence':test_b28_operation.OperationB28Tests().sample()})[1],0)
