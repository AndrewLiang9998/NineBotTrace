"""Regression tests against actual R9 code, not a mocked native app."""
import hashlib, json, os, pathlib, struct, sys, tempfile, unittest, zipfile, warnings
ROOT=pathlib.Path(__file__).resolve().parents[1]
sys.path[:0]=[str(ROOT/'tools'),str(ROOT/'legacy'),str(ROOT/'ios_patch')]
from audit_bundle import inspect_bundle
from att_inventory import Session,uuid
from audit_return_packets import records
from apply_local_patch import apply,verify_generated,digest,MANIFEST
from trace_fusion import load_source

def b(x):return bytes.fromhex(x)
class Bundle(unittest.TestCase):
 def setUp(self):
    self.tmp=tempfile.TemporaryDirectory();self.root=pathlib.Path(self.tmp.name);self.path=self.root/'a.zip';self.out=self.root/'audit'
    self.raw=b'{"schema":"unrecognized"}';self.name='evidence/EvidenceImports-v1/example/original.json'
 def tearDown(self):self.tmp.cleanup()
 def write(self,*,digest_override=None,extra=None,entry_override=None,missing=False,duplicate=False,manifest_text=None):
    e=dict(relativePath=self.name,originalRelativePath=self.name.removeprefix('evidence/'),bytes=len(self.raw),sha256=digest_override or hashlib.sha256(self.raw).hexdigest());e.update(entry_override or {})
    with zipfile.ZipFile(self.path,'w',compression=zipfile.ZIP_STORED) as z:
      if not missing:z.writestr(self.name,self.raw)
      z.writestr('evidence-manifest.json',manifest_text or json.dumps(dict(schema='EvidenceBundle-v1',entries=[e])))
      if extra:z.writestr(*extra)
      if duplicate:
       with warnings.catch_warnings():warnings.simplefilter('ignore');z.writestr(self.name,self.raw)
 def reject(self):
    with self.assertRaises((ValueError,zipfile.BadZipFile,OSError)):inspect_bundle(self.path,self.out)
    self.assertFalse(self.out.exists());self.assertFalse(list(self.root.glob('.nbtrace-audit-*')))
 def test_manifest_consistency(self):
    self.write();r=inspect_bundle(self.path,self.out);self.assertEqual(r['verifiedOriginals'],1);self.assertEqual(r['entries'][0]['analysis'],'originalOnly');self.assertFalse(r['physicalBackConfirmed']);self.assertFalse((self.out/'temporary').exists())
 def test_crc_valid_but_sha_wrong(self):self.write(digest_override='0'*64);self.reject()
 def test_wrong_size(self):self.write(entry_override={'bytes':1});self.reject()
 def test_unindexed_entry(self):self.write(extra=('extra.json',b'abc'));self.reject()
 def test_missing_entry(self):self.write(missing=True);self.reject()
 def test_duplicate_name(self):self.write(duplicate=True);self.reject()
 def test_case_collision(self):self.write(extra=(self.name.upper(),self.raw));self.reject()
 def test_traversal(self):self.write(extra=('../bad',b'a'));self.reject()
 def test_embedded_duplicate_key(self):self.write(manifest_text='{"schema":"EvidenceBundle-v1","schema":"other","entries":[]}');self.reject()
 def test_boolean_length(self):self.write(entry_override={'bytes':True});self.reject()
 def test_symlink_member(self):
    x=zipfile.ZipInfo('link');x.create_system=3;x.external_attr=0o120777<<16;self.write(extra=(x,b'target'));self.reject()
 def test_preserve_existing_output(self):
    self.write();self.out.mkdir();(self.out/'keep').write_text('keep');self.assertRaises(FileExistsError,inspect_bundle,self.path,self.out);self.assertEqual((self.out/'keep').read_text(),'keep')
 def test_real_play_txt_shape(self):
    self.name='evidence/Imports/original.txt';self.raw=json.dumps(dict(schema=2,currentRun='r',scope=[],events=[dict(kind='ble.rx',run='r',sequence=1,time=10)])).encode();self.write();r=inspect_bundle(self.path,self.out);self.assertEqual(r['entries'][0]['format'],'play_json');self.assertEqual(r['entries'][0]['records'],1);self.assertFalse(r['clockVerified'])
 def test_invalid_analysis_does_not_lose_integrity(self):
    self.name='evidence/Imports/original.pklg';self.raw=b'bad';self.write();r=inspect_bundle(self.path,self.out);self.assertEqual(r['entries'][0]['integrity'],'verified');self.assertEqual(r['entries'][0]['analysis'],'parseIncomplete');self.assertNotIn('records',r['entries'][0])
class ATT(unittest.TestCase):
 def setup(self):
    s=Session();s.ingest(1,2,b('10 01 00 ff ff 00 28'));s.ingest(2,3,b('11 06 01 00 09 00 12 18'));s.ingest(3,2,b('08 01 00 09 00 03 28'));s.ingest(4,3,b('09 07 02 00 10 03 00 4d 2a 05 00 02 06 00 4b 2a'));s.ingest(5,2,b('04 04 00 04 00'));s.ingest(6,3,b('05 01 04 00 08 29'));return s
 def test_standard_uuid_128(self):self.assertEqual(uuid(bytes.fromhex('fb349b5f800000800010000012180000')),'1812')
 def test_report_reference(self):
    s=self.setup();s.ingest(7,2,b('0a 04 00'));s.ingest(8,3,b('0b 01 01'));r=s.summary();self.assertEqual(r['reportReferencesObserved'][0]['reportID'],1);self.assertEqual(r['reportReferencesObserved'][0]['candidateValueHandle'],3);self.assertFalse(r['physicalBackConfirmed'])
 def test_wrong_direction_reference(self):
    s=self.setup();s.ingest(7,3,b('0a 04 00'));s.ingest(8,3,b('0b 01 01'));self.assertEqual(s.summary()['reportReferencesObserved'],[])
 def test_reference_conflicts(self):
    s=self.setup();s.ingest(7,2,b('0a 04 00'));s.ingest(8,3,b('0b 01 01'));s.ingest(9,2,b('0a 04 00'));s.ingest(10,3,b('0b 02 01'));self.assertEqual(s.summary()['reportReferenceConflicts'],1);self.assertEqual(s.summary()['reportReferencesObserved'],[])
 def test_read_superseded(self):
    s=self.setup();s.ingest(7,2,b('0a 04 00'));s.ingest(8,2,b('0a 06 00'));s.ingest(9,3,b('0b 01 01'));self.assertEqual(s.summary()['reportReferencesObserved'],[])
 def test_service_changed_invalidates_mapping(self):
    s=self.setup();s.ingest(7,2,b('10 0a 00 ff ff 00 28'));s.ingest(8,3,b('11 06 0a 00 10 00 01 18'));s.ingest(9,2,b('08 0a 00 10 00 03 28'));s.ingest(10,3,b('09 07 0b 00 20 0c 00 05 2a'));s.ingest(11,3,b('1b 03 00 80'));s.ingest(12,3,b('1d 0c 00 01 00 09 00'));r=s.summary();self.assertTrue(r['topologyInvalidated']);self.assertEqual(r['mappedNotificationCount'],0);self.assertEqual(r['incomingNotifications'],2)
 def test_little_endian_pklg(self):
    with tempfile.TemporaryDirectory() as t:
     p=pathlib.Path(t)/'x.pklg';p.write_bytes(struct.pack('<IIIB',12,100,123,1)+b'abc');r,stats,dups=records([p]);self.assertEqual(stats[0]['endian'],'little');self.assertEqual(r[0][2],b'abc')
 def test_pklg_symlink(self):
    with tempfile.TemporaryDirectory() as t:
     p=pathlib.Path(t)/'x.pklg';p.write_bytes(b'');q=p.with_name('y.pklg');q.symlink_to(p);self.assertRaises(ValueError,records,[q])
 def test_live_gatt_invalidation_retained(self):
    with tempfile.TemporaryDirectory() as t:
     p=pathlib.Path(t);(p/'g.jsonl').write_text('\n'.join(json.dumps(e) for e in [dict(type='session_start',epochSeconds=100),dict(type='gatt_services_invalidated',elapsedSeconds=4,serviceUUIDs=['1812'],invalidatedCount=1),dict(type='session_end',elapsedSeconds=5,totalNotifications=0,complete=True,writeErrors=0)]));s=load_source(dict(id='g',endpoint='NoRoot',format='gatt_jsonl',path='g.jsonl',clock=dict(offsetSecondsAdded=0,verified=False,basis='unverified')),p);self.assertEqual(s.loss['serviceTopologyChanged'],1)
class Resume(unittest.TestCase):
 def setUp(self):
    self.tmp=tempfile.TemporaryDirectory();self.r=pathlib.Path(self.tmp.name)/'base';self.r.mkdir();self.out=self.r.parent/'out';(self.r/'App').mkdir();(self.r/'NineBotTrace.xcodeproj').mkdir();(self.r/'App/F.swift').write_text('let a = 1');(self.r/'NineBotTrace.xcodeproj/project.pbxproj').write_text('fixture');names=['App/F.swift','NineBotTrace.xcodeproj/project.pbxproj'];(self.r/MANIFEST).write_text(''.join(digest((self.r/n).read_bytes())+'  '+n+'\n' for n in names));self.spec=dict(revision='test',files={'App/F.swift':dict(base_sha256=digest((self.r/'App/F.swift').read_bytes()),changes=[dict(old='a = 1',new='a = 2')])});apply(self.r,self.out,self.spec)
 def tearDown(self):self.tmp.cleanup()
 def test_resume_exact(self):self.assertGreaterEqual(verify_generated(self.out,self.spec)['verifiedCopiedFiles'],3)
 def test_resume_after_source_change(self):
    (self.out/'App/F.swift').write_text('let a = 3');self.assertRaises(ValueError,verify_generated,self.out,self.spec)
 def test_resume_after_new_source(self):
    (self.out/'App/New.swift').write_text('let b = 1');self.assertRaises(ValueError,verify_generated,self.out,self.spec)
 def test_wrong_revision(self):self.assertRaises(ValueError,verify_generated,self.out,dict(self.spec,revision='other'))
 def test_resume_generated_build_artifacts(self):
    (self.out/'build').mkdir();(self.out/'build/output.txt').write_text('build output');self.assertEqual(verify_generated(self.out,self.spec)['revision'],'test')
if __name__=='__main__':unittest.main()
