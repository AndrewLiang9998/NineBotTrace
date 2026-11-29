"""Behavioral B72 regressions for original preservation and fail-closed imports."""
import contextlib
import copy
import hashlib
import io
import json
from pathlib import Path
import stat
import tempfile
import unittest
from unittest import mock
import warnings
import zipfile

import analyze_evidence_bundle as bundle
import analyze_gatt_observation as gatt


def gatt_rows():
    return [{"type": "session_start", "epochSeconds": 1000, "elapsedSeconds": 0},
            {"type": "session_end", "elapsedSeconds": 1, "complete": True,
             "writeErrors": 0, "expectedLines": 2, "totalNotifications": 0}]


def gatt_data(rows=None):
    return ("\n".join(json.dumps(row) for row in (rows if rows is not None else gatt_rows())) + "\n").encode()


def sidecar(data, lines=2):
    return json.dumps(dict(expectedSHA256=hashlib.sha256(data).hexdigest(), expectedLines=lines,
                           writeErrors=0, verifiedAfterSync=True)).encode()


class EvidenceBundleTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "bundle"
        self.root.mkdir()
        self.entries = []

    def tearDown(self):
        self.tmp.cleanup()

    def add(self, name, raw, category="externalOriginal", count=None, incomplete=False):
        relative = "evidence/" + name
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(raw)
        entry = dict(relativePath=relative, originalRelativePath=name, source=name.split("/")[0],
                     category=category, bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest(),
                     parseStatus="originalOnly" if count is None else "parsedMetadata",
                     incomplete=incomplete, notes=[])
        if count is not None:
            entry.update(eventCount=count, countBasis="retainedRecords")
        self.entries.append(entry)
        return path

    def manifest(self):
        return dict(schema="EvidenceBundle-v1", createdEpoch=1000, entries=self.entries,
                    inventoryKnownRecords=len(self.entries), omittedRecords=3,
                    omittedRecordsIsLowerBound=True, warnings=[], physicalKeyConfirmed=False,
                    associationPolicy="independent_sources_no_automatic_device_or_session_association",
                    integrityScope="local_snapshot_sha256")

    def write_manifest(self, obj=None):
        (self.root / bundle.MANIFEST).write_text(json.dumps(obj if obj is not None else self.manifest()), encoding="utf-8")

    def zip(self, prefix="", extra=None):
        target = Path(self.tmp.name) / "bundle.zip"
        with zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for path in sorted(self.root.rglob("*")):
                if path.is_file():
                    archive.write(path, prefix + path.relative_to(self.root).as_posix())
            if extra:
                archive.writestr(*extra)
        return target

    def test_directory_and_wrapped_zip_verify_same_bytes_unknown_is_not_zero(self):
        self.add("ReturnKeyLab-v2/zero.json", b"{}", "returnLab", count=0)
        self.add("EvidenceImports-v1/id/original.pklg", bytes(range(255)))
        self.write_manifest()
        directory = bundle.analyze_bundle(self.root)
        zipped = bundle.analyze_bundle(self.zip(prefix="Snapshot/"))
        self.assertEqual(directory, zipped)
        self.assertEqual(directory["sources"]["ReturnKeyLab-v2"]["knownCountRecords"], 1)
        self.assertEqual(directory["sources"]["ReturnKeyLab-v2"]["countsByBasis"], {"retainedRecords": 0})
        self.assertEqual(directory["sources"]["EvidenceImports-v1"]["unknownCountRecords"], 1)
        self.assertEqual(directory["sources"]["EvidenceImports-v1"]["countsByBasis"], {})
        self.assertFalse(directory["physicalKeyConfirmed"])
        self.assertEqual(directory["omittedRecords"], 3)

    def test_tamper_missing_and_unindexed_files_fail(self):
        path = self.add("EvidenceImports-v1/original.pklg", b"abc")
        self.write_manifest()
        path.write_bytes(b"xyz")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            bundle.analyze_bundle(self.root)
        path.unlink()
        with self.assertRaisesRegex(ValueError, "missing or unindexed"):
            bundle.analyze_bundle(self.root)
        path.write_bytes(b"abc")
        (self.root / "extra.json").write_bytes(b"{}")
        with self.assertRaisesRegex(ValueError, "missing or unindexed"):
            bundle.analyze_bundle(self.root)

    def test_path_traversal_and_duplicate_manifest_names_fail(self):
        self.add("EvidenceImports-v1/original.pklg", b"abc")
        value = self.manifest()
        for path in ["../outside", "/absolute", "evidence/../outside", "evidence\\outside", "evidence//outside"]:
            malformed = copy.deepcopy(value)
            malformed["entries"][0]["relativePath"] = path
            self.write_manifest(malformed)
            with self.subTest(path=path), self.assertRaises(ValueError):
                bundle.analyze_bundle(self.root)
        malformed = copy.deepcopy(value)
        malformed["entries"].append(malformed["entries"][0])
        self.write_manifest(malformed)
        with self.assertRaises(ValueError):
            bundle.analyze_bundle(self.root)

    def test_strict_manifest_duplicate_keys_nonfinite_bool_counts_and_huge_numbers(self):
        self.add("EvidenceImports-v1/original.pklg", b"abc")
        for change in [("createdEpoch", float("nan")), ("createdEpoch", 10**1000),
                       ("omittedRecords", True), ("physicalKeyConfirmed", True)]:
            obj = self.manifest(); obj[change[0]] = change[1]
            self.write_manifest(obj)
            with self.subTest(change=change[0]), self.assertRaises(ValueError):
                bundle.analyze_bundle(self.root)
        self.write_manifest()
        raw = (self.root / bundle.MANIFEST).read_text()
        (self.root / bundle.MANIFEST).write_text(raw.replace('"schema":', '"schema":"wrong","schema":'))
        with self.assertRaisesRegex(ValueError, "duplicate"):
            bundle.analyze_bundle(self.root)

    def test_directory_symbolic_links_and_replacement_fail(self):
        target = self.add("EvidenceImports-v1/original.pklg", b"abc")
        self.write_manifest()
        outside = Path(self.tmp.name) / "outside"; outside.write_bytes(b"abc")
        target.unlink(); target.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "symbolic link"):
            bundle.analyze_bundle(self.root)
        target.unlink(); target.write_bytes(b"abc")
        real_hash = bundle._hash
        def change_after_hash(reader, name, expected, destination=None):
            real_hash(reader, name, expected, destination)
            target.write_bytes(b"xyz")
        with mock.patch.object(bundle, "_hash", change_after_hash), self.assertRaisesRegex(ValueError, "changed"):
            bundle.analyze_bundle(self.root)

    def test_zip_traversal_duplicate_symlink_and_encrypted_flag_rejected(self):
        self.add("EvidenceImports-v1/original.pklg", b"abc"); self.write_manifest()
        with self.assertRaises(ValueError):
            bundle.analyze_bundle(self.zip(extra=("../outside", b"bad")))
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            with self.assertRaisesRegex(ValueError, "duplicate"):
                bundle.analyze_bundle(self.zip(extra=(bundle.MANIFEST, b"{}")))
        item = zipfile.ZipInfo("link"); item.create_system = 3
        item.external_attr = (stat.S_IFLNK | 0o777) << 16
        with self.assertRaisesRegex(ValueError, "non-regular"):
            bundle.analyze_bundle(self.zip(extra=(item, b"outside")))

    def test_zip_member_total_and_expansion_limits_fail_without_nested_extraction(self):
        nested = io.BytesIO()
        with zipfile.ZipFile(nested, "w") as archive:
            archive.writestr("../malicious", b"inner")
        self.add("EvidenceImports-v1/original.zip", nested.getvalue())
        self.write_manifest()
        self.assertTrue(bundle.analyze_bundle(self.zip())["verified"])
        self.assertFalse((Path(self.tmp.name) / "malicious").exists())
        with mock.patch.object(bundle, "MAX_MEMBERS", 1), self.assertRaisesRegex(ValueError, "budget|count"):
            bundle.analyze_bundle(self.zip())
        with mock.patch.object(bundle, "MAX_RATIO", 1), self.assertRaisesRegex(ValueError, "expansion"):
            bundle.analyze_bundle(self.zip())

    def test_optional_analyzers_preserve_conservative_sources_and_sha_verification(self):
        lab = dict(schema="ReturnKeyLab-v2", id="test", status="closed", createdEpoch=1000,
                   clockAnchor=dict(epochSeconds=1000, uptime=50), events=[], totalEvents=0,
                   droppedEvents=0, coverage=[], projectionMarkers=[], groups=[])
        self.add("ReturnKeyLab-v2/lab.json", json.dumps(lab).encode(), "returnLab", count=0)
        data = gatt_data()
        self.add("GATTObservations/test.jsonl", data, "gatt", count=0)
        self.add("GATTObservations/test.jsonl.sha256.json", sidecar(data), "integrity")
        self.write_manifest()
        result = bundle.analyze_bundle(self.zip(), analyze_return_lab=True, analyze_gatt=True)
        self.assertEqual([a["status"] for a in result["analyses"]], ["analyzed", "analyzed"])
        self.assertFalse(result["analyses"][0]["result"]["physicalBackConfirmed"])
        self.assertTrue(result["analyses"][1]["result"]["sha256SidecarVerified"])
        self.assertTrue(result["analyses"][1]["result"]["fileComplete"])
        self.assertFalse(result["physicalKeyConfirmed"])

    def test_invalid_optional_analysis_does_not_masquerade_as_missing_or_zero(self):
        self.add("ReturnKeyLab-v2/lab.json", b'{"schema":"ReturnKeyLab-v2","status":"closed"}', "returnLab")
        self.add("ReturnKeyLab-v2/wrong-coverage.json", b'{"schema":"ReturnKeyLab-v2","status":"closed","coverage":[1]}', "returnLab")
        self.write_manifest()
        result = bundle.analyze_bundle(self.root, analyze_return_lab=True)
        self.assertTrue(result["verified"])
        for analysis in result["analyses"]:
            self.assertEqual(analysis["status"], "rejected")
            self.assertNotIn("result", analysis)

    def test_cli_output_is_external_and_inputs_unchanged(self):
        self.add("EvidenceImports-v1/original.pklg", b"abc"); self.write_manifest()
        before = (self.root / bundle.MANIFEST).read_bytes()
        output = Path(self.tmp.name) / "result.json"
        self.assertEqual(bundle.main([str(self.root), "--output", str(output)]), 0)
        self.assertTrue(json.loads(output.read_text())["verified"])
        self.assertEqual((self.root / bundle.MANIFEST).read_bytes(), before)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            bundle.main([str(self.root), "--output", str(self.root / "report.json")])

    def test_b58_legacy_gatt_is_verified_as_original_and_never_sent_to_modern_analyzer(self):
        rows = [dict(sequence=1, elapsedSeconds=0, epochSeconds=1000, kind="session_start", detail="0.9.30-B58"),
                dict(sequence=2, elapsedSeconds=1, epochSeconds=1001, kind="notification",
                     service="180F", characteristic="2A19", slot="00000000-0000-0000-0000-000000000001", payload="3q2+7w=="),
                dict(sequence=3, elapsedSeconds=2, epochSeconds=1002, kind="session_end", detail="user")]
        raw = ("\n".join(json.dumps(row) for row in rows) + "\n").encode()
        self.add("NineBotTraceGATT/final.jsonl", raw, "legacyGATT", count=3)
        self.add("NineBotTraceGATT/interrupted.partial.jsonl", raw, "legacyGATT", count=3, incomplete=True)
        for entry in self.entries:
            entry["countBasis"] = "retainedLegacyJSONLRecords"
        self.write_manifest()
        archive = self.zip()
        with mock.patch.object(gatt, "analyze_gatt_jsonl", side_effect=AssertionError("legacy must not use modern analyzer")):
            directory = bundle.analyze_bundle(self.root, analyze_gatt=True)
            zipped = bundle.analyze_bundle(archive, analyze_gatt=True)
        self.assertEqual(directory, zipped)
        self.assertEqual(directory["analyses"], [])
        self.assertEqual(directory["sources"]["NineBotTraceGATT"]["countsByBasis"], {"retainedLegacyJSONLRecords": 6})
        self.assertEqual(directory["sources"]["NineBotTraceGATT"]["incompleteRecords"], 1)
        self.assertEqual((self.root / "evidence/NineBotTraceGATT/final.jsonl").read_bytes(), raw)
        self.entries[0]["category"] = "gatt"; self.write_manifest()
        with self.assertRaisesRegex(ValueError, "legacy GATT"):
            bundle.analyze_bundle(self.root, analyze_gatt=True)

    def test_imported_b66_return_v1_original_is_not_automatically_promoted_to_v2(self):
        from test_return_key_lab import sample_legacy_b66_lab
        import analyze_return_key
        raw = json.dumps(sample_legacy_b66_lab(), ensure_ascii=False).encode()
        path = self.add("EvidenceImports-v1/id/original.json", raw)
        self.write_manifest()
        with mock.patch.object(analyze_return_key, "analyze_lab", side_effect=AssertionError("original-only input must remain explicit")):
            result = bundle.analyze_bundle(self.zip(), analyze_return_lab=True)
        self.assertTrue(result["verified"])
        self.assertEqual(result["analyses"], [])
        self.assertEqual(result["sources"]["EvidenceImports-v1"]["unknownCountRecords"], 1)
        self.assertEqual(result["sources"]["EvidenceImports-v1"]["countsByBasis"], {})
        self.assertEqual(path.read_bytes(), raw)
        self.assertFalse(result["physicalKeyConfirmed"])


class GATTStrictInputB72Tests(unittest.TestCase):
    def analyze(self, data, override_sidecar=None):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "gatt.jsonl"; path.write_bytes(data)
            Path(str(path) + ".sha256.json").write_bytes(sidecar(data) if override_sidecar is None else override_sidecar)
            return gatt.analyze_gatt_jsonl(path)

    def test_valid_control_stays_complete(self):
        self.assertTrue(self.analyze(gatt_data())["fileComplete"])

    def test_nan_infinity_exponent_overflow_and_duplicate_keys_fail_closed(self):
        valid = gatt_data()
        for token in [b"NaN", b"Infinity", b"-Infinity", b"1e999"]:
            data = valid.replace(b'"epochSeconds": 1000', b'"epochSeconds": ' + token)
            result = self.analyze(data)
            self.assertFalse(result["fileComplete"])
            self.assertGreater(result["corruptedLines"], 0)
        duplicate = valid.replace(b'"complete": true', b'"complete": false, "complete": true')
        self.assertFalse(self.analyze(duplicate)["fileComplete"])

    def test_demonstrated_nan_start_infinity_end_cannot_claim_complete(self):
        rows = gatt_rows(); rows[0]["epochSeconds"] = float("nan"); rows[1]["elapsedSeconds"] = float("inf")
        result = self.analyze(gatt_data(rows))
        self.assertFalse(result["fileComplete"])
        self.assertFalse(result["sessionEndTimeValid"])
        self.assertEqual(result["corruptedLines"], 2)

    def test_bad_utf8_and_boolean_or_duplicate_sidecar_not_verified(self):
        valid = gatt_data()
        self.assertFalse(self.analyze(valid + b'{"type":"\xff"}\n')["fileComplete"])
        for raw in [sidecar(valid).replace(b'"writeErrors": 0', b'"writeErrors": false'),
                    sidecar(valid).replace(b'"verifiedAfterSync": true', b'"verifiedAfterSync": false,"verifiedAfterSync":true')]:
            result = self.analyze(valid, raw)
            self.assertFalse(result["sha256SidecarVerified"])
            self.assertFalse(result["fileComplete"])

    def test_parser_limits_and_symbolic_link_reject(self):
        valid = gatt_data()
        with mock.patch.object(gatt, "MAX_LINE_BYTES", 16), self.assertRaises(ValueError):
            self.analyze(valid)
        with mock.patch.object(gatt, "MAX_FILE_BYTES", 16), self.assertRaises(ValueError):
            self.analyze(valid)
        oversized_structure = valid + json.dumps({"type": "extra", "values": [0] * 8192}).encode() + b"\n"
        result = self.analyze(oversized_structure)
        self.assertGreater(result["corruptedLines"], 0)
        self.assertFalse(result["fileComplete"])
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "source.jsonl"; source.write_bytes(valid)
            link = Path(tmp) / "link.jsonl"; link.symlink_to(source)
            with self.assertRaises(OSError):
                gatt.analyze_gatt_jsonl(link)


if __name__ == "__main__":
    unittest.main()
