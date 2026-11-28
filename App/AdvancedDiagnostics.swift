import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine
import Network
import CoreBluetooth
import NetworkExtension
import Darwin
import GameController

// MARK: - 手机端 .pklg 流式快速过滤器（离线元数据；不导出载荷）

struct PKLGQuickFilterView: View {
    @State private var picking = false
    @State private var onlyNinebot = true
    @State private var summary: PKLGFilterSummary?
    @State private var errorMsg: String?
    @State private var copied = false
    @State private var reading = false
    @State private var parseTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                Button { picking = true } label: {
                    Label("选择系统蓝牙日志（.pklg）", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).disabled(reading).accessibilityIdentifier("pklg.choose")
                if reading { ProgressView("正在读取本机文件…") }
                if let errorMsg {
                    Text(errorMsg).font(.caption).foregroundStyle(.red)
                }
            }

            if let s = summary {
                Section("完整性与流式统计（已脱敏）") {
                    row("文件完整性", s.integrityStatus)
                    row("文件大小", "\(s.fileBytes / 1024) KB")
                    row("HCI 总记录", "\(s.totalRecords)")
                    row("实际检查字节", "\(s.bytesInspected)")
                    row("保留的预览元数据", "\(s.previewRecordCount) 条（另省略 \(s.omittedPreviewRecords) 条）")
                    row("ATT 固定通道包", "\(s.attPackets)")
                    if let hid = s.classicHID {
                        row("经典 HID 输入（已确认通道）", "\(hid.confirmed)")
                        row("未确认通道的输入候选", "\(hid.candidates)")
                    }
                    row("匹配帧前缀（非身份确认）", "\(s.ninebotFrames)")
                    row("其他已分类记录", "\(s.ancsOrOtherFiltered)")
                    ForEach(s.anomalies, id: \.self) { a in
                        Text("⚠️ \(a)").font(.caption).foregroundStyle(.orange)
                    }
                    Text(s.coverageNote).font(.caption2).foregroundStyle(.secondary)
                    Toggle("仅显示九号 5A A5 帧", isOn: $onlyNinebot)
                }

                Section("帧元数据预览（最多 60 条，统计与预览范围不同）") {
                    let items = onlyNinebot ? s.frames.filter { $0.isNinebot5AA5 } : s.frames
                    if items.isEmpty {
                        Text("当前预览中无匹配帧（不代表完整文件无匹配）").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(items.prefix(60)) { item in
                            HStack {
                                Text(item.direction).font(.caption2.bold())
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(item.direction == "TX" ? Color.blue.opacity(0.15) : Color.green.opacity(0.15))
                                    .clipShape(Capsule())
                                Text("属性句柄 \(item.handleHex)").font(.caption.monospaced())
                                Spacer()
                                Text("\(item.byteCount) B").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section {
                    Button {
                        let enc = JSONEncoder()
                        enc.outputFormatting = [.prettyPrinted]
                        if let d = try? enc.encode(s), let str = String(data: d, encoding: .utf8) {
                            UIPasteboard.general.string = str
                            copied = true
                        }
                    } label: {
                        Label(copied ? "已复制脱敏摘要" : "复制脱敏统计 JSON", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(".pklg 流式过滤")
        .onDisappear { parseTask?.cancel(); reading = false }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            copied = false
            errorMsg = nil
            summary = nil
            parseTask?.cancel()
            switch result {
            case .failure(let err):
                errorMsg = err.localizedDescription
            case .success(let url):
                reading = true
                parseTask = Task {
                    let worker = Task.detached(priority: .userInitiated) { () -> Result<PKLGFilterSummary, Error> in
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        var coordinatedError: NSError?
                        var result: Result<PKLGFilterSummary, Error> = .failure(CocoaError(.fileReadUnknown))
                        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatedError) { source in
                            result = Result { try PKLGMetadataReader.parse(url: source) }
                        }
                        if let coordinatedError { return .failure(coordinatedError) }
                        return result
                    }
                    let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                    guard !Task.isCancelled else { return }
                    reading = false
                    switch result {
                    case .success(let parsed): summary = parsed
                    case .failure: errorMsg = "无法读取本机日志。请检查文件是否完整、可访问。"
                    }
                }
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).font(.subheadline.monospaced())
        }
    }


}

// MARK: - Optional, single-endpoint TCP reachability diagnostic
// No payload, no port list, no broadcast or autonomous probing.
struct DashboardLANProbeView: View {
    @State private var host = ""
    @State private var port = ""
    @State private var confirmed = false
    @State private var status = "未运行"
    @State private var running = false
    @State private var beforeResult: String?
    @State private var afterResult: String?
    @State private var firstEndpoint: String?
    @State private var attemptID = UUID()
    @State private var connection: NWConnection?
    @Environment(\.scenePhase) private var scenePhase
    private var validPort: UInt16? { guard let value = UInt16(port), value > 0 else { return nil }; return value }
    private var targetValid: Bool { ExperimentalEndpoint.permits(localIP: WiFiObservation.currentWiFiIPv4(), targetIP: host) && validPort != nil }
    var body: some View {
        List {
            Section("实验性主动网络探测 · 默认不运行") {
                Text("仅用于本人已授权的诊断端点。保持停车，确认网络归属与服务用途；只尝试一次 TCP 连接，不发送应用数据。不扫描端口范围或其他设备。")
                    .font(.caption)
                TextField("目标 IPv4（手动填写）", text: $host).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never).disabled(running)
                TextField("已知服务端口", text: $port).keyboardType(.numberPad).disabled(running)
                Toggle("已确认本人目标、车辆静止", isOn: $confirmed).disabled(running).accessibilityIdentifier("lan.consent")
                Button("记录投屏前连通性") { run(after: false) }.disabled(!confirmed || !targetValid || running).accessibilityIdentifier("lan.before")
                Button("记录投屏后连通性") { run(after: true) }.disabled(!confirmed || !targetValid || running || firstEndpoint == nil).accessibilityIdentifier("lan.after")
                if running { Button("取消") { cancel() } }
                Text(status).accessibilityIdentifier("lan.status")
            }
            Section("本机对比结果") {
                Text("前：\(beforeResult ?? "未测试")")
                Text("后：\(afterResult ?? "未测试")")
                Text("连接建立只表示 TCP 可达。前后比较要求地址与端口一致，但不能证明网络身份相同、目标属于车辆或投屏认证成功。") .font(.caption)
                Button("清除对比") { cancel(); firstEndpoint = nil; beforeResult = nil; afterResult = nil; status = "未运行" }
            }
        }.navigationTitle("实验性网络诊断")
         .onChange(of: host) { _, _ in invalidateComparison() }
         .onChange(of: port) { _, _ in invalidateComparison() }
         .onChange(of: scenePhase) { _, value in if value != .active { cancel() } }
         .onDisappear { cancel() }
    }
    private func run(after: Bool) {
        guard confirmed, !running, let rawPort = validPort, let nwPort = NWEndpoint.Port(rawValue: rawPort), let localIP = WiFiObservation.currentWiFiIPv4(), ExperimentalEndpoint.permits(localIP: localIP, targetIP: host) else { return }
        let endpoint = localIP + "/" + host + ":" + port
        if after && (endpoint != firstEndpoint || beforeResult == nil) { invalidateComparison(); status = "网络或目标改变，或前置测试未完成，请重新记录"; return }
        if !after { firstEndpoint = nil; beforeResult = nil; afterResult = nil } else { afterResult = nil }
        let id = UUID(); attemptID = id; running = true; confirmed = false; status = "测试单一端点…"
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        connection = conn
        conn.stateUpdateHandler = { value in
            DispatchQueue.main.async {
                guard running, attemptID == id else { return }
                switch value {
                case .ready: finish(id, result: "TCP 连接已建立（未发送业务数据）", after: after, endpoint: endpoint)
                case .failed: finish(id, result: "连接未建立", after: after, endpoint: endpoint)
                case .waiting:
                    if conn.currentPath?.unsatisfiedReason == .localNetworkDenied { finish(id, result: "局域网权限未授权", after: after, endpoint: nil) }
                case .cancelled: finish(id, result: "已取消", after: after, endpoint: nil)
                default: break
                }
            }
        }
        conn.start(queue: DispatchQueue(label: "ninebottrace.endpoint.check"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if running && attemptID == id { finish(id, result: "超时，未确认连通性", after: after, endpoint: endpoint) }
        }
    }
    private func finish(_ id: UUID, result: String, after: Bool, endpoint: String?) {
        guard running, attemptID == id else { return }
        running = false; status = result
        if after { afterResult = result } else { beforeResult = result; firstEndpoint = endpoint }
        connection?.stateUpdateHandler = nil
        connection?.cancel(); connection = nil
    }
    private func cancel() {
        if running { status = "已取消" }
        attemptID = UUID(); running = false; confirmed = false
        connection?.stateUpdateHandler = nil
        connection?.cancel(); connection = nil
    }
    private func invalidateComparison() {
        cancel(); firstEndpoint = nil; beforeResult = nil; afterResult = nil; status = "未运行"
    }
}
