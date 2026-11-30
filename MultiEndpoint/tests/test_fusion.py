import base64, io, json, pathlib, struct, sys, tarfile, tempfile, unittest
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'tools'))
import trace_fusion as f
from import_sysdiagnose import extract

class Tests(unittest.TestCase):
 def setUp(self):
  self.t=tempfile.TemporaryDirectory();self.p=pathlib.Path(self.t.name)
 def tearDown(self):self.t.cleanup()
 def write(self,n,x):
  p=self.p/n;p.write_bytes(x if isinstance(x,bytes) else x.encode());return p
 def source(self,n,fmt,ep='Mac',verified=True,offset=0,scope='operator_selected'):
  return dict(id=n.replace('.','_'),endpoint=ep,format=fmt,path=n,clock=dict(offsetSecondsAdded=offset,verified=verified,basis='independently checked test clock' if verified else 'unverified'),targetScope=scope)
 def config(self,*sources,windows=()):return dict(schema=f.SCHEMA,experimentId='synthetic-test',sources=list(sources),manualWindows=list(windows))
 def runf(self,*s,windows=()):return f.fuse(self.config(*s,windows=windows),self.p)
 def lab(self):
  def ev(i,t,src,phase,code,channel='manual',details=None,dispatch=None):
   d=dict(id=i,epochSeconds=100+t,uptime=t,source=src,phase=phase,code=code,channel=channel,details=details or {})
   if dispatch:d['dispatchID']=dispatch
   return d
  mark=lambda mode:dict(scope='freeCapture',dashboardMode=mode,meaning='operatorIntentionOnly')
  e=[ev(1,1,'manual','marker','baseline',details=mark('music')),ev(2,3,'manual','marker','knownKey',details=mark('music')),ev(3,4,'observedInput','began','select','responder',dispatch='same'),ev(4,4,'observedInput','began','select','windowDispatch',dispatch='same'),ev(5,5,'manual','marker','physicalBack',details=mark('music')),ev(6,6,'manual','dashboardReaction','home',details=dict(meaning='operatorReportedDashboardState',scope='freeCapture',markerID='5',dashboardMode='music')),ev(7,7,'softwareSelfTest','selfTest','softwareBack','webkit'),ev(8,8,'manual','marker','observationChange',details=mark('home')),ev(9,9,'manual','marker','physicalBack',details=mark('home'))]
  return dict(schema='ReturnKeyLab-v2',build='test',status='closed',clockAnchor=dict(epochSeconds=100,uptime=0),events=e,totalEvents=len(e),droppedEvents=0,droppedCoverage=0,droppedMarkers=0,clockDiscontinuities=0,groups=[],coverage=[dict(startEpoch=100,endEpoch=112,startUptime=0,endUptime=12,active=True)])
 def test_lab_markers_and_reaction(self):
  self.write('lab.json',json.dumps(self.lab()));r=self.runf(self.source('lab.json','return_lab','NoRoot'));w=r['windows'];self.assertEqual(len(w),4);self.assertEqual(w[2]['operator_reported_reactions'],['home']);self.assertEqual(w[1]['observations'][0]['counts']['input'],1);self.assertFalse(r['physicalBackConfirmed']);self.assertEqual(w[3]['mode'],'home')
 def test_manual_selftest_not_input(self):
  self.write('lab.json',json.dumps(self.lab()));r=self.runf(self.source('lab.json','return_lab'));self.assertNotIn('input',r['windows'][2]['observations'][0]['counts']);self.assertEqual(r['windows'][2]['observations'][0]['counts']['selftest'],1)
 def test_unverified_clock(self):
  self.write('lab.json',json.dumps(self.lab()));self.write('can.log','(106.1) can0 123#AA\n');r=self.runf(self.source('lab.json','return_lab'),self.source('can.log','candump','Vehicle',False));self.assertEqual(r['windows'][2]['observations'][1]['status'],'clock_unverified')
 def test_payload_candidate_and_mode_reset(self):
  self.write('lab.json',json.dumps(self.lab()));self.write('can.log','\n'.join(f'({t}) can0 123#{h}' for t,h in [(100,'AA'),(101.5,'AA'),(103.5,'BB'),(105.1,'AA'),(106,'CC'),(107,'CC'),(109.1,'CC'),(112,'AA')]));r=self.runf(self.source('lab.json','return_lab'),self.source('can.log','candump','Vehicle'));w=r['windows'];self.assertEqual(w[2]['observations'][1]['newVsPriorSameModeBaseline'],1);self.assertEqual(w[2]['observations'][1]['candidatePatternReferences'][0]['count'],2);self.assertIsNone(w[3]['observations'][1]['newVsPriorSameModeBaseline'])
 def test_unknown_target_no_candidates(self):
  self.write('lab.json',json.dumps(self.lab()));self.write('can.log','(100) can0 123#AA\n(106) can0 123#CC\n(112) can0 123#AA\n');r=self.runf(self.source('lab.json','return_lab'),self.source('can.log','candump','Vehicle',scope='unverified'));self.assertNotIn('candidatePatternReferences',r['windows'][2]['observations'][1])
 def test_coverage_gap(self):
  d=self.lab();d['coverage']=[dict(startEpoch=100,endEpoch=104,startUptime=0,endUptime=4,active=True),dict(startEpoch=104,endEpoch=112,startUptime=4,endUptime=12,active=False)];self.write('l.json',json.dumps(d));r=self.runf(self.source('l.json','return_lab'));self.assertEqual(r['windows'][2]['observations'][0]['status'],'foreground_coverage_gap')
 def test_duplicate_sources(self):
  self.write('a.log','(100) can0 123#AA\n');self.write('b.log','(100) can0 123#AA\n');with_error=lambda:self.runf(self.source('a.log','candump'),self.source('b.log','candump'));self.assertRaises(ValueError,with_error)
 def test_invalid_can(self):
  self.write('can.log','(100) can0 888#AA\n');self.assertRaises(ValueError,lambda:self.runf(self.source('can.log','candump')))
 def test_vehicle_csv(self):
  self.write('v.csv','epochSeconds,channel,kind,code,payloadHex\n101,bench,bus_frame,event,AB\n');r=self.runf(self.source('v.csv','vehicle_csv','Vehicle'));self.assertEqual(r['sources'][0]['counts']['bus_frame'],1)
 def test_authorized_export(self):
  self.write('a.jsonl',json.dumps(dict(schema='NineBotTrace-AuthorizedEvent-v1',epochSeconds=100,kind='sdk_event',code='test',channel='authorized_sdk')));r=self.runf(self.source('a.jsonl','authorized_jsonl','Vehicle'));self.assertEqual(r['sources'][0]['counts']['sdk_event'],1);self.assertFalse(r['physicalBackConfirmed'])
 def test_root_status_only(self):
  self.write('r.json',json.dumps(dict(schema=1,generatedAt=100,startupRecent=False,rawDataIncluded=False)));r=self.runf(self.source('r.json','root_status','Root'));self.assertEqual(r['sources'][0]['counts'],{'context':1})
 def test_pklg_acl_not_context_extent(self):
  def rec(t,k,p):return struct.pack('>IIIB',len(p)+9,t,0,k)+p
  self.write('x.pklg',rec(100,2,b'\x01\x00\x00\x00')+rec(102,3,b'\x01\x00\x00\x00')+rec(200,0,b''));r=self.runf(self.source('x.pklg','pklg'));self.assertEqual(r['sources'][0]['observedExtentsNs'],[(100*f.NS,102*f.NS)])
 def test_pklg_little_endian(self):
  def rec(t,k,p):return struct.pack('<IIIB',len(p)+9,t,0,k)+p
  self.write('little.pklg',rec(100,2,b'\x01\x00\x00\x00')+rec(102,3,b'\x01\x00\x00\x00'))
  r=self.runf(self.source('little.pklg','pklg'));self.assertEqual(r['sources'][0]['meta']['endian'],'little');self.assertEqual(r['sources'][0]['observedExtentsNs'],[(100*f.NS,102*f.NS)])
 def test_same_mode_observation_change_invalidates_baseline(self):
  d=self.lab();d['events'][7]['details']['dashboardMode']='music';d['events'][8]['details']['dashboardMode']='music'
  self.write('lab.json',json.dumps(d));self.write('can.log','\n'.join(f'({t}) can0 123#{h}' for t,h in [(100,'AA'),(101.5,'AA'),(103.5,'BB'),(105.1,'AA'),(106,'CC'),(107,'CC'),(109.1,'CC'),(112,'AA')]))
  r=self.runf(self.source('lab.json','return_lab'),self.source('can.log','candump','Vehicle'));self.assertIsNone(r['windows'][3]['observations'][1]['newVsPriorSameModeBaseline'])
 def test_invalid_source_shape_rejected(self):
  self.assertRaises(ValueError,lambda:f.fuse(self.config(None),self.p))
 def test_gatt_incomplete_not_eligible(self):
  e=[dict(type='session_start',epochSeconds=100),dict(type='subscription',elapsedSeconds=0.1,charInstanceId='c',subscribed=True),dict(type='operator_marker',elapsedSeconds=1,marker='physicalBack',meaning='operatorIntentionOnly',dashboardMode='music'),dict(type='notification',elapsedSeconds=2,sequence=1,charInstanceId='c',characteristicUUID='x',hex='AA',base64='qg==',byteCount=1)]
  self.write('g.jsonl','\n'.join(json.dumps(x) for x in e));r=self.runf(self.source('g.jsonl','gatt_jsonl'));self.assertEqual(r['sources'][0]['loss']['incompleteSession'],1)
 def test_pklg_truncated(self):
  self.write('x.pklg',b'\x00'*10);self.assertRaises(ValueError,lambda:self.runf(self.source('x.pklg','pklg')))
 def test_pcap_microsecond(self):
  h=b'\xd4\xc3\xb2\xa1'+struct.pack('<HHIIII',2,4,0,0,64,1);self.write('x.pcap',h+struct.pack('<IIII',100,500000,1,1)+b'a');r=self.runf(self.source('x.pcap','pcap'));self.assertEqual(r['sources'][0]['observedExtentsNs'],[(100500000000,100500000000)])
 def test_pcapng_epb(self):
  def block(k,b):return struct.pack('<II',k,12+len(b))+b+struct.pack('<I',12+len(b))
  sh=block(0x0a0d0d0a,struct.pack('<IHHq',0x1a2b3c4d,1,0,-1));idb=block(1,struct.pack('<HHI',1,0,64));epb=block(6,struct.pack('<IIIII',0,0,100000000,1,1)+b'a\x00\x00\x00');self.write('x.pcapng',sh+idb+epb);r=self.runf(self.source('x.pcapng','pcapng'));self.assertEqual(r['sources'][0]['records'],1)
 def test_tshark_csv(self):
  self.write('t.csv','frame.time_epoch,frame.number,frame.protocols,frame.cap_len,frame.len\n100,1,eth:ip:udp,10,20\n');r=self.runf(self.source('t.csv','tshark_csv'));self.assertEqual(r['sources'][0]['loss']['truncatedPackets'],1)
 def test_gatt_mode(self):
  e=[dict(type='session_start',epochSeconds=100,tool='test'),dict(type='subscription',elapsedSeconds=0.1,charInstanceId='c',subscribed=True),dict(type='operator_marker',elapsedSeconds=1,marker='physicalBack',meaning='operatorIntentionOnly',dashboardMode='music'),dict(type='notification',elapsedSeconds=2,sequence=1,charInstanceId='c',characteristicUUID='x',hex='AA',base64='qg==',byteCount=1),dict(type='session_end',elapsedSeconds=3,totalNotifications=1,writeErrors=0)];self.write('g.jsonl','\n'.join(json.dumps(x) for x in e));r=self.runf(self.source('g.jsonl','gatt_jsonl','NoRoot'));self.assertEqual(r['windows'][0]['mode'],'music');self.assertEqual(r['windows'][0]['observations'][0]['counts']['notification'],1)
 def test_gatt_hex_base64_mismatch(self):
  e=[dict(type='session_start',epochSeconds=100),dict(type='notification',elapsedSeconds=2,sequence=1,hex='AA',base64='uw==',byteCount=1)];self.write('g.jsonl','\n'.join(json.dumps(x) for x in e));self.assertRaises(ValueError,lambda:self.runf(self.source('g.jsonl','gatt_jsonl')))
 def test_play(self):
  self.write('p.json',json.dumps(dict(events=[dict(kind='button.setting',run='x',sequence=1,time=100),dict(kind='udp.rx',run='x',sequence=2,time=101)])));r=self.runf(self.source('p.json','play_json'));self.assertEqual(r['sources'][0]['counts'],{'context':1,'network':1})
 def test_bad_json(self):self.assertRaises(ValueError,lambda:f.jload('{"x":1,"x":2}'))
 def test_no_clock_reference_window(self):
  self.write('can.log','(100) can0 123#AA\n');self.assertRaises(ValueError,lambda:self.runf(self.source('can.log','candump',verified=False),windows=[dict(source='can_log',startEpoch=100,endEpoch=101,action='physicalBack')]))
 def test_html_escaped(self):self.assertIn('&lt;script&gt;',f.render_html(dict(sources=[dict(id='<script>',endpoint='Mac',format='pklg',records=1,clockVerified=True,targetScope='unknown',warnings=[])],windows=[],limitations=[])))
 def test_sysdiagnose_import(self):
  a=self.p/'a.tar';d=b'PKLG fixture';
  with tarfile.open(a,'w') as t:
   m=tarfile.TarInfo('logs/Bluetooth/example.pklg');m.size=len(d);t.addfile(m,io.BytesIO(d));m=tarfile.TarInfo('other.txt');m.size=1;t.addfile(m,io.BytesIO(b'x'))
  out=self.p/'out';rows=extract(a,out);self.assertEqual(len(rows),1);self.assertEqual((out/'capture-01.pklg').read_bytes(),d);self.assertFalse((out/'other.txt').exists())
 def test_sysdiagnose_reject_traversal(self):
  a=self.p/'a.tar';
  with tarfile.open(a,'w') as t:
   m=tarfile.TarInfo('../evil.pklg');m.size=1;t.addfile(m,io.BytesIO(b'x'))
  self.assertRaises(ValueError,lambda:extract(a,self.p/'out'));self.assertFalse((self.p/'out').exists())
if __name__=='__main__':unittest.main()
