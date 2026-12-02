#!/usr/bin/env python3
"""Two deterministic rounds using the actual, transplanted B146 Swift candidate manager.
Independent array-based oracle; synthetic credentials only; no real BLE/Keychain.
"""
from pathlib import Path
import subprocess, tempfile
ROOT=Path(__file__).resolve().parents[1]
s=(ROOT/'App/SpeedVehicleProtocol.swift').read_text()
source=s[s.index('public struct VehicleAuthenticationAttempts {'):s.index('/// Same-link PRE/AUTH')].strip()
main=r'''
let keys=[Data(repeating:17,count:32),Data(repeating:33,count:32)]
var state=UInt64(CommandLine.arguments[1])!
func rand(_ n:UInt64)->Int {state=state &* 6364136223846793005 &+ 1442695040888963407;return Int((state>>32)%n)}
var decisions=0, exhausted=0, successes=0, rejections=0
for _ in 0..<100_000 {
    let count=rand(2)+1, input=Array(keys.prefix(count)), ids=Array(0..<count)
    var a=VehicleAuthenticationAttempts(), rounds=[0,0], seen=[false,false], rejected=[false,false]
    var terminated=false
    for _ in 0..<8 {
        let expected=ids.filter{!rejected[$0] && !seen[$0] && rounds[$0]<2}
        if expected.isEmpty {seen=[false,false]}
        a.reopenUnconfirmedRoundIfNeeded(from:input)
        let remaining=ids.filter{!rejected[$0] && !seen[$0] && rounds[$0]<2}
        precondition(a.remaining(from:input+input)==remaining.map{keys[$0]})
        precondition(a.allExplicitlyRejected(from:input)==ids.allSatisfy{rejected[$0]})
        precondition(a.hasRetryableCandidate(from:input)==ids.contains{!rejected[$0] && rounds[$0]<2})
        decisions+=1
        guard let k=remaining.first else {exhausted+=1;terminated=true;break}
        precondition(a.requiresConservativeWrite(for:keys[k]) == (rounds[k]>0))
        let outcome=rand(5)
        if outcome==0 {successes+=1;terminated=true;break}
        if outcome==1 {a.reject(keys[k]);rejected[k]=true;seen[k]=false;rejections+=1}
        else {a.markUnconfirmed(keys[k]);a.markUnconfirmed(keys[k]);if !seen[k] {rounds[k]+=1;seen[k]=true}}
        precondition(rounds[k]<=2)
    }
    precondition(terminated)
}
print("PASS seed=\(CommandLine.arguments[1]) sessions=100000 decisions=\(decisions) successes=\(successes) exhausted=\(exhausted) explicitRejections=\(rejections)")
'''
with tempfile.TemporaryDirectory(prefix='trace-b99-auth-') as td:
 p=Path(td);(p/'main.swift').write_text('import Foundation\n'+source+'\n'+main)
 subprocess.run(['swiftc','-O',str(p/'main.swift'),'-o',str(p/'stress')],check=True)
 for seed in (146099,990146):subprocess.run([str(p/'stress'),str(seed)],check=True)
