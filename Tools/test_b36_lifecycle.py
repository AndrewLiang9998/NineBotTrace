"""Synthetic, local-only B36 display lifecycle and manifest tests."""
import hashlib, json, tempfile, unittest
from pathlib import Path
import verify_export_manifest as verify
ROOT = Path(__file__).resolve().parents[1]

class B36Tests(unittest.TestCase):
    def fixture(self, root):
        names = ['diagnostic-summary.json', 'original-aaaaaaaa-0000-0000-0000-000000000001.pklg']
        entries = []
        for name in names:
            data = b'synthetic'
            (root / name).write_bytes(data)
            entries.append(dict(fileID=name, bytes=len(data), sha256=hashlib.sha256(data).hexdigest(), verification='verified_local'))
        manifest = root / 'integrity-manifest.json'
        manifest.write_text(json.dumps(dict(schemaVersion=1, scope='local_pre_export', files=entries)), encoding='utf-8')
        return manifest, names

    def test_duplicate_manifest_key_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest, _ = self.fixture(root)
            raw = manifest.read_text(encoding='utf-8')
            manifest.write_text(raw.replace('"schemaVersion": 1', '"schemaVersion": 1, "schemaVersion": 1'), encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'duplicate_json_key'):
                verify.verify(root)

    def test_case_variant_extra_original_rejected_when_possible(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, names = self.fixture(root)
            self.assertTrue(verify.verify(root)['verified'])
            variant = root / names[1].upper()
            if variant.exists():
                # Case-insensitive filesystems cannot contain both variants.
                return
            variant.write_bytes(b'synthetic')
            result = verify.verify(root)
            self.assertFalse(result['verified'])
            self.assertEqual(result['unlistedManagedFiles'], 1)

    def test_case_variant_summary_rejected_when_possible(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.fixture(root)
            variant = root / 'DIAGNOSTIC-SUMMARY.JSON'
            if variant.exists(): return
            variant.write_bytes(b'synthetic')
            self.assertFalse(verify.verify(root)['verified'])

    def test_activity_lifecycle_wiring(self):
        c = (ROOT / 'App/CaptureLiveActivityCoordinator.swift').read_text()
        e = (ROOT / 'App/UnifiedCaptureEngine.swift').read_text()
        w = (ROOT / 'LiveActivity/CaptureActivityWidget.swift').read_text()
        for token in ('activity.activityStateUpdates', 'stateTask?.cancel()', 'current?.id == activity.id', 'guard allowNew, attemptedSession != sessionID', 'window.matchesExisting'):
            self.assertIn(token, c)
        self.assertIn('allowNew: !resumed', e)
        self.assertIn('allowNew: false', e)
        self.assertIn('operationMonitor?.isRunning != true', e)
        self.assertIn('let interval = context.attributes.timerRange', w)
        self.assertNotIn('context.attributes.beganAt...context.attributes.deadline', w)

if __name__ == '__main__': unittest.main()
