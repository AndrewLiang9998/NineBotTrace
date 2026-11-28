import json, re, tempfile, unittest, wave, struct
from pathlib import Path
from desktop_diagnostics_companion import merge_multi_source, sanitize_extended_wizard_metadata
import test_b28_operation

ROOT=Path(__file__).resolve().parents[1]
class B52ResponsivenessTests(unittest.TestCase):
    def test_button_mode_no_operation_radio(self):
        eng=(ROOT/'App/UnifiedCaptureEngine.swift').read_text()
        self.assertIn('if !buttonOnly { central = CBCentralManager',eng)
        self.assertIn('guard !buttonOnly, checkBudget()',eng)
        self.assertIn('buttonOnly: draft.buttonOnly == true',eng)
        self.assertIn('draft.buttonOnly=buttonOnly',eng)
    def test_radio_hotpath_aggregate_only(self):
        eng=(ROOT/'App/UnifiedCaptureEngine.swift').read_text()
        callbacks=re.findall(r'func centralManager\(_ central: CBCentralManager, didDiscover.*?\n    }',eng,re.S)
        self.assertEqual(len(callbacks),2)
        for c in callbacks:
            self.assertNotIn('DispatchQueue.main.async',c)
            self.assertNotIn('Task {',c)
            self.assertNotIn('checkpointIfNeeded()',c)
        self.assertIn('flushRadioBatch()\n        onCheckpoint(evidence)',eng)
        self.assertIn('token.matches(sessionID: draft.id, operationID: operationID) { mergeBroadcastStats(batch.stats) }',eng)
    def test_precomputed_finite_tones(self):
        p=(ROOT/'NineBotTrace.xcodeproj/project.pbxproj').read_text()
        app=(ROOT/'App/MediaInputProbe.swift').read_text()
        self.assertIn('AVAudioPlayer(contentsOf:url)',app);self.assertNotIn('func wave(',app)
        for i in range(2):
            name=f'DiagnosticTone{i}.wav';self.assertIn(f'App/Resources/{name}',p)
            with wave.open(str(ROOT/'App/Resources'/name)) as w:
                self.assertEqual((w.getnchannels(),w.getsampwidth(),w.getframerate(),w.getnframes()),(1,2,16000,960000))
                w.setpos(16000);a=struct.unpack('<1600h',w.readframes(1600));self.assertGreater(max(abs(x) for x in a),100)
                self.assertLess(max(abs(x) for x in a),5000)
    def test_build_provenance_roundtrip(self):
        op=test_b28_operation.OperationB28Tests().sample()
        for key in ('foregroundCallbacks','backgroundCallbacks','foregroundScanStarts','backgroundScanStarts'):op[key]=0
        op.pop('activityObservation',None)
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'report.json';p.write_text(json.dumps(dict(captureBuild='0.9.24-B52',buttonOnly=True,operationEvidence=op)))
            m=merge_multi_source(p,None,None)
        self.assertEqual(m['wizardCaptureBuild'],'0.9.24-B52');self.assertIs(m['wizardButtonOnly'],True)
        self.assertEqual(m['metadataFieldErrors'],[])
    def test_contradictory_mode_and_unknown_legacy(self):
        v,err=sanitize_extended_wizard_metadata(dict(buttonOnly=True,operationEvidence={'foregroundCallbacks':12}))
        self.assertNotIn('wizardButtonOnly',v);self.assertIn('buttonOnly_invalid',err)
        v,err=sanitize_extended_wizard_metadata(dict(tool='NineBotTrace-OneButtonWizard-0.9.19-B47'))
        self.assertNotIn('wizardCaptureBuild',v);self.assertEqual(err,[])
