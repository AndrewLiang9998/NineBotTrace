import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine
import Network
import CoreBluetooth
import NetworkExtension
import Darwin
import GameController

enum WizardLaunchMode { case full, buttons, automatic }
@MainActor
struct OneButtonWizardView: View {
    var launchMode: WizardLaunchMode = .full
    var studioMode = false
    var batchMode = false
    var automaticSupplemental = false
    var onOpenRecords: ((UUID) -> Void)? = nil
    @StateObject private var engine = OneButtonWizardEngine()
    @ObservedObject private var gatt = GATTObservationController.shared
    private var gattBusy: Bool { gatt.blocksOtherCapture }
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var confirmLeaveUnsaved = false
    @State private var confirmPause = false
    @State private var pauseRequested = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var wizardActive: Bool { engine.step != .readyBefore && engine.step != .done }
    @ScaledMetric(relativeTo: .body) private var returnButtonHeight: CGFloat = 54
    @State private var exportFeedback = ""
    @State private var advancedResult = false
    @State private var mediaFocused: Bool
    @State private var mediaExpanded = false
    @State private var marksExpanded = true
    @State private var techDetailsExpanded = false
    @State private var proceedWithoutTone = false
    @State private var autoRequested = false
    @State private var attemptedMedia = false
    @State private var autoFinalized = false
    @State private var didEnterAutomatic = false
    @State private var retryGroup = 0
    @State private var autoExportRevision = UUID()
    @StateObject private var rideProbe = B82RideProbe()
    @State private var rideStage = 0 // 0 offered, 1 collecting/awaiting save, 2 saved
    @State private var supplementalExpanded = false
    @State private var keyResultsExpanded = false
    @State private var rideFailure: String?
    @State private var rideSaving = false
    private var automaticMode: Bool { engine.draft.automaticGuidance == true || (launchMode == .automatic && engine.draft.timeline.isEmpty) }
    private var autoCount: Int { (engine.guidedPreview ?? engine.draft.operationEvidence?.guidedKeys)?.automaticCompleted ?? 0 }
    private var automaticGroupCount: Int { engine.guidedPreview?.groups.count ?? engine.draft.operationEvidence?.guidedKeys?.groups.count ?? 0 }
    private var needsAutomaticRetry: Bool {
        guard let group = (engine.guidedPreview ?? engine.draft.operationEvidence?.guidedKeys)?.groups.last, group.phase == .interrupted || group.phase == .cancelled else { return false }
        return retryGroup != group.id
    }
    private var autoTaskKey: String {
        let group = (engine.guidedPreview ?? engine.draft.operationEvidence?.guidedKeys)?.groups.last
        return [engine.draft.id.uuidString, String(engine.step.rawValue), String(engine.guideAvailable), String(engine.mediaTestActive), String(group?.id ?? 0), group?.phase.rawValue ?? "none", String(autoCount), String(phase == .active), String(autoRequested), String(retryGroup), String(engine.saveError), String(gattBusy), String(presentingOrTransitioning), String(confirmPause), String(confirmLeaveUnsaved), String(pauseRequested), String(isViewVisible), String(attemptedMedia), String(autoFinalized), String(rideStage)].joined(separator: "|")
    }
    private var autoAction: TraceAutoFlowPolicy.KeyAction {
        let allowed = automaticMode && autoRequested && isViewVisible && phase == .active && engine.step == .switchToNinebot && engine.guideAvailable && !engine.saveError && !gattBusy && !BluetoothSurveyController.radioInUse && !SpeedVehicleConnection.radioInUse && !presentingOrTransitioning && !confirmPause && !confirmLeaveUnsaved && !pauseRequested && !autoFinalized && !rideSaving && !rideProbe.active && rideStage != 1
        return TraceAutoFlowPolicy.keyAction(allowed: allowed, completed: autoCount, total: WizardGuidedKeys.automaticPlan.count, activeGroup: engine.guideActive, mediaActive: engine.mediaTestActive, attemptedMedia: attemptedMedia, needsRetry: needsAutomaticRetry, groupLimitReached: automaticGroupCount >= WizardGuidedKeys.groupLimit, supplemental: automaticSupplemental)
    }
    private func runAutomaticStep() async {
        switch autoAction {
        case .wait:
            if automaticSupplemental && autoCount == WizardGuidedKeys.automaticPlan.count && phase == .active && isViewVisible && !engine.guideActive && !rideProbe.active { engine.stopAutomaticMedia() }
        case .startMedia: attemptedMedia = true; engine.startAutomaticMedia()
        case .save: finishAutomaticRound()
        case .startCue:
            let session = engine.draft.id
            do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            guard !Task.isCancelled, engine.draft.id == session, autoAction == .startCue else { return }
            engine.startAutomaticCue()
        }
    }
    private func startAutomaticRound() {
        guard !gattBusy, !BluetoothSurveyController.radioInUse, !SpeedVehicleConnection.radioInUse, phase == .active, !engine.saveError, engine.step == .readyBefore else { return }
        autoRequested = true; attemptedMedia = false; rideStage = 0; supplementalExpanded = false; keyResultsExpanded = false; autoFinalized = false; retryGroup = 0; autoExportRevision = UUID()
        engine.updateVehicleProfile(vehicleProfile); engine.startStep1(buttonOnly: false, automaticGuide: true)
    }
    private func finishAutomaticRound(visible: Bool? = nil) {
        guard !autoFinalized, engine.step == .switchToNinebot, !engine.saveError, !rideSaving, !rideProbe.active, rideStage != 1, !gattBusy, !engine.cancelling, phase == .active, !presentingOrTransitioning else { return }
        if let visible { engine.startStep2(visible: visible) } else { engine.finishWithoutProjection() }
        autoFinalized = engine.step == .scanningAfter || engine.step == .done
    }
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
        case finish(Bool), finishWithoutProjection, importLogs, importSDK, attachLogs([URL]), attachSDK([URL]), report, history, historyReport(String), transfer, prepareTransfer, reset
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

    init(launchMode: WizardLaunchMode = .full, studioMode: Bool = false, batchMode: Bool = false, automaticSupplemental: Bool = false, onOpenRecords: ((UUID) -> Void)? = nil) {
        self.launchMode = launchMode
        self.studioMode = studioMode
        self.batchMode = batchMode
        self.automaticSupplemental = automaticSupplemental
        self.onOpenRecords = onOpenRecords
        self.mediaFocused = launchMode == .buttons
    }

    private var primaryAction: WizardPrimaryAction {
        .resolve(step: engine.step, savingFailed: engine.saveError,
                 busy: engine.importing || engine.preparingTransfer || engine.cancelling)
    }
    private func synchronizeSessionMode() {
        if let savedMode = engine.draft.buttonOnly {
            mediaFocused = savedMode; mediaExpanded = false; marksExpanded = true; proceedWithoutTone = false
        } else if engine.step == .readyBefore && engine.draft.timeline.isEmpty {
            mediaFocused = launchMode == .buttons
        }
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
        case .readyBefore: return mediaFocused ? "停车通电，连接车辆；开始后按屏幕提示逐个测试。" : "停车通电，点圆形按钮记录初始状态，再测试按键和投屏。"
        case .scanningBefore, .scanningAfter: return "蓝牙就绪后观察约8秒，请保持本页打开。"
        case .switchToNinebot: return "按当前提示操作车把，每个键三次。"
        case .done: return batchMode ? "本机记录已保存。刚完成本项就返回任务清单；若这是上次结果，请先新建一轮。" : "本轮已保存。可以直接返回记录页统一导出，也可单独导出。"
        }
    }
    private func publicKeyElement(_ key: KeyEquivalent) -> String? {
        let names: [KeyEquivalent: String] = [.upArrow: "key.upArrow", .downArrow: "key.downArrow",
            .leftArrow: "key.leftArrow", .rightArrow: "key.rightArrow", .return: "key.returnOrEnter",
            .escape: "key.escape", .space: "key.spacebar", .tab: "key.tab", .delete: "key.backspace",
            .deleteForward: "key.deleteForward", .home: "key.home", .end: "key.end", .pageUp: "key.pageUp", .pageDown: "key.pageDown"]
        return names[key]
    }
    // Separate opaque view boundaries keep SwiftUI's result-builder and modifier
    // inference local, without changing layout, identity or event ordering.
    private var wizardLayout: some View {
        GeometryReader { geometry in
            let diameter = min(engine.step == .readyBefore ? 154.0 : 178.0, max(0, geometry.size.width - 64))
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(engine.step == .readyBefore ? (mediaFocused ? "车把六键测试" : "综合采集") : "本轮采集")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        HStack(spacing: 7) {
                            Image(systemName: "circle.fill").font(.caption2)
                                .foregroundStyle(engine.saveError ? Color.orange : TraceAppearance.accent)
                                .accessibilityHidden(true)
                            Text(statusTitle).font(.subheadline.weight(.medium))
                                .accessibilityIdentifier("wizard.phaseStatus")
                        }.foregroundStyle(.secondary)
                        StudioStepStrip(titles: ["初始对照", "操作采集", "结束保存"],
                            current: engine.step == .done || engine.step == .scanningAfter ? 2 : engine.step == .switchToNinebot ? 1 : 0,
                            completed: engine.saveError ? [] : engine.step == .done ? [0, 1, 2] : engine.step == .scanningAfter ? [0, 1] : engine.step == .switchToNinebot ? [0] : [])
                    }
                    // Completed capture keeps its export action ahead of this card.
                    if engine.step == .readyBefore {
                        if studioMode && !mediaFocused { StudioPathIllustration(kind: .overview) }
                        else if !studioMode { returnRecommendation }
                    }
                    VStack(spacing: 12) {
                        if engine.step == .readyBefore {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(mediaFocused ? "测试六个实体按键" : "完整采集").font(.headline)
                                    Text(mediaFocused ? "上、下、左、右、确认、返回" : "测试全部按键及投屏状态").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "waveform.path").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                            }
                        }
                        if !automaticMode || engine.step != .switchToNinebot && engine.step != .done || engine.saveError { if engine.step != .switchToNinebot || !mediaFocused || engine.saveError { primaryCircle(diameter: diameter) } }
                        if (!automaticMode || engine.step != .switchToNinebot && engine.step != .done) && (engine.step != .switchToNinebot || !mediaFocused || engine.saveError) { Text(statusDetail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true) }
                        if !automaticMode && (engine.step == .scanningBefore || (!mediaFocused && engine.step == .switchToNinebot) || engine.step == .scanningAfter) {
                            inAppLiveStatusBanner
                        }
                        if engine.step == .switchToNinebot { if automaticMode { automaticPanel } else if mediaFocused { simpleButtonOperationPanel } else { operationPanel } }
                        else if engine.step == .done {
                            if automaticMode && !engine.saveError {
                                StudioAutomaticExportView(sessionID: engine.draft.id).id(autoExportRevision).disabled(presentingOrTransitioning)
                                DisclosureGroup("补充日志") { Button("导入 NineBotPlay 或系统日志") { openSheet(.importLogs) }.disabled(presentingOrTransitioning).frame(minHeight:44) }
                                Button("查看记录") { if let onOpenRecords { onOpenRecords(engine.draft.id) } else { openSheet(.history) } }.frame(minHeight: 44)
                                Button("新建一轮") { engine.reset(); synchronizeSessionMode(); startAutomaticRound() }.frame(minHeight:44).disabled(presentingOrTransitioning)
                            } else if onOpenRecords != nil {
                                Button("再测一轮") { engine.reset(); synchronizeSessionMode() }.buttonStyle(.bordered).disabled(engine.saveError || presentingOrTransitioning).frame(minHeight: 44)
                                DisclosureGroup("查看结果 / 单独导出") {
                                    resultPanel
                                    Button("单独导出本轮") { openSheet(.choice(.export)) }.disabled(presentingOrTransitioning || engine.saveError).frame(minHeight: 44)
                                }
                            } else { resultPanel }
                        }
                        if !engine.liveStatus.isEmpty && (!automaticMode || engine.saveError || engine.importing) && (engine.step != .switchToNinebot || !mediaFocused || engine.saveError) { Text(engine.liveStatus).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                        if engine.step == .switchToNinebot && !mediaFocused && !automaticMode {
                            if let signal = engine.lastLiveSignal {
                                TraceUXGuide(title: "最近收到 · " + signal.channel, detail: signal.detail + " · 回调不等于实体键确认", symbol: "waveform", tint: TraceAppearance.accent)
                                    .id(signal.id).transition(reduceMotion ? .identity : .opacity)
                            } else {
                                TraceUXGuide(title: "等待输入回调", detail: "按下方提示操作车把。没有回调也可以保留对照记录。", symbol: "waveform", tint: .secondary)
                            }
                        }
                        if !exportFeedback.isEmpty { Text(exportFeedback).font(.subheadline).multilineTextAlignment(.center).accessibilityIdentifier("wizard.exportStatus") }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(18)
                    .background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(TraceAppearance.hairline, lineWidth: 1))
                    if gattBusy {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("另一个蓝牙直连实验正在运行，请先结束并保存。")
                                .font(.subheadline).foregroundStyle(.orange)
                            Button("结束蓝牙直连并保存") { gatt.stopAll(reason: "captureConflict") }.buttonStyle(.bordered)
                        }
                    }
                    if !automaticMode && (engine.step == .readyBefore || engine.step == .done) {
                        if engine.step == .done && !studioMode { returnRecommendation }
                        Button { openSheet(.history) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "clock.arrow.circlepath").font(.title3).foregroundStyle(TraceAppearance.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("历史采集记录").font(.body.weight(.semibold)).foregroundStyle(.primary)
                                    Text("查看或分享已保存的数据").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            }.padding(16).frame(minHeight: 64)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!engine.toolsAvailable || presentingOrTransitioning)
                        .accessibilityIdentifier("home.historyDirect")
                    }
                    if engine.step == .readyBefore {
                        TraceTaskHelp(task: automaticMode ? .handlebar : mediaFocused ? .buttons : .full).studioCard()
                        DisclosureGroup("其他设置（可选）") {
                            VStack(alignment: .leading, spacing: 14) {
                                Toggle("只测车把，不测投屏",isOn:$mediaFocused)
                                    .accessibilityIdentifier("wizard.mediaFocus")
                                    .onChange(of:mediaFocused) { _, _ in mediaExpanded=false;marksExpanded=true }
                                    .disabled(!engine.draft.timeline.isEmpty)
                                Divider()
                                Text("车辆资料").font(.headline)
                                Picker("车型系列", selection: $vehicleProfile.series) {
                                    ForEach(NinebotVehicleSeries.allCases) { Text($0.title).tag($0) }
                                }
                                Picker("仪表规格", selection: $vehicleProfile.dashboardSize) {
                                    ForEach(NinebotDashboardSize.allCases) { Text($0.title).tag($0) }
                                }
                                Toggle("此车支持仪表投屏", isOn: $vehicleProfile.supportsProjection)
                                TextField("具体型号（选填）", text: $vehicleProfile.modelNote).textFieldStyle(.roundedBorder).submitLabel(.done)
                                TextField("固件版本（选填）", text: $vehicleProfile.firmwareNote).textFieldStyle(.roundedBorder).submitLabel(.done)
                            }.padding(.top, 10)
                        }
                        .font(.subheadline)
                        .padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                        .onChange(of: vehicleProfile.dashboardSize) { _, newSize in
                            if newSize == .none && vehicleProfile.supportsProjection { vehicleProfile.supportsProjection = false }
                        }
                        .onChange(of: vehicleProfile) { _, updated in engine.updateVehicleProfile(updated) }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Label("数据留在本机，分享由你确认", systemImage: "lock.shield")
                        Text("版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · B\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")")
                    }.font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
        }
    }
    private var wizardPresentation: some View {
        wizardLayout
        .disabled(engine.preparingTransfer)
        .toolbar {
            if wizardActive && !engine.saveError && !presentingOrTransitioning && !engine.cancelling {
                ToolbarItem(placement: .cancellationAction) {
                    Button("暂停返回") { confirmPause = true }.accessibilityIdentifier("wizard.pauseReturn")
                }
            }
            if engine.saveError && !engine.importing && !engine.preparingTransfer && !engine.cancelling {
                ToolbarItem(placement: .cancellationAction) {
                    Button("暂时返回") { confirmLeaveUnsaved = true }
                        .accessibilityIdentifier("wizard.leaveUnsaved")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { openSheet(.tools) } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("高级工具").accessibilityIdentifier("home.tools")
                    .disabled(!engine.toolsAvailable || presentingOrTransitioning)
            }
        }
        .sheet(item: $activeSheet, onDismiss: sheetDismissed) { item in
            sheetContent(item)
        }
        .navigationTitle("NineBotTrace")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(wizardActive || engine.importing || engine.preparingTransfer || engine.cancelling || engine.saveError || presentingOrTransitioning)
        .confirmationDialog("暂停本轮并返回？", isPresented: $confirmPause, titleVisibility: .visible) {
            Button("保存草稿并返回") {
                pauseRequested = true
                if engine.pauseForReturn() { pauseRequested = false; dismiss() }
                else if !engine.cancelling { pauseRequested = false }
            }
            Button("继续采集", role: .cancel) { }
        } message: { Text("会停止本 App 的观察、释放输入和蓝牙扫描，保留草稿。下次进入可继续；这不算完成采集。") }
        .interactiveDismissDisabled(engine.importing || engine.preparingTransfer || engine.cancelling || engine.saveError || presentingOrTransitioning || (engine.step != .readyBefore && engine.step != .done))
        .alert("尚有内容未保存", isPresented: $confirmLeaveUnsaved) {
            Button("重试保存") { engine.retrySave() }
            Button("留在本页", role: .cancel) { }
            Button("保留已有文件并返回", role: .destructive) { dismiss() }
        } message: {
            Text("已经写入的记录与原件会保留；本次未能写入的变化可能丢失。可以留在本页检查空间后重试。")
        }
    }
    private var wizardEngineLifecycle: some View {
        wizardPresentation
        .onAppear {
            isViewVisible = true; engine.appear()
            if let saved = engine.draft.vehicleProfile { vehicleProfile = saved }
            synchronizeSessionMode()
            if launchMode == .automatic && !engine.saveError && !didEnterAutomatic {
                didEnterAutomatic = true
                if engine.step == .done { engine.reset(); synchronizeSessionMode() }
                if engine.step == .readyBefore && engine.draft.timeline.isEmpty { startAutomaticRound() }
                else if engine.draft.automaticGuidance == true {
                    autoRequested = false
                    let path = StudioStorage.applicationSupport.appendingPathComponent("SessionDiagnostics-v1/ride-" + engine.draft.id.uuidString + ".json")
                    if FileManager.default.fileExists(atPath: path.path) { rideStage = 2 }
                }
            }
        }
        .task(id: autoTaskKey) { await runAutomaticStep() }
        .onChange(of: engine.draft.id) { _, _ in synchronizeSessionMode() }
        .onChange(of: gatt.phase) { _, _ in engine.gattPhaseChanged() }
        .onChange(of: engine.draft.vehicleProfile) { _, saved in if let saved, saved != vehicleProfile { vehicleProfile = saved } }
        .onChange(of: engine.lastLiveSignal) { _, signal in
            guard let signal else { return }
            if automaticMode {
                // Feedback only for a real callback inside the current press window.
                // It is a candidate event, not proof of a specific physical key.
                if let group = engine.guidedPreview?.groups.last, group.phase == .pressing,
                   let attempt = group.attempts.last, attempt.contains(signal.elapsedSeconds),
                   ["系统音量", "媒体遥控", "焦点键盘", "标准控制器", "硬件键盘"].contains(signal.channel) { TraceUXFeedback.data() }
            } else if !["系统音量", "音频路由/HFP", "音频中断/语音"].contains(signal.channel) { TraceUXFeedback.data() }
        }
        .onChange(of: engine.guidedPreview?.groups.last?.phase) { oldPhase, newPhase in
            guard oldPhase != newPhase, let newPhase else { return }
            switch newPhase {
            // Instructions are shown visually, not with the same pulse as received data.
            case .pressing: if automaticMode { TraceUXFeedback.step() }
            case .gap, .awaitingConfirmation: break
            case .prompted:
                if automaticMode, let group = engine.guidedPreview?.groups.last,
                   group.attempts.reduce(0, { $0 + $1.down + $1.media + $1.volume }) == 0 { TraceUXFeedback.issue() }
            default: break
            }
        }
        .onChange(of: engine.step) { oldStep, newStep in
            if oldStep != newStep && newStep == .done && !engine.saveError {
                let groups = engine.draft.operationEvidence?.guidedKeys?.groups ?? []
                if automaticMode && !groups.isEmpty && groups.flatMap(\.attempts).allSatisfy({ $0.down + $0.media + $0.volume == 0 }) { TraceUXFeedback.issue() }
                else { TraceUXFeedback.saved() }
            }
            if newStep == .switchToNinebot {
                autoFinalized = false
                if engine.draft.buttonOnly == true { mediaExpanded = false; marksExpanded = true }
                inputFocus = true
            }
        }
        .onChange(of: engine.cancelling) { _, cancelling in
            if pauseRequested && !cancelling { pauseRequested = false; if !engine.saveError && engine.pauseForReturn() { dismiss() } }
        }
        .onChange(of: engine.saveError) { _, failed in if failed { TraceUXFeedback.issue() } }
    }
    var body: some View {
        wizardEngineLifecycle
        .onChange(of: rideProbe.active) { _, active in
            if !active { saveRideIfCollecting() }
        }
        .onDisappear { handleWizardDisappear() }
        .onChange(of: phase) { _, value in if value != .active { autoRequested = false }; handleWizardSceneChange(value) }
        .onChange(of: inputFocus) { _, value in engine.setFocusedInputAvailable(value) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in if engine.saveError { engine.retrySave() } }
        .onChange(of: engine.importCompletion) { _, result in
            guard isViewVisible, let result, let request = importRequest, let ticket = presentation.ticket,
                  presentation.stage == .working else { return }
            importRequest = nil
            if automaticMode {
                presentation.finish(ticket); autoExportRevision = UUID()
                exportFeedback = result.success ? "日志已保存，将重新生成本轮 ZIP。" : "部分日志可能未保存，请核对记录后重试。已保留的原件会纳入本轮 ZIP。"
                return
            }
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
    // Keep lifecycle effects outside the result builder. The save guard and
    // stop/save/leave sequence are identical to the original callbacks.
    private func saveRideIfCollecting() {
        guard rideStage == 1 else { return }
        guard !rideSaving else { return }
        saveRide()
    }
    private func handleWizardDisappear() {
        rideProbe.stop(reason: "viewLeft")
        saveRideIfCollecting()
        leaveView()
    }
    private func handleWizardSceneChange(_ value: ScenePhase) {
        if value == .background {
            rideProbe.stop(reason: "background")
            saveRideIfCollecting()
            attemptedMedia = false
        }
        engine.sceneChanged(value)
        if value == .active && engine.step == .switchToNinebot { inputFocus = true }
    }
    private var returnRecommendation: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.uturn.backward.circle.fill").font(.title2).accessibilityHidden(true)
                Text("当前重点").font(.subheadline.weight(.semibold))
            }.foregroundStyle(Color(red: 0.76, green: 0.85, blue: 1))
            Text("找到返回键的信号").font(.title2.bold()).foregroundStyle(.white)
            Text("先让九号导航在仪表出画，再按提示测试返回键；然后换到音乐页对照。")
                .font(.subheadline).foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
            ReturnLabLaunchButton(enabled: engine.toolsAvailable && !presentingOrTransitioning && !gattBusy)
                .frame(height: returnButtonHeight)
            Text("停车通电后操作 · 无需打开工具与设置").font(.footnote).foregroundStyle(.white.opacity(0.80))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TraceAppearance.ink, in: RoundedRectangle(cornerRadius: 26))
    }
    private func primaryCircle(diameter: CGFloat) -> some View {
        let action = primaryAction
        return Button {
            // Resolve again at tap time, not from a stale rendered view.
            guard !presentingOrTransitioning else { return }
            switch primaryAction {
            case .start: guard !gattBusy, !BluetoothSurveyController.radioInUse else { return }; exportFeedback = ""; proceedWithoutTone = false; if automaticMode { startAutomaticRound() } else { engine.updateVehicleProfile(vehicleProfile); engine.startStep1(buttonOnly:mediaFocused) }
            case .pause: engine.cancelActive()
            case .finish: if engine.guideActive { engine.finishGuided(confirmed:false) }; openSheet(.choice(.finish))
            case .export: if batchMode { dismiss() } else if let onOpenRecords { onOpenRecords(engine.draft.id) } else { openSheet(.choice(.export)) }
            case .retry: if engine.recoveryNeedsChoice { openSheet(.choice(.recovery)) } else { engine.retrySave() }
            case .waiting: break
            }
        } label: {
            ZStack {
                Circle().fill(LinearGradient(colors: [TraceAppearance.primaryBlue, Color(red: 0.035, green: 0.22, blue: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1) }
                VStack(spacing: 10) {
                    if action == .waiting || action == .pause {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: action == .start ? "waveform" : action == .finish ? "stop.fill" : action == .export ? (batchMode ? "arrow.left" : "square.and.arrow.up") : "arrow.clockwise")
                            .font(.title2.weight(.semibold)).accessibilityHidden(true)
                    }
                    Text(action == .retry && engine.recoveryNeedsChoice ? "恢复记录" : batchMode && action == .export ? "返回任务清单" : action == .export && onOpenRecords != nil ? "前往记录" : action.title)
                        .font(.headline.weight(.semibold))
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
        .buttonStyle(TracePressStyle())
        .disabled(!action.enabled || presentingOrTransitioning)
        .disabled(gattBusy && action == .start)
        .opacity(action.enabled ? 1 : 0.76)
        .accessibilityLabel(action == .retry && engine.recoveryNeedsChoice ? "恢复记录" : batchMode && action == .export ? "返回任务清单" : action == .export && onOpenRecords != nil ? "前往记录" : action.accessibilityTitle)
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
                    if techDetailsExpanded, let ble = engine.draft.bleBroadcastStats, ble.totalCallbacks > 0 {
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

    private func mediaLabel(_ kind:B50MediaKind) -> String {
        switch kind {
        case .play: return "播放"
        case .pause: return "暂停"
        case .toggle: return "播放/暂停"
        case .next: return "下一曲"
        case .previous: return "上一曲"
        case .stop: return "停止"
        case .skipForward: return "向前跳过"
        case .skipBackward: return "向后跳过"
        case .seekForward: return "快进（阶段）"
        case .seekBackward: return "快退（阶段）"
        case .like: return "喜欢/收藏"
        case .dislike: return "不喜欢"
        case .bookmark: return "书签/标记"
        case .changeRepeatMode: return "切换循环"
        case .changeShuffleMode: return "切换随机"
        case .changePlaybackRate: return "切换倍速"
        case .changePlaybackPosition: return "跳转进度"
        case .volume: return "音量变化"
        case .route: return "路由变化"
        case .observing: return "开始观察"
        case .suspended: return "暂停观察"
        case .testStarted: return "开始媒体测试"
        case .testStopped: return "结束媒体测试"
        case .testBlocked: return "其他音频占用"
        case .testFailed: return "媒体测试异常"
        case .interruption: return "音频中断(开始)"
        case .interruptionEnded: return "音频中断(结束)"
        case .secondaryAudioSilenced: return "次要音频提示(开始)"
        case .secondaryAudioResumed: return "次要音频提示(结束)"
        }
    }
    private func controllerStatusLabel(_ status: WizardControllerAvailability) -> String {
        switch status {
        case .notChecked: return "未检查"
        case .observing: return "已接入监听"
        case .noneOrAmbiguous: return "未发现"
        case .handlerOccupied: return "被占用"
        case .unsupported: return "不支持"
        case .paused: return "已暂停"
        }
    }
    private func keyboardStatusLabel(_ status: WizardKeyboardStatus) -> String {
        switch status {
        case .observing: return "系统键盘监听"
        case .focusFallback: return "焦点兜底监听"
        case .absent: return "未接入"
        case .handlerOccupied: return "被占用"
        case .paused: return "已暂停"
        }
    }
    private func guidedPhaseLabel(_ phase: WizardGuidedPhase) -> String {
        switch phase {
        case .confirmed: return "已完成确认"
        case .prompted: return "提示已结束（未人工确认）"
        case .cancelled: return "已取消"
        case .interrupted: return "已中断"
        case .awaitingConfirmation: return "待确认"
        case .preparing: return "准备中"
        case .pressing: return "按键中"
        case .gap: return "间隔中"
        }
    }
    private func liveKeyMatchCard(_ op: WizardOperationEvidence) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = engine.mediaTestEndsAt.map { max(0, Int(ceil($0.timeIntervalSince(context.date)))) } ?? 0
            let vol = op.mediaCapture?.lastVolume
            let volPercent = vol.map { Int(($0 * 100).rounded()) }
            let volEdge = vol.map { $0 <= 0.05 || $0 >= 0.95 } ?? false
            let hidTotal = op.inputCapture?.totalEvents ?? (op.controllerInputs.total + op.focusedInputs.total)
            let mediaTotal = op.mediaCapture?.remoteCount ?? 0
            let volTotal = op.mediaCapture?.counts["volume"] ?? 0
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("按键观察").font(.subheadline.weight(.semibold))
                        Text("已收到 \(hidTotal + mediaTotal + volTotal) 条公开事件")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if engine.mediaTestActive {
                        Button {
                            engine.renewMediaTest(); inputFocus = true
                        } label: {
                            Text("续时")
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(remaining <= 20 ? Color.orange : Color.blue.opacity(0.85), in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("wizard.mediaRenew")
                    }
                    Button {
                        engine.toggleMediaTest(); inputFocus = true
                    } label: {
                        Text(engine.mediaTestActive ? "停止(\(remaining)s)" : "播放测试音")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(engine.mediaTestActive ? (remaining <= 10 ? Color.orange : Color.green) : Color.blue, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(engine.guideActive)
                }
                if let signal = engine.lastLiveSignal {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("最近收到：\(signal.channel) · \(signal.detail)")
                            .font(.caption.weight(.medium)).lineLimit(1)
                        Spacer()
                        Text("+\(signal.elapsedSeconds, specifier: "%.1f")s")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Text(engine.mediaTestActive ? "测试音正在播放，请按下方提示操作。" : "建议播放测试音，再按提示操作。")
                        .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 6) {
                    let ctrlText = op.controllerAvailability == .observing ? "控制器:已接入" : "控制器:待命"
                    let kbdText = op.inputProbe?.keyboardStatus == .observing ? "键盘:系统" : "键盘:焦点"
                    let volText = volPercent.map { "音量:\($0)%" } ?? "音量:读取中"
                    Text(ctrlText).font(.caption2).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.10), in: Capsule())
                    Text(kbdText).font(.caption2).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.10), in: Capsule())
                    Text(volEdge ? "\(volText) ⚠" : volText).font(.caption2).padding(.horizontal, 8).padding(.vertical, 4)
                        .background((volEdge ? Color.orange : Color.secondary).opacity(0.14), in: Capsule())
                        .foregroundStyle(volEdge ? Color.orange : Color.primary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if volEdge {
                    Text("当前音量接近极限（0% 或 100%），请先手动调至 20%–80% 再测车把音量键。")
                        .font(.caption2).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("完整采集可先在音乐页测试。只测返回键时，请使用首页专项测试。")
                    .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
    private func nextStepHint(_ op: WizardOperationEvidence) -> String {
        let confirmedCount = (engine.guidedPreview ?? op.guidedKeys)?.groups.filter { $0.phase == .confirmed }.count ?? 0
        if engine.guideActive {
            return "正在逐键对照：跟着蓝色提示与震动按车把键，三次后点「我已实际按完三次」。"
        }
        if !engine.mediaTestActive {
            return confirmedCount > 0
                ? "已完成 \(confirmedCount) 组对照：可继续点「播放测试音」测其他键，或点上方蓝圈「结束」。"
                : "第 1 步：点下方蓝色「播放测试音」，然后直接按车把键观察实时匹配。"
        }
        return confirmedCount > 0
            ? "媒体遥控监听中：继续选下一个车把键对照，全部测完点上方蓝圈「结束」。"
            : "第 2 步：先按车把键看下方绿条，再点「上/下/左/右/确认/返回」逐键测三次。"
    }
    /// User-facing six-key flow; the evidence monitor is unchanged. A zero-event group is still useful.
    private var automaticPanel: some View {
        let group = engine.guidedPreview?.groups.last
        return VStack(alignment: .leading, spacing: 16) {
            if autoCount < WizardGuidedKeys.automaticPlan.count {
                Text("车把测试 · \(min(autoCount + 1, 7))/7").font(.headline)
                TraceProgressRail(value: Double(autoCount), total: 7, label: "操作提示进度，不代表收到数据")
                if automaticGroupCount >= WizardGuidedKeys.groupLimit {
                    Text("本轮重试次数已达上限，请提前保存。").font(.headline)
                } else if !engine.mediaTestActive {
                    Text("等待媒体控制连接").font(.title2.bold())
                    Text("确认系统蓝牙连接了车机，暂停其他音乐，音量保持中间。测试音必须正常启动；返回键本地退出也会记录为待核实。") .font(.subheadline).foregroundStyle(.secondary)
                    Button("启动测试音并继续") { autoRequested = true; attemptedMedia = true; retryGroup = group?.id ?? 0; engine.startAutomaticMedia() }
                        .buttonStyle(.borderedProminent).disabled(!engine.guideAvailable)
                } else if let group, group.phase.active {
                    let key = guidedKeyName(group.expected)
                    TraceMotionOrb(symbol: group.expected == .up ? "arrow.up" : group.expected == .down ? "arrow.down" : group.expected == .left ? "arrow.left" : group.expected == .right ? "arrow.right" : group.expected == .enter ? "checkmark.circle" : "arrow.uturn.backward",
                        side: 144, active: group.phase == .pressing && !reduceMotion, doublePress: group.doublePress == true)
                        .frame(maxWidth: .infinity)
                    Text(group.phase == .pressing ? (group.doublePress == true ? "现在快速双击中键" : "现在按一下\(key)键") : group.phase == .preparing ? "准备：\(group.doublePress == true ? "中键双击" : key + "键")" : "松开，等待提示")
                        .font(.title2.bold()).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                        .contentTransition(.opacity).animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: group.phase).accessibilityIdentifier("wizard.guided.prompt")
                    HStack(spacing: 12) {
                        ForEach(1...3, id: \.self) { n in
                            Capsule().fill(n <= group.attempts.count ? TraceAppearance.accent : Color.secondary.opacity(0.2))
                                .frame(width: n == group.attempts.count ? 24 : 10, height: 9)
                        }
                        Text("第 \(min(3, max(1, group.attempts.count)))/3 次").font(.headline.monospacedDigit())
                    }.frame(maxWidth: .infinity).animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: group.attempts.count)
                    if let deadline = group.deadline {
                        TimelineView(.periodic(from: .now, by: reduceMotion ? 1 : 0.1)) { _ in
                            let window = group.phase == .pressing ? WizardGuidedKeys.pressSeconds : group.phase == .preparing ? 1.5 : 1.0
                            TraceProgressRail(value: max(0, min(window, deadline - engine.guideElapsed)), total: window, label: "本次提示剩余时间", animated: false)
                        }
                    }
                } else if needsAutomaticRetry {
                    Text("上组提示被中断，请停车后重试。").font(.headline)
                    Button("重新测试当前键") { retryGroup = group?.id ?? 0; autoRequested = true }.buttonStyle(.borderedProminent)
                } else { Text(autoRequested ? "准备下一项…" : "继续本轮测试").font(.headline) }
                if let group {
                    let hits = group.attempts.reduce(0) { $0 + $1.down + $1.media + $1.volume }
                    TraceCandidateFeedback(count: hits)
                    if let attempt = group.attempts.last, let signal = engine.lastLiveSignal,
                       attempt.contains(signal.elapsedSeconds) { Text("本次最近回调：" + signal.detail).font(.caption).foregroundStyle(.secondary) }
                }
                if autoRequested && engine.mediaTestActive { Button("暂停自动提示") { autoRequested = false; if engine.guideActive { engine.finishGuided(confirmed: false) } }.buttonStyle(.bordered).accessibilityIdentifier("wizard.auto.pause") }
                if !autoRequested && engine.mediaTestActive && !needsAutomaticRetry && !engine.guideActive { Button("继续自动测试") { autoRequested = true }.buttonStyle(.borderedProminent) }
                Button("提前保存（未完成）") { autoRequested = false; if engine.guideActive { engine.finishGuided(confirmed: false) }; finishAutomaticRound() }.font(.subheadline).disabled(rideSaving).accessibilityIdentifier("wizard.auto.partial")
            } else {
                Text(automaticSupplemental ? "按键提示已完成" : autoRequested ? "正在自动保存" : "等待继续保存").font(.title2.bold())
                Text("只保存实际回调；零回调也会保留。").font(.caption).foregroundStyle(.secondary)
                if automaticSupplemental || rideStage == 1 {
                DisclosureGroup("按键结果", isExpanded: $keyResultsExpanded) {
                    if let groups = engine.guidedPreview?.groups {
                        ForEach(groups.filter { $0.phase == .prompted || $0.phase == .confirmed }, id: \.id) { item in
                            let hits = item.attempts.reduce(0) { $0 + $1.down + $1.media + $1.volume }
                            HStack {
                                Text(item.doublePress == true ? "中键双击" : guidedKeyName(item.expected))
                                Spacer()
                                Text(hits > 0 ? "\(hits) 条候选回调" : "未收到回调").foregroundStyle(hits > 0 ? Color.green : Color.orange)
                            }.font(.caption)
                        }
                    }
                }
                if rideStage == 1 {
                    // An in-progress or failed-to-save optional ride is never hidden in a disclosure.
                    Text(rideProbe.active ? "正在采集手机速度与运动数据" : "采集已停止，停稳后保存").font(.headline)
                    Text("定位 \(rideProbe.locationCount) 条 · IMU \(rideProbe.motionCount) 条").font(.caption.monospacedDigit())
                    if let rideFailure { Text(rideFailure).font(.caption).foregroundStyle(.orange) }
                    Button(rideSaving ? "正在保存…" : "停稳，结束并保存测速") { saveRide() }.buttonStyle(.borderedProminent).disabled(rideSaving).frame(minHeight: 44)
                } else {
                    Button { finishAutomaticRound() } label: {
                        Text("保存车把记录").frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.borderedProminent).disabled(engine.saveError || rideSaving || gattBusy).accessibilityIdentifier("wizard.auto.finishKeys")
                    DisclosureGroup("补充手机速度与投屏（可选）", isExpanded: $supplementalExpanded) {
                        if rideStage == 0 {
                            Text("仅采集手机 GPS 速度与惯性数据，不读取原厂车速。停车固定手机，最长 120 秒。") .font(.subheadline).foregroundStyle(.secondary)
                            Button("开始手机速度对照") {
                                guard !rideSaving, !rideProbe.active, rideStage == 0, !engine.saveError, !gattBusy else { return }
                                rideStage = 1; rideProbe.start(sessionID: engine.draft.id)
                                // A refused or unavailable start does not imply a successful test.
                                if !rideProbe.active { saveRideIfCollecting() }
                            }.disabled(rideSaving || engine.saveError || gattBusy).frame(minHeight: 44)
                                .accessibilityIdentifier("wizard.auto.optionalRide")
                        } else { Text("手机速度对照已保存。") .font(.caption).foregroundStyle(.secondary) }
                        Text("若已观察仪表投屏，请如实标记。") .font(.caption).foregroundStyle(.secondary)
                        Button("有出画，保存整轮") { finishAutomaticRound(visible:true) }.disabled(engine.saveError || gattBusy).frame(minHeight: 44)
                        Button("未出画，保存整轮") { finishAutomaticRound(visible:false) }.disabled(engine.saveError || gattBusy).frame(minHeight: 44)
                    }.accessibilityIdentifier("wizard.auto.supplemental")
                }
                } else {
                    if autoRequested && engine.guideAvailable && !gattBusy { ProgressView("正在准备本机记录与 ZIP") }
                    if !autoRequested || !engine.guideAvailable || gattBusy { Button("保存已有记录") { finishAutomaticRound() }.buttonStyle(.borderedProminent).disabled(engine.saveError || gattBusy || rideSaving) }
                }
            }
        }
    }
    private func saveRide() {
        guard !rideSaving else { return }
        rideSaving = true; rideProbe.stop(reason: "operatorStopped")
        let value = rideProbe.snapshot, root = StudioStorage.applicationSupport
        Task {
            do {
                guard let value else { throw CocoaError(.fileWriteUnknown) }
                try await Task.detached(priority: .utility) { try EvidenceCatalog.storeDiagnostic(value, id: value.id, kind: "ride", applicationSupport: root) }.value
                rideStage = 2; rideFailure = nil
            } catch { rideFailure = "测速记录未保存，请检查空间后重试。" }
            rideSaving = false
        }
    }
    private var simpleButtonOperationPanel: some View {
        let guide = engine.guidedPreview ?? engine.draft.operationEvidence?.guidedKeys
        let completed = guide?.completedRequiredCount ?? 0
        let active = engine.guideActive
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("已操作 \(completed) / 6 个键").font(.headline.monospacedDigit())
                Spacer(minLength: 4)
                Text("记录中").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            if engine.draft.operationEvidence?.simulated == true { Text(engine.draft.operationEvidence?.callbackSummary ?? "模拟观察").font(.caption).accessibilityIdentifier("wizard.operationStatus") }
            ProgressView(value: Double(completed), total: 6).accessibilityLabel("已人工确认操作的按键数，不代表捕获成功")
            if !active && completed == 0 && !engine.mediaTestActive && !proceedWithoutTone && guide?.groups.isEmpty != false && engine.guideAvailable {
                Text("先开启测试音").font(.title2.bold())
                Text("车把的切歌和确认键可能通过音乐指令发送。暂停其他音乐，音量调到中间，再点下方按钮。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button { engine.toggleMediaTest(); inputFocus = true } label: {
                    Label("播放测试音", systemImage: "speaker.wave.2").frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("wizard.mediaTest")
                if let media = engine.draft.operationEvidence?.mediaCapture, (media.counts["testBlocked"] ?? 0) > 0 || (media.counts["testFailed"] ?? 0) > 0 {
                    Text("测试音未启动。暂停其他音频后重试，或继续记录非媒体输入。") .font(.caption).foregroundStyle(.orange)
                }
                Button("不播放，继续测试") { proceedWithoutTone = true; inputFocus = true }
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                if !active && completed < 6 && !engine.mediaTestActive {
                    Button { engine.toggleMediaTest(); inputFocus = true } label: { Label("开启测试音", systemImage: "speaker.wave.2").frame(minHeight: 44) }
                        .buttonStyle(.bordered).disabled(!engine.guideAvailable).accessibilityIdentifier("wizard.mediaTest")
                }
                guidedKeyPanel
            }
            if let signal = engine.lastLiveSignal {
                Text("最近收到：" + signal.detail).font(.subheadline.weight(.medium)).foregroundStyle(TraceAppearance.accent)
                    .fixedSize(horizontal: false, vertical: true)
            } else { Text("尚无系统回调；仍可按提示完成。") .font(.subheadline).foregroundStyle(.secondary) }
            if !engine.guideAvailable && !active { Text("当前无法启动下一组。请检查保存状态、回到前台，或结束并保留现有记录。") .font(.caption).foregroundStyle(.orange) }
            if !active {
                Button {
                    guard !presentingOrTransitioning, !gattBusy else { return }
                    if completed == 6 { engine.finishWithoutProjection() } else { openSheet(.choice(.finish)) }
                } label: { Label(completed == 6 ? "完成并保存" : "提前结束并保存", systemImage: "checkmark.circle").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent).disabled(engine.saveError || presentingOrTransitioning || gattBusy)
                    .accessibilityIdentifier("wizard.end")
            }
            Text("轻点恢复输入观察").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle()).onTapGesture { inputFocus = true }
                .focusable().focused($inputFocus)
                .onKeyPress(keys: [.upArrow,.downArrow,.leftArrow,.rightArrow,.return,.escape,.space,.tab,.delete,.deleteForward,.home,.end,.pageUp,.pageDown], phases: [.down,.repeat,.up]) { press in
                    if let element = publicKeyElement(press.key) {
                        engine.observeFocusedKey(element, phase: press.phase == .up ? .up : press.phase == .repeat ? .repeated : .down)
                        return .handled
                    }
                    return .ignored
                }.onAppear { inputFocus = true }.onDisappear { inputFocus = false; engine.setFocusedInputAvailable(false) }
                .accessibilityIdentifier("wizard.inputArea")
            DisclosureGroup("采集详情", isExpanded: $techDetailsExpanded) {
                if let op = engine.draft.operationEvidence {
                    Text(op.callbackSummary).font(.caption).accessibilityIdentifier("wizard.operationStatus")
                    if let media = op.mediaCapture, let volume = media.lastVolume {
                        Text("系统音量：\(Int((volume * 100).rounded()))%") .font(.caption)
                        if volume <= 0.05 || volume >= 0.95 { Text("音量接近上下限，请手动调整后再测。") .font(.caption).foregroundStyle(.orange) }
                    }
                    if let probe = op.inputProbe {
                        Text("控制器 \(probe.controllerCount) · 键盘 \(keyboardStatusLabel(probe.keyboardStatus))").font(.caption)
                        Button("切换键盘监听路径") { engine.toggleKeyboardRoute(); inputFocus = true }.disabled(active).frame(minHeight: 44)
                    }
                    if let capture = op.inputCapture, let dropped = capture.queueDroppedEvents, dropped > 0 { Text("输入队列丢失 \(dropped) 条事件") .font(.caption).foregroundStyle(.orange) }
                    if op.limitReached { Text("已达到采集限制；已有数据保留。") .font(.caption).foregroundStyle(.orange) }
                }
                if engine.mediaTestActive { Button("停止测试音") { engine.toggleMediaTest(); inputFocus = true }.disabled(active).frame(minHeight: 44) }
                Text("系统回调、媒体回调和人工操作分别保存；不能证明每次物理按键已到达手机。") .font(.caption).foregroundStyle(.secondary)
            }.font(.subheadline).disabled(active)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var operationPanel: some View {
        VStack(spacing: 10) {
            if let op = engine.draft.operationEvidence {
                if !op.simulated {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.point.right.fill").foregroundStyle(.blue)
                        Text(nextStepHint(op)).font(.caption.weight(.medium)).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    liveKeyMatchCard(op)
                }
                if engine.draft.buttonOnly == true && !op.simulated {
                    Text("正在测试车把按键")
                        .font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("wizard.operationStatus")
                } else {
                    Text(op.callbackSummary)
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit().accessibilityIdentifier("wizard.operationStatus")
                }
                if !op.simulated {
                    if let probe = op.inputProbe {
                        DisclosureGroup("停车按键对照（逐键三次）",isExpanded:$marksExpanded) {
                            guidedKeyPanel
                        }.onChange(of: marksExpanded) { _, expanded in
                            if !expanded && engine.guideActive { engine.finishGuided(confirmed:false) }
                            inputFocus = true
                        }
                        DisclosureGroup("专业诊断详情（可选）", isExpanded: $techDetailsExpanded) {
                            VStack(spacing: 6) {
                                Text("标准按键 \(op.controllerInputs.total + op.focusedInputs.total) 次（本 App 收到）")
                                    .font(.caption2).foregroundStyle(.secondary)
                                Text("系统控制器：\(probe.controllerCount)（\(controllerStatusLabel(op.controllerAvailability))）· 键盘：\(keyboardStatusLabel(probe.keyboardStatus))")
                                    .font(.caption2).foregroundStyle(.secondary)
                                if let capture = op.inputCapture {
                                    Text("公开输入事件 \(capture.totalEvents) 次（含按下、松开及系统连发）· 来源 \(capture.sources.count + capture.omittedSources) 段")
                                        .font(.caption2).monospacedDigit()
                                    if let last = capture.lastEvent {
                                        Text("最近处理回调：\(WizardLiveSignal.inputDisplayName(last.element, phase: last.phase)) · 来源 #\(last.sourceID)")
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
                                    .font(.caption).disabled(engine.guideActive)
                            }
                            .padding(.top, 4)
                        }
                        .font(.caption)
                    }
                    DisclosureGroup("测试音详情（可选）",isExpanded:$mediaExpanded) {
                        Text("音量变化只代表系统状态，不能证明来自车把。媒体测试须先停止其他音乐，全程停车；仅播放短测试音，离开本页自动停止。")
                            .font(.caption2).foregroundStyle(.secondary)
                        if let media = op.mediaCapture {
                            if let level=media.lastVolume {
                                Text("当前系统音量：\(Int((level*100).rounded()))%（最近观察）").font(.caption.monospacedDigit().weight(.semibold))
                                if level <= 0.05 || level >= 0.95 { Text("接近音量上下限：按键可能不产生音量变化。请停车手动调整后重试。").font(.caption2).foregroundStyle(.orange) }
                            }
                            if let routes=media.lastRoutes { Text("音频输出类型：\(routes.isEmpty ? "无输出" : routes.joined(separator:" / "))").font(.caption2) }
                            Text("音量变化 \(media.counts["volume"] ?? 0) · 媒体回调 \(media.remoteCount) · 路由事件 \(media.counts["route"] ?? 0)").font(.caption).monospacedDigit()
                            if let directions=media.volumeDirections {
                                let unknown=max(0,(media.counts["volume"] ?? 0)-directions.values.reduce(0,+))
                                Text("音量 + \(directions["up"] ?? 0) / − \(directions["down"] ?? 0)；旧记录方向未知 \(unknown)").font(.caption2)
                            }
                            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:6) {
                                ForEach(B50MediaKind.allCases.filter(\.remote),id:\.rawValue) { kind in
                                    VStack(spacing:2) {
                                        Text(mediaLabel(kind)).font(.caption2)
                                        Text("\(media.counts[kind.rawValue] ?? 0)").font(.headline.monospacedDigit())
                                    }.frame(maxWidth:.infinity).padding(6).background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:8))
                                }
                            }
                            let recent=media.recentEvents ?? media.events
                            ForEach(Array(recent.suffix(12).reversed()),id:\.sequence) { event in
                                Text("+\(event.elapsedSeconds,specifier:"%.2f")s · \(mediaLabel(event.kind))\(event.seekPhase.map { " · \($0)" } ?? "")").font(.caption2.monospacedDigit())
                            }
                            if media.unretainedEvents > 0 { Text("未保留 \(media.unretainedEvents) 条媒体明细；完整总计和最近事件单独保留。").font(.caption2).foregroundStyle(.orange) }
                            if (media.counts["testBlocked"] ?? 0) > 0 { Text("检测到其他音频时会拒绝启动媒体测试。").font(.caption2).foregroundStyle(.orange) }
                        }
                        Button(engine.mediaTestActive ? "停止媒体测试" : "开始短音频媒体测试（有声音）") { engine.toggleMediaTest(); inputFocus = true }
                            .buttonStyle(.bordered).disabled(engine.guideActive).accessibilityIdentifier("wizard.mediaTest")
                    }
                    if let activity = op.activityObservation {
                        Text("增强模式回调 \(activity.deliveredCallbacks) 次（后台计数子集）")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if op.limitReached { Text("观察已达到时间或状态限制；已有证据保留。") .font(.caption).foregroundStyle(.orange) }
            }
                    Text("轻点这里恢复按键观察")
                        .font(.caption).foregroundStyle(.secondary).focusable().focused($inputFocus)
                        .onKeyPress(keys: [.upArrow,.downArrow,.leftArrow,.rightArrow,.return,.escape,.space,.tab,.delete,.deleteForward,.home,.end,.pageUp,.pageDown], phases: [.down,.repeat,.up]) { press in
                            if let element = publicKeyElement(press.key) {
                                engine.observeFocusedKey(element, phase: press.phase == .up ? .up : press.phase == .repeat ? .repeated : .down)
                                return .handled
                            }
                            return .ignored
                        }
                        .onAppear { inputFocus = true }.onTapGesture { inputFocus = true }.accessibilityIdentifier("wizard.inputArea")
                        .onDisappear { inputFocus = false; engine.setFocusedInputAvailable(false) }
            Text((engine.activityStatus == .unavailable || engine.activityStatus == .disabled)
                 ? "已使用 App 内实时状态与计时（单名额模式，不占额外侧载位）"
                 : engine.activityStatus.description)
                .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("wizard.activityStatus")
            Text("请保持本页打开；没有回调也可以完成测试。")
                .font(.caption2).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center)
    }
    private func guidedKeyName(_ key: WizardInputKind) -> String {
        switch key { case .up:return "上";case .down:return "下";case .left:return "左";case .right:return "右";case .enter:return "确认";case .escape:return "返回";case .space:return "空格" }
    }
    private var guidedKeyPanel: some View {
        let guide=engine.guidedPreview ?? engine.draft.operationEvidence?.guidedKeys
        let group=guide?.groups.last
        return VStack(spacing:10) {
            let ordered: [WizardInputKind] = [.up,.down,.left,.right,.enter,.escape]
            let next = guide?.nextRequiredKey ?? (guide == nil ? ordered.first : nil)
            if let next, !engine.guideActive {
                Button("测试下一个：\(guidedKeyName(next))键") {
                    if engine.mediaTestActive { engine.renewMediaTest() }
                    engine.markExpectedInput(next); inputFocus = true
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!engine.guideAvailable || (guide?.groups.count ?? 0) >= WizardGuidedKeys.groupLimit)
                    .accessibilityIdentifier("wizard.nextKey")
                if (guide?.groups.count ?? 0) >= WizardGuidedKeys.groupLimit { Text("已达本轮重测上限，请保存已有记录。 ").font(.caption).foregroundStyle(.orange) }
                if let group, group.phase == .interrupted || group.phase == .cancelled { Text("上一组未完成，可重新测试。 ").font(.caption).foregroundStyle(.orange) }
            } else if next == nil && !engine.guideActive {
                Text("六个键均已完成操作记录，可结束采集。").font(.headline)
            }
            if engine.guideActive { Text("每次只按一下并松开，共三次。") .font(.caption).foregroundStyle(.secondary) }
            if let group, group.phase.active || !mediaFocused {
                let key=guidedKeyName(group.expected)
                let title: String = {
                    switch group.phase {
                    case .preparing:return "准备：不要按键"
                    case .pressing:return "第 \(group.attempts.count)/3 次 · 现在按「\(key)」一次"
                    case .gap:return "松开，等待下一次提示"
                    case .awaitingConfirmation:return "三次提示结束 · 你实际按完了吗？"
                    case .confirmed:return "「\(key)」三次操作已由你确认"
                    case .prompted:return "「\(key)」提示已结束，回调以证据为准"
                    case .cancelled:return "已取消 · 保留已记录数据"
                    case .interrupted:return group.interruption == .timerDelayed ? "提示延迟过久 · 请重新测试「\(key)」" : "提示中断 · 请重新测试「\(key)」"
                    }
                }()
                Text(title).font(.headline).frame(maxWidth:.infinity,minHeight:46)
                    .padding(8).background(group.phase == .pressing ? Color.green.opacity(0.18) : Color.secondary.opacity(0.10),in:RoundedRectangle(cornerRadius:12))
                    .accessibilityIdentifier("wizard.guided.prompt")
                HStack(spacing:8) {
                    ForEach(1...3,id:\.self) { n in
                        let current=group.phase == .pressing && group.attempts.count == n
                        VStack(spacing:3) {
                            Text("第\(n)次").font(.caption)
                            Image(systemName:current ? "circle.fill" : group.attempts.count >= n ? "circle.inset.filled" : "circle")
                                .foregroundStyle(current ? Color.green : Color.secondary)
                        }.frame(maxWidth:.infinity)
                    }
                }
                if group.phase == .awaitingConfirmation {
                    Button("我已实际按完三次") { engine.finishGuided(confirmed:true);inputFocus=true }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("wizard.guided.confirm")
                }
                if group.phase.active {
                    Button("取消本组 / 没按完整") { engine.finishGuided(confirmed:false);inputFocus=true }
                        .buttonStyle(.bordered).accessibilityIdentifier("wizard.guided.cancel")
                }
                if !group.phase.timed {
                    let hitTotal = group.attempts.reduce(0) { $0 + $1.down + $1.media + $1.volume }
                    Text(hitTotal > 0 ? "本组时段收到 \(hitTotal) 条输入相关回调（待核实对应键）" : "本组时段暂未收到输入回调")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(hitTotal > 0 ? Color.green : Color.orange)
                    if techDetailsExpanded {
                        ForEach(group.attempts,id:\.number) { a in
                            Text("第\(a.number)次 · 按下 \(a.down) / 释放 \(a.up) / 连发 \(a.repeated) · 媒体 \(a.media) · 音量 \(a.volume)").font(.caption2.monospacedDigit())
                        }
                    }
                }
            }
            if mediaFocused, let group, group.phase == .confirmed {
                let hits = group.attempts.reduce(0) { $0 + $1.down + $1.media + $1.volume }
                Text("\(guidedKeyName(group.expected))键：已操作 · " + (hits > 0 ? "收到 \(hits) 条回调候选" : "未收到回调"))
                    .font(.caption).foregroundStyle(hits > 0 ? Color.secondary : Color.orange)
            }
            if !engine.guideActive {
            DisclosureGroup("手动选择 / 重测某个键") {
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible()),GridItem(.flexible())],spacing:8) {
                ForEach([WizardInputKind.up,.down,.left,.right,.enter,.escape],id:\.self) { kind in
                    Button { if engine.mediaTestActive { engine.renewMediaTest() }; engine.markExpectedInput(kind);inputFocus=true } label: {
                        VStack(spacing:4) {
                            Text(guidedKeyName(kind)).font(.headline)
                            if guide?.groups.contains(where:{$0.expected == kind && $0.phase == .confirmed}) == true {
                                Text("已做过对照").font(.caption2)
                            }
                        }.frame(maxWidth:.infinity,minHeight:44)
                    }.buttonStyle(.borderedProminent).tint(group?.expected == kind && engine.guideActive ? .blue : .gray)
                    .disabled(engine.guideActive || !engine.guideAvailable || (guide?.groups.count ?? 0) >= WizardGuidedKeys.groupLimit)
                    .accessibilityIdentifier("wizard.guided."+kind.rawValue)
                }
            }
            }
            }
            if engine.draft.captureBuild != "0.9.80-B108" { Text("历史采集版本不能用于本版本验收，请结束并新建一轮。 ").font(.caption2).foregroundStyle(.orange) }
            if !mediaFocused { Text("已记录 \(guide?.groups.filter { $0.phase == .confirmed }.count ?? 0) 组。人工确认不等于抓到信号。").font(.caption2).foregroundStyle(.secondary) }
        }
    }
    private var resultPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if batchMode {
                Button("新建一轮（保留已保存记录）") { engine.reset(); synchronizeSessionMode() }.disabled(engine.saveError || presentingOrTransitioning || gattBusy).frame(minHeight: 44)
                Button("单独导出或补充日志（可选）") { openSheet(.choice(.export)) }.disabled(engine.saveError || presentingOrTransitioning).frame(minHeight: 44)
            }
            if let text = engine.reportJSON() {
                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = text
                        exportFeedback = "已复制脱敏报告（\(text.count) 字符），可直接粘贴发微信。"
                    } label: {
                        Label("一键复制报告（发微信）", systemImage: "doc.on.doc")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.saveError || engine.importing)
                }
            }
            Text(engine.draft.outcome == .visible ? "用户确认仪表出画" : engine.draft.outcome == .notTested ? "本轮未测试投屏（车把专项）" : "用户报告未出画").accessibilityIdentifier("wizard.outcome")
            Text(engine.draft.originalsPurged == true ? "历史原件已清理；诊断摘要仍保留" : engine.draft.localLogs.isEmpty ? "系统日志：未导入（仅有观察摘要）" : "本机原件：\(engine.draft.localLogs.count) 份；覆盖范围未确认").accessibilityIdentifier("wizard.logStatus")
            if engine.draft.metadataBudget != nil {
                Text("报告明细已限量保存；总计和文件校验信息仍保留，省略数已写入报告。")
                    .font(.caption).foregroundStyle(.orange).accessibilityIdentifier("wizard.metadataBudget")
            }
            Text(engine.draft.operationResultDescription)
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("wizard.operationResult")
            if engine.draft.captureBuild == nil { Text("历史会话采集版本未知，不能作为当前版本实车验收。请新建一轮。") .font(.caption).foregroundStyle(.orange) }
            if engine.draft.buttonOnly == true { Text("本轮操作阶段主动停用 BLE 广播；前后采样独立保留。") .font(.caption) }
            if let op=engine.draft.operationEvidence, !op.simulated,
               (op.inputCapture?.totalEvents ?? (op.controllerInputs.total+op.focusedInputs.total)) == 0,
               (op.mediaCapture?.remoteCount ?? 0) == 0, engine.draft.localLogs.isEmpty {
                Text("未获得标准按键或媒体遥控证据，且没有系统日志。请导入同一轮 Apple 蓝牙日志；当前不能判断车把是否发出数据。") .font(.caption).foregroundStyle(.orange)
            }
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
                            if let guide=op.guidedKeys {
                                Text("逐键对照：\(guide.groups.filter{$0.phase == .confirmed}.count) 组人工确认 / \(guide.groups.count) 组记录（非真实按键数）").font(.caption)
                                ForEach(guide.groups,id:\.id) { group in
                                    let hidHits = group.attempts.reduce(0) { $0 + $1.down }
                                    let mediaHits = group.attempts.reduce(0) { $0 + $1.media }
                                    let volHits = group.attempts.reduce(0) { $0 + $1.volume }
                                    Text("\(guidedKeyName(group.expected)) · \(guidedPhaseLabel(group.phase)) · HID \(hidHits) / 媒体 \(mediaHits) / 音量 \(volHits)").font(.caption2)
                                }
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
                    if mediaFocused {
                        Section("提前结束测试？") {
                            Button("保存已完成的按键记录") { select(.finishWithoutProjection, sheetID: sheetID) }.accessibilityIdentifier("wizard.notTested")
                        }
                    } else { Section("确认仪表实际结果") {
                        Button("仪表已出画") { select(.finish(true), sheetID: sheetID) }.accessibilityIdentifier("wizard.visible")
                        Button("未出画 / 连接失败") { select(.finish(false), sheetID: sheetID) }.accessibilityIdentifier("wizard.missing")
                        Button("本轮仅测按键 / 未测试投屏") { select(.finishWithoutProjection, sheetID: sheetID) }.accessibilityIdentifier("wizard.notTested")
                    }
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
            UnifiedAdvancedTools()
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
                Section {
                    NavigationLink { ReturnKeyLabEntryView(historyOnly: true) } label: { Label("返回键测试记录", systemImage: "arrow.uturn.backward.circle") }
                }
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
        case .finishWithoutProjection:
            presentation.finish(ticket)
            guard engine.step == .switchToNinebot else { return }
            engine.finishWithoutProjection()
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
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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
