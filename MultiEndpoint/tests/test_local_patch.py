import hashlib,json,pathlib,sys,tempfile,unittest
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'ios_patch'))
from apply_local_patch import apply,patch_bytes,read_manifest,digest,MANIFEST

class LocalPatchTests(unittest.TestCase):
 def setUp(self):
    self.t=tempfile.TemporaryDirectory(); self.root=pathlib.Path(self.t.name)/'src'; self.root.mkdir(); self.out=self.root.parent/'out'
    self.file='App/F.swift';(self.root/'App').mkdir();(self.root/'NineBotTrace.xcodeproj').mkdir()
    self.p=self.root/self.file;self.p.write_text('let state = 1\n');(self.root/'NineBotTrace.xcodeproj/project.pbxproj').write_text('fixture')
    self.spec=dict(revision='test',files={self.file:dict(base_sha256=digest(self.p.read_bytes()),changes=[dict(old='state = 1',new='state = 2')])})
    self.manifest()
 def tearDown(self):self.t.cleanup()
 def manifest(self):
    names=[self.file,'NineBotTrace.xcodeproj/project.pbxproj'];(self.root/MANIFEST).write_text(''.join(digest((self.root/n).read_bytes())+'  '+n+'\n' for n in names))
 def test_apply_new_tree_verify_original_untouched(self):
    r=apply(self.root,self.out,self.spec);self.assertEqual(r['modifiedFiles'],1);self.assertEqual(self.p.read_text(),'let state = 1\n');self.assertEqual((self.out/self.file).read_text(),'let state = 2\n');self.assertEqual(read_manifest(self.out)[self.file],digest((self.out/self.file).read_bytes()))
 def test_modified_source_rejected_without_output(self):
    self.p.write_text('let state = 3\n');self.assertRaises(ValueError,apply,self.root,self.out,self.spec);self.assertFalse(self.out.exists())
 def test_even_refreshed_manifest_does_not_accept_wrong_base(self):
    self.p.write_text('let state = 3\n');self.manifest();self.assertRaises(ValueError,apply,self.root,self.out,self.spec);self.assertFalse(self.out.exists())
 def test_anchor_not_unique_rejected(self):
    data=b'aa aa';e=dict(base_sha256=digest(data),changes=[dict(old='aa',new='bb')]);self.assertRaises(ValueError,patch_bytes,data,e,'test')
 def test_region_exact_source(self):
    data=b'abc START obsolete END z';e=dict(base_sha256=digest(data),changes=[dict(start='START',end='END',new='clean ')])
    self.assertEqual(patch_bytes(data,e,'test'),b'abc clean END z')
 def test_region_missing_duplicate_reversed_fail(self):
    for data in (b'END START',b'START START END',b'START only',b'START END END'):
       e=dict(base_sha256=digest(data),changes=[dict(start='START',end='END',new='new')])
       self.assertRaises(ValueError,patch_bytes,data,e,'test')
 def test_region_hash_pin(self):
    data=b'START old END';e=dict(base_sha256=digest(data),changes=[dict(start='START',end='END',new='new')])
    self.assertRaises(ValueError,patch_bytes,b'START different END',e,'test')
 def test_existing_output_not_overwritten(self):
    self.out.mkdir();self.assertRaises(FileExistsError,apply,self.root,self.out,self.spec)
 def test_output_inside_source_rejected(self):self.assertRaises(ValueError,apply,self.root,self.root/'new',self.spec)
 def test_symlink_not_followed(self):
    (self.root/'leak').symlink_to(self.p);self.assertRaises(ValueError,apply,self.root,self.out,self.spec)
 def test_real_spec_no_duplicate_source_names_or_noop(self):
    spec=json.loads((pathlib.Path(__file__).resolve().parents[1]/'ios_patch/patch_spec.json').read_text())
    self.assertGreaterEqual(len(spec['files']),14)
    for name,e in spec['files'].items():
       self.assertEqual(len(e['base_sha256']),64)
       for c in e['changes']:
          if 'old' in c:self.assertNotEqual(c['old'],c['new'])
          else:self.assertTrue(c['start'] and c['end'])
if __name__=='__main__':unittest.main()
