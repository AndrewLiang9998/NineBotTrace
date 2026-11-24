import base64
import hashlib
import json
import pathlib
import struct
import tempfile
import unittest
from restore_raw_capture import restore
from analyze_raw_ble import analyze

class RawCaptureTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.root=pathlib.Path(self.tmp.name)
    def tearDown(self):
        self.tmp.cleanup()
    def fixture(self):
        source=self.root/"source";source.mkdir()
        raw=bytes(range(256))*20
        encoded=base64.b64encode(raw)
        h=lambda data:hashlib.sha256(data).hexdigest()
        name="log-000-part-00000.b64";(source/name).write_bytes(encoded)
        manifest={"schemaVersion":1,"encoding":"base64-chunks-v1","files":[{
            "name":"bluetooth-000.pklg","bytes":len(raw),"sha256":h(raw),
            "chunks":[{"path":name,"bytes":len(raw),"sha256":h(raw),"encodedSHA256":h(encoded)}]}]}
        (source/"manifest.json").write_text(json.dumps(manifest))
        return source,raw,manifest
    def test_exact_restore_preserves_original(self):
        source,raw,_=self.fixture()
        result=restore(source,self.root/"restored")
        self.assertEqual(result["bytes"],len(raw))
        self.assertEqual((self.root/"restored/bluetooth-000.pklg").read_bytes(),raw)
        self.assertTrue((source/"log-000-part-00000.b64").exists())
        with self.assertRaises(FileExistsError):
            restore(source,self.root/"restored")
    def test_tampered_or_missing_chunk_leaves_no_complete_output(self):
        source,_,_=self.fixture()
        (source/"log-000-part-00000.b64").write_bytes(b"YWJj")
        with self.assertRaisesRegex(ValueError,"hash mismatch"):
            restore(source,self.root/"out")
        self.assertFalse((self.root/"out").exists())
    def test_escape_and_whole_file_digest_rejected(self):
        source,_,manifest=self.fixture()
        for change in ["path","hash"]:
            if change=="path":
                manifest["files"][0]["chunks"][0]["path"]="../secret"
            else:
                manifest["files"][0]["chunks"][0]["path"]="log-000-part-00000.b64"
                manifest["files"][0]["sha256"]="0"*64
            (source/"manifest.json").write_text(json.dumps(manifest))
            with self.assertRaises(ValueError):
                restore(source,self.root/"out")
    @staticmethod
    def record(time,kind,body):
        data=struct.pack(">IIB",time,0,kind)+body
        return struct.pack(">I",len(data))+data
    @staticmethod
    def acl(pb,data):
        return struct.pack("<HH",1|(pb<<12),len(data))+data
    def test_raw_att_fragment_reassembly_and_repetition(self):
        att=bytes.fromhex("124400010203ff")
        packet=struct.pack("<HH",len(att),4)+att
        data=b""
        for t in [1000,1002,1004]:
            data+=self.record(t,2,self.acl(2,packet[:6]))
            data+=self.record(t,2,self.acl(1,packet[6:]))
        source=self.root/"log.pklg";source.write_bytes(data)
        output=self.root/"att.jsonl"
        result=analyze(source,output)
        rows=[json.loads(s) for s in output.read_text().splitlines()]
        self.assertEqual([r["attHex"] for r in rows],[att.hex()]*3)
        self.assertEqual(result["coverage"]["completeATT"],3)
        self.assertEqual(result["repetitions"][0]["intervalsMs"],[2000,2000])
        self.assertEqual(rows[0]["firstRecord"],0)
        self.assertEqual(rows[0]["lastRecord"],1)
    def test_truncation_and_nonatt_coverage_are_explicit(self):
        source=self.root/"log.pklg"
        source.write_bytes(self.record(1000,3,self.acl(2,struct.pack("<HH",2,5)+b"ab"))+b"\x00")
        with self.assertRaisesRegex(ValueError,"Truncated"):
            analyze(source,self.root/"bad.jsonl")
        source.write_bytes(self.record(1000,3,self.acl(2,struct.pack("<HH",2,5)+b"ab")))
        result=analyze(source,self.root/"valid.jsonl")
        self.assertEqual(result["coverage"]["otherChannel"],1)
        self.assertEqual((self.root/"valid.jsonl").read_text(),"")

if __name__=="__main__":
    unittest.main()
