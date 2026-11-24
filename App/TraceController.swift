import Foundation
import SwiftUI
import UIKit
import CoreBluetooth
import CoreLocation
import Network
import NetworkExtension
import CryptoKit
import GameController

struct Candidate: Identifiable {
    let id: UUID
    var name: String
    var rssi: Int?
    var systemConnected: Bool
}
private struct LocalSession: Codable { let report: Report; let wallStart: Double }
final class TraceController: NSObject, ObservableObject, CBCentralManagerDelegate, CLLocationManagerDelegate {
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
    @Published private(set) var wifiStatus="尚未读取"
    @Published private(set) var links:[PacketLogger.Link]=[]
    @Published private(set) var importing=false
    @Published private(set) var systemReferenceOpen=false
    @Published private(set) var archiveStatus="尚未导入系统日志"
    private var parsedLogs=0, unsupportedLogs=0
    private var central:CBCentralManager?
    private var location:CLLocationManager?
    private var monitor:NWPathMonitor?
    private var timer:Timer?
    private var recorder:Recorder?
    private var target:UUID?
    private var ticket=UUID(), discoveryTicket=UUID()
    private var wallStart=0.0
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
    private var now:Double { ProcessInfo.processInfo.systemUptime }
    private static var directory:URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("NineBotTrace",isDirectory:true)
    }
    private static var saved:URL { directory.appendingPathComponent("local-session.json") }
    override init() {
        super.init()
        if let data=try? Data(contentsOf:Self.saved), data.count<=2_000_000,
           let saved=try? JSONDecoder().decode(LocalSession.self,from:data), saved.report.schemaVersion==1 {
            report=saved.report; wallStart=saved.wallStart
            systemReferenceOpen=saved.report.source == .systemWindow && saved.report.durationMs==180000 && Date().timeIntervalSince1970-wallStart<180 && Date().timeIntervalSince1970>=wallStart
            refreshExport()
        }
    }
    func authorizeWiFi() {
        guard !recording,!discovering else { return }
        if location==nil { location=CLLocationManager(); location?.delegate=self }
        location?.requestWhenInUseAuthorization()
        // Location coordinates are never requested, read or stored.
    }
    func discover() {
        guard !recording,!importing else { return }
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
    func start() {
        guard !recording,!importing,!systemReferenceOpen else { return }
        stopDiscovery()
        target=candidates.contains(where:{$0.id==selected}) ? selected:nil
        ticket=UUID(); wallStart=Date().timeIntervalSince1970
        recorder=Recorder(start:now,selectedBLE:target != nil)
        recording=true; report=nil; exportURL=nil; links=[]; archiveStatus="尚未导入系统日志"
        seconds=0; count=0; advCount=0; keyCount=0
        reports=0; changes=0; pending=nil; fingerprint=nil
        sampled=false; identity=nil; path = .unavailable; wifi = .unavailable
        readID=nil; nextRead=0; lastNetwork=nil; markerUntil=0
        status="观测中 · 不主动连接车辆"
        if target != nil {
            if central==nil { central=CBCentralManager(delegate:self,queue:.main) }
            else { configureRadio() }
        }
        observeControllerIfRequested()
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
        guard recording,now>=markerUntil else { return }
        markerUntil=now+5
        record(.marker) { $0.marker=marker }
        status="标记「"+marker.title+"」；5秒观测窗已开始"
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
        guard recording else { return }; keyCount+=1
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
        status="已结束，仅保留脱敏事件"; persist()
    }
    func background() { if recording { stop(.background) }; stopDiscovery() }
    func systemWindow() {
        guard !recording,!importing,!systemReferenceOpen else { return }
        stopDiscovery(); candidates=[]; selected=nil; links=[]; archiveStatus="尚未导入系统日志"
        systemReferenceOpen=true
        wallStart=Date().timeIntervalSince1970
        report=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:180000,
                      selectedBLE:false,stop:.systemWindow,events:[])
        status="已建立3分钟系统日志时间窗；此功能本身不抓包。可切至官方App正常操作。"
        persist()
    }
    func markSystem(_ marker:Marker) {
        guard systemReferenceOpen, !importing, var report, report.source == .systemWindow else { return }
        let delta=Date().timeIntervalSince1970-wallStart
        guard delta.isFinite, delta>=0 else { status="系统时间发生变化，请结束并重建时间窗"; return }
        guard delta<180 else { finishSystemWindow(); return }
        let ms=Int(delta*1000)
        guard report.events.count<36, report.events.last.map({ms-$0.ms>=5000}) ?? true else {
            status="两次标记至少间隔5秒"; return
        }
        report.events.append(Event(ms:ms,kind:.marker,marker:marker))
        self.report=report; status="已标记 "+marker.title+"，可切到官方App正常操作"; persist()
    }
    func finishSystemWindow() {
        guard systemReferenceOpen,var report,report.source == .systemWindow else { return }
        let delta=Date().timeIntervalSince1970-wallStart
        guard delta.isFinite,delta>=0 else {
            systemReferenceOpen=false; self.report=nil; exportURL=nil; wallStart=0
            try? FileManager.default.removeItem(at:Self.saved)
            status="系统时间发生变化，时间窗已作废，请重建"; return
        }
        report.durationMs=max(1,min(180000,Int(min(180,delta)*1000)))
        self.report=report; systemReferenceOpen=false
        status="时间窗已结束。按Apple官方说明生成系统日志，再导入本机。"; persist()
    }
    func loadPacketLogger(_ url:URL) {
        guard !recording,!importing,!systemReferenceOpen,let current=report else { return }
        importing=true; links=[]
        let anchor=wallStart, duration=current.durationMs, session=current.sessionID
        DispatchQueue.global(qos:.userInitiated).async {
            let scoped=url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let result:Result<ArchiveImport.Result,Error>
            do {
                result = .success(try ArchiveImport.detailed(url,wallStart:anchor,durationMs:duration))
            } catch { result = .failure(error) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }; self.importing=false
                guard self.report?.sessionID==session else { return }
                switch result {
                case .success(let parsed):
                    self.links=parsed.links; self.parsedLogs=parsed.parsed; self.unsupportedLogs=parsed.unsupported
                    self.archiveStatus="支持日志 \(parsed.parsed) 份；无法解析 \(parsed.unsupported) 份；匿名候选 \(parsed.links.count) 条。仅代表可观察范围。"
                    self.status=parsed.links.isEmpty ? "时间窗内没有可解析的完整ATT数据；不代表没有蓝牙通信" : "请比较标记前后的候选事件，无法确定车辆身份时不要选择。"
                case .failure:
                    self.archiveStatus="导入失败；未采纳这次日志"
                    self.status="文件格式、大小、解压预算或系统日志不受支持。不会导出未完整解析的数据。"
                }
            }
        }
    }
    func selectLink(_ id:Int) {
        guard var report,let chosen=links.first(where:{$0.id==id}),!recording else { return }
        var selection=chosen.selection; selection.parsedLogs=parsedLogs; selection.unsupportedLogs=unsupportedLogs
        report.hci=selection; self.report=report; links=[]
        status="已加入所选链路的脱敏ATT元数据（非车辆身份确认）"; persist()
    }
    func erase() {
        guard !recording,!importing else { return }
        try? FileManager.default.removeItem(at:Self.saved)
        if let exportURL { try? FileManager.default.removeItem(at:exportURL) }
        report=nil; exportURL=nil; links=[]; wallStart=0; systemReferenceOpen=false
        candidates=[]; selected=nil; status="本机报告已清除"
    }
    private func persist() {
        guard let report else { return }
        do {
            try FileManager.default.createDirectory(at:Self.directory,withIntermediateDirectories:true)
            var directory=Self.directory
            var values=URLResourceValues(); values.isExcludedFromBackup=true
            try directory.setResourceValues(values)
            try JSONEncoder().encode(LocalSession(report:report,wallStart:wallStart)).write(to:Self.saved,options:[.atomic,.completeFileProtection])
            refreshExport()
        } catch { status="本机保存失败；请保持App打开并重试" }
    }
    private func refreshExport() {
        guard let report else { return }
        do {
            try FileManager.default.createDirectory(at:Self.directory,withIntermediateDirectories:true)
            let url=Self.directory.appendingPathComponent("NineBotTrace-sanitized.json")
            try report.json().write(to:url,options:[.atomic,.completeFileProtection])
            exportURL=url
        } catch { exportURL=nil }
    }
}
