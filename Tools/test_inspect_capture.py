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
        self.session = {'schemaVersion': 1, 'rawFiles': [{'filename': self.name, 'bytes': len(self.data),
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

if __name__ == '__main__': unittest.main()
