#!/usr/bin/env python3
"""Prevent same-app-target type collisions; compile both actual advertisement
implementations together, including Event's original Codable wire format.
Requires a local Swift toolchain, not Xcode. Not an iOS SDK build.
"""
from collections import defaultdict
from pathlib import Path
import re
import subprocess
import tempfile
from verify_xcode_project import verify

ROOT = Path(__file__).resolve().parents[1]

# verify() requires the complete App/Core member list plus the activity attributes
# and the C reader. Thus this is the actual Swift member set of the app target.
verify(ROOT)
files = sorted([p for directory in ('App', 'Core') for p in (ROOT/directory).rglob('*.swift')]
               + [ROOT/'LiveActivity/CaptureActivityAttributes.swift'])
# AST parsing rather than grep: nested names and extension members are not
# module declarations. Conservative gate: even a private top-level duplicate
# should be explicitly namespaced or reviewed before release.
pattern = re.compile(r'^  \((?:struct_decl|class_decl|enum_decl|protocol|protocol_decl|typealias|typealias_decl|actor_decl)\b.*?range=\[[^\n]*?\]\s+"([^"\n]+)"', re.M)
names = defaultdict(list)
for file in files:
    result = subprocess.run(['swiftc','-frontend','-dump-parse',str(file.relative_to(ROOT))], cwd=ROOT, capture_output=True, text=True, check=True)
    for name in pattern.findall(result.stdout): names[name].append(str(file.relative_to(ROOT)))
conflicts = {n: v for n,v in names.items() if len(v) > 1}
if conflicts: raise SystemExit('Duplicate top-level type names (review before release): ' + repr(conflicts))
for required in ('Advertisement', 'NinebotSpeedAdvertisement', 'Event', 'DiscoveryEvidence'):
    assert len(names[required]) == 1, (required, names[required])
print(f'PASS: {len(files)} actual app Swift members parsed; {len(names)} unique top-level type names, no collisions.', flush=True)

core = (ROOT/'Core/TraceCore.swift').read_text()
app = (ROOT/'App/SpeedVehicleProtocol.swift').read_text()
with tempfile.TemporaryDirectory(prefix='trace-b89-same-module-') as folder:
    folder = Path(folder)
    (folder/'TraceTypes.swift').write_text('import Foundation\n'+core[core.index('enum Radio:'):core.index('enum Direction:')])
    (folder/'VehicleTypes.swift').write_text('import Foundation\n'+app[app.index('private func CWL'):app.index('// Original: NinebotWakeVehicleBLEFrame.swift')]+app[app.index('public enum AdvertisementError'):app.index('// Original: NinebotWakePairingRecovery.swift')])
    (folder/'main.swift').write_text('''import Foundation
let legacy = Advertisement(rssi: -43, uuids: ["180A", "1812"], manufacturerLength: 5, serviceDataLength: 2, reports: 3, changes: 1, connectable: true)
var event = Event(ms: 10, kind: .advertisement); event.advertisement = legacy
let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
let encoded = try encoder.encode(event)
let decoded = try JSONDecoder().decode(Event.self, from: encoded)
precondition(decoded.advertisement == legacy && decoded.ms == 10 && decoded.kind == .advertisement)
let previous = Data(#"{"ms":10,"kind":"advertisement","advertisement":{"rssiBucket":-45,"services":["deviceInfo","hid"],"unknownServiceCount":0,"manufacturerLength":5,"serviceDataLength":2,"reports":3,"changes":1,"connectable":true}}"#.utf8)
let old = try JSONDecoder().decode(Event.self, from: previous)
precondition(old.advertisement == legacy)
let bytes = try encoder.encode(old)
precondition(bytes == encoded)
let body: [UInt8] = [0x00, 0x33, 0x02]
let data = Data([0x4e, 0x43] + body + [~body.reduce(UInt8(0), &+)])
let vehicle = try NinebotSpeedAdvertisement.parse(manufacturerData: data)
precondition(vehicle.protocolVersion == 2 && vehicle.model == 0x33)
var discovery = DiscoveryEvidence()
precondition(discovery.merge(manufacturerData: data, localName: nil, isConnectable: true))
precondition(!discovery.isEligible)
precondition(discovery.merge(manufacturerData: nil, localName: "test-vehicle", isConnectable: nil))
precondition(discovery.isEligible)
var damaged = data; damaged[damaged.count-1] ^= 1
precondition((try? NinebotSpeedAdvertisement.parse(manufacturerData: damaged)) == nil)
precondition(discovery.merge(manufacturerData: damaged, localName: nil, isConnectable: nil) && discovery.isEligible)
print("PASS: actual legacy Event Codable, unchanged JSON, vehicle advertisement parsing and fragmented discovery coexist in ONE Swift module.")
''')
    for flag in ('-Onone','-O'):
        subprocess.run(['swiftc','-swift-version','5','-warnings-as-errors',flag,'-module-name','NineBotTrace',str(folder/'TraceTypes.swift'),str(folder/'VehicleTypes.swift'),str(folder/'main.swift'),'-o',str(folder/'probe')],check=True)
        subprocess.run([str(folder/'probe')],check=True)
        print('PASS:',flag,flush=True)
