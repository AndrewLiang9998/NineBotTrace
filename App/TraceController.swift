import Foundation
import SwiftUI
import UIKit
import CoreBluetooth
import CoreLocation
import Network
import NetworkExtension
import CryptoKit
import GameController
import Darwin

struct Candidate: Identifiable {
    let id: UUID
    var name: String
    var rssi: Int?
    var systemConnected: Bool
}
private struct LocalSession: Codable {
    let report: Report; let wallStart: Double
    var systemOpen:Bool? = nil
    var uptimeStart:Double? = nil
    var clockVersion:Int? = nil
    var receipt:UploadReceipt? = nil
}
final class TraceController: NSObject, ObservableObject, CBCentralManagerDelegate, CLLocationManagerDelegate, @unchecked Sendable {
    let purpose:TracePurpose
    let method:Source
    var slot:TraceSlot { TraceSlot(purpose:purpose,source:method) }
    var busy:Bool { recording || importing || systemReferenceOpen }
    @Published private(set) var systemSeconds=0
    @Published private(set) var candidates:[Candidate]=[]
    @Published var selected:UUID?
    @Published var observeStandardController=false
    @Published private(set) var controllerStatus="未开启标准控制器观察"
    @Published private(set) var discovering=false
    @Published private(set) var recording=false
    @Published private(set) var status="请停车后开始，只读观测"
    @Published private(set) var seconds=0
    @Published private(set) var count=0
    @Published private(set) var advCount=0
    @Published private(set) var keyCount=0
    @Published private(set) var report:Report?
    @Published private(set) var exportURL:URL?
    @Published private(set) var exportTextURL:URL?
    @Published private(set) var wifiStatus="尚未读取"
    @Published private(set) var links:[PacketLogger.Link]=[]
    @Published private(set) var importing=false
    @Published private(set) var systemReferenceOpen=false
    @Published private(set) var archiveStatus="尚未导入系统日志"
    @Published private(set) var saveFailed=false
    @Published private(set) var receipt:UploadReceipt?
    var currentUploaded:Bool {report.map{receipt?.matches($0)==true} ?? false}
    private var parsedLogs=0, unsupportedLogs=0
    private var central:CBCentralManager?
    private var location:CLLocationManager?
    private var monitor:NWPathMonitor?
    private var timer:Timer?
    private var recorder:Recorder?
    private var target:UUID?
    private var ticket=UUID(), discoveryTicket=UUID()
    private var wallStart=0.0
    private var uptimeStart:Double?
    private var systemTimer:Timer?
    private var path:Path = .unavailable
    private var wifi:WiFi = .unavailable
    private var identity:String?
    private var sampled=false
    private var readID:UUID?
    private var readStart=0.0
    private var nextRead=0.0
    private var lastNetwork:NetworkObservation?
    private var fingerprint:Data?
    private var pending:(rssi:Int,uuids:[String],man:Int,service:Int,connectable:Bool?)?
    private var reports=0, changes=0
    private var markerUntil=0.0
    private var controllerButtons:[GCControllerButtonInput]=[]
    private var now:Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW))/1_000_000_000 }
    private var directory:URL {
        let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent(CommandLine.arguments.contains("--ui-testing") ? "NineBotTrace-UITest" : "NineBotTrace",isDirectory:true)
        return purpose == .legacy ? root:root.appendingPathComponent(slot.storageComponent,isDirectory:true)
    }
    private var savedURL:URL { directory.appendingPathComponent("local-session.json") }
    init(purpose:TracePurpose,method:Source) {
        self.purpose=purpose;self.method=method
        super.init()
        loadSaved()
    }
    private func loadSaved() {
        guard report==nil else{return}
        guard UIApplication.shared.isProtectedDataAvailable else {
            saveFailed=true;status="请解锁手机，软件会重新读取已保存报告。";return
        }
        do {
            let handle=try FileHandle(forReadingFrom:savedURL)
            defer {try? handle.close()}
            let data=try handle.read(upToCount:2_000_001) ?? Data()
            guard data.count<=2_000_000 else {throw CocoaError(.fileReadCorruptFile)}
            let saved=try JSONDecoder().decode(LocalSession.self,from:data)
            guard (1...2).contains(saved.report.schemaVersion),purpose == .legacy || (saved.report.purpose==purpose && saved.report.source==method) else {throw CocoaError(.fileReadCorruptFile)}
            var restored=saved.report
            let migrated=restored.migrateEncoding()
            report=restored;wallStart=saved.wallStart;receipt=saved.receipt
            uptimeStart=saved.clockVersion==2 ? saved.uptimeStart:nil
            saveFailed=false
            systemReferenceOpen=purpose != .legacy && method == .systemWindow && saved.systemOpen == true
            if systemReferenceOpen {tickSystem();if systemReferenceOpen{armSystemTimer()}}
            else {status="已恢复本机报告";if migrated{persist()}else{refreshExport()}}
            if let e=report?.archiveEvidence {
                archiveStatus="已保存：可解析 \(e.parsedLogs) 份 / 不支持 \(e.unsupportedLogs) 份 / 候选 \(e.candidateLinks) 条"
            }
        } catch where LocalReadPolicy.isMissing(error) {
            saveFailed=false;status="请停车后开始，只读观测"
        } catch {
            saveFailed=true;status="旧报告暂时无法读取，未覆盖任何文件。请重新读取；若持续失败请联系开发者。"
        }
    }
    deinit { timer?.invalidate();systemTimer?.invalidate();monitor?.cancel() }
    private func systemElapsed()->Double? {
        guard let uptimeStart else { return nil }
        return WindowClock.elapsed(wallStart:wallStart,uptimeStart:uptimeStart,
            wall:Date().timeIntervalSince1970,uptime:now)
    }
    private func armSystemTimer() {
        systemTimer?.invalidate()
        systemTimer=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true) { [weak self] _ in self?.tickSystem() }
    }
    private func tickSystem() {
        guard systemReferenceOpen else { return }
        guard let delta=systemElapsed() else { finishSystemWindow();return }
        systemSeconds=Int(min(180,delta))
        if delta>=180 { finishSystemWindow() }
    }
    func foreground() {
        if saveFailed && UIApplication.shared.isProtectedDataAvailable {retrySave()}
        tickSystem();if systemReferenceOpen && systemTimer==nil {armSystemTimer()}
    }
    func protectedDataAvailable() {if saveFailed {retrySave()}}
    func markUploaded(_ sent:Report) {
        guard !busy,let report,UploadReceipt(sent).matches(report) else{return}
        receipt=UploadReceipt(sent);status="报告已发送";persist()
    }
    var nextMarkIn:Int {
        guard systemReferenceOpen,let report,let elapsed=systemElapsed() else {return 0}
        let previous=report.events.last?.ms ?? 0
        let gap=report.events.count<=1 ? 10000:(purpose == .projection ? 1000:10000)
        return max(0,Int(ceil(Double(previous+gap)/1000-elapsed)))
    }
    var canFinishGuided:Bool {
        systemReferenceOpen
    }
    func retrySave() {if report==nil{loadSaved()}else{persist()}}
    func reportPickerFailure(_ error: Error) {
        let failure = error as NSError
        if failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError { return }
        archiveStatus = "未能打开所选文件：" + error.localizedDescription + "。可以重新选择；已有报告仍保留。"
        status = archiveStatus
    }

    func leave() { stopDiscovery(); if recording { stop(.background) }; systemTimer?.invalidate();systemTimer=nil }
    var canImport:Bool { method == .systemWindow && report != nil && report?.stop != .clockChanged && !busy && purpose != .legacy }

    func authorizeWiFi() {
        guard WiFiIdentityCapability.enabled, purpose != .legacy, method == .live, !recording,!discovering else { return }
        if location==nil { location=CLLocationManager(); location?.delegate=self }
        location?.requestWhenInUseAuthorization()
        // Location coordinates are never requested, read or stored.
    }
    @MainActor func gattOwnershipChanged() {
        guard GATTObservationController.shared.blocksOtherCapture else { return }
        if discovering { stopDiscovery(); status = "蓝牙直连正在使用，请结束后再查找。" }
        if recording { stop(.background); status = "蓝牙直连已恢复，已停止本轮实时观察。请检查本机记录。" }
    }
    @MainActor func discover() {
        guard !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else { status = "请先结束蓝牙直连或广播采集并保存。"; return }
        guard purpose != .legacy,method == .live,!recording,!importing else { return }
        stopDiscovery(); candidates=[]; selected=nil
        discovering=true; status="正在发现设备（15秒）"
        let id=UUID(); discoveryTicket=id
        if central==nil { central=CBCentralManager(delegate:self,queue:.main) }
        else { configureRadio() }
        DispatchQueue.main.asyncAfter(deadline:.now()+15) { [weak self] in
            guard let self,self.discoveryTicket==id else { return }
            self.stopDiscovery()
            self.status=self.candidates.isEmpty ? "没有发现设备；可仅观察网络或导入系统日志" : "请选择自己的车辆设备"
        }
    }
    func stopDiscovery() { discoveryTicket=UUID(); discovering=false; central?.stopScan() }
    func centralManagerDidUpdateState(_ central:CBCentralManager) { configureRadio() }
    private func configureRadio() {
        guard let central,discovering || recording else { return }
        let state:Radio
        switch central.state {
        case .poweredOn: state = .ready
        case .unauthorized: state = .denied
        case .unknown,.resetting: state = .unknown
        default: state = .unavailable
        }
        if recording { record(.radio) { $0.radio=state } }
        guard central.state == .poweredOn else {
            status="蓝牙不可用或未授权；不尝试连接"
            return
        }
        if discovering {
            // A service-filtered lookup is not exhaustive and does not connect.
            let services=["180A","180F","1812","6E400001-B5A3-F393-E0A9-E50E24DCCA9E","6E400001-0000-0000-006E-696E65626F74"].map { CBUUID(string:$0) }
            for p in central.retrieveConnectedPeripherals(withServices:services) {
                addCandidate(p,name:p.name,rssi:nil,connected:true)
            }
        }
        if discovering || target != nil {
            central.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:recording])
        }
    }
    private func addCandidate(_ p:CBPeripheral,name:String?,rssi:Int?,connected:Bool) {
        let name=String((name ?? "未命名设备").prefix(80))
        if let index=candidates.firstIndex(where:{$0.id==p.identifier}) {
            candidates[index]=Candidate(id:p.identifier,name:name,rssi:rssi ?? candidates[index].rssi,systemConnected:connected || candidates[index].systemConnected)
        } else if candidates.count<100 { candidates.append(Candidate(id:p.identifier,name:name,rssi:rssi,systemConnected:connected)) }
    }
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData data:[String:Any],rssi RSSI:NSNumber) {
        if discovering {
            addCandidate(peripheral,name:data[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name,rssi:RSSI.intValue,connected:false)
            return
        }
        guard recording,peripheral.identifier==target else { return }
        let manufacturer=data[CBAdvertisementDataManufacturerDataKey] as? Data ?? Data()
        let serviceData=data[CBAdvertisementDataServiceDataKey] as? [CBUUID:Data] ?? [:]
        let advertised = data[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let overflow = data[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []
        let uuids = (advertised + overflow + Array(serviceData.keys)).map(\.uuidString).sorted()
        // Digest exists only in RAM for detecting changes. Never exported.
        var h=SHA256(); h.update(data:manufacturer)
        for u in uuids { h.update(data:Data(u.utf8)) }
        for k in serviceData.keys.sorted(by:{$0.uuidString<$1.uuidString}) {
            h.update(data:Data(k.uuidString.utf8)); h.update(data:serviceData[k] ?? Data())
        }
        let digest=Data(h.finalize())
        reports=min(10000,reports+1)
        if let fingerprint,fingerprint != digest { changes=min(10000,changes+1) }
        fingerprint=digest
        pending=(RSSI.intValue,uuids,manufacturer.count,serviceData.values.reduce(0){$0+$1.count},
                 (data[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue)
    }
    @MainActor func start() {
        guard !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else { status = "请先结束蓝牙直连或广播采集并保存。"; return }
        guard purpose != .legacy, method == .live, !recording,!importing,!systemReferenceOpen,!saveFailed else { return }
        stopDiscovery()
        target=candidates.contains(where:{$0.id==selected}) ? selected:nil
        ticket=UUID(); wallStart=Date().timeIntervalSince1970
        recorder=Recorder(start:now,selectedBLE:target != nil,purpose:purpose)
        recording=true;report=nil;receipt=nil;exportURL=nil;exportTextURL=nil;links=[];archiveStatus="尚未导入系统日志"
        seconds=0; count=0; advCount=0; keyCount=0
        reports=0; changes=0; pending=nil; fingerprint=nil
        sampled=false; identity=nil; path = .unavailable; wifi = .unavailable
        readID=nil; nextRead=0; lastNetwork=nil; markerUntil=0
        status="观测中 · 不主动连接车辆"
        if target != nil {
            if central==nil { central=CBCentralManager(delegate:self,queue:.main) }
            else { configureRadio() }
        }
        mark(.baseline)
        if purpose.acceptsKeys { observeControllerIfRequested() }
        let session=ticket, monitor=NWPathMonitor(); self.monitor=monitor
        monitor.pathUpdateHandler={ [weak self] p in
            let kind:Path
            if p.status != .satisfied { kind = .unavailable }
            else if p.usesInterfaceType(.wifi) { kind = .wifi }
            else if p.usesInterfaceType(.cellular) { kind = .cellular }
            else if p.usesInterfaceType(.wiredEthernet) { kind = .wired }
            else { kind = .other }
            DispatchQueue.main.async {
                guard let self,self.recording,self.ticket==session else { return }
                self.path=kind; self.recordNetwork(false)
            }
        }
        monitor.start(queue:DispatchQueue(label:"NineBotTrace.path"))
        timer=Timer.scheduledTimer(withTimeInterval:0.25,repeats:true) { [weak self] _ in self?.tick() }
        tick()
    }
    private func record(_ kind:Kind,mutate:(inout Event)->Void) {
        guard recording,var r=recorder else { return }
        let t=now
        if let reason=r.limit(t) { stop(reason); return }
        var event=Event(ms:r.ms(t),kind:kind); mutate(&event)
        if r.add(event,now:t) { count=r.events.count }
        recorder=r
    }
    private func flushAdvertisements() {
        guard let p=pending,reports>0 else { return }
        let observation=Advertisement(rssi:p.rssi,uuids:p.uuids,manufacturerLength:p.man,
                                      serviceDataLength:p.service,reports:reports,changes:changes,connectable:p.connectable)
        advCount += reports; reports=0; changes=0; pending=nil
        record(.advertisement) { $0.advertisement=observation }
    }
    private func tick() {
        guard recording,let r=recorder else { return }
        let t=now; seconds=r.ms(t)/1000
        if let reason=r.limit(t) { stop(reason); return }
        flushAdvertisements()
        guard recording else { return }
        if readID != nil && t-readStart>=3 {
            readID=nil; wifi = .unavailable
            wifiStatus="读取超时"; recordNetwork(false); nextRead=t+3
        }
        guard recording,readID==nil,t>=nextRead else { return }
        // The default personal-signing build does not have this entitlement.
        guard WiFiIdentityCapability.enabled else {
            nextRead=t+2; wifi = .unavailable
            wifiStatus="未启用 Wi-Fi 身份权限"; recordNetwork(false); return
        }
        let read=UUID(), session=ticket
        readID=read; readStart=t; nextRead=t+2
        NEHotspotNetwork.fetchCurrent { [weak self] n in
            let raw=n.map{$0.ssid+"\u{0}"+$0.bssid}
            let k:WiFi=n.map{$0.ssid.uppercased().hasPrefix("DIRECT-") ? .directNamed:.otherNamed} ?? .unavailable
            DispatchQueue.main.async {
                guard let self,self.recording,self.ticket==session,self.readID==read else { return }
                self.readID=nil
                let change=self.sampled && raw != nil && self.identity != nil && raw != self.identity
                self.sampled=true; self.identity=raw; self.wifi=k
                self.wifiStatus=k == .unavailable ? "未获系统权限/身份" : (k == .directNamed ? "DIRECT类热点（车型未确认）":"其他命名Wi-Fi")
                self.recordNetwork(change)
            }
        }
    }
    private func recordNetwork(_ changed:Bool) {
        let n=NetworkObservation(path:path,wifi:wifi,changed:changed)
        guard n != lastNetwork else { return }
        lastNetwork=n; record(.network) { $0.network=n }
    }
    func mark(_ marker:Marker) {
        guard recording,purpose.permits(marker) else { return }
        guard now>=markerUntil else { status="请等待当前标记窗口结束";return }
        markerUntil=now+(purpose == .projection ? 1:5)
        record(.marker) { $0.marker=marker }
        status="已记录人工标记「"+marker.title+"」；标记不等于检测到信号"
    }
    private func observeControllerIfRequested() {
        controllerStatus="未开启标准控制器观察"
        guard observeStandardController else { return }
        let controllers=GCController.controllers()
        guard controllers.count==1,let gamepad=controllers.first?.extendedGamepad else {
            controllerStatus="没有唯一的已连接标准扩展控制器；不主动发现或连接"
            return
        }
        let inputs:[(GCControllerButtonInput,Key)]=[(gamepad.dpad.up,.up),(gamepad.dpad.down,.down),
            (gamepad.dpad.left,.left),(gamepad.dpad.right,.right),(gamepad.buttonA,.enter),(gamepad.buttonB,.escape)]
        let session=ticket
        for (button,key) in inputs {
            // A specialist page must not replace another observer's handler.
            guard button.pressedChangedHandler == nil else { continue }
            controllerButtons.append(button)
            button.pressedChangedHandler={ [weak self] _,_,pressed in
                guard pressed else { return }
                DispatchQueue.main.async {
                    guard let self,self.recording,self.ticket==session else { return }
                    self.key(key,origin:.standardController)
                }
            }
        }
        controllerStatus="仅观察系统交付给本App的标准控制器输入，车辆身份未核实"
    }
    func key(_ key:Key,origin:KeyOrigin = .focusedKeyboard) {
        guard recording,purpose.acceptsKeys else { return }; keyCount+=1
        record(.key) { $0.key=key; $0.keyOrigin=origin }
    }
    func stop(_ reason:Stop = .user) {
        guard recording else { return }
        recording=false; ticket=UUID(); readID=nil
        timer?.invalidate(); timer=nil
        monitor?.cancel(); monitor=nil
        central?.stopScan()
        for button in controllerButtons { button.pressedChangedHandler=nil }
        controllerButtons=[]
        if var r=recorder {
            let t=now
            if let p=pending,reports>0,r.limit(t)==nil {
                let ad=Advertisement(rssi:p.rssi,uuids:p.uuids,manufacturerLength:p.man,
                    serviceDataLength:p.service,reports:reports,changes:changes,connectable:p.connectable)
                _=r.add(Event(ms:r.ms(t),kind:.advertisement,advertisement:ad),now:t)
            }
            report=r.finish(reason,now:t)
        }
        recorder=nil; target=nil; fingerprint=nil; pending=nil; identity=nil
        candidates=[]; selected=nil; links=[]
        if reason == .background { status="切至后台，实时观察已停止并保存；没有后台抓包" }
        else { status="已结束，仅保留脱敏事件" }
        persist()
    }
    func background() { if recording { stop(.background) }; stopDiscovery() }
    func systemWindow() {
        guard purpose != .legacy,method == .systemWindow,!busy,!saveFailed else { return }
        stopDiscovery(); candidates=[];selected=nil;links=[];archiveStatus="尚未导入系统日志"
        systemReferenceOpen=true;systemSeconds=0;exportURL=nil;exportTextURL=nil;receipt=nil
        wallStart=Date().timeIntervalSince1970;uptimeStart=now
        report=Report(schemaVersion:2,sessionID:UUID(),source:.systemWindow,durationMs:180000,
            selectedBLE:false,stop:.systemWindow,events:[Event(ms:0,kind:.marker,marker:.baseline)],purpose:purpose,buttonTrials:purpose == .buttons ? []:nil)
        status="已记录基线时间；请保持静止10秒后标记操作。系统时间窗本身不抓包。"
        persist();armSystemTimer()
    }
    func markSystem(_ marker:Marker) {
        guard systemReferenceOpen,!importing,!saveFailed,purpose.permits(marker),var report,report.source == .systemWindow else { return }
        guard let delta=systemElapsed(),delta<180 else { finishSystemWindow();return }
        let ms=Int(delta*1000)
        let gap=report.events.count<=1 ? 10000:(purpose == .projection ? 1000:purpose.windowMs(.systemWindow))
        guard report.events.count<36,report.events.last.map({ms-$0.ms>=gap}) ?? true else {
            status="请等待 \(gap/1000) 秒，避免标记窗口重叠";return
        }
        if purpose == .buttons {
            guard report.beginTrial(marker,at:ms) else {
                status="请先完成当前按键确认，或剩余时间不足；可以结束并另做一次测试。";return
            }
        } else {
            guard report.permitsProjectionMarker(marker) else {status="请按当前步骤操作";return}
            report.events.append(Event(ms:ms,kind:.marker,marker:marker))
        }
        self.report=report;status="已记录人工标记「"+marker.title+"」；请按上方流程操作";persist()
    }
    func resolveButtonTrial(confirmed:Bool) {
        guard systemReferenceOpen,!saveFailed,var report,let delta=systemElapsed(),delta<180 else{return}
        guard report.decideTrial(confirmed:confirmed,at:Int(delta*1000)) else {
            status="请等待10秒观察结束，再确认或重试。";return
        }
        self.report=report;status=confirmed ? "已记录你的按键确认（不是自动识别）":"本次不计入完成次数，可以重试";persist()
    }
    func finishSystemWindow() {
        guard systemReferenceOpen,var report,report.source == .systemWindow else { return }
        let delta=systemElapsed()
        systemReferenceOpen=false;systemTimer?.invalidate();systemTimer=nil
        if let delta {
            report.durationMs=max(1,min(180000,Int(min(180,delta)*1000)))
            status="时间窗已结束。请按 Apple 官方说明生成日志并保存到文件，再导入。"
        } else {
            report.durationMs=max(1,(report.events.last?.ms ?? 0)+1)
            report.stop = .clockChanged
            status="系统时间与单调时钟不一致，本次时间关联无效。保留标记供参考，但禁止导入关联；请重建。"
        }
        report.interruptTrial(at:report.durationMs)
        report.revised();self.report=report;persist()
    }
    func loadPacketLogger(_ url:URL,includeCandidateSummaries:Bool = false) {
        guard canImport,!saveFailed,let current=report else { return }
        importing=true;links=[]
        let anchor=wallStart, duration=current.durationMs, session=current.sessionID
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let scoped=url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let result:Result<(ArchiveImport.Result,[CandidateSummary]?),Error>
            do {
                let parsed=try ArchiveImport.detailed(url,wallStart:anchor,durationMs:duration)
                let summaries=includeCandidateSummaries ? CandidateAnalysis.summarize(report:current,links:parsed.links.map(\.selection)):nil
                result = .success((parsed,summaries))
            } catch { result = .failure(error) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }; self.importing=false
                guard self.report?.sessionID==session else { return }
                switch result {
                case .success(let (parsed,summaries)):
                    self.links=parsed.links; self.parsedLogs=parsed.parsed; self.unsupportedLogs=parsed.unsupported
                    // Replace stale attribution on a successful new import, even when no candidate is found.
                    if var report=self.report {
                        report.hci=nil
                        report.candidateSummaries=summaries
                        report.archiveEvidence=ArchiveEvidence(parsedLogs:parsed.parsed,unsupportedLogs:parsed.unsupported,
                            candidateLinks:parsed.links.count,retainedEvents:parsed.links.reduce(0){$0+$1.events.count},
                            omittedEvents:parsed.links.reduce(0){$0+$1.omitted},parserCoverage:parsed.coverage)
                        report.revised();self.report=report;self.persist()
                    }
                    self.archiveStatus="支持日志 \(parsed.parsed) 份；无法解析 \(parsed.unsupported) 份；匿名候选 \(parsed.links.count) 条。仅代表可观察范围。"
                    if !self.saveFailed {self.status=parsed.links.isEmpty ? "未找到可读事件，可以发送情况报告" : "本次日志已整理，可以发送脱敏报告。"}
                case .failure(let error):
                    self.archiveStatus="这次导入失败；之前保存的报告仍保留。"
                    if let reason=error as? ArchiveImport.Failure {
                        switch reason {
                        case .limit: self.status="日志文件太大。请保留本机文件，稍后使用单独蓝牙日志。"
                        case .unsupported: self.status="选错文件了，请选择系统生成的 .tar.gz 或蓝牙 .pklg 文件。"
                        case .noSupportedLog: self.status="文件里没有能读取的蓝牙日志，请确认已按 Apple 指南启用记录。"
                        case .invalid: self.status="日志不完整或超过处理上限；请重新生成日志。"
                        }
                    } else { self.status="无法读取这个文件，请重新选择。"}

                }
            }
        }
    }
    func selectLink(_ id:Int) {
        guard !busy,!saveFailed,var report,let chosen=links.first(where:{$0.id==id}) else { return }
        var selection=chosen.selection; selection.parsedLogs=parsedLogs; selection.unsupportedLogs=unsupportedLogs
        report.hci=selection; report.revised(); self.report=report; links=[]
        status="已加入所选链路的脱敏ATT元数据（非车辆身份确认）"; persist()
    }
    func erase() {
        guard !busy,!saveFailed else { return }
        do {
            if FileManager.default.fileExists(atPath:savedURL.path) { try FileManager.default.removeItem(at:savedURL) }
            let file=directory.appendingPathComponent("NineBotTrace-\(slot.storageComponent)-sanitized.json")
            if FileManager.default.fileExists(atPath:file.path) {try FileManager.default.removeItem(at:file)}
            if purpose == .legacy {
                let old=directory.appendingPathComponent("NineBotTrace-sanitized.json")
                if FileManager.default.fileExists(atPath:old.path) {try FileManager.default.removeItem(at:old)}
            }
        } catch { status="删除未完全成功，请重试";return }
        report=nil;receipt=nil;exportURL=nil;exportTextURL=nil;links=[];wallStart=0;uptimeStart=nil;systemReferenceOpen=false
        candidates=[];selected=nil;archiveStatus="尚未导入系统日志";status="当前诊断槽本机报告已清除"
    }
    private func persist() {
        guard let report else { return }
        exportURL=nil;exportTextURL=nil;saveFailed=false
        guard UIApplication.shared.isProtectedDataAvailable else {saveFailed=true;status="手机已锁定，解锁后重新保存";return}
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            var directory=self.directory
            var values=URLResourceValues(); values.isExcludedFromBackup=true
            try directory.setResourceValues(values)
            try JSONEncoder().encode(LocalSession(report:report,wallStart:wallStart,systemOpen:systemReferenceOpen,uptimeStart:uptimeStart,clockVersion:2,receipt:receipt)).write(to:savedURL,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            refreshExport()
        } catch {saveFailed=true;status="本机保存失败，请先结束测试或点击重新保存；退出前请确认保存成功。"}
    }
    private func refreshExport() {
        exportURL=nil; exportTextURL=nil
        guard let report,!systemReferenceOpen else { return }
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            let data = try report.json()
            let url=directory.appendingPathComponent("NineBotTrace-\(slot.storageComponent)-sanitized.json")
            try data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            exportURL=url
            let txtURL=directory.appendingPathComponent("NineBotTrace-\(slot.storageComponent)-sanitized.txt")
            try data.write(to:txtURL,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            exportTextURL=txtURL
        } catch {exportURL=nil;exportTextURL=nil;saveFailed=true;status="报告导出文件保存失败，请重新保存。"}
    }
}
