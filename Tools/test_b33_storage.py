import hashlib
import json
import plistlib
import tempfile
import unittest
from pathlib import Path
import desktop_diagnostics_companion as comp
import verify_export_manifest as verify
ROOT = Path(__file__).resolve().parents[1]


class B33ManifestTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.names = ['diagnostic-summary.json', 'original-00000000-0000-0000-0000-000000000001.pklg']
        self.obj = {'schemaVersion': 1, 'scope': 'local_pre_export', 'files': []}
        for name in self.names:
            data = b'synthetic fixture only'
            (self.root / name).write_bytes(data)
            self.obj['files'].append(dict(fileID=name, bytes=len(data), sha256=hashlib.sha256(data).hexdigest(), verification='verified_local'))
        self.write()

    def write(self):
        (self.root / 'integrity-manifest.json').write_text(json.dumps(self.obj), encoding='utf-8')

    def test_valid_local_export(self):
        self.assertTrue(verify.verify(self.root)['verified'])

    def test_same_size_change_is_not_verified(self):
        path = self.root / self.names[1]
        path.write_bytes(b'x' * path.stat().st_size)
        result = verify.verify(self.root)
        self.assertFalse(result['verified'])
        self.assertEqual(result['files'][1]['status'], 'sha256_mismatch')

    def test_missing_and_size_mismatch(self):
        (self.root / self.names[0]).unlink()
        (self.root / self.names[1]).write_bytes(b'x')
        self.assertEqual([v['status'] for v in verify.verify(self.root)['files']], ['missing', 'size_mismatch'])

    def test_traversal_and_duplicate_rejected(self):
        self.obj['files'][1]['fileID'] = '../secret'
        self.write()
        with self.assertRaises(ValueError): verify.verify(self.root)
        self.obj['files'][1]['fileID'] = self.names[0]
        self.write()
        with self.assertRaises(ValueError): verify.verify(self.root)

    def test_invalid_manifest_schema(self):
        self.obj['files'][1]['bytes'] = True
        self.write()
        with self.assertRaises(ValueError): verify.verify(self.root)

    def test_archive_allowlist(self):
        valid = {'structure':'archiveChecked','archiveFormat':'tarGzip','archiveMembers':3,'fileBytes':12}
        invalid = {**valid, 'records': 10}
        valid_private = {**valid, 'privateMemberName':'DO_NOT_EXPORT'}
        _, logs, count = comp.sanitize_wizard_quality({'logChecks':[valid_private, invalid]})
        self.assertEqual(count, 1)
        self.assertEqual(logs,[valid])
        self.assertNotIn('DO_NOT_EXPORT', json.dumps(logs))

    def test_archive_scope_not_fabricated(self):
        _, logs, count = comp.sanitize_wizard_quality({'logChecks':[{'structure':'archiveChecked','records':None}, {'structure':'notInspected','records':None}]})
        self.assertEqual(count,1)
        self.assertEqual(logs,[{'structure':'notInspected','records':None}])

    def test_integration_and_privacy_manifest(self):
        engine = (ROOT/'App/UnifiedCaptureEngine.swift').read_text(encoding='utf-8')
        view = (ROOT/'App/UnifiedCaptureView.swift').read_text(encoding='utf-8')
        for token in ['WizardArchiveInspector.inspect','WizardLocalFiles.preservePointer','saved.originalsPurged = true','historyID: UUID?','store.writeTransferEvidence','spaceFailure']:
            self.assertIn(token, engine)
        for token in ['.choice(.recovery)','恢复最近有效记录','historyTransfer(record.id)','cleanupConsent(record.id)','校验清单']:
            self.assertIn(token, view)
        p=plistlib.loads((ROOT/'App/PrivacyInfo.xcprivacy').read_bytes())
        self.assertEqual(p['NSPrivacyAccessedAPITypes'][0]['NSPrivacyAccessedAPITypeReasons'], ['E174.1'])
        project=(ROOT/'NineBotTrace.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
        self.assertIn('App/PrivacyInfo.xcprivacy',project)
        self.assertEqual(plistlib.loads((ROOT/'App/NineBotTrace.entitlements').read_bytes()),{})
