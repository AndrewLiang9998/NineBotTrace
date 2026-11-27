#!/bin/sh
# Real local persistence tests; only synthetic callbacks, no vendor SDK or vehicle.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT HUP INT TERM
cat > "$WORK/main.swift" <<'SWIFT'
import Foundation
var count=0
func check(_ b: @autoclosure () throws -> Bool,_ label:String) rethrows {guard try b() else{fatalError(label)};count+=1}
func reject(_ label:String,_ work:() throws->Void){do{try work();fatalError("accepted: "+label)}catch{count+=1}}
let dir=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let parent=UUID();let other=UUID()
let store=SDKResponseStore(directory:dir.appendingPathComponent("evidence"),parent:parent)
let vehicle=SDKResponseJournal.Vehicle(powerPercent:80,speedMode:2,currentSpeed:0,totalRange:1234,remainingRange:345)
let iot=SDKResponseJournal.IoT(voltage:12000,majorVersionNumber:1,minorVersionNumber:2,updateTimes:3,isLocked:true)
let sequence:[SDKResponseJournal.Kind]=[.registerRequested,.registrationAccepted,.connectRequested,.connectionAccepted,.queryRequested]
func begin(_ query:SDKResponseJournal.Query,_ n:Int=5)throws->SDKResponseJournal {
    var j=SDKResponseJournal(parent:parent,query:query)
    for i in 0..<n {try j.append(sequence[i],elapsed:Double(i),wall:1000+Double(i))}
    return j
}
for q in SDKResponseJournal.Query.allCases {
    var j=try begin(q,1); check(j.valid,"initial request"); check(!j.finished,"partial")
    try store.save(j);let prior=j
    try check(try SDKResponseJournal.read(store.url(j.id),parent:parent)==j,"recover prior")
    reject("other session"){_=try SDKResponseJournal.read(store.url(j.id),parent:other)}
    for i in 1..<5 {try j.append(sequence[i],elapsed:Double(i),wall:1000+Double(i));try store.save(j);try check(try SDKResponseJournal.read(store.url(j.id))==j,"persist checkpoint")}
    reject("rollback"){try store.save(prior)}
    let last=j
    if q == .vehicle {reject("wrong callback"){try j.append(.iotResult,elapsed:5,wall:1005,iot:iot)};try j.append(.vehicleResult,elapsed:5,wall:1005,vehicle:vehicle)}
    else {reject("wrong callback"){try j.append(.vehicleResult,elapsed:5,wall:1005,vehicle:vehicle)};try j.append(.iotResult,elapsed:5,wall:1005,iot:iot)}
     check(j.finished && j.valid,"terminal success")
    try store.save(j);try store.save(j)
    try check(try SDKResponseJournal.read(store.url(j.id))==j,"idempotent")
    var alternate=last;try alternate.append(.queryFailed,elapsed:5,wall:1005,errorCode:7)
    reject("conflicting terminal"){try store.save(alternate)}
    reject("late callback"){try j.append(.cancelled,elapsed:6,wall:1006)}
}
for (kind,n) in [(SDKResponseJournal.Kind.registrationFailed,1),(.connectionFailed,3),(.queryFailed,5),(.timedOut,1),(.timedOut,3),(.timedOut,5),(.cancelled,1),(.cancelled,3),(.cancelled,5),(.invalidClock,3)] {
    var j=try begin(.iot,n)
    let code:Int? = [.registrationFailed,.connectionFailed,.queryFailed].contains(kind) ? 42:nil
    try j.append(kind,elapsed:Double(n),wall:1000+Double(n),errorCode:code)
    try store.save(j);try check(try SDKResponseJournal.read(store.url(j.id))==j && j.finished,"terminal \(kind)")
}
do {var j=try begin(.vehicle,1);reject("skip stages"){try j.append(.queryRequested,elapsed:1,wall:1001)};reject("false success"){try j.append(.vehicleResult,elapsed:1,wall:1001,vehicle:vehicle)};reject("backward"){try j.append(.registrationAccepted,elapsed:1,wall:999)};reject("drift"){try j.append(.registrationAccepted,elapsed:1,wall:1010)};reject("error on success"){try j.append(.registrationAccepted,elapsed:1,wall:1001,errorCode:2)}; check(j.entries.count==1,"failed append leaves data unchanged")}
do {var j=try begin(.iot);reject("no values"){try j.append(.iotResult,elapsed:5,wall:1005)};reject("invalid fields"){try j.append(.iotResult,elapsed:5,wall:1005,iot:.init(voltage:-1,majorVersionNumber:1,minorVersionNumber:0,updateTimes:0,isLocked:true))};reject("payload on failure"){try j.append(.queryFailed,elapsed:5,wall:1005,iot:iot)}}
do {let j=try begin(.vehicle,1);reject("mismatched store"){try SDKResponseStore(directory:dir.appendingPathComponent("other"),parent:other).save(j)};let bad=dir.appendingPathComponent("bad");try Data(repeating:65,count:32769).write(to:bad);reject("oversize"){_=try SDKResponseJournal.read(bad)};let target=store.url(j.id);try FileManager.default.createSymbolicLink(at:target,withDestinationURL:bad);reject("symlink destination"){try store.save(j)};reject("symlink import"){_=try SDKResponseJournal.read(target)};try FileManager.default.removeItem(at:target)}
try check(try store.history().count==12,"history includes all terminal runs")
let w=try begin(.iot)
check(w.matchesWindow(start:999,durationMS:10000),"window matches")
check(!w.matchesWindow(start:1001,durationMS:10000),"window starts late")
check(!w.matchesWindow(start:999,durationMS:4000),"window ends early")
check(!w.matchesWindow(start:999,durationMS:0),"invalid window")
// Optional diagnostics retain old schema-1 compatibility and real NSError identity.
do {
 var j=try begin(.iot)
 try j.append(.queryFailed,elapsed:8,wall:1008,errorCode:7,errorDomain:"CBErrorDomain",failureSource:.sdkCallback,callbackArrival:.init(elapsed:6,wall:1006),requestDispatch:.init(elapsed:5,wall:1005))
 try store.save(j)
 try check(try SDKResponseJournal.read(store.url(j.id))==j,"round trip NSError domain and source")
 check(j.timing[2].requestDispatchWall==1005 && j.timing[2].requestPreparationMS==1000,"intent and invocation separated")
 check(j.timing[2].callbackLatencyMS==1000 && j.timing[2].callbackDelayMS==2000,"callback latency excludes pre-call storage")
 var object=try JSONSerialization.jsonObject(with:JSONEncoder().encode(j)) as! [String:Any]
 var entries=object["entries"] as! [[String:Any]]
 for i in entries.indices {for key in ["errorDomain","failureSource","requestDispatch"] {entries[i].removeValue(forKey:key)}}
 object["entries"]=entries
 let old=try JSONDecoder().decode(SDKResponseJournal.self,from:JSONSerialization.data(withJSONObject:object))
 check(old.valid && old.entries.last?.errorCode==7 && old.entries.last?.failureSource==nil,"pre-change record still accepted without inferred cause")
 reject("dropping new evidence during update"){try store.save(old)}
}
do {
 var j=try begin(.iot)
 reject("error domain without SDK code"){try j.append(.queryFailed,elapsed:5,wall:1005,errorDomain:"CBErrorDomain")}
 reject("newline error domain"){try j.append(.queryFailed,elapsed:5,wall:1005,errorCode:1,errorDomain:"unsafe\ndomain")}
 reject("unbounded error domain"){try j.append(.queryFailed,elapsed:5,wall:1005,errorCode:1,errorDomain:String(repeating:"x",count:257))}
 reject("local timeout labeled SDK failure"){try j.append(.timedOut,elapsed:5,wall:1005,failureSource:.sdkCallback)}
 reject("query failure labeled local timeout"){try j.append(.queryFailed,elapsed:5,wall:1005,failureSource:.localDeadline)}
 reject("dispatch predates request intent"){try j.append(.queryFailed,elapsed:5,wall:1005,requestDispatch:.init(elapsed:3,wall:1003))}
 reject("response before invocation"){try j.append(.queryFailed,elapsed:7,wall:1007,callbackArrival:.init(elapsed:5,wall:1005),requestDispatch:.init(elapsed:6,wall:1006))}
 try j.append(.timedOut,elapsed:35,wall:1035,failureSource:.localDeadline,requestDispatch:.init(elapsed:5,wall:1005))
 check(j.valid && j.entries.last?.callbackArrival==nil,"timer expiry never fabricates an SDK callback")
}
print("PASS: \(count) B40 SDK response journal assertions; synthetic callbacks, real local file operations")
SWIFT
swiftc -warnings-as-errors "$ROOT/Core/SDKResponseJournal.swift" "$WORK/main.swift" -o "$WORK/test"
"$WORK/test" "$WORK"
