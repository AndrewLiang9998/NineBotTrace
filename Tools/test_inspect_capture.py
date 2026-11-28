import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from inspect_capture import inspect

class CaptureInspectionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.name = 'original-11111111-1111-1111-1111-111111111111.pklg'
        self.data = b'local synthetic packet data'
        (self.root / self.name).write_bytes(self.data)
        self.session = {'schemaVersion': 1, 'kind':'startup', 'clockValid':True, 'ended':False, 'marks':[{'action':'baseline','elapsedMs':0,'unixSeconds':1000}], 'rawFiles': [{'filename': self.name, 'bytes': len(self.data),
                         'sha256': hashlib.sha256(self.data).hexdigest()}]}
    def save(self):
        (self.root / 'capture-local.json').write_text(json.dumps(self.session), encoding='utf-8')
    def test_exact_original(self):
        self.save()
        self.assertEqual(inspect(self.root)[1][0]['bytes'], len(self.data))
    def test_changed_bytes_rejected(self):
        self.save()
        (self.root / self.name).write_bytes(b'changed')
        with self.assertRaises(ValueError): inspect(self.root)
    def test_path_escape_rejected(self):
        self.session['rawFiles'][0]['filename'] = '../original.pklg'
        self.save()
        with self.assertRaises(ValueError): inspect(self.root)
    def test_missing_original_not_pass(self):
        self.save()
        (self.root / self.name).unlink()
        with self.assertRaises(FileNotFoundError): inspect(self.root)
    def test_timeline_only_explicit(self):
        self.session['rawFiles'] = []
        self.save()
        self.assertEqual(inspect(self.root)[1], [])

    def test_duplicate_or_invalid_receipt_rejected(self):
        entry = self.session['rawFiles'][0]
        self.session['rawFiles'].append(dict(entry))
        self.save()
        with self.assertRaises(ValueError): inspect(self.root)
        self.session['rawFiles']=[entry]
        for size in (True, -1, 2*1024**3+1):
            entry['bytes']=size; self.save()
            with self.assertRaises(ValueError): inspect(self.root)
    def test_incomplete_or_impossible_timeline_rejected(self):
        self.session['marks']=[];self.save()
        with self.assertRaises(ValueError): inspect(self.root)
        self.session['marks']=[{'action':'baseline','elapsedMs':0,'unixSeconds':1000}]
        self.session['ended']=True;self.save()
        with self.assertRaises(ValueError): inspect(self.root)
    def test_duplicate_manifest_fields_rejected(self):
        self.save()
        path=self.root/'capture-local.json'
        path.write_text(path.read_text().replace('"schemaVersion": 1', '"schemaVersion": 1, "schemaVersion": 1'))
        with self.assertRaises(ValueError): inspect(self.root)
    def test_wrong_phase_and_false_completion(self):
        for action, elapsed in [('connected', 12000), ('completed', 1000), ('timedOut', 12000), ('holdStarted', 12000)]:
            self.session['marks'] = [{'action':'baseline','elapsedMs':0,'unixSeconds':1000}, {'action':action,'elapsedMs':elapsed,'unixSeconds':1000+elapsed/1000}]
            self.session['ended'] = action in ('completed','timedOut')
            self.save()
            with self.assertRaises(ValueError): inspect(self.root)
    def test_valid_startup_and_clock_mismatch(self):
        self.session['marks'] = [{'action':'baseline','elapsedMs':0,'unixSeconds':1000}, {'action':'startRequested','elapsedMs':10125,'unixSeconds':1010.125}, {'action':'pictureMissing','elapsedMs':15000,'unixSeconds':1015}, {'action':'completed','elapsedMs':16000,'unixSeconds':1016}]
        self.session['ended'] = True; self.save()
        self.assertEqual(len(inspect(self.root)[1]),1)
        self.session['marks'][2]['unixSeconds'] = 1020; self.save()
        with self.assertRaises(ValueError): inspect(self.root)
    def test_invalid_clock_terminal_is_preserved(self):
        self.session['marks'].append({'action':'clockChanged','elapsedMs':0,'unixSeconds':100})
        self.session['ended'] = True; self.session['clockValid'] = False; self.save()
        self.assertFalse(inspect(self.root)[0]['clockValid'])
    def test_declared_start_must_match_baseline(self):
        self.session['startedUnix'] = 999
        self.save()
        with self.assertRaises(ValueError): inspect(self.root)
    def test_cli_returns_failure_without_traceback(self):
        import subprocess,sys
        from pathlib import Path
        self.save()
        (self.root/self.name).unlink()
        result=subprocess.run([sys.executable, str(Path(__file__).with_name('inspect_capture.py')),str(self.root)],capture_output=True,text=True)
        self.assertNotEqual(result.returncode,0)
        self.assertIn('Verification failed',result.stdout)
        self.assertNotIn('Traceback',result.stderr)

if __name__ == '__main__': unittest.main()
