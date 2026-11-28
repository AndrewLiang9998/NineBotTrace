import copy,json,tempfile,unittest
from pathlib import Path
from b50_media import sanitize_media_capture,correlate_marks
from align_pklg_timeline import extract_stage_windows
from desktop_diagnostics_companion import merge_multi_source
import test_b28_operation

class B51FusionTests(unittest.TestCase):
    def fixture(self):
        events=[dict(sequence=1,elapsedSeconds=1,kind='observing',routes=['bluetoothA2DP'],volumeLevel=.5),dict(sequence=2,elapsedSeconds=2,kind='seekForward',seekPhase='begin'),dict(sequence=3,elapsedSeconds=3,kind='seekForward',seekPhase='end'),dict(sequence=4,elapsedSeconds=4,kind='skipBackward',skipSeconds=5),dict(sequence=5,elapsedSeconds=5,kind='volume',before=.5,after=.7)]
        return dict(total=5,omitted=0,counts={'observing':1,'seekForward':2,'skipBackward':1,'volume':1},events=events,recentEvents=events,last=events[-1],lastVolume=.7,lastRoutes=['bluetoothA2DP'],volumeDirections={'up':1,'down':0})
    def test_metadata_lossless(self):
        f=self.fixture();self.assertEqual(sanitize_media_capture(f),f)
    def test_reject_phase_and_ring_contradiction(self):
        for key,value in [('seekPhase','invalid'),('skipSeconds',5)]:
            f=self.fixture();f['events'][1][key]=value
            with self.assertRaises(ValueError):sanitize_media_capture(f)
        f=self.fixture();f['recentEvents']=copy.deepcopy(f['events']);f['recentEvents'][1]['elapsedSeconds']=2.1
        with self.assertRaises(ValueError):sanitize_media_capture(f)
    def test_reject_invalid_direction_and_route(self):
        for key,value in [('volumeDirections',{'up':2,'down':0}),('lastVolume',1.01),('lastRoutes',['private name'])]:
            f=self.fixture();f[key]=value
            with self.assertRaises(ValueError):sanitize_media_capture(f)
    def test_legacy_fields_optional(self):
        f=self.fixture()
        for k in ('recentEvents','lastVolume','lastRoutes','volumeDirections'):del f[k]
        self.assertEqual(sanitize_media_capture(f),f)
    def test_correlation_deduplicates_detail_copies_not_physical_events(self):
        f=self.fixture();result=correlate_marks([dict(expected='right',elapsedSeconds=3)],f,None,0)
        self.assertEqual(len(result['marks'][0]['nearbyLive']),4)
        self.assertEqual(result['liveOmitted'],0)
        self.assertTrue(result['associationOnly'])
    def test_missing_projection_is_not_failure(self):
        r={'clockValid':True,'outcome':'notTested','timeline':[dict(stage=s,epochSeconds=t,elapsedSeconds=t-100) for s,t in [('baselineStart',100),('baselineDone',108),('userProjectionSkipped',130),('observationDone',138)]]}
        windows=extract_stage_windows(r,pad_seconds=0)
        self.assertEqual(windows[1]['end'],130);self.assertIn('车把',windows[1]['name'])
        op=test_b28_operation.OperationB28Tests().sample();op['mediaCapture']=self.fixture();r['operationEvidence']=op
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/'report.json';path.write_text(json.dumps(r));m=merge_multi_source(path,None,None)
        self.assertEqual(m['wizardOutcome'],'notTested');self.assertEqual(m['wizardOperationEvidence']['mediaCapture'],self.fixture());self.assertEqual(m['rejectedEventCount'],0)
