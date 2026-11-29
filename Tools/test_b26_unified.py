"""Synthetic tests for unified flow metadata and compatibility, no device access."""
from source_layout import app_source
import json
import tempfile
import unittest
from pathlib import Path
import desktop_diagnostics_companion as comp
ROOT=Path(__file__).resolve().parents[1]
class UnifiedB26(unittest.TestCase):
    def window(self, signal=None):
        v=dict(status='completed',activeSeconds=8,callbacks=3,distinctObserved=2,likelyCandidates=0,distinctLimitReached=False)
        if signal is not None:v['signal']=signal
        return v
    def test_signal_retained_without_unknown_fields(self):
        raw=self.window(dict(validSamples=2,weakSamples=1,unavailableSamples=1,identity='DO_NOT_EXPORT'))
        observations,_,invalid=comp.sanitize_wizard_quality({'before':{'bleWindow':raw}})
        self.assertEqual(invalid,0)
        self.assertEqual(observations['before']['signal'],dict(validSamples=2,weakSamples=1,unavailableSamples=1))
        self.assertNotIn('DO_NOT_EXPORT',json.dumps(observations))
    def test_signal_invalid_rejects_window(self):
        for signal in ([],{'validSamples':3,'weakSamples':4,'unavailableSamples':0}, {'validSamples':1,'weakSamples':0,'unavailableSamples':1}, {'validSamples':True,'weakSamples':0,'unavailableSamples':2}):
            observations,_,invalid=comp.sanitize_wizard_quality({'after':{'bleWindow':self.window(signal)}})
            self.assertEqual(observations,{})
            self.assertEqual(invalid,1)
    def test_log_sizes_and_integrity(self):
        good={'structure':'validRecords','records':2,'fileBytes':26,'bytesInspected':26}
        _,logs,invalid=comp.sanitize_wizard_quality({'logChecks':[good,{**good,'bytesInspected':13},{'structure':'notInspected','records':None,'fileBytes':42}]})
        self.assertEqual(invalid,1)
        self.assertEqual(logs,[good,{'structure':'notInspected','records':None,'fileBytes':42}])
    def test_notes_network_and_foreground_are_independent(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'report.json'
            p.write_text(json.dumps({'clockValid':True,'timeline':[{'epochSeconds':100,'stage':'leftForeground'},{'epochSeconds':101,'stage':'returnedForeground'},{'epochSeconds':102,'stage':'reopenedAfterBackground'}], 'userNotes':{'buttons':'responded','stability':'interrupted','unknown':'PRIVATE'},'before':{'network':'当前网络身份未知','networkChangedDuringObservation':True,'bleWindow':self.window()}}),encoding='utf-8')
            result=comp.merge_multi_source(p,None,None)
            self.assertEqual(result['emittedTimelineCount'],3)
            self.assertEqual(result['wizardUserNotes'],{'buttons':'responded','stability':'interrupted'})
            self.assertEqual(result['wizardNetworkObservations']['before']['networkChangedDuringObservation'],True)
            self.assertNotIn('PRIVATE',json.dumps(result))
    def test_bad_network_and_notes_rejected(self):
        notes, networks, invalid=comp.sanitize_wizard_extras({'userNotes':{'buttons':'PRIVATE','stability':'notChecked'},'after':{'network':'疑似仪表网络（未确认归属）','networkChangedDuringObservation':True}})
        self.assertEqual(notes,{'stability':'notChecked'})
        self.assertEqual(networks['after']['network'],'当前网络身份未知')
        self.assertEqual(invalid,2)
    def test_legacy_without_extras(self):
        self.assertEqual(comp.sanitize_wizard_extras({'before':{'bleWindow':self.window()}}),({}, {}, 0))
    def test_single_entry_and_batch_guards(self):
        app=app_source()
        home=app.split('struct TraceHome: View',1)[1].split('struct UnifiedAdvancedTools',1)[0]
        self.assertIn('CaptureStudioView()',home)
        self.assertNotIn('OneButtonWizardView()',home)
        self.assertNotIn('NavigationLink',home)
        studio=(ROOT/'App/CaptureStudioView.swift').read_text(encoding='utf-8')
        self.assertIn('case fullCapture, buttons, returnLab, bluetooth, projection, logs',studio)
        self.assertIn('OneButtonWizardView(launchMode: .full, studioMode: true)',studio)
        self.assertIn('OneButtonWizardView(launchMode: .buttons, studioMode: true)',studio)
        for token in ['.disabled(!engine.toolsAvailable || presentingOrTransitioning)','picker.allowsMultipleSelection = true','WizardImportPolicy.accepts','for source in sources','self.draft.localLogs.append(receipt); checks.append(check)','self.mark(.logRetained); self.persist()','WizardImportPolicy.allSaved','result.success, canContinue(request), phase == .active','wizard.notes','return [summary, manifest] + urls','home.pklgFilter','home.lanProbe']:
            self.assertIn(token,app)
if __name__=='__main__':unittest.main()
