#!/usr/bin/env python3
from source_layout import app_source
import pathlib,re,plistlib
root=pathlib.Path(__file__).resolve().parents[1]
s="\n".join(p.read_text(encoding="utf-8") for folder in ("App","Core","LiveActivity") for p in (root/folder).glob("*.swift"))
media=(root/"App/MediaInputProbe.swift").read_text(encoding="utf-8")
nonmedia="\n".join(p.read_text(encoding="utf-8") for folder in ("App","Core","LiveActivity") for p in (root/folder).glob("*.swift") if p != root/"App/MediaInputProbe.swift")
for token in ("MPRemoteCommandCenter", ".setActive(", ".setCategory("):
    assert token not in nonmedia, "Media API outside explicit probe: "+token
assert "isOtherAudioPlaying" in media and "numberOfLoops = 0" in media and "time()+B67MediaRenewalPlan.windowSeconds" in media and "timestamp < expires" in media and "removeTarget(handler)" in media
assert "static let windowSeconds: Double = 60" in (root/"Core/MediaDiagnostics.swift").read_text()
gatt=(root/"App/GATTObservationProbe.swift").read_text(encoding="utf-8")
nongatt="\n".join(p.read_text(encoding="utf-8") for folder in ("App","Core","LiveActivity") for p in (root/folder).glob("*.swift") if p not in {root/"App/GATTObservationProbe.swift", root/"App/SpeedVehicleConnection.swift", root/"App/SpeedBLETransport.swift", root/"App/SpeedReferenceCollector.swift"})
for token in (".connect(", ".setNotifyValue(", ".discoverServices(", ".cancelPeripheralConnection("):
    assert token not in nongatt, "GATT API outside isolated probe: "+token
radio=(root/"App/BluetoothSurveyProbe.swift").read_text(encoding="utf-8")
radio_view=(root/"App/BluetoothSurveyView.swift").read_text(encoding="utf-8")
# The radio survey has its own opt-in, foreground-only scan. It does not add a
# second GATT connection owner or an implicit restoration manager.
assert radio.count("CBCentralManager(")==1 and radio.count(".scanForPeripherals(")==1
for token in ("CBCentralManagerOptionRestoreIdentifierKey", "registerForConnectionEvents", ".stopAll("):
    assert token not in radio, "Survey unexpectedly controls a persistent radio owner: "+token
appear=radio.split("func appear()",1)[1].split("func leave()",1)[0]
assert "CBCentralManager(" not in appear and "beginScan(" not in appear
assert "model.startDiscovery()" in radio_view and '"survey.bluetooth.start"' in radio_view
assert "model.startCapture(duration:" in radio_view and '"survey.bluetooth.record"' in radio_view
speed=(root/"App/SpeedVehicleConnection.swift").read_text(encoding="utf-8")
transport=(root/"App/SpeedBLETransport.swift").read_text(encoding="utf-8")
reference=(root/"App/SpeedReferenceCollector.swift").read_text(encoding="utf-8")
other="\n".join(p.read_text(encoding="utf-8") for folder in ("App","Core","LiveActivity") for p in (root/folder).glob("*.swift") if p != root/"App/SpeedBLETransport.swift")
assert ".writeValue(" not in other and transport.count(".writeValue(")==1
assert ".writeValue(" not in reference and 'CBUUID(string: "1816")' in reference and 'CBUUID(string: "2A5B")' in reference
assert "guard peripheral.identifier == target" in reference and "SpeedPacketPrivacyPolicy" in transport
assert 'DispatchQueue(label: "NineBotTrace.speed.ble.transport"' in transport
assert "guard allowed else" in speed and "profile.permitsRead(index)" in speed
assert "payload == currentKey" in speed and "phase == .needsPairing" in speed and "handshake == .verified" in speed
assert "central.cancelPeripheralConnection(item)" in speed and "nextAfterDisconnect" in speed
assert "SpeedVehicleConnection.radioInUse" in radio
nonsensor="\n".join(p.read_text(encoding="utf-8") for folder in ("App","Core","LiveActivity") for p in (root/folder).glob("*.swift") if p not in {root/"App/SpeedSensorCollector.swift",root/"App/UnifiedCaptureEngine.swift"})
assert "startUpdatingLocation" not in nonsensor
for token in (".readValue(", "NEHotspotConfigurationManager", "NETunnelProvider", "requestAlwaysAuthorization", "startWirelessControllerDiscovery"):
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
# Main operation observer is bounded, does not connect or start discovery of controllers.
assert "WizardOperationBudget.permits" in app_txt and "endOperationMonitor()" in app_txt
assert "startWirelessControllerDiscovery" not in app_txt
assert "toggleMediaTest()" in app_txt and "mediaProbe?.suspend()" in app_txt
identity = (root/"Core/EvidenceCatalog.swift").read_text(encoding="utf-8")
maintainer = "AndrewLiang9998"
repository = "https://github.com/AndrewLiang9998/NineBotTrace"
assert p.get("NBTProjectMaintainer") == maintainer and p.get("NBTSourceRepository") == repository
assert p.get("NSHumanReadableCopyright") == "NineBotTrace · Original project: " + maintainer
assert f'maintainer: "{maintainer}"' in identity and f'repository: "{repository}"' in identity
assert f'version: "{p["CFBundleShortVersionString"]}", build: "{p["CFBundleVersion"]}"' in identity
assert "TraceProjectIdentity.current" in (root/"App/NineBotTraceApp.swift").read_text(encoding="utf-8")
assert "home.tools" in (root/"App/CaptureStudioView.swift").read_text(encoding="utf-8")
assert "home.aboutSource" in (root/"App/NineBotTraceApp.swift").read_text(encoding="utf-8") and "NavigationLink { TraceProjectAboutView() }" in (root/"App/NineBotTraceApp.swift").read_text(encoding="utf-8")
assert "generator: TraceProjectIdentity.current" in (root/"Core/EvidenceBundle.swift").read_text(encoding="utf-8")
for name in ("ATTRIBUTION.md", "CITATION.cff"):
    notice = (root/name).read_text(encoding="utf-8")
    assert maintainer in notice and repository in notice, "Missing original project attribution: " + name
print("PASS: source attribution guard (not a signature or runtime license check)")
print("PASS: B88 source scope guard (isolated GATT/media ownership, explicit radio survey, gated single TCP endpoint, user-directed transfer)")
