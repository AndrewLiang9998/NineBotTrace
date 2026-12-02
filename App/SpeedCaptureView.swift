import SwiftUI
import UIKit

// One guided journey; no raw packet or register choices in the main interface.
@MainActor
struct SpeedCaptureView: View {
    let connectionOnly: Bool
    let preferDraft: Bool
    @ObservedObject private var model = SpeedVehicleConnection.shared
    @ObservedObject private var wheel = SpeedReferenceCollector.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = false
    @State private var autoPrepareRequested: Bool
    @State private var showLiveDetails = false
    @State private var showConnectionDetails = false
    @State private var endRideConfirm = false
    @State private var resumeOnForeground = false
    @State private var exportSheet = false
    @State private var shareSheet = false
    @State private var sheetMessage = ""
    @State private var repairConfirm = false
    @State private var resumeDraftConfirm = false
    @State private var physicalSerialPrompt = false
    @State private var physicalSerialText = ""
    @State private var physicalSerialCandidate: SpeedVehicleConnection.Candidate?
    @State private var cleanupConfirm = false
    @State private var cleanupAll = false
    @State private var cleanupVehicleID: UUID?
    @State private var cleanupVehicleName = ""
    init(connectionOnly: Bool, preferDraft: Bool = false, autoPrepare: Bool = false) {
        self.connectionOnly = connectionOnly; self.preferDraft = preferDraft
        _autoPrepareRequested = State(initialValue: autoPrepare && !connectionOnly)
    }
    private var automaticPreparationKey: String {
        [String(autoPrepareRequested), String(started), String(scenePhase == .active), String(describing: model.phase), String(model.captureReady), String(model.telemetryReady), String(model.sessionAuthenticated), String(model.clearingCredentials), String(model.claimed), String(model.rideInProgress)].joined(separator: "|")
    }
    private func prepareAutomatically() {
        guard !Task.isCancelled, model.claimed, !model.rideInProgress, TraceAutoFlowPolicy.prepareSpeed(requested: autoPrepareRequested && started, foreground: scenePhase == .active, ready: model.phase == .ready, connectionOnly: model.connectionOnly, authenticated: model.sessionAuthenticated, telemetry: model.telemetryReady, storage: model.captureReady, blocked: model.clearingCredentials || model.diagnosticWithoutRaw) else { return }
        autoPrepareRequested = false; model.beginBenchmark()
    }

    private var title: String {
        if model.clearingCredentials { return model.phase == .failed ? "清理尚未完成" : "正在清理本机连接" }
        if model.rideInProgress { return "正在采集" }
        switch model.phase {
        case .idle, .scanning: return "查找车辆"
        case .choose: return model.profileConfirmationNeeded ? "确认车型" : "选择你的车辆"
        case .connecting: return "连接车辆"
        case .needsPairing: return "车辆授权"
        case .pairing: return "等待授权"
        case .pressP: return "按下 P 键"
        case .ready: return model.diagnosticWithoutRaw ? "连接已验证 · 存储不可用" : model.connectionOnly ? "连接成功" : "停车准备"
        case .preparingSensors: return "检查采集环境"
        case .sensorReview: return "需要检查传感器"
        case .benchmarking: return "自动测速测试"
        case .rideReady: return "准备骑行测试"
        case .riding: return "正在采集"
        case .saving: return "保存证据"
        case .finished: return model.preRideFailure ? "测试未开始" : model.exportURL == nil ? "已完成" : (model.reportIncomplete ? "证据已保存 · 部分待复核" : "证据包已就绪")
        case .failed: return "需要处理"
        }
    }
    private var symbol: String {
        if model.rideInProgress { return "speedometer" }
        switch model.phase {
        case .ready: return model.sessionAuthenticated && model.telemetryReady ? "checkmark.circle.fill" : "clock"
        case .finished: return model.preRideFailure || model.reportIncomplete ? "exclamationmark.circle" : model.exportURL == nil ? "checkmark.circle" : "checkmark.circle.fill"
        case .needsPairing, .pairing, .pressP: return "lock.shield"
        case .preparingSensors, .sensorReview, .benchmarking, .rideReady, .riding: return "speedometer"
        case .saving: return "archivebox"
        case .failed: return "exclamationmark.circle"
        default: return "antenna.radiowaves.left.and.right"
        }
    }
    private var compactHeader: Bool { model.rideInProgress || model.phase == .benchmarking || model.phase == .preparingSensors || model.phase == .saving }
    private var warningHeader: Bool { model.phase == .failed || (model.phase == .finished && (model.reportIncomplete || model.preRideFailure)) }
    private var running: Bool { [.scanning,.connecting,.pairing,.preparingSensors,.benchmarking,.riding,.saving].contains(model.phase) }
    private var stepIndex: Int { model.guidanceStep }
    private var isLinking: Bool { [.scanning, .connecting, .pairing, .pressP].contains(model.phase) && !model.rideInProgress }
    private var guidance: String {
        if model.clearingCredentials || model.phase == .failed || model.phase == .finished { return model.status }
        if model.rideInProgress { return model.phoneOnlyRide ? "原厂车速中断，手机数据继续保存。" : model.phase == .connecting ? "车辆正在重连，无需操作。" : model.status }
        switch model.phase {
        case .idle, .scanning: return "停车通电，保持手机靠近车辆。"
        case .choose: return model.profileConfirmationNeeded ? "只确认你自己的车辆。" : "选择自己的车辆。"
        case .connecting: return model.status
        case .needsPairing: return model.status
        case .pairing: return "等待车辆回应，无需反复操作。"
        case .pressP: return "短按一次车辆 P 键，然后等待。"
        case .ready: return model.diagnosticWithoutRaw ? "先释放空间，再开始采集。" : "保持停车，准备下一步。"
        case .preparingSensors: return "检查手机传感器，请保持静止。"
        case .sensorReview: return "按下方提示处理，缺少的数据会标记。"
        case .benchmarking: return "保持停车，自动测试连续回包和稳定读取频率。"
        case .rideReady: return "固定手机，等到出发提示再骑行。"
        case .riding: return "正常骑行，无需操作手机。"
        case .saving: return model.status
        case .finished, .failed: return model.status
        }
    }
    var body: some View {
        capturePage
        .task {
            guard !started else { return }; started = true
            model.begin(connectionOnly: connectionOnly, resumeRecovered: SpeedVehicleConnection.hasRememberedVehicle, preferDraft: preferDraft)
        }
        .task(id: automaticPreparationKey) { prepareAutomatically() }
        .onDisappear { autoPrepareRequested = false; if !exportSheet && !shareSheet { resumeOnForeground = false; model.leave() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && model.claimed {
                autoPrepareRequested = false
                // Never restart a recording or a pairing consent dialog on return.
                resumeOnForeground = model.canResumeRememberedConnection && (model.phase == .ready || ([.scanning,.connecting].contains(model.phase) && model.guidanceStep == 1))
                model.stop(reason: "background", message: "已离开前台，本轮数据保留。")
            } else if phase == .active { model.retryAutomaticRadioIfReady(); resumeIfReady() }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .riding { showLiveDetails = false }
            resumeIfReady()
        }
        .onChange(of: model.claimed) { _, _ in resumeIfReady() }
        .sheet(isPresented: $exportSheet) {
            if let url = model.exportURL { StudioFileExportSheet(url: url) { message in sheetMessage = message; exportSheet = false } }
        }
        .sheet(isPresented: $shareSheet) {
            if let url = model.exportURL { StudioArchiveShareSheet(url: url) { message in sheetMessage = message; shareSheet = false } }
        }
        .alert("已经安全停车？", isPresented: $endRideConfirm) {
            Button("继续采集", role: .cancel) {}
            Button("结束并保存") { if model.rideInProgress { model.stop() } }
        } message: { Text("请确认车辆已停稳。已有数据会保留。") }
        .alert("核对车身序列号", isPresented: $physicalSerialPrompt) {
            TextField("车身上的实际序列号", text: $physicalSerialText).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("取消", role: .cancel) { physicalSerialText = ""; physicalSerialCandidate = nil }
            Button("核对并连接") {
                if let item = physicalSerialCandidate { model.selectWithPhysicalSerial(item, serialText: physicalSerialText) }
                physicalSerialText = ""; physicalSerialCandidate = nil
            }
        } message: { Text("仅填写你自己车辆车身上的序列号，不使用陌生设备返回的身份。仍须通过 PRE、车主授权及正式认证。") }
        .alert("继续未完成授权？", isPresented: $resumeDraftConfirm) {
            Button("取消", role: .cancel) {}
            Button("继续同一份授权") { model.retryPendingAuthorization() }
        } message: { Text("请停车并确认这是你的车。继续本机保存的同一候选；只有仪表明确提示时才短按 P 键。其他 App 的绑定可能受影响。") }
        .alert("更换车辆授权？", isPresented: $repairConfirm) {
            Button("取消", role: .cancel) {}
            Button("下一步") { model.retryPairing() }
        } message: { Text("仅对你自己的车操作。新候选将在再次确认时生成，只有成功认证才替换本机已确认凭据。仅在车辆明确提示时按 P 键。新授权可能影响其他 App 绑定。") }
        .confirmationDialog(cleanupAll ? "清除 Trace 的全部车辆凭据？" : "清除此车辆的本机凭据？", isPresented: $cleanupConfirm, titleVisibility: .visible) {
            Button(cleanupAll ? "清除全部车辆凭据" : "清除此车辆凭据", role: .destructive) {
                if cleanupAll { model.clearAllLocalCredentials() }
                else if let id = cleanupVehicleID { model.clearLocalCredentials(for: id) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(cleanupAll ? "会先结束连接并保存已有记录，再删除 Trace 保存的全部车辆授权。采集文件与其他 App 的凭据保留；下次连接需重新授权。" : "车辆：\(cleanupVehicleName)。会先结束连接并保存已有记录，再删除这辆车在 Trace 的本机授权。采集文件保留；下次连接需重新授权。")
        }
    }
    private var capturePage: some View {
        ScrollView {
            VStack(spacing: 16) {
                stepProgress
                captureHeader
                content
                credentialManagement
                captureNotices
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
        .safeAreaInset(edge: .top) {
            if model.deferredRecoveryCount > 0 { Text("部分旧记录暂不可恢复，原件保留，不影响新连接。").font(.caption).foregroundStyle(.secondary).padding(6) }
            if model.quarantinedRecoveryCount > 0 {
                Text("有 \(model.quarantinedRecoveryCount) 份旧恢复记录待人工核对，原件保留。")
                    .font(.caption).foregroundStyle(.secondary).padding(6)
            }
        }
        .navigationTitle(model.connectionOnly ? "连接车辆" : "车速采集")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.rideInProgress || model.phase == .saving)
    }

    @ViewBuilder
    private var stepProgress: some View {
        if !model.connectionOnly {
            HStack(spacing: 6) {
                ForEach(Array(["连接", "停车", "骑行", "导出"].enumerated()), id: \.offset) { index, label in
                    VStack(spacing: 5) {
                        Capsule().fill(index+1 <= stepIndex ? TraceAppearance.accent : Color.secondary.opacity(0.18)).frame(height: 4)
                        Text(label).font(.caption.weight(index+1 == stepIndex ? .semibold : .regular)).foregroundStyle(index+1 == stepIndex ? TraceAppearance.accent : Color.secondary)
                    }.frame(maxWidth: .infinity)
                }
            }.animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: stepIndex).accessibilityElement(children: .ignore).accessibilityLabel("第 \(stepIndex) 步，共四步").accessibilityIdentifier("speed.steps")
        }
    }

    private var captureHeader: some View {
        VStack(spacing: 14) {
            TraceMotionOrb(symbol: symbol, tint: warningHeader || model.diagnosticWithoutRaw ? .orange : symbol == "checkmark.circle.fill" ? .green : TraceAppearance.accent,
                side: compactHeader ? 52 : 100, active: isLinking && !reduceMotion)
            // Do not animate the entire capture view or the live vehicle speed.
            Text(title).font(.title2.bold()).multilineTextAlignment(.center).contentTransition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: title).accessibilityAddTraits(.isHeader).accessibilityIdentifier("speed.title")
            Text(guidance).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("speed.guidance")
            if !model.vehicleName.isEmpty { Text(model.vehicleName).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2) }
            if running && !model.rideInProgress && model.phase != .benchmarking && model.phase != .preparingSensors && model.phase != .saving { ProgressView().accessibilityLabel("处理中") }
        }.frame(maxWidth: .infinity).padding(compactHeader ? 10 : 18)
            .background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder
    private var captureNotices: some View {
        if model.radioReleasePending { Text("系统蓝牙尚未释放，仍会尝试保存证据；停车后再开始新一轮。") .font(.footnote).foregroundStyle(.orange) }
        if model.checkpointWarning { Text("中途保存或清理恢复副本暂未成功。本轮原始数据仍会尝试完整保存。") .font(.footnote).foregroundStyle(.orange) }
        if !sheetMessage.isEmpty { Text(sheetMessage).font(.footnote).foregroundStyle(.secondary) }
        if model.claimed && !model.radioReleasePending && model.phase != .saving && model.phase != .finished {
            Button(model.rideInProgress ? "停车后结束本轮" : "结束本轮") {
                if model.rideInProgress { endRideConfirm = true } else { model.stop() }
            }.font(.subheadline).frame(minHeight: 44).foregroundStyle(.secondary).disabled(model.clearingCredentials).accessibilityIdentifier("speed.end")
        }
        Text("请在停车时操作手机。骑行期间保持前台。")
            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }

    private func resumeIfReady() {
        guard resumeOnForeground, scenePhase == .active, !model.claimed,
              model.phase == .finished || model.phase == .failed else { return }
        // A save/ZIP failure remains recoverable through the explicit retry action.
        guard !model.offersResumeDraft, !model.originalNeedsSaving, !model.recoveryWarning, model.canResumeRememberedConnection else { resumeOnForeground = false; return }
        resumeOnForeground = false
        model.begin(connectionOnly: connectionOnly, resumeRecovered: true)
    }
    @ViewBuilder private var content: some View {
        if model.rideInProgress { livePanel(riding: true) }
        else { switch model.phase {
        case .idle: EmptyView()
        case .connecting: linkProgress
        case .pairing, .pressP: pairingContent
        case .saving: savingContent
        case .scanning, .choose: vehicleSelectionContent
        case .needsPairing: authorizationContent
        case .ready: readyContent
        case .preparingSensors: sensorPreparationContent
        case .sensorReview: sensorReviewContent
        case .benchmarking, .riding:
            livePanel(riding: model.phase == .riding)
        case .rideReady: rideReadyContent
        case .finished: finishedContent
        case .failed: failedContent
        } }
    }

    @ViewBuilder private var pairingContent: some View {
        linkProgress
        VStack(spacing: 8) {
            Text(model.phase == .pressP ? "请短按车上 P 键" : "等待车机授权回应").font(.headline)
            Text("剩余 \(model.pairingSecondsLeft) 秒").font(.caption.monospacedDigit())
            ProgressView(value: Double(max(0,model.pairingSecondsLeft)), total: model.phase == .pressP ? SpeedPairingWaitPolicy.confirmationWindow : SpeedPairingWaitPolicy.replyWindow).tint(TraceAppearance.accent)
            Text(model.phase == .pressP ? "按下后松开，等待自动验证。" : "授权请求会自动重试，无需反复点击。") .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var savingContent: some View {
        VStack(spacing: 8) {
            TraceProgressRail(value: model.progress, label: "文件保存进度")
            Text(model.progress == 0 ? "等待原件保存" : model.progress < 0.67 ? "原件已保存" : "正在验证 ZIP")
                .font(.footnote).foregroundStyle(.secondary)
        }.accessibilityLabel("文件保存进度")
    }

    @ViewBuilder private var vehicleSelectionContent: some View {
        if model.profileConfirmationNeeded {
            Button("确认所选车辆是 MMAX2") { model.confirmMMAX2Profile() }.frame(minHeight: 44).buttonStyle(.borderedProminent).accessibilityIdentifier("speed.confirmProfile")
            Button("其他车型 · 保存发现记录") { model.stop(reason:"unsupportedModel",message:"已保存发现记录。") }.frame(minHeight: 44)
        } else if !model.candidates.isEmpty {
            VStack(spacing: 8) {
                Text("核对车辆名称或序列号。系统已连接的车辆也需要通过身份验证，不确定就不要连接。") .font(.footnote).foregroundStyle(.secondary)
                ForEach(model.candidates.sorted { $0.signal > $1.signal }) { item in
                    Button { model.select(item) } label: {
                        HStack { Image(systemName: "bicycle"); Text(item.name).lineLimit(2); Spacer(); Text(item.signal == 0 ? "系统已连接" : "\(item.signal) dBm").font(.caption); Image(systemName: "chevron.right") }
                            .frame(minHeight: 48).padding(.horizontal, 12)
                    }.buttonStyle(.bordered)
                    if item.signal == 0 && item.serialHint == nil {
                        Button("蓝牙名称不一致？核对车身序列号") {
                            physicalSerialCandidate = item; physicalSerialText = ""; physicalSerialPrompt = true
                        }.font(.footnote).frame(minHeight: 44)
                    }
                }
            }
        }
        if model.phase == .choose && !model.profileConfirmationNeeded { Button("重新搜索") { model.rescan() }.frame(minHeight: 44) }
    }

    @ViewBuilder private var authorizationContent: some View {
        linkProgress
        Text("只为本车建立授权，可能影响其他车辆 App 的配对。确认后等待提示，再按车辆 P 键。")
            .font(.footnote).foregroundStyle(.secondary)

    }

    @ViewBuilder private var readyContent: some View {
        readinessPanel
        if model.connectionOnly {
            if model.diagnosticWithoutRaw {
                Text("车辆与原厂车速已验证，但原始采集文件不可用。请先释放存储空间，再新建测速任务。") .font(.subheadline).foregroundStyle(.orange)
            } else {
                Text("车速读取已验证。保持停车，点下一步直接开始测速，不需要再次连接。") .font(.subheadline)
            }

            Button("仅保存连接") { model.stop(reason: "connectionVerified", message: "本机授权已保存。") }.font(.footnote).frame(minHeight: 44).disabled(model.clearingCredentials)
        } else {
            Text("保持车辆静止，系统会自动选择稳定频率。无需填写参数。") .font(.subheadline)

        }
        if !model.diagnosticWithoutRaw { externalReferenceSetup.disabled(model.clearingCredentials) }
    }

    @ViewBuilder private var sensorPreparationContent: some View {
        Text(model.sensorHint).font(.subheadline).multilineTextAlignment(.center)
        ProgressView(value: model.progress)
        Text("等待时间 · 非采集成功率").font(.caption).foregroundStyle(.secondary)
        compactSignalRow("GPS 对照", model.liveFeedback.gps)
        compactSignalRow("运动传感器", model.liveFeedback.imu)
        Text("首次使用请允许精确定位。准备完成后自动继续；GPS 对照质量仍需复核。") .font(.footnote).foregroundStyle(.secondary)
    }

    @ViewBuilder private var sensorReviewContent: some View {
        Text(model.sensorHint).font(.subheadline)
        if model.sensorRetries < 1 { Button("继续采集已有数据") { model.acceptPartialSensors() }.frame(minHeight: 44) }
        if model.sensorHint.contains("未授权") || model.sensorHint.contains("精确位置") {
            Button("保存本轮并打开设置") {
                model.stop(reason: "openSettings", message: "正在保存本轮证据，返回后重新测试。")
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }.frame(minHeight: 44)
        }
        Text("可继续保留部分记录。缺少合格 GPS 对照时，不会补造车速或标定结果。") .font(.footnote).foregroundStyle(.secondary)
    }

    @ViewBuilder private var rideReadyContent: some View {
        TraceUXGuide(title: "停车测试完成", detail: "已自动选择稳定读取档位；不代表车机内部刷新率。", symbol: "checkmark.circle.fill", tint: .green)
        DisclosureGroup("测频详情") {
            if let rate = model.savedHz { Text("停车测试通过档位：\(rate) Hz（目标）").font(.subheadline) }
            if !model.benchmarkHint.isEmpty { Text(model.benchmarkHint).font(.footnote).foregroundStyle(.secondary) }
        }
        DisclosureGroup("采集设置 · \(model.selectedRideDuration / 60) 分钟") {
            Text("采集时长").font(.headline)
            ForEach(SpeedRunPolicy.rideDurations, id: \.self) { seconds in
                Button { model.selectRideDuration(seconds) } label: {
                    HStack {
                        Text("\(seconds / 60) 分钟" + (seconds == 180 ? " · 默认" : ""))
                            .font(.subheadline.weight(.medium))
                        Spacer(minLength: 8)
                        Image(systemName: model.selectedRideDuration == seconds ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(model.selectedRideDuration == seconds ? TraceAppearance.accent : Color.secondary).accessibilityHidden(true)
                    }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(model.selectedRideDuration == seconds ? AccessibilityTraits.isSelected : [])
                    .accessibilityIdentifier("speed.duration.\(seconds)")
            }
        }.padding(14).background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 16))
        if model.selectedRideDuration > 180 {
            Text("长时采集按段保存原始记录。单次上限 1 GiB，剩余空间或写入速度不足时会提前结束。摘要只保留部分样本，完整数据可导出分析。").font(.footnote)
        }
        Text("固定手机，等出发提示。正常停车、缓慢加减速和稳速即可。骑行中保持前台，不操作手机。") .font(.subheadline)

        Button("只保存停车测试") { model.stop(reason: "stationaryOnly", message: "正在保存停车记录。") }.font(.footnote).frame(minHeight: 44)
    }

    @ViewBuilder private var finishedContent: some View {
        if model.exportURL != nil {
            if !model.resultHint.isEmpty { Text(model.resultHint).font(.subheadline).multilineTextAlignment(.center) }
            if !model.preRideFailure, let counts = model.finalCounts {
                VStack(alignment: .leading, spacing: 9) {
                    Text(counts.scope).font(.caption).foregroundStyle(.secondary)
                    finalRow("原厂车速", counts.vehicle)
                    finalRow("GPS", counts.gps)
                    finalRow("IMU", counts.imu)
                    finalRow("车辆功率（可选）", counts.power)
                }.padding(14).background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 16))
            }
            if !model.preRideFailure {
            DisclosureGroup("保存详情") {
            storageFeedback
            if let baseline = model.streamMetrics.lastFlushUptime {
                Text(String(format: "诊断时间基准：设备启动后 %.3f 秒。导出包含本轮事件时间戳，用于分析连接和车速问题。", baseline))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            finalRow("原始加速度（落盘）", model.streamMetrics.durableCounts["RawAccelerometer"] ?? 0)
            finalRow("原始陀螺仪（落盘）", model.streamMetrics.durableCounts["RawGyroscope"] ?? 0)
            }.font(.subheadline)
            if model.reportIncomplete { Text("证据已保存，部分记录待复核。请导出完整 ZIP，不要仅使用本机摘要。") .font(.footnote).foregroundStyle(.orange) }

            }
            if model.preRideFailure { Text("未完成连接或停车准备。无需先导出，直接重试即可；原件已保留。").font(.footnote).foregroundStyle(.orange)
                Button("存储故障诊断") { model.verifyBeforeExport { exportSheet = true } }.disabled(model.checkingExport).frame(minHeight:44)
            }
            Text("保存成功不代表绝对速度已校准。电脑会核对原始报文、时钟和稳速对照；无充分证据时不输出精度或延迟结论。").font(.footnote).foregroundStyle(.secondary)
            Text("原始测速 ZIP 含采集时间和连接记录；有定位样本时还含相对轨迹，记录也可能带有车型标识。请选择可信的保存位置或接收方。").font(.footnote).foregroundStyle(.secondary)
            if let summary = model.publicDiagnosticJSON {
                ShareLink(item: summary) { Label("分享脱敏故障摘要", systemImage: "doc.text") }.frame(minHeight: 44)
                Text("摘要只含阶段计数、结果分类和数据覆盖，不含车辆身份、时间戳、路线或原始报文。") .font(.footnote).foregroundStyle(.secondary)
            }
            Button("分享原始 ZIP（私下）") { model.verifyBeforeExport { shareSheet = true } }.disabled(model.checkingExport).frame(minHeight: 44)
            if let summary = model.lastConnectionSummary { Text(summary).font(.footnote).foregroundStyle(.secondary) }
            if model.identityRecoveryNeeded {
                Text("请核对车身序列号和系统蓝牙名称后重新搜索，不会跳过身份校验。").font(.footnote)
                Button("重新搜索并选择车辆") { model.chooseOther() }.frame(minHeight: 44)
            }
            if model.offersRepair { recoveryActions }
            if !model.preRideFailure && !model.offersResumeDraft { Button("再测一轮") { sheetMessage = ""; model.retry() }.disabled(model.claimed || model.checkingExport).frame(minHeight: 44) }
        }
    }

    @ViewBuilder private var failedContent: some View {
        if model.needsExportRetry && !model.originalNeedsSaving && !model.claimed {
            Button("开始新的车辆连接") { model.retry() }.buttonStyle(.bordered).frame(minHeight: 44)
            Text("原始数据已保存，可在记录中重新生成 ZIP。").font(.footnote)
        }
        if let summary = model.lastConnectionSummary { Text(summary).font(.footnote).foregroundStyle(.secondary) }
        if let report = model.publicDiagnosticJSON { ShareLink(item: report) { Label("分享脱敏故障摘要",systemImage:"doc.text") }.frame(minHeight:44) }
        if model.identityRecoveryNeeded {
            Text("请核对车身序列号、系统蓝牙名称和当前车辆，重新搜索。不会跳过身份校验。").font(.footnote)
            Button("重新搜索并选择车辆") { model.chooseOther() }.frame(minHeight: 44)
        }
        if model.offersRepair { recoveryActions }
        if !model.claimed && !model.needsExportRetry && !model.offersRepair && !model.recoveryWarning { Button("选择其他车辆") { model.chooseOther() }.frame(minHeight: 44) }
    }

    @ViewBuilder private var recoveryActions: some View {
        let primaryRetriesSavedAuthorization = !(model.prefersRepair && model.offersResumeDraft)
            && ((model.phase == .failed && !model.needsExportRetry) || (model.phase == .finished && model.preRideFailure && model.exportURL != nil))
        if !primaryRetriesSavedAuthorization && !model.needsExportRetry {
            Button("仅重试已保存凭据（不写入新授权）") { model.retry() }.frame(minHeight: 44)
        }
        if model.offersResumeDraft && !model.prefersRepair {
            Button("继续未完成授权（停车后）") { resumeDraftConfirm = true }.frame(minHeight: 44)
        }
        Button("更换授权（停车后）") { repairConfirm = true }.frame(minHeight: 44)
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
        case .needsPairing: next(model.isResumeDraftDecision ? "确认继续同一份授权" : model.isReplacementDecision ? "确认更换授权" : "确认车辆归我所有 · 开始授权") { model.authorize() }
        case .ready:
            if model.diagnosticWithoutRaw { next("结束连接诊断") { model.stop(reason:"connectionVerified",message:"连接已验证；原始记录不完整。") } }
            else if model.connectionOnly { next("停车后 · 开始自动测速") { autoPrepareRequested = false; model.continueToSpeed() }.disabled(model.clearingCredentials || !model.captureReady || !model.telemetryReady) }
            else { next("下一步 · 停车测试") { model.beginBenchmark() }.disabled(model.clearingCredentials || !model.captureReady || !model.telemetryReady) }
        case .sensorReview:
            if model.sensorRetries < 1 { next("下一步 · 重新检查") { model.retrySensors() } }
            else { next("下一步 · 保留现有数据") { model.acceptPartialSensors() } }
        case .rideReady: next("下一步 · 骑行采集") { model.beginRide() }.disabled(!model.captureReady || !model.telemetryReady || model.savedHz == nil || model.clearingCredentials)
        case .finished:
            if model.prefersRepair && model.offersResumeDraft {
                next("继续未完成授权") { resumeDraftConfirm = true }
            } else if model.preRideFailure && model.exportURL != nil {
                next(model.claimed ? "等待蓝牙释放…" : "下一步 · 重新连接") { sheetMessage = ""; model.retry() }.disabled(model.claimed || model.checkingExport || model.clearingCredentials)
            } else if model.exportURL != nil {
                next(model.checkingExport ? "正在校验证据包…" : "下一步 · 存储到文件") { model.verifyBeforeExport { exportSheet = true } }.disabled(model.checkingExport)
            } else if model.clearingCredentials { next("等待蓝牙连接结束…") {}.disabled(true) }
            else if model.credentialsCleared { next("下一步 · 重新连接") { model.retry() } }
            else { next("完成") { dismiss() } }
        case .failed:
            if model.needsExportRetry { next("下一步 · 重试导出") { model.saveEvidence() } }
            else if model.prefersRepair && model.offersResumeDraft { next("继续未完成授权") { resumeDraftConfirm = true } }
            else if model.offersRepair { next("下一步 · 重试原授权") { model.retry() } }
            else if !model.claimed { next(model.recoveryWarning ? "下一步 · 重试恢复" : "下一步 · 重试连接") { model.retry() } }
        default: EmptyView()
        }
    }
    private func next(_ label: String = "下一步", action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(label).font(.headline).frame(maxWidth: .infinity,minHeight: 50) }
            .buttonStyle(TracePressStyle(primary: true))
            .accessibilityIdentifier("speed.next")
    }
    private var linkProgress: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("连接验证").font(.subheadline.weight(.medium)); Spacer(); Text("\(model.linkStep)/5").font(.caption.monospacedDigit()) }
            TraceProgressRail(value: Double(model.linkStep), total: 5, label: "已验证连接阶段")
            HStack(spacing: 6) {
                ForEach(0..<5, id: \.self) { index in
                    TraceStateIcon(symbol: index < model.linkStep ? "checkmark.circle.fill" : index == model.linkStep ? "circle.dotted" : "circle",
                        tint: index < model.linkStep ? .green : index == model.linkStep ? TraceAppearance.accent : .secondary,
                        token: index < model.linkStep ? 1 : 0)
                        .frame(maxWidth: .infinity)
                }
            }.accessibilityHidden(true)
            DisclosureGroup("连接详情", isExpanded: $showConnectionDetails) {
                ForEach(Array(["蓝牙连接", "车辆读写通道", "回包订阅", "车辆授权验证", "有效车速回包"].enumerated()), id: \.offset) { index, label in
                    HStack(spacing: 8) {
                        Image(systemName: index < model.linkStep ? "checkmark.circle.fill" : index == model.linkStep ? "circle.dotted" : "circle")
                            .foregroundStyle(index < model.linkStep ? Color.green : Color.secondary)
                        Text(label).font(.caption)
                    }
                }
            }.font(.subheadline)
        }.padding(14).background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 16))
    }
    private var readinessPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.telemetryReady, let speed = model.latestSpeed, speed.isFinite {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(format: "%.1f", speed)).font(.system(.largeTitle, design: .rounded).weight(.bold)).monospacedDigit()
                    Text("km/h").font(.subheadline).foregroundStyle(.secondary)
                }.accessibilityLabel("停车验证的原厂车速")
            }
            readinessRow("车辆认证", model.sessionAuthenticated)
            readinessRow("长期授权复用", model.durableAuthorizationVerified)
            readinessRow("原厂车速", model.telemetryReady)
            readinessRow("采集就绪", model.captureReady)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 16))
    }
    private func readinessRow(_ name: String, _ verified: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            TraceStateIcon(symbol: verified ? "checkmark.circle.fill" : "clock", tint: verified ? .green : .secondary, token: verified ? 1 : 0)
            Text(name).font(.subheadline)
            Spacer(minLength: 8)
            Text(verified ? "已验证" : "待验证").font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }
    private func livePanel(riding: Bool) -> some View {
        let live = model.liveFeedback
        return VStack(alignment: .leading, spacing: 14) {
            liveHeading(riding: riding, live: live)
            TraceProgressRail(value: model.progress, label: "时间进度，不代表采集成功", animated: !riding)
                .accessibilityIdentifier("speed.progress")
            liveSignals(live: live)
            liveStorageHealth(metrics: model.streamMetrics)
            liveNotices(riding: riding)
            liveDiagnostics(live: live)
            if riding { Text("骑行中不震动、不播放提示音，以免影响运动测量。请停车后再操作。" ).font(.caption).foregroundStyle(.secondary) }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 18))
    }
    @ViewBuilder private func liveHeading(riding: Bool, live: SpeedLiveFeedback) -> some View {
        let seconds = max(0, model.rideSecondsLeft)
        if riding {
            VStack(spacing: 6) {
                Text("原厂车速 · 当前读数").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                if let speed = live.vehicle.lastValue, live.vehicle.state == .receiving, speed.isFinite {
                    Text(String(format: "%.1f", speed)).font(.system(.largeTitle, design: .rounded).weight(.bold)).monospacedDigit().accessibilityIdentifier("speed.liveValue")
                } else { Text("—").font(.largeTitle.bold()).foregroundStyle(.secondary).accessibilityIdentifier("speed.liveValue") }
                Text("km/h").font(.subheadline).foregroundStyle(.secondary)
                Text(String(format: "%02d:%02d", seconds / 60, seconds % 60)).font(.title2.monospacedDigit().weight(.semibold))
                Text("剩余采集时间").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).accessibilityElement(children: .contain)
        } else {
            Text("正在自动测试读取频率").font(.headline)
            Text(model.rateLabel).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func liveSignals(live: SpeedLiveFeedback) -> some View {
        compactSignalRow("原厂车速", live.vehicle)
        compactSignalRow("GPS 对照", live.gps)
        compactSignalRow("融合运动", live.imu)
        compactSignalRow("原始加速度", model.rawAccelerometer)
        compactSignalRow("原始陀螺仪", model.rawGyroscope)
    }

    @ViewBuilder private func liveStorageHealth(metrics: SpeedStreamMetrics) -> some View {
        let storageWarning = metrics.errors > 0 || metrics.dropped > 0
        let storageHealthy = !storageWarning && metrics.captureHealthy()
        Label(storageWarning ? "保存异常 · 已记录" : storageHealthy ? "持续保存中" : "等待写盘确认", systemImage: storageWarning ? "exclamationmark.triangle" : storageHealthy ? "checkmark.circle.fill" : "clock")
            .font(.subheadline.weight(.medium)).foregroundStyle(storageWarning ? Color.orange : storageHealthy ? Color.green : Color.secondary)
            .accessibilityIdentifier("speed.storageHealth")
    }

    @ViewBuilder private func liveNotices(riding: Bool) -> some View {
        if model.phoneOnlyRide { Text("原厂车速中断 · GPS / IMU 继续采集").font(.footnote).foregroundStyle(.orange) }
        else if model.phase == .connecting && riding { Text("车辆正在自动重连，手机采集不中断。" ).font(.footnote).foregroundStyle(.orange) }
        if riding && !model.motionGuidance.isEmpty { Text(model.motionGuidance).font(.footnote).foregroundStyle(TraceAppearance.accent) }
    }

    @ViewBuilder private func liveDiagnostics(live: SpeedLiveFeedback) -> some View {
        DisclosureGroup("高级诊断", isExpanded: $showLiveDetails) {
            VStack(alignment: .leading, spacing: 10) {
                liveDiagnosticSignals(live: live)
                liveDiagnosticDetails(live: live)
            }.padding(.top, 10)
        }.font(.subheadline).accessibilityIdentifier("speed.details")
    }

    @ViewBuilder private func liveDiagnosticSignals(live: SpeedLiveFeedback) -> some View {
        signalRow("原厂车速", live.vehicle)
        signalRow("GPS 对照", live.gps)
        signalRow("融合运动", live.imu)
        signalRow("原始加速度", model.rawAccelerometer)
        signalRow("原始陀螺仪", model.rawGyroscope)
        signalRow("功率（可选）", live.power)
        signalRow("气压高度（可选）", model.barometer)
        storageFeedback
    }

    @ViewBuilder private func liveDiagnosticDetails(live: SpeedLiveFeedback) -> some View {
        Text("请求 \(live.requests) · 超时 \(live.timeouts)").font(.caption.monospacedDigit())
        if let ms = live.lastLatencyMS { Text(String(format: "最近 RTT %.0f ms（主机侧）", ms)).font(.caption.monospacedDigit()) }
        if live.integrityErrors > 0 { Text("异常回包 \(live.integrityErrors) 次，已记录").font(.caption).foregroundStyle(.orange) }
        Text("辅助字段已收到 \(model.auxiliaryValues.count) 项；未应答项目单独标记。" ).font(.caption).foregroundStyle(.secondary)
        if wheel.configured { Text(wheel.status).font(.caption).foregroundStyle(.secondary) }
    }

    private func compactSignalRow(_ name: String, _ signal: SpeedLiveSignal) -> some View {
        let label: String
        let icon: String
        let tint: Color
        switch signal.state {
        case .receiving: label = "采集中"; icon = "checkmark.circle.fill"; tint = .green
        case .waiting: label = "等待"; icon = "clock"; tint = .secondary
        case .paused: label = "未采集"; icon = "pause.circle"; tint = .secondary
        case .stale: label = "暂时断档"; icon = "exclamationmark.circle"; tint = .orange
        case .poorQuality: label = "质量不足"; icon = "exclamationmark.triangle"; tint = .orange
        case .unavailable: label = "不可用"; icon = "exclamationmark.circle"; tint = .orange
        }
        return HStack(alignment: .top, spacing: 8) {
            Text(name).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Label(label, systemImage: icon).font(.caption.weight(.medium)).foregroundStyle(tint)
        }.accessibilityElement(children: .combine)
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
    @ViewBuilder private var credentialManagement: some View {
        if model.canManageCredentials && (model.connectionOnly || model.phase == .failed || model.preRideFailure || model.credentialsCleared) {
            DisclosureGroup("连接与凭据管理") {
                VStack(alignment: .leading, spacing: 10) {
                    if let target = model.credentialTarget {
                        Text(target.name.isEmpty ? "当前车辆" : target.name).font(.caption).foregroundStyle(.secondary)
                        Button("清理此车辆连接与凭据", role: .destructive) {
                            cleanupAll = false; cleanupVehicleID = target.id; cleanupVehicleName = target.name.isEmpty ? "当前车辆" : target.name; cleanupConfirm = true
                        }.frame(minHeight: 44)
                    }
                    Button("清除 Trace 全部车辆凭据", role: .destructive) {
                        cleanupAll = true; cleanupVehicleID = nil; cleanupVehicleName = ""; cleanupConfirm = true
                    }.frame(minHeight: 44)
                    Text("仅在停车、未采集时操作。清理后需重新授权，已有采集文件保留。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 8)
            }
        }
        if !model.credentialCleanupMessage.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if model.clearingCredentials && model.phase != .failed { ProgressView().accessibilityLabel("正在结束连接并清理本机凭据") }
                Text(model.credentialCleanupMessage).font(.footnote).foregroundStyle(model.credentialsCleared ? Color.secondary : Color.orange)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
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
                if signal.omitted > 0 { Text("未获有效入队 \(signal.omitted) 条").font(.caption).foregroundStyle(.orange) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(signal.validCount) 条有效入队").font(.subheadline.monospacedDigit())
                if let hz = signal.recentHz { Text(String(format: "%.1f Hz · 近5秒时间点", hz)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                else { Text("原始 \(signal.rawCount) 条").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }.accessibilityElement(children: .combine)
    }
}
