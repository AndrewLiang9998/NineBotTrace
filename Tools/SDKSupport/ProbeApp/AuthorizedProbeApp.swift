#if os(iOS)
import SwiftUI
import Foundation
#if NBT_REQUIRE_VENDOR_SDK
#if !canImport(NBIoTBleKit) || targetEnvironment(simulator)
#error("Official vendor SDK is required for this build; fallback is not acceptance.")
#endif
#endif
#if canImport(NBIoTBleKit) && !targetEnvironment(simulator)
import CoreBluetooth
import OSLog
import NBIoTBleKit

// This companion uses the documented SDK for a new, authorized session only.
// Never attaches to a different app, obtains a vehicle key, or issues control commands.
final class SDKProbeController: NSObject, ObservableObject, NBIoTBleDelegate {
    @Published private(set) var state = SDKProbeState()
    @Published private(set) var report: URL?
    @Published private(set) var lifecycleReport: URL?
    @Published private(set) var journal: SDKResponseJournal?
    @Published private(set) var writeFailed = false
    private var sdk: NBIoTBle?
    private var timeout: Timer?
    private var officialInput: Input?
    private var connectionAttemptStarted=false
    private var requestDispatched:Arrival?
    private var store: SDKResponseStore?
    private static var processUsed=false
    private static let timelineLog=Logger(subsystem:"com.ninebottrace.authorizedsdkprobe",category:"sdk-callback")
    private typealias Arrival=SDKProbeStamp
    private struct Callback {
        let event:SDKProbeState.Event
        var errorCode:Int?=nil
        var errorDomain:String?=nil
        var failureSource:SDKResponseJournal.FailureSource?=nil
        var vehicle:SDKResponseJournal.Vehicle?=nil
        var iot:SDKResponseJournal.IoT?=nil
        var query:SDKResponseJournal.Query?=nil
    }
    private let inbox=SDKProbeInbox<Callback>()
    private static func domain(_ error:Error?)->String? {
        guard let domain=error.map({($0 as NSError).domain}),SDKResponseJournal.validErrorDomain(domain) else{return nil}
        return domain
    }
    /// Publish before hopping to the main queue. Ticks use this same ordering point.
    private func enqueue(_ value:()->Callback) {
        guard inbox.enqueue(value) else{return}
        DispatchQueue.main.async{[weak self] in self?.drainCallbacks()}
    }
    private func drainCallbacks() {
        precondition(Thread.isMainThread)
        let batch=inbox.take()
        if batch.overflow {cancel(source:.callbackOverflow);return}
        for item in batch.items {
            let c=item.value
            guard !state.terminal,!writeFailed else{return}
            if let query=c.query {guard state.phase == .querying,query == journal?.query else{continue}}
            switch c.event {
            case .connectionReady,.connectionError,.disconnected:guard connectionAttemptStarted else{continue}
            default:break
            }
            dispatch(c.event,errorCode:c.errorCode,errorDomain:c.errorDomain,failureSource:c.failureSource,vehicle:c.vehicle,iot:c.iot,arrival:item.stamp)
        }
    }
    var canStart:Bool{!Self.processUsed && !writeFailed}
    struct Input { let operatorCode:String;let secret:String;let vehicleIMEI:String;let vehicleMAC:String;let deviceKey:String;let parent:UUID;let query:SDKResponseJournal.Query }
    func start(_ input:Input) {
        guard Thread.isMainThread,state.phase == .idle,canStart else{return}
        Self.processUsed=true
        do {store=SDKResponseStore(directory:try SDKResponseStore.companionFolder(),parent:nil)} catch {writeFailed=true;return}
        journal=SDKResponseJournal(parent:input.parent,query:input.query)
        officialInput=input
        dispatch(.begin)
        if state.phase == .idle {storageFailure();return}
        if state.active && !writeFailed {
            timeout=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true){ [weak self] _ in self?.enqueue{Callback(event:.tick)} }
        }
    }
    func cancel(source:SDKResponseJournal.FailureSource = .userCancelled) {
        if !Thread.isMainThread {DispatchQueue.main.async{[weak self] in self?.cancel(source:source)};return}
        // An explicit stop wins over unhandled callbacks and cannot start another SDK stage.
        inbox.close();dispatch(.cancel,failureSource:source)
    }
    // Journal is written before any new SDK call. SDK request intent is not proof of an on-air transmission.
    private func record(_ kind:SDKResponseJournal.Kind,errorCode:Int?=nil,errorDomain:String?=nil,failureSource:SDKResponseJournal.FailureSource?=nil,vehicle:SDKResponseJournal.Vehicle?=nil,iot:SDKResponseJournal.IoT?=nil,arrival:Arrival?=nil)->Bool {
        guard var j=journal,let store,let start=state.beganUptime,let uptime=state.lastUptime,let wall=state.lastWall else {return false}
        do {
            let stamp:SDKResponseJournal.CallbackArrival? = arrival.flatMap { a in
                guard kind != .invalidClock,let prior=j.entries.last,a.wall.isFinite,a.uptime.isFinite,
                      a.wall>=prior.wall,a.wall<=wall,a.uptime-start>=prior.elapsed,a.uptime<=uptime,
                      abs((a.wall-(j.entries.first?.wall ?? a.wall))-(a.uptime-start))<=3 else{return nil}
                return .init(elapsed:a.uptime-start,wall:a.wall)
            }
            let requests:[SDKResponseJournal.Kind]=[.registerRequested,.connectRequested,.queryRequested]
            let sent=requests.contains(kind) ? nil:requestDispatched.map{SDKResponseJournal.CallbackArrival(elapsed:$0.uptime-start,wall:$0.wall)}
            try j.append(kind,elapsed:uptime-start,wall:wall,errorCode:errorCode,errorDomain:errorDomain,failureSource:failureSource,vehicle:vehicle,iot:iot,callbackArrival:stamp,requestDispatch:sent)
            try store.save(j);journal=j;lifecycleReport=store.url(j.id)
            if requests.contains(kind) {requestDispatched=nil}
            // Fixed stage and research UUID only; never log SDK keys, identifiers or values.
            Self.timelineLog.info("research=\(j.parent.uuidString, privacy: .private) stage=\(kind.rawValue, privacy: .public)")
            return true
        } catch {return false}
    }
    private func markInvocation()->Bool {
        let stamp=Arrival.now()
        var next=state
        guard next.markRequestDispatched(stamp) else{dispatch(.clockFailure);return false}
        state=next;requestDispatched=stamp
        return true
    }
    private func closeTransport(){
        inbox.close()
        timeout?.invalidate();timeout=nil;officialInput=nil;connectionAttemptStarted=false
        sdk?.delegate=nil;sdk?.disconnect();sdk=nil
    }
    private func storageFailure(){
        writeFailed=true
        if state.active {var next=state;_=next.step(.cancel,wall:Date().timeIntervalSince1970,uptime:ProcessInfo.processInfo.systemUptime);state=next}
        closeTransport()
    }
    private func dispatch(_ event: SDKProbeState.Event,errorCode:Int?=nil,errorDomain:String?=nil,failureSource:SDKResponseJournal.FailureSource?=nil,vehicle:SDKResponseJournal.Vehicle?=nil,iot:SDKResponseJournal.IoT?=nil,arrival:Arrival?=nil) {
        precondition(Thread.isMainThread)
        guard !writeFailed else{return}
        let callbackMatchesStage:Bool
        switch (state.phase,event) {
        case (.registering,.registered),(.connecting,.connectionReady),(.connecting,.connectionError),(.querying,.queryResult),(.querying,.connectionError),(.querying,.disconnected):callbackMatchesStage=true
        default:callbackMatchesStage=false
        }
        let observed=arrival
        let arrival=callbackMatchesStage ? observed:nil
        var next=state
        let now=Date().timeIntervalSince1970
        let action=next.step(event,wall:now,uptime:ProcessInfo.processInfo.systemUptime,observed:observed)
        state=next
        switch action {
        case .register:
            guard record(.registerRequested) else{storageFailure();return}
            guard let input=officialInput else{dispatch(.registered(false),failureSource:.missingInput);return}
            guard markInvocation() else{return}
            NBIoTBleService.shared().start(withOperatorCode:input.operatorCode,andSecret:input.secret){[weak self] ok,error in
                self?.enqueue {
                    let registered = ok && error == nil
                    return Callback(event:.registered(registered),errorCode:error.map{($0 as NSError).code},errorDomain:Self.domain(error),failureSource:registered ? nil:(error == nil ? .registrationRejected:.sdkCallback))
                }
            }
        case .connect:
            guard record(.registrationAccepted,arrival:arrival),record(.connectRequested) else{storageFailure();return}
            guard let input=officialInput else{dispatch(.connectionError,failureSource:.missingInput);return}
            let controller=NBIoTBle();sdk=controller;controller.delegate=self
            officialInput=nil // Our code does not store or export credentials.
            connectionAttemptStarted=true
            guard markInvocation() else{return}
            controller.connectDevice(byIMEI:input.vehicleIMEI,macAddress:input.vehicleMAC,andDeviceKey:input.deviceKey)
        case .query:
            guard record(.connectionAccepted,arrival:arrival),record(.queryRequested) else{storageFailure();return}
            guard let sdk else{dispatch(.connectionError,failureSource:.missingInput);return}
            guard markInvocation() else{return}
            if journal?.query == .iot {sdk.queryIoTInformation()} else {sdk.queryVehicleInformation()}
        case .finish:
            let kind:SDKResponseJournal.Kind
            switch state.phase {
            case .success:kind=journal?.query == .iot ? .iotResult : .vehicleResult
            case .registrationFailed:kind = .registrationFailed
            case .connectionFailed:kind = .connectionFailed
            case .queryFailed:kind = .queryFailed
            case .timedOut:kind = .timedOut
            case .cancelled:kind = .cancelled
            case .invalidClock:kind = .invalidClock
            default:storageFailure();return
            }
            let resultCode:[SDKResponseJournal.Kind]=[.registrationFailed,.connectionFailed,.queryFailed]
            let source:SDKResponseJournal.FailureSource?
            switch kind {
            case .timedOut:source = .localDeadline
            case .invalidClock:source = .invalidClock
            case .vehicleResult,.iotResult:source = nil
            default:source = failureSource
            }
            guard record(kind,errorCode:resultCode.contains(kind) ? errorCode:nil,errorDomain:resultCode.contains(kind) ? errorDomain:nil,failureSource:source,vehicle:kind == .vehicleResult ? vehicle:nil,iot:kind == .iotResult ? iot:nil,arrival:arrival) else{storageFailure();return}
            // Keep the legacy vehicle-only result format for previous analysis tools.
            if journal?.query == .vehicle,let start=state.queryStartedAt,[.success,.queryFailed].contains(state.phase) {
                do {
                    let folder=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
                    let values=vehicle.map{NBTSDKReadOnlyExporter.Values(powerPercent:$0.powerPercent,speedMode:$0.speedMode,currentSpeed:$0.currentSpeed,totalRange:$0.totalRange,remainingRange:$0.remainingRange)}
                    report=try NBTSDKReadOnlyExporter.write(sdkVersion:"1.1.2",startedAt:start,values:state.phase == .success ? values:nil,to:folder,endedAt:now)
                } catch {writeFailed=true}
            }
            closeTransport()
        case .ignore:break
        }
    }
    func connectionStateChange(_ state:ConnectionState) {
        enqueue {
            let ready = state.rawValue == 1
            return Callback(event:ready ? .connectionReady:.disconnected,failureSource:ready ? nil:.transportDisconnected)
        }
    }
    func connectDevice(onError error:Error?) {
        enqueue {
            Callback(event:.connectionError,errorCode:error.map{($0 as NSError).code},errorDomain:Self.domain(error),failureSource:.sdkCallback)
        }
    }
    func queryVehicleInformationResult(_ scooterInfo:NBVehicleInfo?,withError error:Error?) {
        enqueue {
            let v=scooterInfo.map{SDKResponseJournal.Vehicle(powerPercent:Int($0.powerPercent),speedMode:Int($0.speedMode.rawValue),currentSpeed:Int($0.currentSpeed),totalRange:Int($0.totalRange),remainingRange:Int($0.remainingRange))}
            let accepted=error == nil && v?.valid == true
            return Callback(event:.queryResult(accepted),errorCode:error.map{($0 as NSError).code},errorDomain:Self.domain(error),failureSource:accepted ? nil:(error != nil ? .sdkCallback:(v == nil ? .missingResult:.invalidResult)),vehicle:accepted ? v:nil,query:.vehicle)
        }
    }
    // Official API spelling uses Infomation (without r).
    func queryIoTInfomationResult(_ iotInfo:NBIoTInfo?,withError error:Error?) {
        enqueue {
            let v=iotInfo.map{SDKResponseJournal.IoT(voltage:Int($0.voltage),majorVersionNumber:Int($0.majorVersionNumber),minorVersionNumber:Int($0.minorVersionNumber),updateTimes:Int($0.updateTimes),isLocked:$0.isLocked)}
            let accepted=error == nil && v?.valid == true
            return Callback(event:.queryResult(accepted),errorCode:error.map{($0 as NSError).code},errorDomain:Self.domain(error),failureSource:accepted ? nil:(error != nil ? .sdkCallback:(v == nil ? .missingResult:.invalidResult)),iot:accepted ? v:nil,query:.iot)
        }
    }
}

struct SDKProbeScreen:View {
    @StateObject private var controller=SDKProbeController()
    @Environment(\.scenePhase) private var scenePhase
    @State private var operatorCode=""
    @State private var secret=""
    @State private var vehicleIMEI=""
    @State private var vehicleMAC=""
    @State private var deviceKey=""
    @State private var confirmed=false
    @State private var parentID=""
    @State private var query=SDKResponseJournal.Query.vehicle
    private var ready:Bool{confirmed && UUID(uuidString:parentID.trimmingCharacters(in:.whitespacesAndNewlines)) != nil && controller.canStart && [operatorCode,secret,vehicleIMEI,vehicleMAC,deviceKey].allSatisfy{!$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.count<=512}}
    private var status:String {
        switch controller.state.phase {
        case .idle:return "等待授权测试"
        case .registering:return "正在向官方 SDK 注册"
        case .connecting:return "正在建立授权连接"
        case .querying:return "正在执行已选择的只读查询"
        case .success:return "收到只读查询结果"
        case .registrationFailed:return "SDK 注册失败"
        case .connectionFailed:return "连接失败或中断"
        case .queryFailed:return "只读查询失败"
        case .timedOut:return "本次测试超时"
        case .cancelled:return "测试已停止"
        case .invalidClock:return "时间异常，本轮无效"
        }
    }
    var body:some View {
        NavigationStack {
            Form {
                Section("官方授权兼容性测试"){
                    Text("适用于取得厂商授权的自有车辆；不限制车型。本测试只注册、连接、查询公开车辆或 IoT 信息，不能证明支持导航投屏。")
                    if controller.state.phase == .idle {
                        if !controller.canStart {Text("本次 App 进程已使用或存储失败，请彻底退出后重新启动再测试。").font(.caption)}
                        TextField("主 App 会话 UUID",text:$parentID).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Picker("本轮只读操作",selection:$query){Text("车辆信息").tag(SDKResponseJournal.Query.vehicle);Text("IoT 信息").tag(SDKResponseJournal.Query.iot)}
                        TextField("厂商提供的运营方代码",text:$operatorCode).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("官方开发者授权",text:$secret).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("厂商提供的车辆标识",text:$vehicleIMEI).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("厂商提供的车辆蓝牙地址",text:$vehicleMAC).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("官方本车授权",text:$deviceKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Toggle("已获得厂商授权，车辆安全停放且没有其他控制会话",isOn:$confirmed)
                        Button("开始一次只读测试"){
                            guard let parent=UUID(uuidString:parentID.trimmingCharacters(in:.whitespacesAndNewlines)) else{return}
                            let input=SDKProbeController.Input(operatorCode:operatorCode,secret:secret,vehicleIMEI:vehicleIMEI,vehicleMAC:vehicleMAC,deviceKey:deviceKey,parent:parent,query:query)
                            operatorCode="";secret="";vehicleIMEI="";vehicleMAC="";deviceKey="";confirmed=false
                            controller.start(input)
                        }.disabled(!ready)
                    } else {
                        Text(status).font(.headline)
                        if let stage=controller.state.stoppedDuring{Text("结束阶段：\(stage.rawValue)").font(.caption)}
                        if controller.state.active{Button("停止测试",role:.cancel){controller.cancel()}}
                        if let url=controller.report{ShareLink(item:url){Label("保存只读结果至文件",systemImage:"square.and.arrow.up")}}
                        
                        if controller.state.terminal{Text("一次启动仅允许一次测试，防止迟到回调混入新会话。需要重测时彻底退出再启动。") .font(.caption)}
                    }
                }
                Section("实时响应与归档") {
                    if let j=controller.journal {
                        ForEach(Array(j.entries.enumerated()),id:\.offset){ pair in Text("\(pair.element.kind.rawValue) · \(pair.element.elapsed,format:.number.precision(.fractionLength(2))) s").font(.caption) }
                        if let v=j.entries.last?.vehicle { Text("电量 \(v.powerPercent)% · 速度 \(v.currentSpeed) km/h");Text("速度模式 \(v.speedMode) · 总里程 \(v.totalRange) ×10m · 剩余 \(v.remainingRange) ×10m") }
                        if let v=j.entries.last?.iot { Text("IoT 电压 \(v.voltage) mV · 版本 \(v.majorVersionNumber).\(v.minorVersionNumber) · 更新次数 \(v.updateTimes)"); Text(v.isLocked ? "锁定（只读）" : "未锁定（只读）") }
                        if let code=j.entries.last?.errorCode {Text("SDK 错误：\(j.entries.last?.errorDomain ?? "未提供错误域") · \(code)")}
                        if let source=j.entries.last?.failureSource {Text("结束来源：\(source.rawValue)").font(.caption)}
                        ForEach(Array(j.timing.enumerated()),id:\.offset){ pair in
                            if let latency=pair.element.callbackLatencyMS,let delay=pair.element.callbackDelayMS {
                                Text("\(pair.element.stage)：\(pair.element.requestDispatchWall == nil ? "记录意图至回调":"SDK 调用至回调") \(latency,format:.number.precision(.fractionLength(1))) ms · 主线程延迟 \(delay,format:.number.precision(.fractionLength(1))) ms").font(.caption)
                                if let preparation=pair.element.requestPreparationMS {Text("调用前记录耗时：\(preparation,format:.number.precision(.fractionLength(1))) ms").font(.caption)}
                            }
                        }
                    }
                    if let url=controller.lifecycleReport {ShareLink(item:url){Label("导出已保存的过程记录",systemImage:"square.and.arrow.up")}}
                    if controller.writeFailed {Text("文件保存失败：本轮已停止或旧格式导出失败；仅此前已写入节点可用。").foregroundStyle(.red)}
                    Text("调用节点表示本机准备调用，不证明无线发送；结果是 SDK 回调，不证明独立唤醒。").font(.caption)
                }
                Section("独立仪表投屏") {
                    Text("官方导航投屏启动与停止接口尚未确认。只读车辆查询即使成功，也不代表已取得投屏控制授权。当前版本不会发送车辆唤醒指令。")
                    if controller.state.phase == .success { Text("已收到只读 SDK 查询；导航投屏仍待厂商接口及实车验证。").font(.caption) }
                }
                Section("范围"){Text("只读结果不含密钥、车辆标识或原始数据；SDK 的内部存储与行为由官方实现决定。本工具不提取其他 App 的会话。") .font(.caption)}
            }.navigationTitle("九号 SDK 只读测试")
        }.onChange(of:scenePhase){_,p in
            if p == .background {
                operatorCode="";secret="";vehicleIMEI="";vehicleMAC="";deviceKey="";confirmed=false
                if controller.state.active {controller.cancel(source:.appBackgrounded)}
            }
        }.onDisappear {
            operatorCode="";secret="";vehicleIMEI="";vehicleMAC="";deviceKey="";confirmed=false
            if controller.state.active { controller.cancel(source:.screenClosed) }
        }
    }
}
#else
struct SDKProbeScreen:View {var body:some View {ContentUnavailableView("尚未连接官方 SDK",systemImage:"antenna.radiowaves.left.and.right.slash",description:Text("请在独立 ProbeApp 工程中安装官方授权 SDK，并使用物理 iPhone。当前构建无法调用厂商 SDK。"))}}
#endif
struct CompanionHistoryScreen: View {
    @State private var records:[CompanionJournal]=[]
    @State private var sdkRecords:[SDKResponseJournal]=[]
    @State private var message=""
    private func reload() {
        do {let r=try CompanionJournalStore(directory:CompanionJournalStore.applicationFolder("CompanionEvidenceB38")).historyResult();records=r.items;if r.damaged>0{message="已跳过 \(r.damaged) 份损坏记录，保留原件。"}}
        catch {message="历史读取失败，请解锁后重试；不会覆盖记录。"}
        do {let r=try SDKResponseStore(directory:SDKResponseStore.companionFolder(),parent:nil).historyResult();sdkRecords=r.items;if r.damaged>0{message += " SDK 已跳过 \(r.damaged) 份损坏记录。"}} catch {message="SDK 历史读取失败，保留原件。"}
    }
    var body:some View {
        NavigationStack {List {
            Text("只保留自有实验帧序号、心跳事件及人工观察节点，不保存私有认证材料。未结束的历史记录可能在运行中断时留下；绝不自动重启实验。") .font(.caption)
            ForEach(records) {j in
                VStack(alignment:.leading) {
                    Text(j.kind.rawValue).font(.headline)
                    Text(j.createdAt.formatted()).font(.caption)
                    Text("\(j.entries.count) 节点 · \(j.finished ? "已结束（非通过证明）" : "未结束 / 中断待核验")").font(.caption)
                    if let folder=try? CompanionJournalStore.applicationFolder("CompanionEvidenceB38") {
                        ShareLink(item:CompanionJournalStore(directory:folder).url(j.id)){Text("导出供主 App 关联")}
                    }
                }
            }
            Section("官方 SDK 过程历史") {
                ForEach(sdkRecords){j in
                    VStack(alignment:.leading){
                        Text(j.query.rawValue+" · "+(j.entries.last?.kind.rawValue ?? ""))
                        Text(j.finished ? "已结束（非授权证明）":"中断或未结束").font(.caption)
                        if let folder=try? SDKResponseStore.companionFolder(){ShareLink(item:SDKResponseStore(directory:folder,parent:nil).url(j.id)){Text("导出供主 App 关联")}}
                    }
                }
                if sdkRecords.isEmpty {Text("尚无 SDK 记录")}
            }
            if records.isEmpty {Text("尚无其他记录")}
            if !message.isEmpty {Text(message)}
        }.navigationTitle("本机过程历史").onAppear{reload()}}
    }
}
struct ProbeHome: View {
    enum Screen: String, Identifiable { case sdk, lab, trial, display, history; var id: String { rawValue } }
    @State private var screen: Screen?
    var body: some View {
        NavigationStack {
            Form {
                Section("测试工具 1.4.3") {
                    Button("自有 BLE 实时数据实验") { screen = .lab }
                    Button("官方 SDK 响应实验室") { screen = .sdk }
                    Button("真实仪表控制通道测试") { screen = .display }
                    Button("独立投屏实车验收记录") { screen = .trial }
                    Button("本机过程历史与导出") {screen = .history}
                }
                Section("独立仪表投屏：未实现") {
                    Text("缺少车型适用的厂商授权导航投屏 API 文档与实车确认；不将只读连接、实验帧或视频链路等同于唤醒成功。")
                }
            }.navigationTitle("NineBotTrace 实验伴侣")
        }.sheet(item: $screen) { value in
            switch value { case .sdk: SDKProbeScreen(); case .lab: OwnedBLELabScreen(); case .trial: ProjectionTrialScreen(); case .display: DisplayProbeScreen(); case .history: CompanionHistoryScreen() }
        }
    }
}
@main struct AuthorizedSDKProbeApp:App {var body:some Scene{WindowGroup{ProbeHome()}}}
#endif
