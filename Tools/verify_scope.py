#!/usr/bin/env python3
from source_layout import app_source
import pathlib,re,plistlib
root=pathlib.Path(__file__).resolve().parents[1]
s="\n".join(p.read_text(encoding="utf-8") for folder in ("App","Core","LiveActivity") for p in (root/folder).glob("*.swift"))
media=(root/"App/MediaInputProbe.swift").read_text(encoding="utf-8")
nonmedia="\n".join(p.read_text(encoding="utf-8") for folder in ("App","Core","LiveActivity") for p in (root/folder).glob("*.swift") if p != root/"App/MediaInputProbe.swift")
for token in ("MPRemoteCommandCenter", ".setActive(", ".setCategory("):
    assert token not in nonmedia, "Media API outside explicit probe: "+token
assert "isOtherAudioPlaying" in media and "numberOfLoops = 0" in media and "time()+60" in media and "timestamp < expires" in media and "removeTarget(handler)" in media
gatt=(root/"App/GATTObservationProbe.swift").read_text(encoding="utf-8")
nongatt="\n".join(p.read_text(encoding="utf-8") for folder in ("App","Core","LiveActivity") for p in (root/folder).glob("*.swift") if p != root/"App/GATTObservationProbe.swift")
for token in (".connect(", ".setNotifyValue(", ".discoverServices(", ".cancelPeripheralConnection("):
    assert token not in nongatt, "GATT API outside isolated probe: "+token
for token in (".writeValue(", ".readValue(", "NEHotspotConfigurationManager", "NETunnelProvider", "startUpdatingLocation", "requestAlwaysAuthorization", "startWirelessControllerDiscovery"):
    if token in s: raise SystemExit("Forbidden active operation: "+token)
p=plistlib.loads((root/"App/Info.plist").read_bytes())
assert p.get("UIBackgroundModes") == ["bluetooth-central"]
assert "NSBluetoothAlwaysUsageDescription" in p
ent=plistlib.loads((root/"App/NineBotTrace.entitlements").read_bytes())
assert ent == {}
assert "https://api.github.com/repos/AndrewLiang9998/NineBotTrace" in (root/"Core/TraceCore.swift").read_text(encoding="utf-8")
upload=(root/"App/GitHubUploader.swift").read_text(encoding="utf-8")
core=(root/"Core/TraceCore.swift").read_text(encoding="utf-8")
assert "UploadTransaction.run(report,token:token)" in upload
assert "let data=try report.json()" in core
assert "UploadPolicy.destination(report)" in core
assert "UploadPolicy.accepts" in core
assert "c.allowsCellularAccess=true" in upload
assert "completionHandler(nil)" in upload
capture=(root/"App/CaptureGuide.swift").read_text(encoding="utf-8")
store=(root/"Core/LocalCaptureStore.swift").read_text(encoding="utf-8")
assert "UploadView(report:report" in capture and "capture.session?.uploadReport()" in capture
assert "URLSession" not in store and "isExcludedFromBackup=true" in store
# Historical raw upload modules were unreachable from the app and are not shipped.
assert not (root/"Core/RawUpload.swift").exists()
assert not (root/"Core/RawCapture.swift").exists()
assert "RawUploadTransaction" not in s
# Advanced networking is isolated from the passive wizard. No application payload or broad scan.
assert "scanCommonSubnetHosts" not in s and "NWBrowser(" not in s
assert "RawUploadTransaction.run(" not in "\n".join(q.read_text() for q in (root/"App").glob("*.swift"))
assert "NSBonjourServices" not in p and "NSLocalNetworkUsageDescription" in p
app_txt=app_source()
assert app_txt.count("NWConnection(")==1
advanced=app_txt.split("struct DashboardLANProbeView: View",1)[1]
assert "ExperimentalEndpoint.permits" in advanced and "requiredInterfaceType = .wifi" in advanced
assert "conn.send(" not in advanced and "confirmed = false" in advanced
assert "home.pklgFilter" in app_txt and "home.lanProbe" in app_txt
assert "capture.rawUpload" in capture and "rawTransferConsent" in capture
assert "WizardMetadataBudget.compact(saved)" in app_txt and "?.reportJSON()" in app_txt
assert "WizardSanitizedReport" in (root/"Core/WizardEvidence.swift").read_text() and "retained_unverified" in (root/"Core/WizardMetadataBudget.swift").read_text()
assert "withTaskCancellationHandler" in app_txt
assert "case suspectedDashboard" in (root/"Core/WizardEvidence.swift").read_text()
assert "self.draft.before = value" in app_txt and "self.draft.after = value" in app_txt
print("PASS: B65 source scope guard (passive wizard, gated single TCP endpoint, local metadata filtering, user-directed transfer)")

# Main operation observer is bounded, does not connect or start discovery of controllers.
assert "WizardOperationBudget.permits" in app_txt and "endOperationMonitor()" in app_txt
assert "startWirelessControllerDiscovery" not in app_txt
assert "toggleMediaTest()" in app_txt and "mediaProbe?.suspend()" in app_txt
