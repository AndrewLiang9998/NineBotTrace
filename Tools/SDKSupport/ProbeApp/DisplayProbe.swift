#if os(iOS)
import SwiftUI
import Foundation
import Network

/// Explicit single datagram to an owner-confirmed display hotspot; never scans or retries.
final class DisplayProbeController: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var status = "尚未发送"
    @Published private(set) var receipt: DisplayProbeCore.Receipt?
    @Published private(set) var report: URL?
    private let recorder = CompanionRecorder()
    private var connection: NWConnection?
    private var currentID: UUID?
    private var start = 0.0
    private var sent: Int?
    private var accepted: Int?
    private var requestInfo: (id: UUID, model: String, firmware: String, target: DisplayProbeCore.Target, counter: UInt32, date: Date, cold: Bool)?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private func offset() -> Int { Int(max(0, now - start) * 1000) }
    func begin(model: String, firmware: String, target: DisplayProbeCore.Target, stationary: Bool, cold: Bool) {
        guard Thread.isMainThread, !running, receipt == nil, stationary else { return }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.utf8.count <= 128, firmware.utf8.count <= 128 else { status = "车型或固件字段不合法"; return }
        let id = UUID(), counter = UInt32.random(in: 1...UInt32.max)
        guard recorder.begin(.displayHeartbeat,id:id) else {status="无法建立持久记录，未发送";return}
        start = now; sent = nil; accepted = nil; currentID = id
        requestInfo = (id, model, firmware, target, counter, Date(), cold)
        running = true; status = "等待 Wi-Fi 控制通道"
        let p = NWParameters.udp
        p.requiredInterfaceType = .wifi
        p.allowLocalEndpointReuse = false
        guard let port = NWEndpoint.Port(rawValue: DisplayProbeCore.port) else { finish(.transportFailed); return }
        p.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("0.0.0.0"), port: port)
        let c = NWConnection(host: NWEndpoint.Host(target.rawValue), port: port, using: p)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self, self.currentID == id, self.running else { return }
            switch state {
            case .ready:
                guard self.sent == nil else { return }
                guard self.recorder.record(.sendRequested) else {self.finish(.transportFailed);return}
                self.sent = self.offset(); self.status = "已请求发送一次控制心跳"
                c.send(content: DisplayProbeCore.request(counter: counter), completion: .contentProcessed { [weak self] error in
                    guard let self, self.currentID == id, self.running else { return }
                    guard error == nil else { self.finish(.transportFailed); return }
                    guard self.recorder.record(.sendAccepted) else {self.finish(.transportFailed);return}
                    self.accepted = self.offset(); self.status = "系统已接受发送，等待仪表应答"
                    c.receiveMessage { [weak self] data, _, _, error in
                        guard let self, self.currentID == id, self.running else { return }
                        guard error == nil, let data else { self.finish(.transportFailed); return }
                        guard self.recorder.record(.response,value:data.count) else {self.finish(.transportFailed);return}
                        let r = DisplayProbeCore.classify(data, counter: counter)
                        self.finish(r == .matching20 || r == .candidate24 ? .reply : .unexpectedReply,
                                    responseOffset: self.offset(), length: data.count, reply: r)
                    }
                })
            case .failed: self.finish(.transportFailed)
            case .cancelled: self.finish(.cancelled)
            default: break
            }
        }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + DisplayProbeCore.deadline) { [weak self] in
            guard let self, self.currentID == id, self.running else { return }
            self.finish(.timedOut)
        }
    }
    func stop() { if running { finish(.cancelled) } }
    private func finish(_ outcome: DisplayProbeCore.Outcome, responseOffset: Int? = nil, length: Int? = nil, reply: DisplayProbeCore.Reply? = nil) {
        guard running, let r = requestInfo else { return }
        let result = DisplayProbeCore.Receipt(id: r.id, model: r.model, firmware: r.firmware, target: r.target, counter: r.counter,
            startedAt: r.date, ownerConfirmedStationaryNetwork: true, ownerReportedColdBaseline: r.cold,
            sendRequestedOffsetMs: sent, localSendAcceptedOffsetMs: accepted, responseOffsetMs: responseOffset,
            responseLength: length, reply: reply, endedOffsetMs: offset(), outcome: outcome)
        let outcomes:[DisplayProbeCore.Outcome] = [.reply,.unexpectedReply,.timedOut,.transportFailed,.cancelled]
        _ = recorder.record(.finished,value:outcomes.firstIndex(of:outcome) ?? 3)
        running = false; currentID = nil; requestInfo = nil
        connection?.stateUpdateHandler = nil; connection?.cancel(); connection = nil
        receipt = result; status = outcome.rawValue; save(); if recorder.failed {status += "；过程记录中断，不认定完整"}
    }
    func save() {
        guard report == nil, let receipt else { return }
        do {
            let folder = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let file = folder.appendingPathComponent("display-probe-\(receipt.id.uuidString).json")
            try JSONEncoder().encode(receipt).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]); report = file
        } catch { status = "记录保存失败，可重试保存；本轮不可视为已保存" }
    }
    func reset() { guard !running, receipt == nil || report != nil else { return }; receipt = nil; report = nil; status = "尚未发送" }
}
struct DisplayProbeScreen: View {
    @StateObject private var probe = DisplayProbeController()
    @Environment(\.scenePhase) private var phase
    @State private var model = ""
    @State private var firmware = ""
    @State private var target = DisplayProbeCore.Target.dash1
    @State private var confirmed = false
    @State private var cold = false
    var body: some View {
        NavigationStack {
            Form {
                Section("真实控制通道测试（不是唤醒）") {
                    Text("仅发送一次公开描述的投屏心跳。不启动车辆、不改设置、不发送未知命令。无回复不证明仪表故障；有回复不证明独立唤醒。")
                    if !probe.running && probe.receipt == nil {
                        TextField("车型（勿填写车架号）", text: $model)
                        TextField("固件版本（可选）", text: $firmware)
                        Picker("已连接仪表的实际地址", selection: $target) { ForEach(DisplayProbeCore.Target.allCases, id: \.self) { t in Text(t.rawValue).tag(t) } }
                        Toggle("自有车辆已安全停放，已连接本车仪表 Wi-Fi，无其他投屏发送端占用控制端口", isOn: $confirmed)
                        Toggle("车主确认本轮为冷启动基准（可选）", isOn: $cold)
                        Button("发送一次5013心跳") {
                            probe.begin(model: model, firmware: firmware, target: target, stationary: confirmed, cold: cold)
                            confirmed = false; cold = false
                        }.disabled(!confirmed || model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text(probe.status)
                    if probe.running { Button("停止", role: .cancel) { probe.stop() } }
                    if let r = probe.receipt {
                        Text("发送请求：\(r.sendRequestedOffsetMs == nil ? "未发出" : "已发起")；本机接受：\(r.localSendAcceptedOffsetMs == nil ? "未确认" : "已确认")")
                        Text("应答：\(r.reply?.rawValue ?? "无")；长度：\(r.responseLength ?? 0) 字节")
                        Text("结论：不构成唤醒证据。24 字节应答为未确认布局的候选结果。")
                        if let url = probe.report { ShareLink(item: url) { Label("导出本轮本地记录", systemImage: "square.and.arrow.up") }; Button("开始下一轮") { probe.reset() } }
                        else { Button("重试保存记录") { probe.save() } }
                    }
                }
                Section("范围") { Text("目标仅为已连接的已知仪表地址；不扫描、不自动重试、不保存第三方会话内容。切换后台或退出页面即停止。") }
            }.navigationTitle("仪表控制通道")
        }.onChange(of: phase) { _, p in if p != .active { probe.stop() } }.onDisappear { probe.stop() }
    }
}
#endif
