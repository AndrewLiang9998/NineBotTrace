import Foundation

enum CaptureKind:String,Codable,CaseIterable,Identifiable {
    case authentication, startup, keepalive
    var id:String {rawValue}
    var title:String {
        switch self {case .authentication:return "BLE 认证采集";case .startup:return "仪表启动采集";case .keepalive:return "持续保活采集"}
    }
    var limit:Double {self == .keepalive ? 600:240}
    var preparation:String {
        switch self {
        case .authentication:return "从连接前开始。保持已绑定车辆，不解绑、不删除配对、不重置密码。按日常方式让车辆处于未连接状态；若已自动连接，记录‘已提前连接’，另做一轮。先准备系统日志，再进行正常连接。"
        case .startup:return "先正常连接车辆蓝牙，但不要开启导航投屏。确认仪表还没有导航画面。此轮保持连接，只观察开启与结束投屏。"
        case .keepalive:return "先用九号出行正常开启导航投屏并确认出画。此轮保持九号出行运行，不划掉、不切换热点、不操作车辆。建议静置观察5分钟。"
        }
    }
}
enum CaptureAction:String,Codable {
    case baseline, connectRequested, connected, connectionFailed, alreadyConnected
    case startRequested, pictureVisible, pictureMissing, holdStarted, holdCompleted, pictureLost
    case stopRequested, stopped, stopFailed, completed, interrupted, timedOut, clockChanged
    var title:String {
        switch self {
        case .baseline:return "基线开始"
        case .connectRequested:return "我现在去正常连接车辆"
        case .connected:return "官方 App 已显示连接成功"
        case .connectionFailed:return "连接失败或一直未连上"
        case .alreadyConnected:return "开始前已经自动连接"
        case .startRequested:return "我现在去开启导航投屏"
        case .pictureVisible:return "仪表已经出画"
        case .pictureMissing:return "仪表没有出画"
        case .holdStarted:return "开始5分钟静置观察"
        case .holdCompleted:return "观察结束，画面一直正常"
        case .pictureLost:return "观察到画面中断"
        case .stopRequested:return "我现在去正常结束投屏"
        case .stopped:return "投屏已正常结束"
        case .stopFailed:return "未能正常结束投屏"
        case .completed:return "完成时间记录"
        case .interrupted:return "提前结束，保留已有记录"
        case .timedOut:return "达到时间窗上限"
        case .clockChanged:return "时钟改变，时间关联无效"
        }
    }
}
struct CaptureMark:Codable,Equatable {
    let action:CaptureAction
    let elapsedMs:Int
    let unixSeconds:Double
}
struct CaptureContext:Codable,Equatable {
    var vehicle="MMAX2 110P（请核对）"
    var displayFirmware="2.5.12（请核对）"
    var centralFirmware="5.12.11（请核对）"
    var phone=""
    var system=""
    var officialAppVersion="未填写"
}
struct RawCaptureReceipt:Codable,Equatable {
    let filename:String
    let bytes:Int64
    let sha256:String
}
struct CaptureSession:Codable,Identifiable,Equatable {
    let schemaVersion:Int
    let id:UUID
    let kind:CaptureKind
    let context:CaptureContext
    let startedUnix:Double
    let startedUptime:Double
    var marks:[CaptureMark]
    var rawFiles:[RawCaptureReceipt]
    var ended:Bool
    var clockValid:Bool
    var revision:UUID? = nil
    var uploadReceipt:UploadReceipt? = nil
    // Local only: this type is deliberately not accepted by UploadTransaction.
    let classification:String
    init(kind:CaptureKind,context:CaptureContext,wall:Double,uptime:Double) {
        schemaVersion=1;id=UUID();self.kind=kind;self.context=context
        startedUnix=wall;startedUptime=uptime
        marks=[CaptureMark(action:.baseline,elapsedMs:0,unixSeconds:wall)]
        rawFiles=[];ended=false;clockValid=true;revision=UUID()
        classification="LOCAL_ONLY_RAW_CAPTURE; manual observations are not protocol verification"
    }
    func elapsed(wall:Double,uptime:Double)->Double? {
        let delta=uptime-startedUptime
        guard wall.isFinite,uptime.isFinite,delta>=0,abs((wall-startedUnix)-delta)<=3 else{return nil}
        return delta
    }
    func allowed(at seconds:Double)->[CaptureAction] {
        guard !ended,seconds>=0,seconds<kind.limit else{return []}
        let last=marks.last!.action
        if last == .baseline {
            if kind == .authentication && seconds<10 {return [.alreadyConnected]}
            guard seconds>=10 else{return []}
            switch kind {
            case .authentication:return [.connectRequested,.alreadyConnected]
            case .startup:return [.startRequested]
            case .keepalive:return [.holdStarted]
            }
        }
        switch last {
        case .connectRequested:return [.connected,.connectionFailed]
        case .startRequested:return [.pictureVisible,.pictureMissing]
        case .pictureVisible:return [.stopRequested,.completed]
        case .holdStarted:
            return seconds-Double(marks.last!.elapsedMs)/1000>=300 ? [.holdCompleted,.pictureLost]:[.pictureLost]
        case .holdCompleted,.pictureLost:return [.stopRequested,.completed]
        case .stopRequested:return [.stopped,.stopFailed]
        case .connected,.connectionFailed,.alreadyConnected,.pictureMissing,.stopped,.stopFailed:return [.completed]
        default:return []
        }
    }
    @discardableResult mutating func record(_ action:CaptureAction,wall:Double,uptime:Double)->Bool {
        guard !ended else{return false}
        guard let seconds=elapsed(wall:wall,uptime:uptime) else {
            clockValid=false;ended=true;revision=UUID()
            marks.append(CaptureMark(action:.clockChanged,elapsedMs:marks.last!.elapsedMs,unixSeconds:wall));return false
        }
        guard Int(seconds*1000)>=marks.last!.elapsedMs else{return false}
        if seconds>=kind.limit {
            revision=UUID()
            marks.append(CaptureMark(action:.timedOut,elapsedMs:Int(kind.limit*1000),unixSeconds:startedUnix+kind.limit))
            ended=true;return false
        }
        guard action == .interrupted || allowed(at:seconds).contains(action) else{return false}
        revision=UUID()
        marks.append(CaptureMark(action:action,elapsedMs:Int(seconds*1000),unixSeconds:wall))
        if action == .completed || action == .interrupted {ended=true}
        return true
    }
    @discardableResult mutating func reconcile(wall:Double,uptime:Double)->Bool {
        guard !ended else{return false}
        if let seconds=elapsed(wall:wall,uptime:uptime),seconds<kind.limit {return false}
        _=record(.interrupted,wall:wall,uptime:uptime);return true
    }
}

// Explicit projection, never encode CaptureSession itself for GitHub.
struct CaptureUploadSummary:Codable {
    struct Mark:Codable {let action:CaptureAction;let elapsedMs:Int}
    let kind:CaptureKind
    let marks:[Mark]
    let clockValid:Bool
    let retainedOriginalCount:Int
    let retainedOriginalBytes:Int64
    let evidence:String
}
extension CaptureSession {
    func uploadReport()->Report? {
        guard ended else{return nil}
        let summary=CaptureUploadSummary(kind:kind,
            marks:marks.map{.init(action:$0.action,elapsedMs:$0.elapsedMs)},clockValid:clockValid,
            retainedOriginalCount:rawFiles.count,retainedOriginalBytes:rawFiles.reduce(0){$0+$1.bytes},
            evidence:"MANUAL_TIMELINE; RAW_CONTENT_LOCAL_ONLY; HARDWARE_PROTOCOL_UNVERIFIED")
        return Report(schemaVersion:2,sessionID:id,source:.systemWindow,durationMs:marks.last?.elapsedMs ?? 0,
            selectedBLE:false,stop:clockValid ? .systemWindow:.clockChanged,events:[],purpose:.capture,
            revision:revision,captureSummary:summary)
    }
}
