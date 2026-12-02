"""Small, deterministic versions of the ten R4 stress workloads, plus guidance contracts."""
import tempfile
import unittest
from pathlib import Path
from stress_speed_precision_r4 import CASES

ROOT = Path(__file__).resolve().parents[1]

class SpeedEvidenceR4Tests(unittest.TestCase):
    def test_all_ten_fault_regressions(self):
        for name, case in CASES.items():
            with self.subTest(name=name), tempfile.TemporaryDirectory() as folder:
                result, check = case(Path(folder), 100)
                self.assertTrue(check(result), result)

    def test_current_speed_guidance_and_reference_boundary(self):
        view = (ROOT/'App/SpeedCaptureView.swift').read_text()
        guide = (ROOT/'App/NineBotTraceApp.swift').read_text()
        for term in ('有效入队', '完整 ZIP', '稳速', '绝对速度已校准'):
            self.assertIn(term, view)
        for term in ('完整 ZIP', '缓慢加减速', '稳速'):
            self.assertIn(term, guide)
        for name in ('README.md','README.en.md','Documentation/图文使用指南.md','Documentation/UserGuide.en.md','本轮实车操作卡.md'):
            self.assertIn('B97-R4', (ROOT/name).read_text())
        self.assertIn('B97-R4', (ROOT/'Verification/B96/preview.html').read_text())
