"""Native filesystem regression; runs on Windows, macOS and Linux in CI."""
import os
from pathlib import Path
import stat
import tempfile
import unittest
from verify_export_manifest import path_stat, fd_stat, fingerprint
from analyze_evidence_bundle import open_relative, path_parts
from trace_file_identity import open_read_fd


class FileIdentityTests(unittest.TestCase):
    def test_path_and_descriptor_use_same_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'sample.bin'
            path.write_bytes(b'\x00\r\n\xff')
            before = path_stat(path)
            with os.fdopen(open_read_fd(path), 'rb') as stream:
                self.assertTrue(stat.S_ISREG(before.st_mode))
                self.assertNotEqual(before.st_ino, 0)
                self.assertEqual(fingerprint(before), fingerprint(fd_stat(stream.fileno())))
                self.assertEqual(stream.read(), b'\x00\r\n\xff')
                self.assertEqual(fingerprint(before), fingerprint(fd_stat(stream.fileno())))
            self.assertEqual(fingerprint(path_stat(path)), fingerprint(before))

    def test_replace_same_length_preserved_mtime_still_changes_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'sample.bin'; other = Path(tmp) / 'replacement.bin'
            path.write_bytes(b'abc'); other.write_bytes(b'def')
            stamp = path.stat(); before = path_stat(path)
            os.utime(other, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            os.replace(other, path); after = path_stat(path)
            self.assertEqual(before.st_size, after.st_size)
            self.assertNotEqual((before.st_dev, before.st_ino), (after.st_dev, after.st_ino))
            self.assertNotEqual(fingerprint(before), fingerprint(after))

    def test_same_file_mutation_is_detected(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'sample.bin'
            path.write_bytes(b'abc'); before = path_stat(path)
            with path.open('ab') as stream:
                stream.write(b'def')
            self.assertNotEqual(fingerprint(before), fingerprint(path_stat(path)))

    def test_nested_member_with_native_no_follow(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); (root / 'nested').mkdir()
            path = root / 'nested' / 'sample.bin'; path.write_bytes(b'abc')
            with open_relative(root, 'nested/sample.bin') as (stream, info):
                self.assertEqual(stream.read(), b'abc')
                self.assertEqual(fingerprint(info), fingerprint(path_stat(path)))
            for unsafe in ('../sample.bin', 'nested/../sample.bin', 'nested/a:stream', '/sample.bin'):
                with self.subTest(unsafe=unsafe), self.assertRaises(ValueError):
                    path_parts(unsafe)

    def test_symlink_member_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); target = root / 'target.bin'; target.write_bytes(b'abc')
            link = root / 'link.bin'
            try:
                link.symlink_to(target)
            except (OSError, NotImplementedError):
                self.skipTest('symlink creation unavailable')
            with self.assertRaises((OSError, ValueError)):
                with open_relative(root, 'link.bin'):
                    pass

    def test_windows_junction_ancestor_rejected(self):
        if os.name != 'nt':
            self.skipTest('Windows junction behavior')
        import subprocess
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); target = root / 'target'; target.mkdir(); (target / 'sample.bin').write_bytes(b'abc')
            link = root / 'junction'
            command = subprocess.run(['cmd.exe', '/d', '/c', 'mklink', '/J', str(link), str(target)], capture_output=True)
            if command.returncode:
                self.skipTest('junction creation unavailable')
            try:
                with self.assertRaises((OSError, ValueError)):
                    with open_relative(root, 'junction/sample.bin'):
                        pass
            finally:
                os.rmdir(link)
