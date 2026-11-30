import SwiftUI
import UIKit

// One guided journey; no raw packet or register choices in the main interface.
struct SpeedCaptureView: View {
    let connectionOnly: Bool
    @ObservedObject private var model = SpeedVehicleConnection.shared
    @ObservedObject private var wheel = SpeedReferenceCollector.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var started = false
    @State private var exportSheet = false
    @State private var shareSheet = false
    @State private var sheetMessage = ""
    @State private var repairConfirm = false
    private var title: String {
        if model.rideInProgress { return "正在采集" }
        switch model.phase {
        case .idle, .scanning: return "查找车辆"
        case .choose: return "选择你的车辆"
        case .connecting: return "连接车辆"
        case .needsPairing: return "首次授权"
        case .pairing: return "等待授权"
        case .pressP: return "按下 P 键"
        case .ready: return model.connectionOnly ? "连接成功" : "停车准备"
        case .preparingSensors: return "检查采集环境"
        case .sensorReview: return "需要检查传感器"
        case .benchmarking: return "自动测速测试"
        case .rideReady: return "准备骑行测试"
        case .riding: return "正在采集"
        case .saving: return "保存证据"
        case .finished: return model.exportURL == nil ? "已完成" : (model.reportIncomplete ? "证据已保存 · 部分待复核" : "证据包已就绪")
        case .failed: return "需要处理"
        }
    }
    private var symbol: String {
        if model.rideInProgress { return "speedometer" }
        switch model.phase {
        case .ready: return "checkmark.circle.fill"
        case .finished: return model.reportIncomplete ? "exclamationmark.circle" : "checkmark.circle.fill"
        case .needsPairing, .pairing, .pressP: return "lock.shield"
        case .preparingSensors, .sensorReview, .benchmarking, .rideReady, .riding: return "speedometer"
        case .saving: return "archivebox"
        case .failed: return "exclamationmark.circle"
        default: return "antenna.radiowaves.left.and.right"
        }
    }
    private var compactHeader: Bool { model.rideInProgress || model.phase == .benchmarking || model.phase == .preparingSensors || model.phase == .saving }
    private var warningHeader: Bool { model.phase == .failed || (model.phase == .finished && model.reportIncomplete) }
    private var running: Bool { [.scanning,.connecting,.pairing,.preparingSensors,.benchmarking,.riding,.saving].contains(model.phase) }
    private var stepIndex: Int { model.guidanceStep }
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if !model.connectionOnly {
                    HStack(spacing: 6) {
                        ForEach(Array(["连接", "停车", "骑行", "导出"].enumerated()), id: \.offset) { index, label in
                            VStack(spacing: 5) {
                                Capsule().fill(index+1 <= stepIndex ? TraceAppearance.accent : Color.secondary.opacity(0.18)).frame(height: 4)
                                Text(label).font(.caption).foregroundStyle(index+1 == stepIndex ? TraceAppearance.accent : Color.secondary)
                            }.frame(maxWidth: .infinity)
                        }
                    }.accessibilityLabel("第 \(stepIndex) 步，共四步")
                }
                VStack(spacing: 14) {
                    Image(systemName: symbol).font(.system(size: compactHeader ? 28 : 44, weight: .semibold)).foregroundStyle(warningHeader ? Color.orange : TraceAppearance.accent)
                        .frame(width: compactHeader ? 48 : 90, height: compactHeader ? 48 : 90).background(TraceAppearance.accent.opacity(0.10), in: Circle())
                        .accessibilityHidden(true)
                    Text(title).font(.title.bold()).multilineTextAlignment(.center)
                    Text(model.status).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if !model.vehicleName.isEmpty { Text(model.vehicleName).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2) }
                    if running && !model.rideInProgress && model.phase != .benchmarking && model.phase != .preparingSensors && model.phase != .saving { ProgressView().accessibilityLabel("处理中") }
                }.frame(maxWidth: .infinity).padding(compactHeader ? 12 : 24)
                    .background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 22))
                content
                if model.radioReleasePending { Text("系统蓝牙尚未释放，仍会尝试保存证据；停车后再开始新一轮。") .font(.footnote).foregroundStyle(.orange) }
                if model.checkpointWarning { Text("中途保存或清理恢复副本暂未成功。本轮原始数据仍会尝试完整保存。") .font(.footnote).foregroundStyle(.orange) }
                if !sheetMessage.isEmpty { Text(sheetMessage).font(.footnote).foregroundStyle(.secondary) }
                if model.claimed && !model.radioReleasePending && model.phase != .saving && model.phase != .finished {
                    Button(model.rideInProgress ? "停车后结束本轮" : "结束本轮") { model.stop() }.font(.footnote).frame(minHeight: 44).foregroundStyle(.secondary)
                }
                Text("只记录本机可验证的数据。请在停车时操作手机。")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }
        .background(TraceAppearance.canvas)
        .safeAreaInset(edge: .bottom) {
            if hasPrimaryAction {
                primaryAction.padding(.horizontal, 20).padding(.vertical, 10)
                    .frame(maxWidth: 600).frame(maxWidth: .infinity)
                    .background(TraceAppearance.canvas)
            }
        }
        .navigationTitle(model.connectionOnly ? "车辆 BLE" : "实时速度专项")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !started else { return }; started = true
            model.begin(connectionOnly: connectionOnly)
        }
        .onDisappear { if !exportSheet && !shareSheet { model.leave() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && model.claimed { model.stop(reason: "background", message: "已离开前台，本轮数据保留。") }
        }
        .sheet(isPresented: $exportSheet) {
            if let url = model.exportURL { StudioFileExportSheet(url: url) { message in sheetMessage = message; exportSheet = false } }
        }
        .sheet(isPresented: $shareSheet) {
            if let url = model.exportURL { StudioArchiveShareSheet(url: url) { message in sheetMessage = message; shareSheet = false } }
        }
        .alert("重新授权车辆？", isPresented: $repairConfirm) {
            Button("取消", role: .cancel) {}
            Button("下一步") { model.retryPairing() }
        } message: { Text("可能使 NineBotPlay 或其他 App 已保存的车辆凭据失效。仅对你自己的车操作，并按仪表 P 键确认。") }
    }
    @ViewBuilder private var content: some View {
        if model.rideInProgress { livePanel(riding: true) }
        else { switch model.phase {
        case .idle: EmptyView()
        case .connecting, .pairing, .pressP: linkProgress
        case .saving:
            VStack(spacing: 8) {
                ProgressView(value: model.progress).tint(TraceAppearance.accent)
                Text(model.progress == 0 ? "等待原件保存" : model.progress < 0.67 ? "原件已保存" : "正在验证 ZIP")
                    .font(.footnote).foregroundStyle(.secondary)
            }.accessibilityLabel("文件保存进度")
        case .scanning, .choose:
            if !model.candidates.isEmpty {
                VStack(spacing: 8) {
                    Text("核对车辆名称后选择，避免连接附近其他车辆。") .font(.footnote).foregroundStyle(.secondary)
                    ForEach(model.candidates.sorted { $0.signal > $1.signal }) { item in
                        Button { model.select(item) } label: {
                            HStack { Image(systemName: "bicycle"); Text(item.name).lineLimit(2); Spacer(); Text("\(item.signal) dBm").font(.caption); Image(systemName: "chevron.right") }
                                .frame(minHeight: 48).padding(.horizontal, 12)
                        }.buttonStyle(.bordered)
                    }
                }
            }
            if model.phase == .choose { Button("重新搜索") { model.rescan() }.frame(minHeight: 44) }
        case .needsPairing:
            linkProgress
            Text("只为本车建立授权，可能影响其他车辆 App 的配对。确认后等待提示，再按车辆 P 键。")
                .font(.footnote).foregroundStyle(.secondary)

        case .ready:
            if model.connectionOnly {
                Text("车速读取已验证。保持停车，点下一步直接开始测速，不需要再次连接。") .font(.subheadline)

                Button("仅保存连接并退出") { model.stop(reason: "connectionVerified", message: "本机授权已保存。"); dismiss() }.font(.footnote).frame(minHeight: 44)
            } else {
                Text("保持车辆静止。接下来自动尝试读取频率，并同时记录手机传感器。会保留相对位移用于分析，不记录经纬度。") .font(.subheadline)

            }
            externalReferenceSetup
        case .preparingSensors:
            Text(model.sensorHint).font(.subheadline).multilineTextAlignment(.center)
            ProgressView(value: model.progress)
            Text("等待时间 · 非采集成功率").font(.caption).foregroundStyle(.secondary)
            signalRow("GPS", model.liveFeedback.gps)
            signalRow("IMU", model.liveFeedback.imu)
            Text("准备好后自动继续。首次使用请允许精确定位。") .font(.footnote).foregroundStyle(.secondary)
        case .sensorReview:
            Text(model.sensorHint).font(.subheadline)
            if model.sensorRetries < 1 { Button("继续采集已有数据") { model.acceptPartialSensors() }.frame(minHeight: 44) }
            if model.sensorHint.contains("未授权") || model.sensorHint.contains("精确位置") {
                Button("保存本轮并打开设置") {
                    model.stop(reason: "openSettings", message: "正在保存本轮证据，返回后重新测试。")
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }.frame(minHeight: 44)
            }
            Text("缺少的数据会明确标记，仍可导出，不会标为完整测速证据。") .font(.footnote).foregroundStyle(.secondary)
        case .benchmarking, .riding:
            livePanel(riding: model.phase == .riding)
        case .rideReady:
            if let rate = model.savedHz { Text("停车测试通过档位：\(rate) Hz（目标）").font(.headline) }
            if !model.benchmarkHint.isEmpty { Text(model.benchmarkHint).font(.footnote).foregroundStyle(.secondary) }
            Text("先固定手机并保持停车。点下一步后会检查传感器，出现“现在可以正常骑行”再开始。正常起步、匀速、减速即可，180秒自动保存，不用在行驶时操作。") .font(.subheadline)

            Button("只保存停车测试") { model.stop(reason: "stationaryOnly", message: "正在保存停车记录。") }.font(.footnote).frame(minHeight: 44)
        case .finished:
            if model.exportURL != nil {
                if !model.resultHint.isEmpty { Text(model.resultHint).font(.subheadline).multilineTextAlignment(.center) }
                if let counts = model.finalCounts {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(counts.scope).font(.caption).foregroundStyle(.secondary)
                        finalRow("原厂车速", counts.vehicle)
                        finalRow("GPS", counts.gps)
                        finalRow("IMU", counts.imu)
                        finalRow("车辆功率（可选）", counts.power)
                    }.padding(14).background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 16))
                }
                storageFeedback
                if let baseline = model.streamMetrics.lastFlushUptime {
                    Text(String(format: "诊断时间基准：设备启动后 %.3f 秒。导出包含本轮事件时间戳，用于分析连接和车速问题。", baseline))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                finalRow("原始加速度（落盘）", model.streamMetrics.durableCounts["RawAccelerometer"] ?? 0)
                finalRow("原始陀螺仪（落盘）", model.streamMetrics.durableCounts["RawGyroscope"] ?? 0)
                if model.reportIncomplete { Text("已保存，但部分数据不足以校准速度。可以先导出，必要时复测。") .font(.footnote).foregroundStyle(.orange) }

                Button("分享 ZIP") { model.verifyBeforeExport { shareSheet = true } }.disabled(model.checkingExport).frame(minHeight: 44)
                if model.offersRepair { Button("重新授权") { repairConfirm = true }.frame(minHeight: 44) }
                Button("再测一轮") { sheetMessage = ""; model.retry() }.disabled(model.claimed || model.checkingExport).frame(minHeight: 44)
            }
        case .failed:
            if !model.claimed && !model.needsExportRetry && !model.offersRepair && !model.recoveryWarning { Button("选择其他车辆") { model.chooseOther() }.frame(minHeight: 44) }
        } }
    }
    private var hasPrimaryAction: Bool {
        switch model.phase {
        case .needsPairing, .ready, .sensorReview, .rideReady, .finished: return true
        case .failed: return model.needsExportRetry || model.offersRepair || !model.claimed
        default: return false
        }
    }
    @ViewBuilder private var primaryAction: some View {
        switch model.phase {
        case .needsPairing: next("下一步 · 确认授权") { model.authorize() }
        case .ready:
            if model.connectionOnly { next("下一步 · 开始测速") { model.continueToSpeed() } }
            else { next("下一步 · 停车测试") { model.beginBenchmark() } }
        case .sensorReview:
            if model.sensorRetries < 1 { next("下一步 · 重新检查") { model.retrySensors() } }
            else { next("下一步 · 保留现有数据") { model.acceptPartialSensors() } }
        case .rideReady: next("下一步 · 骑行采集") { model.beginRide() }
        case .finished:
            if model.exportURL != nil {
                next(model.checkingExport ? "正在校验证据包…" : "下一步 · 存储到文件") { model.verifyBeforeExport { exportSheet = true } }.disabled(model.checkingExport)
            } else { next("完成") { dismiss() } }
        case .failed:
            if model.needsExportRetry { next("下一步 · 重试导出") { model.saveEvidence() } }
            else if model.offersRepair { next("下一步 · 重新授权") { repairConfirm = true } }
            else if !model.claimed { next(model.recoveryWarning ? "下一步 · 重试恢复" : "下一步 · 重试连接") { model.retry() } }
        default: EmptyView()
        }
    }
    private func next(_ label: String = "下一步", action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(label).font(.headline).frame(maxWidth: .infinity,minHeight: 50) }
            .buttonStyle(.borderedProminent).tint(TraceAppearance.accent)
            .accessibilityIdentifier("speed.next")
    }
    private var linkProgress: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("连接验证").font(.subheadline.weight(.medium)); Spacer(); Text("\(model.linkStep)/5").font(.caption.monospacedDigit()) }
            ProgressView(value: Double(model.linkStep), total: 5).tint(TraceAppearance.accent)
            ForEach(Array(["蓝牙连接", "车辆读写通道", "回包订阅", "车辆授权验证", "有效车速回包"].enumerated()), id: \.offset) { index, label in
                HStack(spacing: 8) {
                    Image(systemName: index < model.linkStep ? "checkmark.circle.fill" : index == model.linkStep ? "circle.dotted" : "circle")
                        .foregroundStyle(index < model.linkStep ? Color.green : Color.secondary)
                    Text(label).font(.caption)
                }
            }
        }.padding(14).background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 16))
    }
    private func livePanel(riding: Bool) -> some View {
        let live = model.liveFeedback
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(riding ? "剩余 \(model.rideSecondsLeft) 秒" : model.rateLabel).font(.headline.monospacedDigit())
                Spacer(minLength: 4)
                Text("\(Int((model.progress * 100).rounded(.down)))%").font(.caption.monospacedDigit())
            }
            ProgressView(value: model.progress).tint(TraceAppearance.accent).accessibilityLabel("时间进度，不代表采集成功")
            Text(riding ? "本次骑行有效样本 · 自动保存" : "本次停车测频有效样本").font(.caption).foregroundStyle(.secondary)
            if let speed = live.vehicle.lastValue, live.vehicle.state == .receiving {
                Text(String(format: "%.1f km/h", speed)).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                Text("原厂字段读数").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("— km/h").font(.system(size: 30, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
            }
            signalRow("原厂车速", live.vehicle)
            signalRow("GPS", live.gps)
            signalRow("融合运动", live.imu)
            signalRow("原始加速度", model.rawAccelerometer)
            signalRow("原始陀螺仪", model.rawGyroscope)
            storageFeedback
            if riding && !model.motionGuidance.isEmpty { Text(model.motionGuidance).font(.subheadline).foregroundStyle(TraceAppearance.accent) }
            if model.phoneOnlyRide { Text("原厂车速中断 · GPS / IMU 继续采集").font(.footnote).foregroundStyle(.orange) }
            else if model.phase == .connecting && riding { Text("车辆正在自动重连，手机采集不中断。").font(.footnote).foregroundStyle(.orange) }
            HStack(spacing: 8) {
                Text("请求 \(live.requests) · 超时 \(live.timeouts)")
                Spacer(minLength: 4)
                if let ms = live.lastLatencyMS { Text(String(format: "最近 RTT %.0f ms", ms)) }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if live.integrityErrors > 0 { Text("异常回包 \(live.integrityErrors) 次，已记录").font(.caption).foregroundStyle(.orange) }
            if !riding {
                DisclosureGroup("采集详情") {
                    signalRow("功率（可选）", live.power)
                    signalRow("气压高度（可选）", model.barometer)
                    Text("辅助字段已收到 \(model.auxiliaryValues.count) 项；未应答项目单独标记。").font(.caption).foregroundStyle(.secondary)
                    if wheel.configured { Text(wheel.status).font(.caption).foregroundStyle(.secondary) }
                    Text("原厂车速 \(live.vehicle.rawCount) 条 · GPS \(live.gps.rawCount) 条 · IMU \(live.imu.rawCount) 条原始记录").font(.caption).foregroundStyle(.secondary)
                }.font(.caption)
            }
            if riding { Text("手机震动会影响 IMU，骑行中只显示实时反馈，结束后再震动。无需操作手机。") .font(.caption).foregroundStyle(.secondary) }
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 18))
    }
    private var storageFeedback: some View {
        let m = model.streamMetrics
        return VStack(alignment: .leading, spacing: 5) {
            Text("已落盘 \(m.durable) 条 · 待写入 \(m.pending) 条")
                .font(.caption.monospacedDigit()).accessibilityIdentifier("speed.durable-count")
            Text(String(format: "原始流 %.1f MB · 每秒同步保存", Double(m.bytes)/1_048_576))
                .font(.caption).foregroundStyle(.secondary)
            if m.errors > 0 || m.dropped > 0 {
                Text("写入异常 \(m.errors) 次 · 未入队 \(m.dropped) 条；已记录到导出报告。")
                    .font(.caption).foregroundStyle(.orange)
            } else if m.accepted > 0 && m.durable == 0 {
                Text("已收到样本，正在等待首次落盘确认。").font(.caption).foregroundStyle(.orange)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var externalReferenceSetup: some View {
        DisclosureGroup("可选：外部轮速参考") {
            VStack(alignment: .leading, spacing: 10) {
                Text("有标准 CSC 车轮传感器时可作独立参考。不配置也能完成全部手机与车辆采集。")
                    .font(.footnote).foregroundStyle(.secondary)
                if !wheel.selectedName.isEmpty { Text(wheel.selectedName).font(.subheadline) }
                Text(wheel.status).font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("实测轮周长（毫米）", text: $wheel.circumferenceText).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                    Button("保存") { wheel.saveCircumference() }.frame(minHeight: 44)
                }
                Button(wheel.isScanning ? "正在搜索…" : "选择轮速传感器") { wheel.scan() }.disabled(wheel.isScanning).frame(minHeight: 44)
                ForEach(wheel.candidates) { item in
                    Button(item.name) { wheel.select(item) }.frame(minHeight: 44)
                }
                if wheel.configured { Button("清除参考设备", role: .destructive) { wheel.forget() }.frame(minHeight: 44) }
                Text("首次选好后自动采集；周长未填写时保留轮转原始值，不换算为车速。轮胎误差与打滑仍会影响结果。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.top, 8)
        }
    }
    private func finalRow(_ label: String, _ count: Int) -> some View {
        HStack {
            Text(label).font(.subheadline)
            Spacer(minLength: 4)
            Text(count > 0 ? "\(count) 条有效" : "未采到有效数据").font(.caption.monospacedDigit())
                .foregroundStyle(count > 0 ? Color.primary : Color.orange)
        }
    }
    private func signalRow(_ label: String, _ signal: SpeedLiveSignal) -> some View {
        let title: String
        let symbol: String
        let tint: Color
        switch signal.state {
        case .waiting: title = "等待样本"; symbol = "clock"; tint = .secondary
        case .receiving: title = "收到有效数据"; symbol = "checkmark.circle.fill"; tint = .green
        case .stale: title = signal.rawCount == 0 ? "尚未收到" : "暂时断档"; symbol = "exclamationmark.circle"; tint = .orange
        case .poorQuality: title = "收到但质量不足"; symbol = "exclamationmark.triangle"; tint = .orange
        case .paused: title = "未在采集"; symbol = "pause.circle"; tint = .secondary
        case .unavailable: title = "暂不可用"; symbol = "exclamationmark.circle"; tint = .orange
        }
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.subheadline.weight(.medium))
                Text(title).font(.caption).foregroundStyle(tint)
                if signal.omitted > 0 { Text("未保存 \(signal.omitted) 条").font(.caption).foregroundStyle(.orange) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(signal.validCount) 条有效").font(.subheadline.monospacedDigit())
                if let hz = signal.recentHz { Text(String(format: "%.1f Hz · 近5秒", hz)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                else { Text("原始 \(signal.rawCount) 条").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }.accessibilityElement(children: .combine)
    }
}
