#!/usr/bin/env python3
import pathlib,re,plistlib
root=pathlib.Path(__file__).resolve().parents[1]
s="\n".join(p.read_text() for folder in ("App","Core") for p in (root/folder).glob("*.swift"))
for token in (".connect(", ".writeValue(", ".setNotifyValue(", ".readValue(", ".discoverServices(", "NEHotspotConfigurationManager", "NETunnelProvider", "MPRemoteCommandCenter", "startUpdatingLocation", "requestAlwaysAuthorization", "startWirelessControllerDiscovery", ".setActive(", ".setCategory(", ".cancelPeripheralConnection("):
    if token in s: raise SystemExit("Forbidden active operation: "+token)
p=plistlib.loads((root/"App/Info.plist").read_bytes())
assert "UIBackgroundModes" not in p
assert "NSBluetoothAlwaysUsageDescription" in p
ent=plistlib.loads((root/"App/NineBotTrace.entitlements").read_bytes())
assert ent=={"com.apple.developer.networking.wifi-info":True}
assert "https://api.github.com/repos/AndrewLiang9998/NineBotTrace" in (root/"Core/TraceCore.swift").read_text()
upload=(root/"App/GitHubUploader.swift").read_text()
core=(root/"Core/TraceCore.swift").read_text()
assert "UploadTransaction.run(report,token:token)" in upload
assert "let data=try report.json()" in core
assert "UploadPolicy.destination(report)" in core
assert "UploadPolicy.accepts" in core
assert "c.allowsCellularAccess=true" in upload
assert "completionHandler(nil)" in upload
print("PASS: source-scope guard (not a proof of radio noninterference)")
