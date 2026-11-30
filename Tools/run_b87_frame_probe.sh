#!/usr/bin/env bash
# Executes the actual portable frame/assembler and read-reply policy extracted
# verbatim from production. No CommonCrypto/Keychain or Bluetooth radio emulation.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
python3 - "$ROOT" "$TMP" <<'PY'
from pathlib import Path
import sys
root,tmp=map(Path,sys.argv[1:]); s=(root/'App/SpeedVehicleProtocol.swift').read_text()
s=s[:s.index('// Original: NinebotWakeV2Crypto.swift')].replace('import CommonCrypto\n','').replace('import Security\n','')
core=(root/'Core/SpeedBenchmarkEvidence.swift').read_text()
s += core[core.index('enum SpeedReplyPolicy {'):core.index('// Used by both the real collector')]
(tmp/'Production.swift').write_text(s)
PY
cat >"$TMP/main.swift" <<'SWIFT'
import Foundation
func check(_ value: @autoclosure () -> Bool, _ label: String) { if !value() { fatalError(label) } }
let frame = VehicleBLEFrame(src: 1, dst: 0x3e, command: 4, index: 0x26, payload: Data([0x2c,0x01]))
let plain = try frame.encode()
let wire = plain + Data(repeating: 0, count: 6) // framing fixture only, not valid authenticated ciphertext
var splits = 0
for i in 1..<wire.count {
    let assembler = VehicleBLEFrameAssembler()
    check(assembler.append(wire.prefix(i)).isEmpty,"premature frame")
    let frames = assembler.append(wire.dropFirst(i))
    check(frames == [wire], "split \(i)")
    let decoded = try VehicleBLEFrame.decode(Data(frames[0].dropLast(6)))
    check(decoded == frame, "decoded header/payload")
    check(SpeedReplyPolicy.decode(source: decoded.src, destination: decoded.dst, command: decoded.command, register: decoded.index, payload: Array(decoded.payload), expectedRegister: 0x26, replyCommand: nil) == 30, "speed scale")
    splits += 1
}
let assembler = VehicleBLEFrameAssembler()
check(assembler.append(Data([1,2,3,0x5a,0xff])+wire+wire) == [wire,wire], "coalesced frames + garbage")
_ = assembler.append(wire.prefix(4)); assembler.reset()
check(assembler.bufferedByteCount == 0, "reset isolation")
check(SpeedReplyPolicy.decode(source: 2,destination:0x3e,command:4,register:0x26,payload:[0,0],expectedRegister:0x26,replyCommand:nil) == nil,"wrong board rejected")
check(SpeedReplyPolicy.decode(source: 1,destination:0x3e,command:4,register:0x26,payload:[0],expectedRegister:0x26,replyCommand:nil) == nil,"truncated payload rejected")
check(SpeedReplyPolicy.decode(source: 1,destination:0x3e,command:1,register:0x26,payload:[0,0],expectedRegister:0x26,replyCommand:nil) == 0,"actual zero accepted")
check(SpeedReplyPolicy.decode(source: 1,destination:0x3e,command:1,register:0x26,payload:[0,0],expectedRegister:0x26,replyCommand:4) == nil,"locked reply mismatch")
print("PASS: \(splits) notification split points, coalescing/noise, reset, decoded speed, zero and invalid replies. Synthetic framing only; no authentication or BLE radio claim.")
SWIFT
swiftc "$TMP/Production.swift" "$TMP/main.swift" -o "$TMP/frame-probe"
"$TMP/frame-probe"
