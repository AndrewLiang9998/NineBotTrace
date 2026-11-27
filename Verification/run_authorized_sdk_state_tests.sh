#!/bin/sh
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT HUP INT TERM
cat > "$WORK/main.swift" <<'SWIFT'
import Foundation
var count=0
func expect(_ b: @autoclosure ()->Bool,_ label:String) {guard b() else {fatalError(label)};count+=1}
func begin(_ s:inout SDKProbeState) {expect(s.step(.begin,wall:1000,uptime:10) == .register,"explicit start")}
func connected(_ s:inout SDKProbeState) {begin(&s);expect(s.step(.registered(true),wall:1001,uptime:11) == .connect,"registered");expect(s.step(.connectionReady,wall:1002,uptime:12) == .query,"authorized query")}
do {
 var s=SDKProbeState();expect(s.step(.connectionReady,wall:1000,uptime:10) == .ignore,"no implicit connect");begin(&s)
 expect(s.step(.registered(true),wall:1001,uptime:11) == .connect,"registered")
 expect(s.step(.disconnected,wall:1001,uptime:11) == .ignore,"initial disconnected")
 expect(s.step(.connectionReady,wall:1002,uptime:12) == .query,"query after connection")
 expect(s.queryStartedAt==1002,"query time")
 expect(s.step(.connectionReady,wall:1003,uptime:13) == .ignore,"duplicate callback")
 expect(s.step(.queryResult(true),wall:1004,uptime:14) == .finish && s.phase == .success,"success")
 expect(s.step(.begin,wall:1005,uptime:15) == .ignore,"single use")
 expect(s.step(.queryResult(false),wall:1006,uptime:16) == .ignore,"late callback")
}
do { var s=SDKProbeState();begin(&s);expect(s.step(.registered(false),wall:1001,uptime:11) == .finish && s.phase == .registrationFailed,"registration fail");expect(s.queryStartedAt==nil,"no false query") }
do { var s=SDKProbeState();begin(&s);_=s.step(.registered(true),wall:1001,uptime:11);expect(s.step(.connectionError,wall:1002,uptime:12) == .finish && s.phase == .connectionFailed,"connection fail");expect(s.queryStartedAt==nil,"no false query") }
do { var s=SDKProbeState();connected(&s);expect(s.step(.queryResult(false),wall:1003,uptime:13) == .finish && s.phase == .queryFailed,"actual query fail") }
do { var s=SDKProbeState();connected(&s);expect(s.step(.disconnected,wall:1003,uptime:13) == .finish && s.phase == .connectionFailed,"disconnect") }
do { var s=SDKProbeState();begin(&s);expect(s.step(.registered(true),wall:1030,uptime:40) == .finish && s.phase == .timedOut,"deadline");expect(s.stoppedDuring == .registering,"timeout stage") }
do { var s=SDKProbeState();connected(&s);expect(s.step(.cancel,wall:1003,uptime:13) == .finish && s.phase == .cancelled,"cancel");expect(s.step(.queryResult(true),wall:1004,uptime:14) == .ignore,"no late report") }
do { var s=SDKProbeState();connected(&s);expect(s.step(.queryResult(true),wall:2000,uptime:13) == .finish && s.phase == .invalidClock,"wall clock changed") }
do { var s=SDKProbeState();connected(&s);expect(s.step(.tick,wall:1001,uptime:11) == .finish && s.phase == .invalidClock,"uptime reversed") }
// A small wall-clock reversal used to pass the drift tolerance and yield success.
do { var s=SDKProbeState();connected(&s);expect(s.step(.queryResult(true),wall:1001.5,uptime:12.2) == .finish && s.phase == .invalidClock,"wall time reversed inside tolerance");expect(s.step(.queryResult(true),wall:1003,uptime:13) == .ignore,"late result after invalid clock") }
do { var s=SDKProbeState();expect(s.step(.begin,wall:4_102_444_801,uptime:10) == .ignore && s.phase == .idle,"invalid absolute timestamp");expect(s.step(.begin,wall:1000,uptime:1e12+1) == .ignore,"invalid uptime") }
do { var s=SDKProbeState();connected(&s);expect(s.step(.tick,wall:1002,uptime:12) == .ignore,"same clock observation allowed");expect(s.step(.queryResult(true),wall:1003,uptime:13) == .finish && s.phase == .success,"monotonic normal result") }
// A response published before the deadline remains timely when the UI is blocked.
do {
 var s=SDKProbeState();begin(&s)
 expect(s.step(.registered(true),wall:1032,uptime:42,observed:.init(wall:1029.9,uptime:39.9)) == .connect,"timely SDK receipt survives delayed handling")
 expect(s.markRequestDispatched(.init(wall:1032.2,uptime:42.2)),"actual connect invocation")
 expect(s.step(.tick,wall:1032.3,uptime:42.3,observed:.init(wall:1030,uptime:40)) == .ignore && s.phase == .connecting,"queued old deadline cannot terminate the new connection")
 expect(s.step(.connectionReady,wall:1032.4,uptime:42.4,observed:.init(wall:1032.1,uptime:42.1)) == .ignore,"callback before actual connect is stale")
 expect(s.step(.connectionReady,wall:1033,uptime:43,observed:.init(wall:1032.5,uptime:42.5)) == .query,"current connection accepted")
 expect(s.markRequestDispatched(.init(wall:1033.2,uptime:43.2)),"actual query invocation")
 expect(s.step(.queryResult(true),wall:1064,uptime:74,observed:.init(wall:1063.1,uptime:73.1)) == .finish && s.phase == .success,"timely query survives late UI handling")
}
do {
 var s=SDKProbeState();begin(&s)
 expect(s.markRequestDispatched(.init(wall:1005,uptime:15)),"save intent before SDK call")
 expect(s.deadline==45,"storage time does not consume response deadline")
 expect(s.step(.registered(false),wall:1036,uptime:46,observed:.init(wall:1034.9,uptime:44.9)) == .finish && s.phase == .registrationFailed,"real error is not replaced by UI-delay timeout")
}
do {var s=SDKProbeState();begin(&s);expect(s.step(.registered(true),wall:1031,uptime:41,observed:.init(wall:1030,uptime:40)) == .finish && s.phase == .timedOut,"arrival at deadline remains late")}
do {var s=SDKProbeState();begin(&s);expect(s.step(.queryResult(true),wall:1031,uptime:41) == .ignore && s.phase == .registering,"wrong-stage callback cannot cause a timeout");expect(s.step(.tick,wall:1031,uptime:41) == .finish && s.phase == .timedOut,"timer still terminates a missing response")}
do {var s=SDKProbeState();begin(&s);expect(s.step(.registered(true),wall:1001,uptime:11,observed:.init(wall:1002,uptime:12)) == .finish && s.phase == .invalidClock,"future callback timestamp rejected")}
do {var s=SDKProbeState();begin(&s);expect(s.markRequestDispatched(.init(wall:1000.5,uptime:10.5)),"stamp invocation before callback clock test");expect(s.step(.registered(true),wall:1001,uptime:11,observed:.init(wall:1000.4,uptime:10.6)) == .finish && s.phase == .invalidClock,"callback wall reversal cannot create an invalid journal even when handling clock recovers")}
do {var s=SDKProbeState();begin(&s);expect(!s.markRequestDispatched(.init(wall:900,uptime:11)),"invalid invocation clock rejected");expect(s.step(.clockFailure,wall:1001,uptime:11) == .finish && s.phase == .invalidClock,"invalid invocation ends without SDK call")}
// The same production inbox orders callback publication and timeout publication.
do {
 var stamp=SDKProbeStamp(wall:1029.9,uptime:39.9)
 let inbox=SDKProbeInbox<SDKProbeState.Event>(clock:{stamp})
 expect(inbox.enqueue{.registered(true)},"publish callback")
 stamp = .init(wall:1030.1,uptime:40.1)
 expect(inbox.enqueue{.tick},"publish subsequent timer")
 let batch=inbox.take();expect(!batch.overflow && batch.items.count==2,"receive both events")
 var s=SDKProbeState();begin(&s)
 expect(s.step(batch.items[0].value,wall:1032,uptime:42,observed:batch.items[0].stamp) == .connect,"callback precedes pending timeout")
 expect(s.step(batch.items[1].value,wall:1032.1,uptime:42.1,observed:batch.items[1].stamp) == .ignore,"stale timeout cannot overtake callback")
}
do {
 let inbox=SDKProbeInbox<Int>(capacity:2)
 expect(inbox.enqueue{1} && inbox.enqueue{2} && inbox.enqueue{3},"overflow schedules an explicit failure")
 let batch=inbox.take();expect(batch.overflow && batch.items.count==2,"bounded inbox never hides overflow")
 expect(inbox.enqueue{4},"publish before cancellation");inbox.close()
 expect(inbox.take().items.isEmpty && !inbox.enqueue{5},"stop discards pending and late callbacks")
}
do {
 let inbox=SDKProbeInbox<Int>(capacity:128)
 DispatchQueue.concurrentPerform(iterations:100){i in _=inbox.enqueue{i}}
 let batch=inbox.take()
 expect(!batch.overflow && Set(batch.items.map{$0.value})==Set(0..<100),"concurrent callback publication loses no events")
 expect(zip(batch.items,batch.items.dropFirst()).allSatisfy{$0.stamp.uptime <= $1.stamp.uptime},"receipt timestamps follow the same serialized order")
}
print("PASS: \(count) lifecycle assertions; synthetic provider events, no vendor SDK or radio")
SWIFT
swiftc -warnings-as-errors "$ROOT/Tools/SDKSupport/ProbeApp/ProbeState.swift" "$WORK/main.swift" -o "$WORK/probe"
"$WORK/probe"
