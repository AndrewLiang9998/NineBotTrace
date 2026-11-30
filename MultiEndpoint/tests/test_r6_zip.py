"""Exercise the exact Foundation ZIP implementation used by the iOS patch."""
import hashlib,json,os,pathlib,shutil,subprocess,tempfile,unittest,zipfile
ROOT=pathlib.Path(__file__).resolve().parents[1]
RUNNER=r'''
import Foundation
struct Input: Decodable { let relativePath: String; let source: String; let bytes: Int64; let sha256: String? }
@main struct TestZIP {
    static func main() async {
        do {
            let mode = CommandLine.arguments[1]
            let output = URL(fileURLWithPath: CommandLine.arguments[2])
            if mode == "ready" { print(TraceStoredZIP.isReady(output) ? "ready" : "invalid"); return }
            if mode == "verify" { try TraceStoredZIP.verifyContents(output); print("verified"); return }
            let raw = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))
            let entries = try JSONDecoder().decode([Input].self, from: raw).map {
                TraceStoredZIP.Entry(relativePath: $0.relativePath, source: URL(fileURLWithPath: $0.source), bytes: $0.bytes, sha256: $0.sha256)
            }
            if mode == "predict" { print(try TraceStoredZIP.predictedSize(entries)); return }
            if mode == "cancel" {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            try TraceStoredZIP.write(entries, to: output, progress: { count, _ in
                if mode == "cancelAfterFirst" && count == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            })
            print(TraceStoredZIP.isReady(output) ? "ready" : "invalid")
        } catch { print("BLOCKED: \(error.localizedDescription)"); exit(2) }
    }
}
'''
@unittest.skipUnless(shutil.which('swiftc'),'requires Swift Foundation toolchain')
class ZIPTests(unittest.TestCase):
 @classmethod
 def setUpClass(cls):
    cls.env=tempfile.TemporaryDirectory(); cls.base=pathlib.Path(cls.env.name);cls.bin=cls.base/'ziptest'
    src=ROOT/'ios_patch/regions/TraceStoredZIP.swift';spec=json.loads((ROOT/'ios_patch/patch_spec.json').read_text())
    assert any(src.read_text() in e['new'] for e in spec['files']['App/CaptureStudioView.swift']['changes'])
    (cls.base/'Writer.swift').write_text('import Foundation\n#if canImport(CryptoKit)\nimport CryptoKit\n#endif\n'+src.read_text())
    (cls.base/'Runner.swift').write_text(RUNNER)
    subprocess.run(['swiftc','-O',str(cls.base/'Writer.swift'),str(cls.base/'Runner.swift'),'-o',str(cls.bin)],check=True,capture_output=True)
 @classmethod
 def tearDownClass(cls):cls.env.cleanup()
 def setUp(self):
    self.env2=tempfile.TemporaryDirectory(dir=self.base);self.d=pathlib.Path(self.env2.name);self.out=self.d/'bundle.zip';self.spec=self.d/'entries.json'; self.a=self.d/'a';self.a.write_bytes(b'123456789');self.b=self.d/'b';self.b.write_bytes(os.urandom(2*1024*1024+9))
 def tearDown(self):self.env2.cleanup()
 def entry(self,path,src=None,size=None):
    src=src or self.a;return {'relativePath':path,'source':str(src),'bytes':src.stat().st_size if size is None else size,'sha256':None}
 def invoke(self,entries,mode='write',success=True):
    self.spec.write_text(json.dumps(entries,ensure_ascii=False));r=subprocess.run([str(self.bin),mode,str(self.out),str(self.spec)],capture_output=True,text=True,timeout=90)
    self.assertEqual(r.returncode==0,success,r.stdout+r.stderr);return r.stdout.strip()
 def valid(self,entries):
    self.assertEqual(self.invoke(entries),'ready')
    with zipfile.ZipFile(self.out) as z:
      self.assertIsNone(z.testzip());self.assertEqual(z.namelist(),[x['relativePath'] for x in entries])
      for e in entries:
       self.assertEqual(z.read(e['relativePath']),pathlib.Path(e['source']).read_bytes())
    self.assertFalse(list(self.d.glob('.partial-*')))
    self.assertEqual(self.invoke([],mode='verify'),'verified')
 def test_crc_and_bytes(self):self.valid([self.entry('evidence/键位.json'),self.entry('evidence/raw.bin',self.b)])
 def test_empty_file(self):self.a.write_bytes(b'');self.valid([self.entry('empty.json')])
 def test_manifest_and_nested_original(self):self.valid([self.entry('evidence/ReturnKeyLab-v2/report.json'),self.entry('evidence-manifest.json',self.b)])
 def test_duplicate(self):self.invoke([self.entry('a'),self.entry('A')],success=False);self.assertFalse(self.out.exists())
 def test_traversal(self):
    for p in ['../bad','/bad','a/../bad','a\\b','a//b','a/','a:stream','bad\x00x']:
     self.invoke([self.entry(p)],success=False);self.assertFalse(self.out.exists())
 def test_large_prediction(self):self.invoke([self.entry('a',size=2**31),self.entry('b',size=2**31)],mode='predict',success=False)
 def test_changed_length(self):self.invoke([self.entry('a',size=10)],success=False);self.assertFalse(self.out.exists());self.assertFalse(list(self.d.glob('.partial-*')))
 def test_no_overwrite(self):self.out.write_bytes(b'old');self.invoke([self.entry('a')],success=False);self.assertEqual(self.out.read_bytes(),b'old')
 def test_cancel_before_commit(self):self.invoke([self.entry('a')],mode='cancel',success=False);self.assertFalse(self.out.exists());self.assertFalse(list(self.d.glob('.partial-*')))
 def test_cancel_after_one_file(self):self.invoke([self.entry('a'),self.entry('b',self.b)],mode='cancelAfterFirst',success=False);self.assertFalse(self.out.exists());self.assertFalse(list(self.d.glob('.partial-*')))
 def test_readiness_rejects_truncation(self):
    self.valid([self.entry('a')]);self.out.write_bytes(self.out.read_bytes()[:-1]);self.assertEqual(self.invoke([],mode='ready'),'invalid')
 def test_exact_size(self):
    e=[self.entry('a'),self.entry('b',self.b)];size=int(self.invoke(e,mode='predict'));self.valid(e);self.assertEqual(size,self.out.stat().st_size)
 def test_symlink_rejected(self):
    sy=self.d/'link';sy.symlink_to(self.a);self.invoke([self.entry('a',sy)],success=False);self.assertFalse(self.out.exists())
 def test_payload_corruption_with_valid_trailer(self):
    self.valid([self.entry('a')]);raw=bytearray(self.out.read_bytes());raw[31]^=1;self.out.write_bytes(raw)
    self.assertEqual(self.invoke([],mode='ready'),'ready');self.invoke([],mode='verify',success=False)
 def test_directory_crc_mismatch(self):
    self.valid([self.entry('a')]);raw=bytearray(self.out.read_bytes());pos=raw.index(b'PK\x01\x02');raw[pos+16]^=1;self.out.write_bytes(raw)
    self.invoke([],mode='verify',success=False)
 def test_invalid_local_header_size(self):
    self.valid([self.entry('a')]);raw=bytearray(self.out.read_bytes());raw[18]^=1;self.out.write_bytes(raw);self.invoke([],mode='verify',success=False)
 def test_directory_name_mismatch(self):
    self.valid([self.entry('a')]);raw=bytearray(self.out.read_bytes());pos=raw.index(b'PK\x01\x02');raw[pos+46]=ord('b');self.out.write_bytes(raw);self.invoke([],mode='verify',success=False)
 def test_directory_offset_invalid(self):
    self.valid([self.entry('a')]);raw=bytearray(self.out.read_bytes());pos=raw.index(b'PK\x01\x02');raw[pos+42]=1;self.out.write_bytes(raw);self.invoke([],mode='verify',success=False)
if __name__=='__main__':unittest.main()
