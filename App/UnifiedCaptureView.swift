import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine
import Network
import CoreBluetooth
import NetworkExtension
import Darwin
import GameController

struct OneButtonWizardView: View {
    @StateObject private var engine = OneButtonWizardEngine()
    @Environment(\.scenePhase) private var phase
    @State private var exportFeedback = ""
    @State private var advancedResult = false
    @FocusState private var inputFocus: Bool

    private enum Choice { case finish, export, recovery }
    private enum SheetKind {
        case choice(Choice), tools, history, importLogs, importSDK, consent(UUID?), cleanupConsent(UUID?), exportReport([URL]), exportOriginals([URL])
    }
    private struct ActiveSheet: Identifiable {
        let id = UUID()
        let kind: SheetKind
    }
    private enum Followup {
        case finish(Bool), importLogs, importSDK, attachLogs([URL]), attachSDK([URL]), report, history, historyReport(String), transfer, prepareTransfer, reset
        case historyTransfer(UUID), prepareHistoryTransfer(UUID), cleanupConsent(UUID?), cleanup(UUID?), recover(Bool)
        var allowsRecovery: Bool { if case .recover = self { return true }; return false }
    }
    private struct PendingFollowup {
        let action: Followup
        let sessionID: UUID
        let step: WizardStep
    }
    @State private var activeSheet: ActiveSheet?
    @State private var presentedSheetID: UUID?
    @State private var followup: PendingFollowup?
    @State private var presentation = WizardPresentationGate()
    @State private var importRequest: PendingFollowup?
    @State private var handoffTask: Task<Void, Never>?
    @State private var handoffGeneration: UUID?
    @State private var temporaryReportDirectory: URL?
    @State private var isViewVisible = false
    @State private var storageInventory: WizardLocalFiles.Inventory?
    @State private var vehicleProfile = WizardVehicleProfile()

    private var primaryAction: WizardPrimaryAction {
        .resolve(step: engine.step, savingFailed: engine.saveError,
                 busy: engine.importing || engine.preparingTransfer || engine.cancelling)
    }
    private var presentingOrTransitioning: Bool {
        presentation.isBusy || activeSheet != nil || followup != nil || engine.importing || engine.preparingTransfer
    }
    private var statusTitle: String {
        if engine.cancelling { return "正在结束观察" }
        if engine.importing { return "正在检查系统日志" }
        if engine.preparingTransfer { return "正在核对文件" }
        if engine.saveError { return engine.recoveryNeedsChoice ? "本机记录需要恢复" : "本机保存需要重试" }
        switch engine.step {
        case .readyBefore: return "准备就绪"
        case .scanningBefore: return "正在记录初始状态"
        case .switchToNinebot: return "采集中"
        case .scanningAfter: return "正在整理观察结果"
        case .done: return "本轮观察已保存"
        }
    }
    private var statusDetail: String {
        if engine.importing || engine.preparingTransfer || engine.cancelling { return "请保持本页打开。" }
        if engine.saveError { return engine.recoveryNeedsChoice ? "点击圆圈选择恢复方式，旧记录及原件仍保留。" : "已有记录不会被主动删除，请重试。" }
        switch engine.step {
        case .readyBefore: return "停车通电后开始，无需提前连接 Wi-Fi。"
        case .scanningBefore, .scanningAfter: return "蓝牙就绪后观察约8秒，请保持本页打开。"
        case .switchToNinebot: return "先在本页逐键测试，再使用九号出行投屏；返回后复测。实时零回调也要导入同次官方蓝牙日志。"
        case .done: return "点击圆圈，选择本轮系统日志并统一导出。"
        }
    }
    private func publicKeyElement(_ key: KeyEquivalent) -> String? {
        let names: [KeyEquivalent: String] = [.upArrow: "key.upArrow", .downArrow: "key.downArrow",
            .leftArrow: "key.leftArrow", .rightArrow: "key.rightArrow", .return: "key.returnOrEnter",
            .escape: "key.escape", .space: "key.spacebar", .tab: "key.tab", .delete: "key.backspace",
            .deleteForward: "key.deleteForward", .home: "key.home", .end: "key.end", .pageUp: "key.pageUp", .pageDown: "key.pageDown"]
        return names[key]
    }
    var body: some View {
        GeometryReader { geometry in
            let diameter = min(262, max(0, geometry.size.width - 56))
            // Equal space above and below the circle centers it in the normal viewport.
            // Long accessibility text and expanded details can scroll without clipping.
            let wing = max(0, (geometry.size.height - diameter - 56) / 2)
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 8) {
                        Text("一键诊断采集")
                            .font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(statusTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("wizard.phaseStatus")
                    }
                    .frame(maxWidth: .infinity, minHeight: wing, alignment: .bottom)
                    primaryCircle(diameter: diameter)
                    VStack(spacing: 12) {
                        Text(statusDetail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        if engine.step == .scanningBefore || engine.step == .switchToNinebot || engine.step == .scanningAfter {
                            inAppLiveStatusBanner
                        }
                        if engine.step == .switchToNinebot {
                            operationPanel
                        } else if engine.step == .done {
                            resultPanel
                        }
                        if !engine.liveStatus.isEmpty { Text(engine.liveStatus).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                        if !exportFeedback.isEmpty { Text(exportFeedback).font(.caption).multilineTextAlignment(.center).accessibilityIdentifier("wizard.exportStatus") }
                        if engine.step == .readyBefore {
                            DisclosureGroup("车型与仪表规格（全系通用：\(vehicleProfile.series.rawValue) · \(vehicleProfile.dashboardSize.title)）") {
                                VStack(alignment: .leading, spacing: 10) {
                                    Picker("车型系列", selection: $vehicleProfile.series) {
                                        ForEach(NinebotVehicleSeries.allCases) { Text($0.title).tag($0) }
                                    }
                                    Picker("仪表规格", selection: $vehicleProfile.dashboardSize) {
                                        ForEach(NinebotDashboardSize.allCases) { Text($0.title).tag($0) }
                                    }
                                    Toggle("此车支持仪表投屏", isOn: $vehicleProfile.supportsProjection)
                                    TextField("具体型号/备注（如 MMAX2 110P，可留空）", text: $vehicleProfile.modelNote)
                                        .textFieldStyle(.roundedBorder)
                                        .submitLabel(.done)
                                    TextField("固件版本（可选，如 5.x）", text: $vehicleProfile.firmwareNote)
                                        .textFieldStyle(.roundedBorder)
                                        .submitLabel(.done)
                                }
                                .padding(.top, 6)
                            }
                            .font(.caption)
                            .onChange(of: vehicleProfile.dashboardSize) { _, newSize in
                                if newSize == .none && vehicleProfile.supportsProjection { vehicleProfile.supportsProjection = false }
                            }
                            .onChange(of: vehicleProfile) { _, updated in engine.updateVehicleProfile(updated) }
                            DisclosureGroup("首次设置：系统蓝牙日志") {
                                Link("Apple 官方日志配置说明", destination: URL(string: "https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
                                Text("系统日志由 iOS 生成；如需系统级诊断，请提前按 Apple 说明启用并在结束后导入。")
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        Text("系统允许的数据观察 · 原件本机保留")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: wing, alignment: .top)
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .disabled(engine.preparingTransfer)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { openSheet(.tools) } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("记录与工具").accessibilityIdentifier("home.tools")
                    .disabled(!engine.toolsAvailable || presentingOrTransitioning)
            }
        }
        .sheet(item: $activeSheet, onDismiss: sheetDismissed) { item in
            sheetContent(item)
        }
        .navigationTitle("NineBotTrace")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(engine.importing)
        .onAppear { isViewVisible = true; engine.appear(); if let saved = engine.draft.vehicleProfile { vehicleProfile = saved } }
        .onChange(of: engine.draft.vehicleProfile) { _, saved in if let saved, saved != vehicleProfile { vehicleProfile = saved } }
        .onDisappear { leaveView() }
        .onChange(of: phase) { _, value in engine.sceneChanged(value) }
        .onChange(of: inputFocus) { _, value in engine.setFocusedInputAvailable(value) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in if engine.saveError { engine.retrySave() } }
        .onChange(of: engine.importCompletion) { _, result in
            guard isViewVisible, let result, let request = importRequest, let ticket = presentation.ticket,
                  presentation.stage == .working else { return }
            importRequest = nil
            guard result.success, canContinue(request), phase == .active else {
                presentation.finish(ticket)
                if result.success { exportFeedback = "日志已保留，请返回后点导出报告与日志。" }
                return
            }
            if presentation.advance(ticket, from: .working, to: .presented) {
                present(.consent(nil))
            }
        }
    }
    private func primaryCircle(diameter: CGFloat) -> some View {
        let action = primaryAction
        return Button {
            // Resolve again at tap time, not from a stale rendered view.
            guard !presentingOrTransitioning else { return }
            switch primaryAction {
            case .start: exportFeedback = ""; engine.updateVehicleProfile(vehicleProfile); engine.startStep1()
            case .pause: engine.cancelActive()
            case .finish: openSheet(.choice(.finish))
            case .export: openSheet(.choice(.export))
            case .retry: if engine.recoveryNeedsChoice { openSheet(.choice(.recovery)) } else { engine.retrySave() }
            case .waiting: break
            }
        } label: {
            ZStack {
                Circle().fill(Color(red: 0.025, green: 0.37, blue: 0.88))
                VStack(spacing: 10) {
                    if action == .waiting || action == .pause {
                        ProgressView().tint(.white)
                    }
                    Text(action == .retry && engine.recoveryNeedsChoice ? "恢复记录" : action.title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white)
                .padding(diameter * 0.18)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!action.enabled || presentingOrTransitioning)
        .opacity(action.enabled ? 1 : 0.76)
        .accessibilityLabel(action == .retry && engine.recoveryNeedsChoice ? "恢复记录" : action.accessibilityTitle)
        .accessibilityIdentifier(action.identifier)
    }
    /// App 内实时状态与计时条：替代灵动岛扩展，不占额外侧载名额，且可实时查看经过时间、当前阶段与已记录操作数。
    private var inAppLiveStatusBanner: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince1970 - engine.draft.startedWall))
            let mm = elapsed / 60
            let ss = elapsed % 60
            let timerText = String(format: "%02d:%02d", mm, ss)
            let eventCount = engine.draft.timeline.count
            HStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.subheadline.weight(.semibold))
                    Text("已记录事件 \(eventCount) 条 · 本机原件 \(engine.draft.localLogs.count) 份")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let ble = engine.draft.bleBroadcastStats, ble.totalCallbacks > 0 {
                        Text("BLE 广播 \(ble.totalCallbacks) 次 · RSSI \(ble.rssiSummary) · 可连接 \(ble.connectableCount)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Text(timerText)
                    .font(.system(.headline, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue.opacity(0.10), in: Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.blue.opacity(0.18), lineWidth: 0.8)
            )
        }
    }

    private var operationPanel: some View {
        VStack(spacing: 8) {
            if let op = engine.draft.operationEvidence {
                Text(op.callbackSummary)
                    .font(.caption).monospacedDigit().accessibilityIdentifier("wizard.operationStatus")
                if !op.simulated {
                    Text("标准按键 \(op.controllerInputs.total + op.focusedInputs.total) 次（本 App 收到）")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let probe = op.inputProbe {
                        Text("系统控制器：\(probe.controllerCount) · \(op.controllerAvailability.rawValue) · 键盘：\(probe.keyboardStatus.rawValue)")
                            .font(.caption2).foregroundStyle(.secondary)
                        if let capture = op.inputCapture {
                            Text("公开输入事件 \(capture.totalEvents) 次（含按下、松开及系统连发）· 来源 \(capture.sources.count + capture.omittedSources) 段")
                                .font(.caption2).monospacedDigit()
                            if let last = capture.lastEvent {
                                Text("最近处理回调：\(last.element) · \(last.phase == .down ? "按下" : last.phase == .up ? "松开" : "系统连发") · 来源 #\(last.sourceID)")
                                    .font(.caption).monospacedDigit()
                            }
                            if capture.omittedEvents > 0 {
                                Text(capture.totalEvents < 1_000_000
                                     ? "已保留前 \(capture.events.count) 条明细；另有 \(capture.omittedEvents) 条未逐条保存，最近处理回调仍更新。"
                                     : "已达到 100 万条输入事件上限；之后的回调未计数，最后记录不代表最新输入。")
                                    .font(.caption2).foregroundStyle(.orange)
                            }
                            if capture.omittedIntervals > 0 || capture.omittedSources > 0 {
                                Text("来源或监听区间达到上限；缺失部分会按未知处理。")
                                    .font(.caption2).foregroundStyle(.orange)
                            }
                            if let dropped = capture.queueDroppedEvents, dropped > 0 {
                                Text("输入处理队列曾满：\(dropped) 条回调未保留，本轮输入明细不完整。")
                                    .font(.caption2).foregroundStyle(.orange)
                            }
                            let occupied = capture.sources.reduce(0) { $0 + $1.occupiedElements }
                            if occupied > 0 { Text("部分公开按键监听被占用；其他可用按键继续记录。") .font(.caption2).foregroundStyle(.orange) }
                        } else if let last = op.inputEvents.last {
                            Text("最后已保留明细：\(last.kind.rawValue) · \(last.channel?.rawValue ?? last.origin.rawValue)")
                                .font(.caption).monospacedDigit()
                        }
                        Button(probe.keyboardStatus == .focusFallback ? "切换至系统键盘监听" : "切换键盘监听路径") { engine.toggleKeyboardRoute(); inputFocus = true }
                            .font(.caption)
                        DisclosureGroup("停车按键对照（手动时间标记）") {
                            Text("先用已知可用的蓝牙键盘/手柄做对照。多个控制器会按匿名来源分别记录；来源编号不证明车辆身份。选择即将测试的按键，再按车把同一个按钮三次。切换九号出行前及返回后分别测试；标记不会计作真实输入。") .font(.caption2)
                            HStack { ForEach([WizardInputKind.up, .down, .left, .right], id: \.self) { kind in
                                Button([WizardInputKind.up:"上",.down:"下",.left:"左",.right:"右"][kind] ?? "") { engine.markExpectedInput(kind); inputFocus = true }
                            } }.buttonStyle(.bordered)
                            HStack {
                                Button("确认") { engine.markExpectedInput(.enter); inputFocus = true }
                                Button("返回") { engine.markExpectedInput(.escape); inputFocus = true }
                            }.buttonStyle(.bordered)
                            Text("已标记 \(probe.marks.count)/64 · 系统输入 \(op.controllerInputs.total + op.focusedInputs.total) 次") .font(.caption2)
                        }
                    }
                    DisclosureGroup("媒体与音量诊断") {
                        Text("音量变化只代表系统状态，不能证明来自车把。媒体测试须先停止其他音乐，全程停车；仅播放短测试音，离开本页自动停止。")
                            .font(.caption2).foregroundStyle(.secondary)
                        if let media = op.mediaCapture {
                            Text("音量变化 \(media.counts["volume"] ?? 0) · 媒体回调 \(media.remoteCount) · 路由事件 \(media.counts["route"] ?? 0)").font(.caption).monospacedDigit()
                            if let event=media.last { Text("最近媒体证据：\(event.kind.rawValue)").font(.caption2) }
                            if media.omitted > 0 { Text("省略 \(media.omitted) 条媒体明细；计数和最近事件保留。").font(.caption2).foregroundStyle(.orange) }
                            if (media.counts["testBlocked"] ?? 0) > 0 { Text("检测到其他音频时会拒绝启动媒体测试。").font(.caption2).foregroundStyle(.orange) }
                        }
                        Button(engine.mediaTestActive ? "停止媒体测试" : "开始短音频媒体测试（有声音）") { engine.toggleMediaTest() }
                            .buttonStyle(.bordered).accessibilityIdentifier("wizard.mediaTest")
                    }
                    if let activity = op.activityObservation {
                        Text("增强模式回调 \(activity.deliveredCallbacks) 次（后台计数子集）")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if op.limitReached { Text("观察已达到时间或状态限制；已有证据保留。") .font(.caption).foregroundStyle(.orange) }
            }
                    Text("公开非文本按键观察区（点此恢复焦点；仅本 App 收到的输入）")
                        .font(.caption).foregroundStyle(.secondary).focusable().focused($inputFocus)
                        .onKeyPress(keys: [.upArrow,.downArrow,.leftArrow,.rightArrow,.return,.escape,.space,.tab,.delete,.deleteForward,.home,.end,.pageUp,.pageDown], phases: [.down,.repeat,.up]) { press in
                            if let element = publicKeyElement(press.key) {
                                engine.observeFocusedKey(element, phase: press.phase == .up ? .up : press.phase == .repeat ? .repeated : .down)
                            }
                            return .ignored
                        }
                        .onAppear { inputFocus = true }.onTapGesture { inputFocus = true }.accessibilityIdentifier("wizard.inputArea")
                        .onDisappear { inputFocus = false; engine.setFocusedInputAvailable(false) }
            Text((engine.activityStatus == .unavailable || engine.activityStatus == .disabled)
                 ? "已使用 App 内实时状态与计时（单名额模式，不占额外侧载位）"
                 : engine.activityStatus.description)
                .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("wizard.activityStatus")
            Text("iOS 26 及以后，活动有效时可增强公开广播观察；熄屏、权限及系统调度仍可能限制回调。不是完整蓝牙抓包。")
                .font(.caption2).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center)
    }
    private var resultPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(engine.draft.outcome == .visible ? "用户确认仪表出画" : "用户报告未出画").accessibilityIdentifier("wizard.outcome")
            Text(engine.draft.originalsPurged == true ? "历史原件已清理；诊断摘要仍保留" : engine.draft.localLogs.isEmpty ? "系统日志：未导入（仅有观察摘要）" : "本机原件：\(engine.draft.localLogs.count) 份；覆盖范围未确认").accessibilityIdentifier("wizard.logStatus")
            if engine.draft.metadataBudget != nil {
                Text("报告明细已限量保存；总计和文件校验信息仍保留，省略数已写入报告。")
                    .font(.caption).foregroundStyle(.orange).accessibilityIdentifier("wizard.metadataBudget")
            }
            Text(engine.draft.operationResultDescription)
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("wizard.operationResult")
            let readiness = engine.draft.logReadiness
            Text(readiness.description)
                .foregroundStyle(readiness.unverified > 0 || readiness.recordsValid == 0 ? Color.orange : Color.secondary)
                .accessibilityIdentifier("wizard.logReadiness")
            if let before = engine.draft.before?.bleWindow, let after = engine.draft.after?.bleWindow {
                Text("BLE：\(BLEObservationQuality.assess(before).title) → \(BLEObservationQuality.assess(after).title)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("查看详情与补充结果（可选）", isExpanded: $advancedResult) {
                    DisclosureGroup("补充按键与画面稳定性结果（可选）") {
                        Picker("车把按键（本人观察）", selection: Binding(get: { engine.draft.userNotes?.buttons ?? .notChecked }, set: { engine.updateNotes(button: $0) })) {
                            ForEach(WizardButtonResult.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.disabled(engine.importing || engine.saveError)
                        Picker("画面稳定性（本人观察）", selection: Binding(get: { engine.draft.userNotes?.stability ?? .notChecked }, set: { engine.updateNotes(stability: $0) })) {
                            ForEach(WizardStabilityResult.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.disabled(engine.importing || engine.saveError)
                    }.accessibilityIdentifier("wizard.notes")
                    VStack(alignment: .leading, spacing: 8) {
                        if let vp = engine.draft.vehicleProfile {
                            let modelSuffix = vp.modelNote.isEmpty ? "" : " · \(vp.modelNote)"
                            let fwSuffix = vp.firmwareNote.isEmpty ? "" : " · 固件 \(vp.firmwareNote)"
                            Text("车型与仪表：\(vp.series.title) · \(vp.dashboardSize.title)\(modelSuffix)\(fwSuffix)（\(vp.supportsProjection ? "支持投屏" : "无投屏")）").font(.caption)
                        }
                        if let ble = engine.draft.bleBroadcastStats, ble.totalCallbacks > 0 {
                            Text("BLE 广播统计：共 \(ble.totalCallbacks) 次，RSSI \(ble.rssiSummary)，可连接 \(ble.connectableCount) / 不可连接 \(ble.nonConnectableCount)；字段命中 名称 \(ble.localNameHits) / 厂商 \(ble.manufacturerDataHits) / 服务UUID \(ble.serviceUUIDHits)").font(.caption)
                        }
                        if let sdks = engine.draft.sdkEvidence, !sdks.isEmpty {
                            ForEach(sdks) { ev in
                                let soc = ev.powerPercent.map { "电量 \($0)%" } ?? "电量未提供"
                                let mode = ev.speedMode.map { "模式 \($0)" } ?? ""
                                let rem = ev.remainingRange.map { String(format: "续航 %.1f", $0) } ?? ""
                                let detail = [soc, mode, rem].filter { !$0.isEmpty }.joined(separator: " · ")
                                Text("导入查询数据：\(detail)（SHA256 \(ev.sha256.prefix(12))；来源未经认证）").font(.caption)
                            }
                        }
                        if let op = engine.draft.operationEvidence {
                            Text("操作阶段：前台 \(op.foregroundCallbacks) 次、后台 \(op.backgroundCallbacks) 次系统回调；网络状态更新 \(op.pathUpdates) 次。") .font(.caption)
                            if let activity = op.activityObservation {
                                Text("Live Activity 增强模式：确认扫描 \(activity.confirmedScanStarts) 次、交付回调 \(activity.deliveredCallbacks) 次（后台计数的子集，不证明连续覆盖）。").font(.caption)
                            }
                            if let health = op.pathHealth {
                                Text("系统网络路径：可用 \(health.satisfied) 次、不可用 \(health.unsatisfied) 次、需要连接 \(health.requiresConnection) 次、未知 \(health.unknown) 次（不代表仪表连接）。").font(.caption)
                            }
                            if let media=op.mediaCapture {
                                Text("媒体：音量变化 \(media.counts["volume"] ?? 0) 次，公开遥控 \(media.remoteCount) 次；来源未知，非物理键映射。").font(.caption)
                            }
                            Text("标准控制器输入 \(op.controllerInputs.total) 次，聚焦硬件键 \(op.focusedInputs.total) 次；车辆身份及未交付的输入无法确认。") .font(.caption)
                            if op.omittedInputEvents > 0 { Text("另有 \(op.omittedInputEvents) 次输入超出事件明细上限，计数仍保留。") .font(.caption).foregroundStyle(.orange) }
                            if op.resumedSegments > 0 { Text("存在重启或恢复区间，不保证连续覆盖。") .font(.caption).foregroundStyle(.orange) }
                        }
                        Text("冷车：\(engine.draft.before?.network.rawValue ?? "未观察")")
                        Text("投屏后：\(engine.draft.after?.network.rawValue ?? "未观察")")
                        if engine.draft.before?.interfaces != nil || engine.draft.after?.interfaces != nil {
                            let beforeText = engine.draft.before?.interfaces?.shortSummary ?? "未记录"
                            let afterText = engine.draft.after?.interfaces?.shortSummary ?? "未记录"
                            Text("热点/网卡快照（冷车 → 投屏后）：\(beforeText) → \(afterText)").font(.caption)
                        }
                        if let before = engine.draft.before, let after = engine.draft.after {
                            Text("疑似相关广播：\(before.bluetoothAvailable ? String(before.likelyBroadcastCount) : "不可用") → \(after.bluetoothAvailable ? String(after.likelyBroadcastCount) : "不可用")（不代表连接成功）").font(.caption)
                        }
                        ForEach(Array([engine.draft.before, engine.draft.after].enumerated()), id: \.offset) { index, observation in
                            if let ble = observation?.bleWindow {
                                Text("\(index == 0 ? "冷车" : "投屏后") BLE：\(ble.status.title)，\(ble.activeSeconds, specifier: "%.1f") 秒，\(ble.callbacks) 次系统回调，\(ble.distinctObserved) 个不同外设\(ble.distinctLimitReached ? "（达计数上限）" : "")").font(.caption)
                            }
                        }
                        ForEach(Array([engine.draft.before, engine.draft.after].enumerated()), id: \.offset) { index, observation in
                            if let signal = observation?.bleWindow?.signal {
                                Text("\(index == 0 ? "冷车" : "投屏后") RSSI 可用 \(signal.validSamples) 次，弱信号 \(signal.weakSamples) 次，不可用 \(signal.unavailableSamples) 次").font(.caption)
                            }
                            if observation?.networkChangedDuringObservation == true { Text("本次观察期间网络 IPv4 发生变化，身份按未知处理。").font(.caption).foregroundStyle(.orange) }
                        }
                        if let checks = engine.draft.logChecks {
                            ForEach(Array(checks.enumerated()), id: \.offset) { index, check in
                                Text("日志 \(index + 1)：\(check.structure.title)；记录数 \(check.records.map(String.init) ?? "未检查")").font(.caption)
                                if let hid = check.classicHID {
                                    Text("离线经典 HID 输入：已确认通道 \(hid.confirmed)；未确认候选 \(hid.candidates)（全文件，非实时回调）").font(.caption2)
                                }
                                if let wire = check.protocolEvidence?.mediaWire {
                                    Text("离线 AVRCP：已协商通道 \(wire.total) 条；传入按下/释放 \((wire.counts["in.passPress"] ?? 0))/\((wire.counts["in.passRelease"] ?? 0))；查询、应答不计作按键。").font(.caption2)
                                }
                                if let checks = check.sessionChecks {
                                    ForEach(Array(checks.enumerated()), id: \.offset) { _, c in Text(c.display).font(.caption2) }
                                    Text("以上是未确认的时钟假设，不证明日志完整或设备归属。").font(.caption2)
                                } else if check.classicHID != nil { Text("本轮时间关联未验证；请勿将全文件计数当作本轮输入。").font(.caption2) }
                                if let format = check.archiveFormat, let members = check.archiveMembers {
                                    Text("\(format.title)；已检查 \(members) 个归档成员。").font(.caption2).foregroundStyle(.secondary)
                                    if let hid = check.archiveHID {
                                        Text("离线 PKLG：\(hid.members.count) 份已解析，\(hid.unreadable) 份不可解析；归档成员可能重复。").font(.caption2)
                                        ForEach(Array(hid.members.enumerated()), id: \.offset) { n, item in
                                            Text("成员 \(n+1)：\(item.records) 条记录，确认 HID \(item.hid.confirmed)，候选 \(item.hid.candidates)").font(.caption2)
                                            if let wire = item.protocolEvidence?.mediaWire {
                                                Text("AVRCP：\(wire.total) 条；传入按下/释放 \((wire.counts["in.passPress"] ?? 0))/\((wire.counts["in.passRelease"] ?? 0))；省略关联样本 \(wire.omitted)。").font(.caption2)
                                            }
                                            if let checks = item.sessionChecks {
                                                ForEach(Array(checks.enumerated()), id: \.offset) { _, c in Text(c.display).font(.caption2) }
                                                Text("时钟假设须另行核验；边界附近有日志不等于连续覆盖。").font(.caption2)
                                            } else { Text("本轮时间关联未验证").font(.caption2) }
                                        }
                                    } else { Text("未解析内层 PKLG（不可推断零输入）").font(.caption2) }
                                } else if let bytes = check.fileBytes { Text("保留 \(bytes) 字节，检查 \(check.bytesInspected.map(String.init) ?? "未检查") 字节").font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                        if !engine.draft.clockValid { Text("系统时间发生变化，不能精确关联观察时间线。").foregroundStyle(.orange) }
                        if engine.draft.omittedEvents > 0 { Text("达到记录上限，另有 \(engine.draft.omittedEvents) 个操作未写入时间线。").foregroundStyle(.orange) }
                        Button("复制脱敏摘要") { if let text = engine.reportJSON() { UIPasteboard.general.string = text } }.disabled(engine.saveError || engine.importing).accessibilityIdentifier("wizard.copy")
                    }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func choiceSheet(_ item: Choice, sheetID: UUID) -> some View {
        NavigationStack {
            List {
                switch item {
                case .finish:
                    Section("确认仪表实际结果") {
                        Button("仪表已出画") { select(.finish(true), sheetID: sheetID) }.accessibilityIdentifier("wizard.visible")
                        Button("未出画 / 连接失败") { select(.finish(false), sheetID: sheetID) }.accessibilityIdentifier("wizard.missing")
                    }
                    Text("确认后自动结束操作阶段观察并完成最后一次 BLE 与网络状态观察。")
                        .font(.caption).foregroundStyle(.secondary)
                case .export:
                    Section("本轮数据") {
                        if engine.draft.originalsPurged == true {
                            Text("本轮历史原件已清理，请导出保留的诊断报告或新建一轮。")
                        } else if engine.draft.localLogs.isEmpty {
                            Button("导入日志并导出") { select(.importLogs, sheetID: sheetID) }.accessibilityIdentifier("wizard.import")
                        } else {
                            Button("导出报告与日志（私有位置）") { select(.transfer, sheetID: sheetID) }.accessibilityIdentifier("wizard.originalTransfer")
                            if engine.draft.localLogs.count < 16 {
                                Button("补充日志并导出") { select(.importLogs, sheetID: sheetID) }.accessibilityIdentifier("wizard.import")
                            }
                        }
                        Button(engine.draft.localLogs.isEmpty ? "仅导出观察报告" : "仅导出脱敏报告") { select(.report, sheetID: sheetID) }.accessibilityIdentifier("wizard.export")
                        Button("导入 .nbtsdk / JSON 查询数据（已导 \(engine.draft.sdkEvidence?.count ?? 0) 份）") {
                            select(.importSDK, sheetID: sheetID)
                        }.disabled(engine.saveError || engine.importing || engine.preparingTransfer || engine.draft.originalsPurged == true || engine.sdkImportCapacity == 0).accessibilityIdentifier("wizard.importSDK")
                        if let text = engine.reportJSON() {
                            ShareLink(item: text, subject: Text("NineBotTrace 脱敏诊断报告")) {
                                Label("直接分享文本（支持微信）", systemImage: "square.and.arrow.up")
                            }
                            Button("复制脱敏报告到剪贴板（发微信）") {
                                UIPasteboard.general.string = text
                                exportFeedback = "已复制脱敏报告（\(text.count) 字符），可直接粘贴发送到微信。"
                                closeSheet(sheetID)
                            }
                        }
                    }
                    Section {
                        Button("新建一轮（保留旧记录）") { select(.reset, sheetID: sheetID) }.accessibilityIdentifier("wizard.reset")
                    }
                    Text("系统日志需提前按 Apple 官方方式生成；每轮请选择独立空目录，原件只转存到本人确认的私有位置。")
                        .font(.caption).foregroundStyle(.secondary)
                case .recovery:
                    Section("非破坏性恢复") {
                        Text("损坏的索引会另存，原始日志及其他历史记录不会被删除。")
                        Button("恢复最近有效记录") { select(.recover(true), sheetID: sheetID) }
                        Button("新建一轮（保留旧文件）") { select(.recover(false), sheetID: sheetID) }
                    }
                }
            }
            .navigationTitle(item == .finish ? "结束采集" : item == .recovery ? "恢复本机记录" : "导出数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { closeSheet(sheetID) } } }
        }
        .presentationDetents([.medium, .large])
    }
    @ViewBuilder private func sheetContent(_ item: ActiveSheet) -> some View {
        switch item.kind {
        case .choice(let choice):
            choiceSheet(choice, sheetID: item.id)
        case .tools:
            UnifiedAdvancedTools(openHistory: { select(.history, sheetID: item.id) })
                .interactiveDismissDisabled(true)
        case .history:
            historySheet(item.id)
        case .importLogs:
            WizardLogPicker(onSelection: { select(.attachLogs($0), sheetID: item.id) }, onCancel: {
                guard presentedSheetID == item.id else { return }
                exportFeedback = "未选择日志，本机记录仍保留。"
                closeSheet(item.id)
            })
        case .importSDK:
            WizardLogPicker(onSelection: { select(.attachSDK($0), sheetID: item.id) }, onCancel: {
                guard presentedSheetID == item.id else { return }
                exportFeedback = "未选择 .nbtsdk 文件，本机记录仍保留。"
                closeSheet(item.id)
            })
        case .consent(let historyID):
            NavigationStack {
                List {
                    Section {
                        Text("报告、校验清单与原件将一起转存。原件可能包含隐私；请只选择本人有权管理的私有位置。")
                        if historyID == nil {
                            Text(engine.draft.logReadiness.description).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("请选择本轮专用空目录，避免文件被重命名或与旧轮次混合。转存后仍需核对完整性；归档内层日志覆盖范围未确认。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("选择私有存储位置") {
                            if let historyID { select(.prepareHistoryTransfer(historyID), sheetID: item.id) }
                            else { select(.prepareTransfer, sheetID: item.id) }
                        }.accessibilityIdentifier("wizard.confirmPrivateTransfer")
                    }
                }.navigationTitle("确认转存").toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { closeSheet(item.id) } } }
            }.presentationDetents([.medium, .large])
        case .cleanupConsent(let id):
            NavigationStack {
                List {
                    Text(id == nil ? "仅清理非当前轮次中超过24小时的未完成副本，不删除完整原件。" : "永久删除所选历史轮次中已登记的本机原件，保留诊断报告和校验记录。请先确认已另行备份。")
                    Button("确认清理", role: .destructive) { select(.cleanup(id), sheetID: item.id) }
                }.navigationTitle("确认清理").toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { closeSheet(item.id) } } }
            }.presentationDetents([.medium])
        case .exportReport(let urls), .exportOriginals(let urls):
            CaptureFolderExport(files: urls, onResult: { result in pickerReturned(result, sheetID: item.id) })
        }
    }
    private func historySheet(_ sheetID: UUID) -> some View {
        NavigationStack {
            List {
                Section("本机统一采集存储") {
                    if let inventory = storageInventory {
                        Text("日志目录占用：" + ByteCountFormatter.string(fromByteCount: inventory.bytes, countStyle: .file))
                        Text("未完成副本：\(inventory.stalePartials) 份（超过24小时）").font(.caption)
                        if inventory.incomplete { Text("部分目录无法读取，统计不完整。") .font(.caption).foregroundStyle(.orange) }
                        if inventory.stalePartials > 0 {
                            Button("清理历史未完成副本") { select(.cleanupConsent(nil), sheetID: sheetID) }
                        }
                    } else { Text("正在统计本机日志目录，或暂时无法读取。") .font(.caption) }
                }
                let records = engine.savedReports()
                if records.isEmpty { Text("暂无可读取的已完成记录；无法读取的文件仍保留在本机。") }
                ForEach(records) { record in
                    Section(record.date) {
                        Text(record.originalsPurged ? "原件已清理；报告保留" : "登记 \(record.originalCount) 份原件 · " + ByteCountFormatter.string(fromByteCount: record.retainedBytes, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                        if !record.checks.isEmpty {
                            DisclosureGroup("文件结构检查") {
                                ForEach(Array(record.checks.enumerated()), id: \.offset) { index, check in
                                    Text("日志 \(index + 1)：\(check.structure.title)").font(.caption)
                                }
                            }
                        }
                        Button { select(.historyReport(record.json), sheetID: sheetID) } label: {
                            Label("导出诊断报告", systemImage: "square.and.arrow.up")
                        }.accessibilityIdentifier("wizard.historyReport")
                        if record.canTransfer {
                            Button("重新核验并导出报告与原件") { select(.historyTransfer(record.id), sheetID: sheetID) }
                            if record.id != engine.draft.id {
                                Button("清理本机原件", role: .destructive) { select(.cleanupConsent(record.id), sheetID: sheetID) }
                            }
                        }
                    }
                }
            }.navigationTitle("本机记录").toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { closeSheet(sheetID) } } }
            .task { storageInventory = nil; let value = await engine.storageInventory(); if !Task.isCancelled { storageInventory = value } }
        }
    }
    private func pickerReturned(_ result: String, sheetID: UUID) {
        guard presentedSheetID == sheetID, presentation.stage == .presented else { return }
        exportFeedback = result
        closeSheet(sheetID)
    }
    private func present(_ kind: SheetKind) {
        let item = ActiveSheet(kind: kind)
        presentedSheetID = item.id
        activeSheet = item
    }
    private func openSheet(_ kind: SheetKind) {
        guard isViewVisible, phase == .active, !presentingOrTransitioning, presentation.begin() != nil else { return }
        present(kind)
    }
    private func closeSheet(_ id: UUID) {
        guard presentedSheetID == id, presentation.stage == .presented else { return }
        activeSheet = nil
    }
    private func select(_ action: Followup, sheetID: UUID) {
        guard presentedSheetID == sheetID, presentation.stage == .presented, followup == nil else { return }
        guard (!engine.saveError || (action.allowsRecovery && engine.recoveryNeedsChoice)), !engine.importing, !engine.preparingTransfer, !engine.cancelling else {
            exportFeedback = "当前记录仍在处理或需要重新保存；请稍后重试。"
            closeSheet(sheetID)
            return
        }
        followup = PendingFollowup(action: action, sessionID: engine.draft.id, step: engine.step)
        closeSheet(sheetID)
    }
    private func canContinue(_ pending: PendingFollowup) -> Bool {
        isViewVisible && phase == .active && !engine.importing && !engine.preparingTransfer &&
        !engine.cancelling && (!engine.saveError || (pending.action.allowsRecovery && engine.recoveryNeedsChoice)) && pending.sessionID == engine.draft.id && pending.step == engine.step
    }
    private func removeTemporaryReport() {
        if let directory = temporaryReportDirectory {
            try? FileManager.default.removeItem(at: directory)
            temporaryReportDirectory = nil
        }
    }
    private func leaveView() {
        isViewVisible = false
        handoffTask?.cancel(); handoffTask = nil; handoffGeneration = nil
        followup = nil; importRequest = nil
        // Invalidate first so delayed picker and handoff callbacks are inert.
        if let ticket = presentation.ticket { presentation.finish(ticket) }
        activeSheet = nil; presentedSheetID = nil
        removeTemporaryReport()
        engine.leave()
    }
    private func sheetDismissed() {
        guard isViewVisible, let ticket = presentation.ticket,
              presentation.advance(ticket, from: .presented, to: .settling) else { return }
        activeSheet = nil; presentedSheetID = nil
        removeTemporaryReport()
        // onDismiss is the primary barrier. A short settling interval reduces
        // UIKit transition overlap; this is not a guarantee of presentation timing.
        handoffTask?.cancel()
        let generation = UUID(); handoffGeneration = generation
        handoffTask = Task { @MainActor in
            defer {
                if handoffGeneration == generation { handoffTask = nil; handoffGeneration = nil }
            }
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard isViewVisible, !Task.isCancelled, presentation.matches(ticket, .settling) else { return }
            // Keep the task until asynchronous followup work has actually completed.
            let pending = followup; followup = nil
            guard let pending else { presentation.finish(ticket); return }
            guard canContinue(pending) else {
                presentation.finish(ticket)
                exportFeedback = "本次操作未继续，记录仍保留；请返回后再次点击圆圈。"
                return
            }
            await applyFollowup(pending, ticket: ticket)
        }
    }
    @MainActor private func applyFollowup(_ pending: PendingFollowup, ticket: UUID) async {
        guard isViewVisible, !Task.isCancelled, presentation.matches(ticket, .settling) else { return }
        switch pending.action {
        case .finish(let visible):
            presentation.finish(ticket)
            guard engine.step == .switchToNinebot else { return }
            engine.startStep2(visible: visible)
        case .importLogs:
            guard engine.step == .done, presentation.advance(ticket, from: .settling, to: .presented) else { presentation.finish(ticket); return }
            exportFeedback = ""; present(.importLogs)
        case .importSDK:
            guard engine.step == .done, presentation.advance(ticket, from: .settling, to: .presented) else { presentation.finish(ticket); return }
            exportFeedback = ""; present(.importSDK)
        case .attachSDK(let urls):
            guard engine.step == .done, presentation.advance(ticket, from: .settling, to: .working) else { presentation.finish(ticket); return }
            let message = await engine.importSDKEvidence(from: urls)
            guard isViewVisible, !Task.isCancelled, presentation.matches(ticket, .working) else { return }
            exportFeedback = message
            presentation.finish(ticket)
        case .attachLogs(let urls):
            guard engine.step == .done, presentation.advance(ticket, from: .settling, to: .working) else { presentation.finish(ticket); return }
            importRequest = pending
            engine.attachLocal(urls)
        case .report:
            guard engine.step == .done, let text = engine.reportJSON() else { presentation.finish(ticket); exportFeedback = "无法生成报告；本机记录未删除，请重试。"; return }
            beginReportExport(text, ticket: ticket)
        case .history:
            guard engine.toolsAvailable, presentation.advance(ticket, from: .settling, to: .presented) else { presentation.finish(ticket); return }
            present(.history)
        case .historyReport(let text):
            guard engine.toolsAvailable else { presentation.finish(ticket); return }
            beginReportExport(text, ticket: ticket)
        case .transfer:
            guard engine.step == .done, !engine.draft.localLogs.isEmpty, presentation.advance(ticket, from: .settling, to: .presented) else { presentation.finish(ticket); return }
            present(.consent(nil))
        case .prepareTransfer:
            guard engine.step == .done, !engine.draft.localLogs.isEmpty, presentation.advance(ticket, from: .settling, to: .working) else { presentation.finish(ticket); return }
            exportFeedback = "正在核对原件完整性，请保持本页打开…"
            let urls = await engine.retainedFilesForLocalTransfer()
            guard isViewVisible, !Task.isCancelled, presentation.matches(ticket, .working) else { return }
            if let urls, canContinue(pending), presentation.advance(ticket, from: .working, to: .presented) {
                exportFeedback = ""; present(.exportOriginals(urls))
            } else {
                presentation.finish(ticket)
                exportFeedback = urls == nil ? "原件缺失、内容变化或报告生成失败；本机记录仍保留。" : "原件核验完成，请返回后重新选择导出。"
            }
        case .historyTransfer(let id):
            guard engine.toolsAvailable, presentation.advance(ticket, from: .settling, to: .presented) else { presentation.finish(ticket); return }
            present(.consent(id))
        case .prepareHistoryTransfer(let id):
            guard engine.toolsAvailable, presentation.advance(ticket, from: .settling, to: .working) else { presentation.finish(ticket); return }
            exportFeedback = "正在重新核验历史原件…"
            let urls = await engine.retainedFilesForLocalTransfer(historyID: id)
            guard isViewVisible, !Task.isCancelled, presentation.matches(ticket, .working) else { return }
            if let urls, canContinue(pending), presentation.advance(ticket, from: .working, to: .presented) {
                exportFeedback = ""; present(.exportOriginals(urls))
            } else { presentation.finish(ticket); exportFeedback = "历史原件缺失、内容变化或报告生成失败；本机诊断报告仍可单独导出。" }
        case .cleanupConsent(let id):
            guard engine.toolsAvailable, presentation.advance(ticket, from: .settling, to: .presented) else { presentation.finish(ticket); return }
            present(.cleanupConsent(id))
        case .cleanup(let id):
            guard engine.toolsAvailable, presentation.advance(ticket, from: .settling, to: .working) else { presentation.finish(ticket); return }
            let message: String
            if let id { message = await engine.cleanHistoricalOriginals(id) }
            else { message = await engine.cleanStaleCopies() }
            guard isViewVisible, !Task.isCancelled, presentation.matches(ticket, .working) else { return }
            exportFeedback = message; presentation.finish(ticket)
        case .recover(let useLatest):
            presentation.finish(ticket)
            engine.recoverRecord(useLatest: useLatest)
        case .reset:
            presentation.finish(ticket)
            guard engine.step == .done else { return }
            exportFeedback = ""; advancedResult = false; engine.reset()
        }
    }
    private func beginReportExport(_ text: String, ticket: UUID) {
        // The system picker copies an ephemeral JSON file, never the saved draft.
        // Originals and history remain untouched on success, failure or cancellation.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NineBotTrace-Export-" + UUID().uuidString, isDirectory: true)
        do {
            guard text.utf8.count < 1_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            // Report-only export uses the same local integrity manifest format.
            // No originals are read or copied on this route.
            let store = LocalCaptureStore(root: directory)
            let (summary, manifest) = try store.writeTransferEvidence(report: text, receipts: [], for: UUID())
            guard presentation.advance(ticket, from: .settling, to: .presented) else {
                try? FileManager.default.removeItem(at: directory); presentation.finish(ticket); return
            }
            temporaryReportDirectory = directory; exportFeedback = ""; present(.exportReport([summary, manifest]))
        } catch {
            try? FileManager.default.removeItem(at: directory); presentation.finish(ticket)
            exportFeedback = "无法准备导出；本机报告仍保留，可以重试。"
        }
    }
}

// Use the same sheet coordinator for system file selection. The UIKit delegate
// supplies an explicit cancellation result on the iOS 17 deployment target.
private struct WizardLogPicker: UIViewControllerRepresentable {
    let onSelection: ([URL]) -> Void
    let onCancel: () -> Void
    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private var completed = false
        let onSelection: ([URL]) -> Void
        let onCancel: () -> Void
        init(onSelection: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onSelection = onSelection; self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !completed else { return }; completed = true
            if urls.isEmpty { onCancel() } else { onSelection(urls) }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !completed else { return }; completed = true; onCancel()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection, onCancel: onCancel) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
        picker.allowsMultipleSelection = true; picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}
