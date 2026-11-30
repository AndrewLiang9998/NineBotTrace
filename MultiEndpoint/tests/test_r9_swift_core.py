import json,pathlib,shutil,subprocess,tempfile,unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
RUNNER=r'''
import Foundation
@main struct Runner {
 static func main() {
    do {
      let mode = CommandLine.arguments[1]
      if mode == "modal" {
        var gate = StudioModalGate(); let a=UUID(), b=UUID()
        precondition(gate.begin(a, delivery: true)); precondition(gate.isLocked)
        precondition(!gate.begin(b, delivery: true)); precondition(!gate.receive(b))
        precondition(gate.receive(a)); precondition(!gate.receive(a)); precondition(gate.isLocked)
        precondition(!gate.dismiss()); precondition(!gate.isLocked)
        precondition(gate.begin(b, delivery: true)); precondition(!gate.receive(a)); precondition(gate.dismiss()); precondition(!gate.isLocked)
        precondition(gate.begin(a, delivery: false)); precondition(!gate.receive(a)); precondition(!gate.dismiss())
      } else {
        let raw = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
        try TraceStoredZIP.verifyManifest(raw, originals: ["evidence/source/a.json": .init(bytes: 3, sha256: String(repeating: "a", count: 64))])
      }
      print("PASS")
    } catch { print(error.localizedDescription); exit(2) }
 }
}
'''
@unittest.skipUnless(shutil.which('swiftc'),'Swift Foundation required')
class NativeLogic(unittest.TestCase):
 @classmethod
 def setUpClass(cls):
    cls.tmp=tempfile.TemporaryDirectory();cls.dir=pathlib.Path(cls.tmp.name);cls.bin=cls.dir/'runner';spec=json.loads((ROOT/'ios_patch/patch_spec.json').read_text());allcode='\n'.join(x['new'] for x in spec['files']['App/CaptureStudioView.swift']['changes']);files=[]
    for name in ('StudioModalGate.swift','TraceStoredZIP.swift'):
     raw=(ROOT/'ios_patch/regions'/name).read_text();assert raw in allcode
     p=cls.dir/name;p.write_text('import Foundation\n#if canImport(CryptoKit)\nimport CryptoKit\n#endif\n'+raw);files.append(str(p))
    p=cls.dir/'Runner.swift';p.write_text(RUNNER);subprocess.run(['swiftc','-O',*files,str(p),'-o',str(cls.bin)],check=True,capture_output=True)
 @classmethod
 def tearDownClass(cls):cls.tmp.cleanup()
 def test_real_modal_gate(self):self.assertEqual(subprocess.run([str(self.bin),'modal'],capture_output=True).returncode,0)
 def check_manifest(self,entries,valid=True):
    p=self.dir/'manifest.json';p.write_text(json.dumps(dict(schema='EvidenceBundle-v1',entries=entries)));r=subprocess.run([str(self.bin),'index',str(p)],capture_output=True,text=True);self.assertEqual(r.returncode==0,valid,r.stdout+r.stderr)
 def entry(self,**changes):
    d=dict(relativePath='evidence/source/a.json',originalRelativePath='source/a.json',bytes=3,sha256='a'*64);d.update(changes);return d
 def test_manifest_exact_match(self):self.check_manifest([self.entry()])
 def test_manifest_wrong_hash(self):self.check_manifest([self.entry(sha256='b'*64)],False)
 def test_manifest_wrong_length(self):self.check_manifest([self.entry(bytes=4)],False)
 def test_manifest_unindexed(self):self.check_manifest([],False)
 def test_manifest_duplicate(self):self.check_manifest([self.entry(),self.entry()],False)
 def test_manifest_unsafe_path(self):self.check_manifest([self.entry(originalRelativePath='../a.json')],False)
if __name__=='__main__':unittest.main()
