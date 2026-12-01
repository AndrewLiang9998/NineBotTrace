"""B96 source-level UI/document regression; not a native SwiftUI renderer."""
import json, plistlib, re, unittest
from pathlib import Path
R=Path(__file__).resolve().parents[1]
def read(p): return (R/p).read_text(encoding='utf-8')
class B96Contract(unittest.TestCase):
    def test_home_priorities_and_existing_routes(self):
        t=read('App/CaptureStudioView.swift')
        self.assertLess(t.index('Text("开始车速采集")'),t.index('title: "开始车把采集"'))
        for v in ['StudioRoute.vehicleSpeed','StudioRoute.automatic','StudioRoute.vehicleLink','StudioRoute.returnLab','StudioRoute.buttons','studio.home.batch','DisclosureGroup("连接设置")','DisclosureGroup("专项工具（需要时使用）")']:
            self.assertIn(v,t)
    def test_safe_actions_and_diagnostics(self):
        t=read('App/SpeedCaptureView.swift')
        for v in ['model.beginBenchmark()','model.beginRide()','model.verifyBeforeExport','!model.captureReady || !model.telemetryReady','DisclosureGroup("高级诊断", isExpanded: $showLiveDetails)','@State private var showLiveDetails = false','endRideConfirm = true','已经安全停车？','navigationBarBackButtonHidden(model.rideInProgress || model.phase == .saving)','live.vehicle.state == .receiving','speed.isFinite','Text("—")','metrics.captureHealthy()','!reduceMotion']:
            self.assertIn(v,t)
    def test_guides(self):
        t=read('App/NineBotTraceApp.swift')
        for v in ['case .speed:','case .vehicleLink:','case .handlebar:','默认 3 分钟，可选 30 或 120 分钟','开始车把采集','原厂车速']:
            self.assertIn(v,t)
    def test_version_and_document_links(self):
        p=plistlib.loads((R/'App/Info.plist').read_bytes())
        self.assertEqual(p['CFBundleShortVersionString'],'0.9.69');self.assertEqual(p['CFBundleVersion'],'97')
        for f in [R/'README.md', R/'README.en.md', *[x for x in (R/'Documentation').glob('*.md') if x.name not in ['早期版本功能对照.md','B94_ExternalResearch.md']], R/'本轮实车操作卡.md', R/'MMAX2_手机采集与Mac分析.md']:
            for link in re.findall(r'\]\(([^)]+)\)',f.read_text()):
                if '://' not in link and not link.startswith('#'):
                    self.assertTrue((f.parent/link.split('#')[0]).exists(),(f,link))
        for f in ['README.md','README.en.md','Documentation/图文使用指南.md','Documentation/UserGuide.en.md','Documentation/功能全览.md','Documentation/Features.en.md','本轮实车操作卡.md','MMAX2_手机采集与Mac分析.md']:
            self.assertIn('B97',read(f),f)
    def test_browser_artifact_is_labeled(self):
        t=read('Documentation/preview/index.html')
        self.assertIn('所有数据为模拟',t);self.assertIn('不连接车机',t)
        for f in ['home','ready','duration','ride','result']:
            self.assertTrue((R/f'Documentation/images/b96/{f}.png').stat().st_size>1000)
if __name__=='__main__': unittest.main()
