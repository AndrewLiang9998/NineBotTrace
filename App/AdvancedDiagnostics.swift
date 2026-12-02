import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine
import Network
import CoreBluetooth
import NetworkExtension
import Darwin
import GameController

// MARK: - 手机端 .pklg 流式快速过滤器（离线元数据；本机保留原件与摘要）
private struct PKLGSavedAnalysis: Encodable, Sendable {
    var schema = "PKLGAnalysis-v1"
    let id = UUID()
    let createdEpoch = Date().timeIntervalSince1970
    let originalRelativePath: String
    let summary: PKLGFilterSummary
}
private struct PKLGAnalysisJob: Sendable {
    var originalRetained = false
    var report: PKLGSavedAnalysis?
    var saved = false
    var error: String?
}
private struct NetworkCheckRecord: Encodable, Sendable {
    var schema = "NetworkCheck-v1"
    let id: UUID
    let comparisonID: UUID
    let startedEpoch: Double
    let createdEpoch: Double
    let phase: String
    let authorizedEndpoint: String
    let result: String
    let eligibleForComparison: Bool
    var physicalKeyConfirmed = false
    var scope = "single_user_authorized_TCP_endpoint_no_application_payload"
}

struct PKLGQuickFilterView: View {
    @State private var picking = false
    @State private var onlyNinebot = true
    @State private var summary: PKLGFilterSummary?
    @State private var errorMsg: String?
    @State private var copied = false
    @State private var reading = false
    @State private var parseTask: Task<Void, Never>?
    @State private var pendingReport: PKLGSavedAnalysis?
    @State private var retainedRecords: [EvidenceCatalog.Record] = []
    @State private var retentionMessage = ""
    @State private var cancelling = false
    @State private var discard = false
    @State private var statsExpanded = false
    @State private var framesExpanded = false

    var body: some View {
        List {
            Section {
                TraceUXGuide(title: reading ? "分析中" : errorMsg != nil ? "读取未完成" : summary == nil ? "选择 PKLG 文件" : "分析结果已就绪",
                             detail: reading ? "正在检查原始记录边界。" : errorMsg != nil ? "核对文件格式，重新选择。" : summary == nil ? "选择 .pklg 后自动保留原件与分析摘要；不是在线抓包。" : "先查看完整性。已保留的结果可最后在记录页统一导出。",
                             symbol: errorMsg != nil ? "exclamationmark.circle" : "doc.text.magnifyingglass", tint: errorMsg != nil ? .orange : TraceAppearance.accent)
                Button { picking = true } label: {
                    Label("选择系统蓝牙日志（.pklg）", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).disabled(reading || pendingReport != nil).accessibilityIdentifier("pklg.choose")
                if !retainedRecords.isEmpty {
                    Menu("分析已保留的 PKLG（不重复导入）") {
                        ForEach(retainedRecords.prefix(32)) { record in
                            Button(record.name + " · " + String(record.relativePath.split(separator: "/").dropFirst().first?.prefix(8) ?? "")) { startAnalysis(external: nil, existing: record) }
                        }
                    }.disabled(reading || pendingReport != nil).frame(minHeight: 44).accessibilityIdentifier("pklg.existing")
                    if retainedRecords.count > 32 { Text("这里只显示最近 32 份；其他文件可从文件选择器另选。") .font(.caption).foregroundStyle(.secondary) }
                }
                if reading {
                    ProgressView(cancelling ? "正在取消，已写入的原件会保留…" : "正在保留原件、检查记录边界并保存摘要…")
                    Button("取消分析") { cancelling = true; parseTask?.cancel() }.disabled(cancelling)
                }
                if !retentionMessage.isEmpty {
                    let saved = !reading && pendingReport == nil && (retentionMessage.hasPrefix("原件与分析摘要已保留") || retentionMessage.hasPrefix("分析摘要已保留"))
                    HStack { if saved { TraceStateIcon(symbol: "checkmark.circle.fill", tint: .green, token: 1) }; Text(retentionMessage).font(.subheadline) }.accessibilityIdentifier("pklg.localStatus")
                }
                if let pendingReport, !reading {
                    Button("重试保存分析摘要") { retrySave(pendingReport) }.buttonStyle(.borderedProminent)
                    Button("放弃未保存摘要", role: .destructive) { discard = true }
                }
                if let errorMsg {
                    Text(errorMsg).font(.caption).foregroundStyle(.red)
                }
                if !reading && pendingReport == nil && summary == nil { TraceTaskHelp(task: .pklg) }
            }

            if let s = summary {
                Section("分析结果") {
                    row("文件完整性", s.integrityStatus)
                    row("HCI 总记录", "\(s.totalRecords)")
                    ForEach(s.anomalies, id: \.self) { a in
                        Text(a).font(.caption).foregroundStyle(.orange)
                    }
                    Text(s.coverageNote).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    DisclosureGroup("详细统计", isExpanded: $statsExpanded) {
                    row("文件大小", "\(s.fileBytes / 1024) KB")
                    row("实际检查字节", "\(s.bytesInspected)")
                    row("保留的预览元数据", "\(s.previewRecordCount) 条（另省略 \(s.omittedPreviewRecords) 条）")
                    row("ATT 固定通道包", "\(s.attPackets)")
                    if let hid = s.classicHID {
                        row("经典 HID 输入（已确认通道）", "\(hid.confirmed)")
                        row("未确认通道的输入候选", "\(hid.candidates)")
                    }
                    row("匹配帧前缀（非身份确认）", "\(s.ninebotFrames)")
                    row("其他已分类记录", "\(s.ancsOrOtherFiltered)")
                    }
                }

                Section {
                    DisclosureGroup("帧元数据预览（最多 60 条）", isExpanded: $framesExpanded) {
                    Toggle("仅显示九号 5A A5 帧", isOn: $onlyNinebot)
                    Text("统计与预览范围不同。") .font(.caption).foregroundStyle(.secondary)
                    let items = onlyNinebot ? s.frames.filter { $0.isNinebot5AA5 } : s.frames
                    if items.isEmpty {
                        Text("当前预览中无匹配帧（不代表完整文件无匹配）").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(items.prefix(60)) { item in
                            HStack {
                                Text(item.direction).font(.caption2.bold())
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background { item.direction == "TX" ? Color.blue.opacity(0.15) : Color.green.opacity(0.15) }
                                    .clipShape(Capsule())
                                Text("属性句柄 \(item.handleHex)").font(.caption.monospaced())
                                Spacer()
                                Text("\(item.byteCount) B").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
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
                            copied = true; TraceUXFeedback.saved()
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
        .navigationTitle("蓝牙日志分析")
        .navigationBarBackButtonHidden(reading || pendingReport != nil)
        .interactiveDismissDisabled(reading || pendingReport != nil)
        .task { await refreshRetained() }
        .onDisappear { parseTask?.cancel() }
        .confirmationDialog("只放弃未保存的摘要？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃摘要", role: .destructive) { pendingReport = nil; retentionMessage = "已放弃未保存的摘要；原件仍保留在记录页。" }
            Button("取消", role: .cancel) { }
        } message: { Text("不会删除已导入原件或其他已保存结果。") }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            switch result {
            case .failure(let err):
                if (err as NSError).code != NSUserCancelledError { errorMsg = err.localizedDescription }
            case .success(let url):
                startAnalysis(external: url, existing: nil)
            }
        }
    }

    private func refreshRetained() async {
        let root = StudioStorage.applicationSupport
        let result = try? await Task.detached(priority: .utility) { try EvidenceCatalog.scan(applicationSupport: root) }.value
        if let result, !Task.isCancelled {
            retainedRecords = result.records.filter { $0.source == "EvidenceImports-v1" && $0.relativePath.lowercased().hasSuffix(".pklg") && $0.snapshotToken != nil && !["changed", "unreadable"].contains($0.parseStatus) }
        }
    }
    private func startAnalysis(external: URL?, existing: EvidenceCatalog.Record?) {
        guard !reading, pendingReport == nil, external != nil || existing != nil else { return }
        copied = false; summary = nil; statsExpanded = false; framesExpanded = false; retentionMessage = ""
        if let external, external.pathExtension.lowercased() != "pklg" { errorMsg = "请选择 .pklg 文件；完整 sysdiagnose 归档请先在系统日志页保留。"; return }
        errorMsg = nil; reading = true; cancelling = false
        let root = StudioStorage.applicationSupport
        parseTask = Task {
            let worker = Task.detached(priority: .userInitiated) { () -> PKLGAnalysisJob in
                var result = PKLGAnalysisJob()
                do {
                    let record: EvidenceCatalog.Record
                    if let existing {
                        record = existing
                        guard try EvidenceFileIO.snapshotRelative(record.relativePath, root: root).token == record.snapshotToken else { throw EvidenceCatalog.Failure.sourceChanged }
                        result.originalRetained = true
                    } else if let external {
                        let scoped = external.startAccessingSecurityScopedResource()
                        defer { if scoped { external.stopAccessingSecurityScopedResource() } }
                        var coordinatedError: NSError?
                        var committed: Result<EvidenceCatalog.Record, Error>?
                        NSFileCoordinator().coordinate(readingItemAt: external, options: [], error: &coordinatedError) { source in
                            committed = Result { try EvidenceCatalog.retainExternal(from: source, applicationSupport: root) }
                        }
                        if let committed { record = try committed.get(); result.originalRetained = true }
                        else { throw coordinatedError ?? CocoaError(.fileReadUnknown) as NSError }
                    } else { throw EvidenceCatalog.Failure.invalidSource }
                    try Task.checkCancellation()
                    let token = try EvidenceFileIO.snapshotRelative(record.relativePath, root: root).token
                    let parsed = try PKLGMetadataReader.parse(url: root.appendingPathComponent(record.relativePath))
                    guard try EvidenceFileIO.snapshotRelative(record.relativePath, root: root).token == token else { throw EvidenceCatalog.Failure.sourceChanged }
                    let report = PKLGSavedAnalysis(originalRelativePath: record.relativePath, summary: parsed)
                    result.report = report
                    try EvidenceCatalog.storeDiagnostic(report, id: report.id, kind: "pklg", applicationSupport: root)
                    result.saved = true
                } catch is CancellationError { result.error = "已取消；已经保留的原件不会删除。" }
                catch { result.error = error.localizedDescription }
                return result
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            // After a commit, cancellation must not discard the result or pretend it was never saved.
            reading = false; cancelling = false; parseTask = nil
            if let report = result.report { summary = report.summary; pendingReport = result.saved ? nil : report }
            if result.saved { retentionMessage = "原件与分析摘要已保留。直接返回，最后统一导出。"; TraceUXFeedback.saved() }
            else {
                retentionMessage = result.originalRetained ? "原件已保留；新摘要未保存。" : "本次未能保留原件；已有记录不受影响。"
                errorMsg = result.error
                if !Task.isCancelled { TraceUXFeedback.issue() }
            }
            if !Task.isCancelled { await refreshRetained() }
        }
    }
    private func retrySave(_ report: PKLGSavedAnalysis) {
        guard !reading, pendingReport?.id == report.id else { return }
        reading = true; cancelling = false; errorMsg = nil
        let root = StudioStorage.applicationSupport
        parseTask = Task {
            let worker = Task.detached(priority: .utility) { try EvidenceCatalog.storeDiagnostic(report, id: report.id, kind: "pklg", applicationSupport: root) }
            do {
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                pendingReport = nil; retentionMessage = "分析摘要已保留，最后统一导出。"; TraceUXFeedback.saved()
            } catch { errorMsg = error.localizedDescription }
            reading = false; cancelling = false; parseTask = nil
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
    @State private var comparisonID = UUID()
    @State private var attemptStartedEpoch = 0.0
    @State private var attemptEndpoint = ""
    @State private var saving = false
    @State private var pendingReport: NetworkCheckRecord?
    @State private var saveFeedback = ""
    @State private var discardResult = false
    private var blocked: Bool { running || saving || pendingReport != nil }
    @Environment(\.scenePhase) private var scenePhase
    private var validPort: UInt16? { guard let value = UInt16(port), value > 0 else { return nil }; return value }
    private var targetValid: Bool { ExperimentalEndpoint.permits(localIP: WiFiObservation.currentWiFiIPv4(), targetIP: host) && validPort != nil }
    var body: some View {
        List {
            Section {
                TraceUXGuide(title: saving ? "正在保存本机结果" : pendingReport != nil ? "请重试保存" : running ? "正在测试" : firstEndpoint == nil ? "1 · 投屏前测试" : "2 · 投屏后对照",
                             detail: saving ? "完成后继续。" : pendingReport != nil ? "结果仍在内存，可重试或明确放弃。" : running ? "等待结果或取消。" : firstEndpoint == nil ? "填写已知端点，停车并确认后测试。" : "保持相同端点，操作投屏后再测试。")
                Text(status).accessibilityIdentifier("lan.status")
                    .foregroundStyle(running ? Color.secondary : status.hasPrefix("TCP 连接已建立") ? Color.green : status == "未运行" ? Color.secondary : Color.orange)
                if running { Button("取消测试") { cancel() } }
                if saving { ProgressView("正在保存结果…") }
                if !saveFeedback.isEmpty {
                    HStack { if !running && !saving && pendingReport == nil && saveFeedback.hasPrefix("本次对照结果已保存") { TraceStateIcon(symbol: "checkmark.circle.fill", tint: .green, token: 1) }; Text(saveFeedback).font(.subheadline) }.accessibilityIdentifier("lan.localStatus")
                }
                if pendingReport != nil && !saving {
                    Button("重试保存结果") { savePending() }.buttonStyle(.borderedProminent)
                    Button("放弃未保存结果", role: .destructive) { discardResult = true }
                }
            }
            if !blocked {
                Section {
                    TextField("目标 IPv4（手动填写）", text: $host).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
                    TextField("已知服务端口", text: $port).keyboardType(.numberPad)
                    if (!host.isEmpty || !port.isEmpty) && !targetValid {
                        Label(WiFiObservation.currentWiFiIPv4() == nil ? "尚未连接可用 Wi-Fi，请先恢复网络" : "检查本人局域网 IPv4 地址及 1–65535 端口", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                    }
                    Toggle("已确认本人目标、车辆静止", isOn: $confirmed).accessibilityIdentifier("lan.consent")
                    if firstEndpoint == nil {
                        Button("记录投屏前连通性") { run(after: false) }.buttonStyle(.borderedProminent).disabled(!confirmed || !targetValid).accessibilityIdentifier("lan.before")
                    } else {
                        Button("记录投屏后连通性") { run(after: true) }.buttonStyle(.borderedProminent).disabled(!confirmed || !targetValid).accessibilityIdentifier("lan.after")
                        Button("重新开始对照（保留本机记录）") { invalidateComparison() }
                    }
                } header: { Text("目标端点") } footer: { Text("仅尝试一次 TCP 连接，不发送业务数据，不扫描其他端点。") }
            }
            if beforeResult != nil || afterResult != nil {
                Section("本机对照结果") {
                    if let beforeResult { Text("前：\(beforeResult)") }
                    if let afterResult { Text("后：\(afterResult)") }
                    Text("TCP 可达不代表投屏认证成功。前后比较要求地址与端口一致，但不能证明网络身份相同。") .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !blocked {
                Section {
                    TraceTaskHelp(task: .network)
                    DisclosureGroup("测试范围与隐私") {
                        Text("仅用于本人已授权端点。结果含你填写的端点，导出前请核对。不会自动联网探测。") .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.scrollContentBackground(.hidden).background(TraceAppearance.canvas).navigationTitle("网络诊断")
         .navigationBarBackButtonHidden(blocked).interactiveDismissDisabled(blocked)
         .confirmationDialog("放弃尚未保存的网络结果？", isPresented: $discardResult, titleVisibility: .visible) {
             Button("放弃未保存结果", role: .destructive) { pendingReport = nil; saveFeedback = "已放弃未保存结果；此前保存的记录不受影响。" }
             Button("取消", role: .cancel) { }
         } message: { Text("仅本次未写入结果会丢失。") }
         .onChange(of: host) { _, _ in invalidateComparison() }
         .onChange(of: port) { _, _ in invalidateComparison() }
         .onChange(of: scenePhase) { _, value in if value != .active { cancel() } }
         .onDisappear { cancel() }
    }
    private func run(after: Bool) {
        guard confirmed, !blocked, let rawPort = validPort, let nwPort = NWEndpoint.Port(rawValue: rawPort), let localIP = WiFiObservation.currentWiFiIPv4(), ExperimentalEndpoint.permits(localIP: localIP, targetIP: host) else { return }
        let endpoint = localIP + "/" + host + ":" + port
        if after && (endpoint != firstEndpoint || beforeResult == nil) { invalidateComparison(); status = "网络或目标改变，或前置测试未完成，请重新记录"; return }
        if !after { comparisonID = UUID(); firstEndpoint = nil; beforeResult = nil; afterResult = nil } else { afterResult = nil }
        attemptStartedEpoch = Date().timeIntervalSince1970; attemptEndpoint = endpoint; saveFeedback = ""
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
                case .failed(let error): finish(id, result: "连接未建立：\(error.localizedDescription)", after: after, endpoint: endpoint)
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
        if result.hasPrefix("TCP 连接已建立") { TraceUXFeedback.step() }
        else if result != "已取消" { TraceUXFeedback.issue() }
        if after { afterResult = result } else { beforeResult = result; firstEndpoint = endpoint }
        connection?.stateUpdateHandler = nil
        connection?.cancel(); connection = nil
        guard result != "已取消" else { return }
        pendingReport = NetworkCheckRecord(id: id, comparisonID: comparisonID, startedEpoch: attemptStartedEpoch,
            createdEpoch: Date().timeIntervalSince1970, phase: after ? "after" : "before", authorizedEndpoint: attemptEndpoint,
            result: result, eligibleForComparison: endpoint != nil)
        savePending()
    }
    private func savePending() {
        guard !saving, let report = pendingReport else { return }
        saving = true; saveFeedback = ""
        let root = StudioStorage.applicationSupport
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try EvidenceCatalog.storeDiagnostic(report, id: report.id, kind: "network", applicationSupport: root)
                }.value
                pendingReport = nil; saveFeedback = "本次对照结果已保存，可继续操作，最后统一导出。"; TraceUXFeedback.saved()
            } catch { saveFeedback = "结果未写入本机：" + error.localizedDescription; TraceUXFeedback.issue() }
            saving = false
        }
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
