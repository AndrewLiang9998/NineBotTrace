#!/usr/bin/env python3
"""Host verification of the real production automation policy and guided windows."""
from pathlib import Path
import re, subprocess, tempfile
ROOT=Path(__file__).resolve().parents[1]
source=(ROOT/'Core/WizardEvidence.swift').read_text()
main=r'''
import Foundation
var checks=0
func check(_ result: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(result(), message) }
for round in 1...5 {
 let before=checks
 for bits in 0..<128 {
  let f=(0..<7).map{bits & (1 << $0) != 0}
  for n in -1...8 {
   let a=TraceAutoFlowPolicy.keyAction(allowed:f[0],completed:n,total:7,activeGroup:f[1],mediaActive:f[2],attemptedMedia:f[3],needsRetry:f[4],groupLimitReached:f[5],supplemental:f[6])
   if !f[0] || f[1] || !(0...7).contains(n) {check(a == .wait,"blocked keys")}
   else if n==7 {check(a == (f[6] ? .wait : .save),"save only complete normal")}
   else if f[4] || f[5] {check(a == .wait,"retry gate")}
   else if f[2] {check(a == .startCue,"media ready")}
   else {check(a == (f[3] ? .wait : .startMedia),"media attempt gate")}
  }
 }
 for bits in 0..<256 {
  let f=(0..<8).map{bits & (1 << $0) != 0}
  check(TraceAutoFlowPolicy.prepareSpeed(requested:f[0],foreground:f[1],ready:f[2],connectionOnly:f[3],authenticated:f[4],telemetry:f[5],storage:f[6],blocked:f[7]) == (bits==119),"speed gate")
 }
 for bits in 0..<16 {
  let f=(0..<4).map{bits & (1 << $0) != 0}
  check(TraceAutoFlowPolicy.recordBroadcast(selectedMatches:f[0],foreground:f[1],ready:f[2],blocked:f[3]) == (bits==7),"radio gate")
 }
 var g=WizardGuidedKeys(); var now=Double(round)
 for i in 0..<7 {
  check(g.start(WizardGuidedKeys.automaticPlan[i],at:now,mediaTest:true,doublePress:i==5),"start real window")
  if i==round-1 {
   check(g.tick(at:g.groups.last!.deadline!+1),"late interrupt")
   check(g.groups.last!.phase == .interrupted && g.automaticCompleted==i,"late timer never completes")
   now=g.groups.last!.endedSeconds!+0.5
   check(g.start(WizardGuidedKeys.automaticPlan[i],at:now,mediaTest:true,doublePress:i==5),"retry")
  }
  var inputs=0
  while let due=g.groups.last!.deadline {
   now=due+Double(round)/100
   check(g.tick(at:now),"transition")
   if g.groups.last!.phase == .pressing && round%2==0 {g.recordInput(at:now+0.1,phase:.down);inputs+=1}
  }
  check(g.groups.last!.phase == .awaitingConfirmation,"window done")
  check(g.finish(at:now,as:.prompted),"prompted only")
  check(g.automaticCompleted==i+1,"ordered plan")
  check(g.groups.last!.attempts.reduce(0){$0+$1.down}==inputs,"fixture counts only")
  check(g.groups.last!.phase != .confirmed,"no fabricated confirmations")
  now+=0.5
 }
 check(g.consistent && !g.active && g.automaticCompleted==7,"guide consistency")
 print("round \(round): \(checks-before) assertions PASS")
}
print("total \(checks) assertions PASS")
'''
with tempfile.TemporaryDirectory() as d:
 d=Path(d)
 (d/'Input.swift').write_text('\n'.join(re.search(r'enum '+name+r'\b[^{}]*\{[^{}]*\}',source).group() for name in ('WizardInputKind','WizardInputPhase')))
 (d/'main.swift').write_text(main)
 subprocess.run(['swiftc',str(ROOT/'Core/GuidedKeys.swift'),str(d/'Input.swift'),str(d/'main.swift'),'-o',str(d/'test')],check=True)
 subprocess.run([str(d/'test')],check=True)
