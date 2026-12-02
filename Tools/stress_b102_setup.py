#!/usr/bin/env python3
"""Two seeded stress rounds of production setup policy and B151 owner-intent state.
Synthetic credentials and virtual time only; no Apple SDK or real BLE.
"""
from pathlib import Path
import subprocess, tempfile
r=Path(__file__).resolve().parents[1]
s=(r/'App/SpeedVehicleProtocol.swift').read_text()
wait=s[s.index('struct SpeedPairingWaitPolicy {'):s.index('public enum VehicleBLEFrameError')]
state=s[s.index('struct NinebotWakePairingRecovery {'):s.index('/// Existing Keychain JSON layout')]
main=r'''
var rng=UInt64(CommandLine.arguments[1])!
func rand(_ n:UInt64)->Int {rng=rng &* 6364136223846793005 &+ 1442695040888963407;return Int((rng>>32)%n)}
var decisions=0,timeout=0,confirmed=0,promptCount=0
for _ in 0..<100_000 {
    var owner=NinebotWakePairingRecovery()
    let replace=rand(2)==1,existing=rand(2)==1,vehicle=rand(2)==1
    precondition(owner.nextStep(vehicleHasKey:vehicle,hasCandidates:existing) == (existing && vehicle ? .authenticate : .ownerActionRequired))
    owner.beginSetup(replacing:replace)
    precondition(owner.nextStep(vehicleHasKey:vehicle,hasCandidates:existing) == (!replace && existing && vehicle ? .authenticate : .pair))
    owner.didPersistCandidate();precondition(owner.ownerRequestedSetup && owner.candidatePrepared && !owner.needsFreshCandidate && !owner.canPairAfterRejectedCredentials)
    let prompt=rand(24), ack=rand(40), stop=rand(90), start=Double(rand(10000))
    var wait=SpeedPairingWaitPolicy(started:start);wait.noteSend();wait.noteCompletion();var observedPrompt:Double?=nil,sends=1,done=false
    for i in 1...100 {
        let now=start+Double(i)*2
        if i==stop {owner.cancel();done=true;break}
        if i==prompt && now<start+16 {
            precondition(wait.notePrompt(at:now));observedPrompt=now;promptCount+=1
            precondition(!wait.notePrompt(at:now+0.1))
        }
        let busy=rand(4)==0
        let expires=observedPrompt.map{$0+60} ?? start+16
        let expected:SpeedPairingWaitPolicy.Action = now>=expires ? (observedPrompt == nil ? (busy ? .writeBlocked:.noReply):.confirmationTimeout) : busy || (observedPrompt == nil && sends>=8) ? .wait:.resend
        let a=wait.action(at:now,busy:busy);precondition(a==expected);decisions+=1
        if now>=expires {timeout+=1;owner.cancel();done=true;break}
        if i==ack {confirmed+=1;owner.cancel();done=true;break}
        if a == .resend {precondition(owner.ownerRequestedSetup && owner.candidatePrepared);wait.noteSend();wait.noteCompletion();sends+=1}
        precondition(wait.attempts==sends && wait.promptAt==observedPrompt)
        precondition(observedPrompt != nil || sends<=8)
    }
    precondition(done && !owner.ownerRequestedSetup && !owner.candidatePrepared)
    precondition(owner.nextStep(vehicleHasKey:false,hasCandidates:false) == .ownerActionRequired)
}
print("PASS setup seed=\(CommandLine.arguments[1]) sessions=100000 decisions=\(decisions) prompts=\(promptCount) timeout=\(timeout) ack=\(confirmed)")
'''
with tempfile.TemporaryDirectory(prefix='trace-b102-stress-') as td:
 p=Path(td);(p/'main.swift').write_text('import Foundation\n'+wait+'\n'+state+'\n'+main)
 subprocess.run(['swiftc','-O',str(p/'main.swift'),'-o',str(p/'stress')],check=True)
 for seed in (102151,151102):subprocess.run([str(p/'stress'),str(seed)],check=True)
