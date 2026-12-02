#!/usr/bin/env python3
"""Compile the actual PRE/AUTH scheduler and run deterministic fault stress.
This tests policy timing only, not RF/CoreBluetooth, real credentials, or iOS.
"""
import subprocess,tempfile
from pathlib import Path
root=Path(__file__).resolve().parents[1]
s=(root/'App/SpeedVehicleProtocol.swift').read_text()
policy=s[s.index('struct SpeedHandshakeRetryPolicy {'):s.index('// One owner-confirmed candidate')]
main=r'''
import Foundation
var state:UInt64 = UInt64(CommandLine.arguments[1])!
func random(_ bound:UInt64)->Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double((state >> 32) % bound) / 1000 }
let count=100_000
var outcomes=[String:Int](), checked=0
for _ in 0..<count {
    let start=random(100000), blocked=random(4)<0.001
    var p=SpeedHandshakeRetryPolicy(started:start)
    p.noteSend(at:start)
    var now=start, busy=true, finish=start+(blocked ? 20 : random(4000))
    var ended=false, iterations=0
    while !ended {
        iterations+=1; precondition(iterations<200)
        if busy && now>=finish {busy=false;p.noteCompletion(at:finish)}
        let a=p.action(at:now,busy:busy)
        checked+=1
        switch a {
        case .resend:
            precondition(!busy && p.attempts<3 && now-start<12)
            precondition(now-p.completedAt!>=3)
            p.noteSend(at:now);busy=true;finish=now+random(4000)
        case .wait:
            precondition(now-start<12)
        case .noReply:
            precondition(!busy && p.completedAt != nil)
            outcomes["noReply",default:0]+=1;ended=true
        case .writeBlocked:
            precondition(now-start>=12 && (busy || p.completedAt == nil))
            outcomes["writeBlocked",default:0]+=1;ended=true
        }
        precondition(p.attempts<=3)
        if !ended { now += p.nextDelay(at:now,busy:busy)+random(300) }
    }
    precondition(now-start<=12.5)
}
print("PASS seed=\(CommandLine.arguments[1]) sessions=\(count) decisions=\(checked) outcomes=\(outcomes)")
'''
with tempfile.TemporaryDirectory(prefix='trace-b98-stress-') as td:
 p=Path(td);(p/'main.swift').write_text('import Foundation\n'+policy+'\n'+main)
 subprocess.run(['swiftc','-O',str(p/'main.swift'),'-o',str(p/'stress')],check=True)
 for seed in (99173,77129): subprocess.run([str(p/'stress'),str(seed)],check=True)
