from source_layout import app_source
import json, tempfile, unittest
from pathlib import Path
import desktop_diagnostics_companion as comp
ROOT=Path(__file__).resolve().parents[1]
class B24Workflow(unittest.TestCase):
    def test_new_mobile_metadata_merged_without_extra_fields(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'report.json'
            p.write_text(json.dumps({'timeline':[], 'clockValid':True, 'before':{'bleWindow':{'status':'completed','activeSeconds':8.0,'callbacks':10,'distinctObserved':4,'likelyCandidates':1,'distinctLimitReached':False,'extra':'DO_NOT_EXPORT'}}, 'logChecks':[{'structure':'validRecords','records':1,'extra':'DO_NOT_EXPORT'}]}))
            r=comp.merge_multi_source(p,None,None)
            self.assertEqual(r['wizardBLEObservations']['before']['callbacks'],10)
            self.assertEqual(r['wizardLogChecks'],[{'structure':'validRecords','records':1}])
            self.assertNotIn('DO_NOT_EXPORT',json.dumps(r))
    def test_legacy_report_does_not_invent_new_ble_data(self):
        observed,logs,invalid=comp.sanitize_wizard_quality({'before':{'bluetoothAvailable':True}})
        self.assertEqual((observed,logs,invalid),({},[],0))
    def test_invalid_quality_fields_rejected(self):
        bad={'status':'completed','activeSeconds':8.0,'callbacks':1,'distinctObserved':2,'likelyCandidates':0,'distinctLimitReached':False}
        observed,logs,invalid=comp.sanitize_wizard_quality({'before':{'bleWindow':bad},'logChecks':[{'structure':'not-a-state','records':0}]})
        self.assertEqual((observed,logs,invalid),({},[],2))
    def test_core_flow_has_real_export_and_existing_tools(self):
        app=app_source()
        self.assertIn('已停车，开始采集',(ROOT/'Core/WizardEvidence.swift').read_text(encoding='utf-8'))
        self.assertIn('CaptureFolderExport(files: urls',app)
        self.assertIn('present(.exportReport([summary, manifest]))',app)
        self.assertIn('wizard.originalTransfer',app)
        self.assertIn('home.pklgFilter',app)
        self.assertIn('home.lanProbe',app)
        self.assertIn('self.central?.isScanning == true',app)
        self.assertIn('CBCentralManagerScanOptionAllowDuplicatesKey: true',app)
        self.assertIn('case .unauthorized: finish(.unauthorized)',app)
        self.assertIn('case .poweredOff: finish(.poweredOff)',app)
        self.assertIn('case .resetting, .unknown:',app)
if __name__=='__main__':unittest.main()
