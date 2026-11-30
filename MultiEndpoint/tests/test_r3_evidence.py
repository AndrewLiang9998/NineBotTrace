import hashlib,json, pathlib, sys, unittest
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parent))
import test_fusion
import trace_fusion as f

# Reuse the fixture helpers without inheriting the previous 28 test methods.
class R3EvidenceTests(unittest.TestCase):
    setUp=test_fusion.Tests.setUp; tearDown=test_fusion.Tests.tearDown; write=test_fusion.Tests.write; source=test_fusion.Tests.source; config=test_fusion.Tests.config; runf=test_fusion.Tests.runf; lab=test_fusion.Tests.lab
    def gatt(self, extras=(), *, complete=True, valid_sidecar=True, count=None):
        rows=[dict(type='session_start',epochSeconds=100,tool='test'),dict(type='subscription',elapsedSeconds=0.1,charInstanceId='instance1',subscribed=True)]
        rows += list(extras)
        n=sum(x.get('type')=='notification' for x in rows)
        rows.append(dict(type='session_end',elapsedSeconds=10,totalNotifications=n if count is None else count,complete=complete,writeErrors=0,expectedLines=len(rows)+1))
        data='\n'.join(json.dumps(x) for x in rows)+'\n'; self.write('g.jsonl',data)
        if valid_sidecar is not None:
            self.write('g.jsonl.sha256.json',json.dumps(dict(expectedSHA256=hashlib.sha256(data.encode()).hexdigest() if valid_sidecar else '0'*64, expectedLines=len(rows), writeErrors=0,verifiedAfterSync=True)))
        return self.runf(self.source('g.jsonl','gatt_jsonl','NoRoot'))
    @staticmethod
    def marker(t,tag,count,mode='music'):
        return dict(type='operator_marker',elapsedSeconds=t,marker=tag,meaning='operatorIntentionOnly',dashboardMode=mode,notificationCountAtMarker=count)
    @staticmethod
    def notification(t,seq,instance='instance1'):
        return dict(type='notification',elapsedSeconds=t,sequence=seq,charInstanceId=instance,characteristicUUID='same-uuid',hex='AA',base64='qg==',byteCount=1)
    def test_paused_input_is_not_counted_in_window(self):
        d=self.lab();d['coverage']=[dict(startEpoch=100,endEpoch=103,startUptime=0,endUptime=3,active=True),dict(startEpoch=103,endEpoch=112,startUptime=3,endUptime=12,active=False)]
        self.write('lab.json',json.dumps(d));r=self.runf(self.source('lab.json','return_lab'));row=r['windows'][1]['observations'][0]
        self.assertNotIn('input',row['counts']);self.assertEqual(row['excludedInputCounts']['input'],2);self.assertEqual(row['status'],'foreground_coverage_gap')
    def test_missing_coverage_not_positive(self):
        d=self.lab();d['coverage']=[];self.write('lab.json',json.dumps(d));r=self.runf(self.source('lab.json','return_lab'),windows=[dict(source='lab_json',startEpoch=103,endEpoch=105,action='knownKey',mode='music')]);row=r['windows'][0]['observations'][0]
        self.assertNotIn('input',row['counts']);self.assertEqual(row['status'],'foreground_coverage_gap')
    def test_unknown_session_state_fails_closed(self):
        d=self.lab();d['status']='success';self.write('lab.json',json.dumps(d));self.assertRaises(ValueError,lambda:self.runf(self.source('lab.json','return_lab')))
    def test_recovered_state_explicit_loss(self):
        d=self.lab();d['status']='recoveredInterrupted';self.write('lab.json',json.dumps(d));r=self.runf(self.source('lab.json','return_lab'));self.assertEqual(r['sources'][0]['loss']['incompleteSession'],1)
    def test_gatt_valid_sidecar_and_count(self):
        r=self.gatt([self.marker(1,'baseline',0),self.notification(2,1),self.marker(3,'physicalBack',1),self.notification(4,2)])
        self.assertTrue(r['sources'][0]['meta']['integritySidecarVerified']);self.assertNotIn('sidecarNotVerified',r['sources'][0]['loss'])
    def test_gatt_sidecar_missing_or_wrong(self):
        for valid in (None,False):
            with self.subTest(valid=valid):
                r=self.gatt([self.marker(1,'physicalBack',0),self.notification(2,1)],valid_sidecar=valid)
                self.assertFalse(r['sources'][0]['meta']['integritySidecarVerified']);self.assertEqual(r['sources'][0]['loss']['sidecarNotVerified'],1)
    def test_gatt_incomplete_marker_or_count_mismatch(self):
        r=self.gatt([self.marker(1,'physicalBack',9),self.notification(2,1)],complete=False,count=4);loss=r['sources'][0]['loss']
        self.assertEqual(loss['markerCountMismatch'],1);self.assertEqual(loss['completionNotVerified'],1);self.assertEqual(loss['notificationCountMismatch'],1)
    def test_gatt_restoration_gap(self):
        r=self.gatt([dict(type='restoration_gap',elapsedSeconds=0.5),self.marker(1,'physicalBack',0),self.notification(2,1)])
        self.assertEqual(r['sources'][0]['loss']['restorationGaps'],1)
    def test_gatt_instances_separate(self):
        r=self.gatt([dict(type='subscription',elapsedSeconds=0.2,charInstanceId='instance2',subscribed=True),self.marker(1,'physicalBack',0),self.notification(2,1),self.notification(3,2,'instance2')]);self.assertEqual(r['windows'][0]['observations'][0]['distinctPayloadPatterns'],2)
    def test_overlapping_windows_no_baseline(self):
        self.write('c.log','(100) can0 123#AA\n(101) can0 123#BB\n(104) can0 123#CC\n(107) can0 123#AA\n');src=self.source('c.log','candump','Vehicle')
        windows=[dict(source=src['id'],startEpoch=100,endEpoch=105,action='baseline',mode='music'),dict(source=src['id'],startEpoch=103,endEpoch=106,action='physicalBack',mode='music')]
        r=self.runf(src,windows=windows);self.assertTrue(all(w['overlappingOriginWindow'] for w in r['windows']));self.assertTrue(all(not w['observations'][0]['baselineComparisonEligible'] for w in r['windows']))
    def test_no_positive_control_is_unknown_not_zero(self):
        self.write('c.log','(100) can0 123#AA\n(101) can0 123#BB\n(104) can0 123#CC\n(107) can0 123#AA\n');src=self.source('c.log','candump','Vehicle')
        windows=[dict(source=src['id'],startEpoch=100,endEpoch=102,action='baseline',mode='music'),dict(source=src['id'],startEpoch=103,endEpoch=106,action='physicalBack',mode='music')]
        r=self.runf(src,windows=windows);self.assertIsNone(r['windows'][1]['observations'][0]['sharedWithPriorKnownKey'])
    def test_missing_gatt_marker_time_is_rejected(self):
        self.assertRaises(ValueError,lambda:self.gatt([dict(type='operator_marker',marker='physicalBack',meaning='operatorIntentionOnly',notificationCountAtMarker=0)]))
if __name__=='__main__': unittest.main()
