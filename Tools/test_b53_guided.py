import unittest,copy,json,tempfile
from pathlib import Path
from b53_guided import sanitize_guided_keys,correlate_guided
from desktop_diagnostics_companion import sanitize_operation_evidence,merge_multi_source
import test_b28_operation

ROOT=Path(__file__).resolve().parents[1]
def guide():
    return {'groups':[{'id':1,'expected':'up','startedSeconds':10,'endedSeconds':22,'phase':'confirmed','mediaTestAtStart':False,'attempts':[{'number':i+1,'startSeconds':t,'endSeconds':t+2.5,'down':0,'up':0,'repeated':0,'media':0,'volume':0} for i,t in enumerate((11.5,15,18.5))]}]}

class GuidedB53Tests(unittest.TestCase):
    def test_validate_and_merge(self):
        g=guide();self.assertEqual(sanitize_guided_keys(g,finished=True),g)
        op=test_b28_operation.OperationB28Tests().sample();op['guidedKeys']=g
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'report.json';p.write_text(json.dumps(dict(captureBuild='0.9.25-B53',operationEvidence=op)))
            r=merge_multi_source(p,None,None)
        self.assertEqual(r['wizardOperationEvidence']['guidedKeys'],g);self.assertEqual(r['metadataFieldErrors'],[])
    def test_invalid_and_simulation(self):
        for field,value in [('phase','confirmed'),('id',2),('endedSeconds',10),('mediaTestAtStart',1)]:
            g=guide();g['groups'][0][field]=value
            if field=='phase':g['groups'][0]['attempts'].pop()
            with self.assertRaises(ValueError):sanitize_guided_keys(g,finished=True)
        g=guide();g['groups'][0]['attempts'][1]['startSeconds']=13
        with self.assertRaises(ValueError):sanitize_guided_keys(g,finished=True)
        g=guide();g['groups'][0]['phase']='interrupted'
        with self.assertRaises(ValueError):sanitize_guided_keys(g,finished=True)
        op=test_b28_operation.OperationB28Tests().sample();op['guidedKeys']=guide();op['simulated']=True
        self.assertEqual(sanitize_operation_evidence({'operationEvidence':op})[1],1)
        op=test_b28_operation.OperationB28Tests().sample();op['guidedKeys']=guide();op['guidedKeys']['groups'][0]['attempts'][0]['down']=1
        self.assertEqual(sanitize_operation_evidence({'operationEvidence':op})[1],1)
    def test_hypothesis_three_windows_no_overlap(self):
        r={'operationEvidence':{'guidedKeys':guide()}};spec={'start':1000,'end':1040,'origin':1000}
        # first end boundary is excluded; second and third remain distinct
        meta={'records':[(t,'ACL_RX',None) for t in (1012,1014,1016,1019)],'hid_details':[(1012,'confirmed',1),(1014,'confirmed',1),(1016,'confirmed',1),(1019,'candidate',2)],'protocol_evidence':{'hidSamples':[{'recordIndex':1,'sourceAlias':1,'patternAlias':3,'confirmed':True}]},'hid_sample_epochs':[1012],'truncated':False}
        out=correlate_guided(r,meta,spec,0,True)
        self.assertEqual(out['status'],'clockOffsetHypothesis');a=out['groups'][0]['attempts']
        self.assertEqual([x['offline']['confirmedHID'] for x in a],[1,1,0]);self.assertEqual([x['offline']['candidateHID'] for x in a],[0,0,1]);self.assertEqual(a[0]['offline']['retainedHIDPatterns'][0]['patternAlias'],3)
        self.assertEqual(correlate_guided(r,{**meta,'truncated':True},spec,0,True)['status'],'alignmentUnavailable')
    def test_missing_logs_not_success(self):
        r={'operationEvidence':{'guidedKeys':guide()}}
        m={'records':[],'hid_details':[],'protocol_evidence':{},'truncated':False}
        out=correlate_guided(r,m,{'start':1000,'end':1040,'origin':1000},0,True)
        self.assertTrue(all(x['offline']['status']=='noRecordsObserved' and not x['offline']['continuousCoverageProven'] for x in out['groups'][0]['attempts']))
        self.assertIsNone(correlate_guided({},m,None,0,False))
    def test_source_integration(self):
        eng=(ROOT/'App/UnifiedCaptureEngine.swift').read_text();view=(ROOT/'App/UnifiedCaptureView.swift').read_text();pbx=(ROOT/'NineBotTrace.xcodeproj/project.pbxproj').read_text()
        self.assertIn('if !force && evidence.guidedKeys?.timed == true { return }',eng)
        self.assertIn('interruptGuided(.background)',eng);self.assertIn('guideTimer?.invalidate()',eng)
        self.assertIn('Core/GuidedKeys.swift',pbx);self.assertIn('wizard.guided.confirm',view)
        self.assertNotIn('observePublicInput',eng.split('func markExpectedInput(_ kind:',1)[1].split('func setFocusedInputAvailable',1)[0])
