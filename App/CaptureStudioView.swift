import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine
#if canImport(CryptoKit)
import CryptoKit
#endif

enum StudioStorage {
    static var applicationSupport: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if ProcessInfo.processInfo.arguments.contains("--ui-testing"),
           let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--wizard-test-id=") }),
           let id = UUID(uuidString: String(arg.dropFirst("--wizard-test-id=".count))) {
            return root.appendingPathComponent("DataStudioUITest-" + id.uuidString, isDirectory: true)
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            return root.appendingPathComponent("DataStudioUITest", isDirectory: true)
        }
        return root
    }
}

enum StudioRoute: String, CaseIterable, Identifiable {
    case fullCapture, buttons, returnLab, bluetooth, projection, logs, automatic, vehicleSpeed, vehicleLink
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "一键采集"
        case .vehicleSpeed: return "实时速度专项"
        case .vehicleLink: return "车辆 BLE 连接"
        case .fullCapture: return "综合采集"
        case .buttons: return "车把六键测试"
        case .returnLab: return "返回键实验"
        case .bluetooth: return "蓝牙数据"
        case .projection: return "投屏与网络"
        case .logs: return "系统日志"
        }
    }
    var subtitle: String {
        switch self {
        case .automatic: return "自动媒体按键与连接环境"
        case .vehicleSpeed: return "原厂车速 · GPS · IMU"
        case .vehicleLink: return "独立授权并验证原厂车速"
        case .fullCapture: return "按步骤记录完整一轮"
        case .buttons: return "跟随提示按六个实体键"
        case .returnLab: return "返回短按、长按与网页观察"
        case .bluetooth: return "原始广播 · GATT 通知"
        case .projection: return "仪表画面 · 手机状态"
        case .logs: return "保留原件 · 离线检查"
        }
    }
    var symbol: String {
        switch self {
        case .automatic: return "waveform.path.ecg"
        case .vehicleSpeed: return "speedometer"
        case .vehicleLink: return "antenna.radiowaves.left.and.right"
        case .fullCapture: return "waveform.path.ecg"
        case .buttons: return "gamecontroller"
        case .returnLab: return "arrow.uturn.backward"
        case .bluetooth: return "antenna.radiowaves.left.and.right"
        case .projection: return "display"
        case .logs: return "doc.text.magnifyingglass"
        }
    }
    var color: Color {
        switch self {
        case .automatic: return TraceAppearance.accent
        case .vehicleSpeed: return .blue
        case .vehicleLink: return .teal
        case .fullCapture: return TraceAppearance.accent
        case .buttons: return .indigo
        case .returnLab: return .purple
        case .bluetooth: return .teal
        case .projection: return .blue
        case .logs: return .orange
        }
    }
    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .automatic: OneButtonWizardView(launchMode: .automatic, studioMode: true)
        case .vehicleSpeed: SpeedCaptureView(connectionOnly: false, autoPrepare: true)
        case .vehicleLink: SpeedCaptureView(connectionOnly: true)
        case .fullCapture: OneButtonWizardView(launchMode: .full, studioMode: true)
        case .buttons: OneButtonWizardView(launchMode: .buttons, studioMode: true)
        case .returnLab: StudioReturnEntryView()
        case .bluetooth: StudioBluetoothEntryView()
        case .projection: ProjectionSurveyView()
        case .logs: StudioLogImportView()
        }
    }
}

// A guided round routes to the existing independent capture pages, never
// starts hardware implicitly, and persists user decisions independently of logs.
@MainActor
private final class StudioBatchModel: ObservableObject {
    @Published private(set) var plan: StudioBatchPlan?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var restoreFailed = false
    @Published private(set) var reviewedStep: StudioBatchStep?
    @Published private(set) var reviewedFiles: [EvidenceCatalog.Record] = []
    @Published private(set) var reviewError: String?
    @Published private(set) var reviewing = false
    @Published private(set) var latestConfirmed: StudioBatchStep?
    private var reviewID = UUID()
    private var reviewTask: Task<Void, Never>?
    func invalidateReview() {
        reviewTask?.cancel(); reviewTask = nil; reviewID = UUID(); reviewedStep = nil; reviewedFiles = []; reviewError = nil; reviewing = false
    }
    func review(_ step: StudioBatchStep) {
        guard !busy, !restoreFailed, let plan, plan.current == step, !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else { return }
        invalidateReview(); reviewing = true
        let token = reviewID, root = StudioStorage.applicationSupport
        reviewTask = Task { [weak self] in
            do {
                let job = Task.detached(priority: .utility) {
                    let inventory = try EvidenceCatalog.scan(applicationSupport: root)
                    guard inventory.omittedRecords == 0 && inventory.unreadableFiles == 0 else { throw EvidenceCatalog.Failure.ioFailure }
                    return plan.stepCandidates(for: step, in: inventory.records)
                }
                let files = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                guard let self, self.reviewID == token, self.plan?.id == plan.id, self.plan?.current == step else { return }
                self.reviewTask = nil; self.reviewing = false; self.reviewedStep = step; self.reviewedFiles = files
            } catch {
                guard let self, self.reviewID == token else { return }
                self.reviewTask = nil; self.reviewing = false; self.reviewedStep = step; self.reviewError = "暂时无法核对本轮文件。请刷新重试；已有原件不会删除。"
            }
        }
    }
    init() { DispatchQueue.main.async { [weak self] in self?.reload() } }
    func reload() {
        guard !busy else { return }
        do { plan = try EvidenceCatalog.loadBatchPlan(applicationSupport: StudioStorage.applicationSupport); restoreFailed = false; error = nil }
        catch { restoreFailed = true; self.error = "无法读取上次任务。解锁手机后重试；原始采集文件不受影响。" }
    }
    func start(_ goal: StudioBatchGoal) {
        guard !busy, !restoreFailed, !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else { return }
        invalidateReview(); latestConfirmed = nil; busy = true; error = nil
        let root = StudioStorage.applicationSupport
        Task { [weak self] in
            do {
                let next = try await Task.detached(priority: .utility) {
                    let inventory = try EvidenceCatalog.scan(applicationSupport: root)
                    // Do not claim a clean baseline if some history was not enumerated.
                    guard inventory.omittedRecords == 0 && inventory.unreadableFiles == 0 else { throw EvidenceCatalog.Failure.ioFailure }
                    let plan = StudioBatchPlan(goal: goal, records: inventory.records)
                    try EvidenceCatalog.saveBatchPlan(plan, applicationSupport: root)
                    return plan
                }.value
                self?.plan = next; TraceUXFeedback.step()
            } catch { self?.error = "无法建立本轮文件基线。请解锁手机、检查空间或到记录页检查不可读文件；仍可单独采集并手动批量导出。" }
            self?.busy = false
        }
    }
    func set(_ outcome: StudioBatchOutcome?, for step: StudioBatchStep) {
        guard !busy, !restoreFailed, var next = plan else { return }
        guard !reviewing, !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else { return }
        // A late confirmation must never advance a different current step.
        guard outcome == nil || next.current == step else { return }
        if outcome == .operated { guard reviewedStep == step, !reviewedFiles.isEmpty, reviewError == nil else { return } }
        next.set(outcome, for: step)
        do {
            try EvidenceCatalog.saveBatchPlan(next, applicationSupport: StudioStorage.applicationSupport); plan = next; error = nil
            invalidateReview()
            latestConfirmed = outcome == .operated ? step : nil
            if outcome == .operated { TraceUXFeedback.saved() } else { TraceUXFeedback.step() }
        }
        catch { self.error = "步骤状态未保存，请重试；采集原件仍保留。" }
    }
    func finish(_ completion: @escaping () -> Void) {
        guard !busy, !restoreFailed, !reviewing, !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse, let plan, plan.current == nil else { return }
        busy = true; error = nil
        let root = StudioStorage.applicationSupport
        Task { [weak self] in
            do {
                try await Task.detached(priority: .utility) {
                    try EvidenceCatalog.storeDiagnostic(plan.summary, id: plan.reportID, kind: "batch", applicationSupport: root)
                }.value
                self?.busy = false; TraceUXFeedback.saved(); completion()
            } catch { self?.busy = false; self?.error = "任务清单尚未保存。请检查空间并重试；也可直接到记录页查看已有原件。" }
        }
    }
}
private extension StudioBatchGoal {
    var title: String { switch self { case .keys: return "车把按键"; case .projection: return "投屏与连接"; case .complete: return "完整采集" } }
    var subtitle: String { switch self {
        case .keys: return "按键、返回键与蓝牙证据"
        case .projection: return "出画、启动、蓝牙与网络对照"
        case .complete: return "按键、投屏、连接及补充日志"
    } }
    var symbol: String { switch self { case .keys: return "gamecontroller"; case .projection: return "display"; case .complete: return "checklist" } }
}
private extension StudioBatchStep {
    var guide: TraceTaskGuide { switch self {
        case .full: return .full; case .buttons: return .buttons; case .returnLab: return .returnLab
        case .radio: return .radio; case .gatt: return .gatt; case .projection: return .projection
        case .legacyCapture: return .legacyCapture; case .network: return .network; case .logs: return .logs; case .pklg: return .pklg
    } }
    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .full: OneButtonWizardView(launchMode: .full, studioMode: true, batchMode: true)
        case .buttons: OneButtonWizardView(launchMode: .buttons, studioMode: true, batchMode: true)
        case .returnLab: StudioReturnEntryView()
        case .radio: BluetoothSurveyView()
        case .gatt: GATTHandlebarLabView()
        case .projection: ProjectionSurveyView()
        case .legacyCapture: CaptureGuide()
        case .network: DashboardLANProbeView()
        case .logs: StudioLogImportView()
        case .pklg: PKLGQuickFilterView()
        }
    }
    var optionalNote: String {
        switch self {
        case .radio: return "仅选自己的设备；不需要与 GATT 同时运行。"
        case .gatt: return "先结束占用车辆连接的其他实验；无法获准订阅就跳过。"
        case .network: return "仅在已知本人端点时使用；先测投屏前，再测投屏后。"
        case .legacyCapture: return "需要系统日志时才做认证 / 启动 / 保活。每种目标分别操作，原件可最后打包。"
        case .logs, .pklg: return "没有日志可以跳过，稍后从记录页补充；不必重复导入相同文件。"
        default: return "完成本页操作并等待保存；无回调也可以保留真实记录。"
        }
    }
}
private extension StudioBatchOutcome {
    var title: String { switch self { case .operated: return "已处理"; case .noResult: return "未取得结果"; case .skipped: return "已跳过" } }
    var symbol: String { switch self { case .operated: return "checkmark.circle"; case .noResult: return "exclamationmark.circle"; case .skipped: return "forward.end" } }
}
@MainActor
private struct StudioBatchView: View {
    @ObservedObject var model: StudioBatchModel
    var openRecords: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var opened: StudioBatchStep?
    @State private var presentingStep = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var newGoal: StudioBatchGoal?
    @State private var replacing = false
    @State private var showGoals = false
    @ObservedObject private var gatt = GATTObservationController.shared
    private var gattBusy: Bool { gatt.blocksOtherCapture }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let plan = model.plan, !showGoals {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(plan.goal.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text("\(plan.handled) / \(plan.goal.steps.count) 项已处理 · \(plan.skipped) 项跳过").font(.headline).monospacedDigit()
                        ProgressView(value: Double(plan.handled), total: Double(plan.goal.steps.count)).accessibilityLabel("任务处理进度，非信号采集成功率")
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: plan.handled)
                        Text("已操作 \(plan.outcomes.values.filter { $0 == .operated }.count) · 无结果 \(plan.outcomes.values.filter { $0 == .noResult }.count)")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        Text("每项结束后保存本机，不用逐项分享。旧版操作标记不代表文件已核对。") .font(.subheadline).foregroundStyle(.secondary)
                    }.studioCard()
                    if let confirmed = model.latestConfirmed {
                        TraceUXGuide(title: "记录已确认 · " + confirmed.guide.content.title, detail: "步骤状态已保存；最后统一导出。", symbol: "checkmark.circle.fill", tint: .green).studioCard().id(confirmed)
                    }
                    if let step = plan.current {
                        currentCard(step, plan: plan)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("已处理所有计划步骤", systemImage: "checklist").font(.title2.bold())
                            Text("这只是操作清单，不代表各项采集成功。到记录页检查本轮候选文件，补齐需要的原件，再统一生成 ZIP。") .font(.subheadline).foregroundStyle(.secondary)
                            Button { model.finish { dismiss(); openRecords() } } label: {
                                Label("检查记录并统一导出", systemImage: "archivebox").frame(maxWidth: .infinity, minHeight: 44)
                            }.buttonStyle(.borderedProminent).disabled(model.busy || model.restoreFailed || gattBusy).accessibilityIdentifier("batch.review")
                        }.studioCard()
                    }
                    DisclosureGroup("全部任务 · 可重做") {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(plan.goal.steps) { step in
                                HStack(alignment: .top) {
                                    TraceStateIcon(symbol: plan.outcomes[step] == .operated ? "checkmark.circle.fill" : plan.outcomes[step]?.symbol ?? "circle", tint: plan.outcomes[step] == .operated ? .green : plan.outcomes[step] == .noResult ? .orange : .secondary, token: plan.outcomes[step] == .operated ? 1 : 0)
                                    Text(step.guide.content.title).font(.subheadline.weight(.medium))
                                    Spacer(minLength: 8)
                                    if let outcome = plan.outcomes[step] {
                                        Button { model.set(nil, for: step); if model.plan?.outcomes[step] == nil { opened = nil } } label: { Text(outcome.title + " · 重做").font(.caption).frame(minHeight: 44) }.disabled(model.busy || model.restoreFailed || model.reviewing || gattBusy)
                                    } else { Text(step == plan.current ? "当前" : "待处理").font(.caption).foregroundStyle(.secondary).frame(minHeight: 44) }
                                }
                            }
                        }.padding(.top, 8)
                    }.studioCard()
                    Button("另建采集计划") { showGoals = true }.disabled(model.busy || model.restoreFailed || gattBusy).frame(minHeight: 44)
                } else {
                    Text("想采集什么？").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("停车通电后选一个目标。App 会安排顺序，你只需操作车辆并确认实际结果。") .font(.subheadline).foregroundStyle(.secondary)
                    ForEach(StudioBatchGoal.allCases) { goal in
                        Button {
                            if model.plan == nil { model.start(goal); showGoals = false }
                            else { newGoal = goal; replacing = true }
                        } label: {
                            StudioDestinationCard(title: goal.title, detail: goal.subtitle + " · \(goal.steps.count) 项", symbol: goal.symbol, tint: TraceAppearance.accent)
                        }.buttonStyle(.plain).disabled(model.busy || model.restoreFailed || gattBusy).accessibilityIdentifier("batch.goal." + goal.rawValue)
                    }
                    if model.plan != nil { Button("继续上次计划") { showGoals = false }.frame(minHeight: 44) }
                }
                if model.busy { ProgressView("正在保留任务状态…") }
                if let error = model.error {
                    TraceUXGuide(title: "需要检查", detail: error, symbol: "exclamationmark.circle", tint: .orange).studioCard()
                    if model.restoreFailed { Button("重新读取计划") { model.reload() }.frame(minHeight: 44) }
                }
                Button("查看已保存记录") { dismiss(); openRecords() }.disabled(model.busy || model.reviewing).frame(minHeight: 44)
                Text("本轮候选按文件身份差异及本轮 PKLG 明确引用的原件筛选，不自动判断车辆或日志轮次。导出前可增删；仅分享给授权接收方。") .font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 660).frame(maxWidth: .infinity)
        }.background(TraceAppearance.canvas).navigationTitle("本轮采集").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.busy).interactiveDismissDisabled(model.busy)
        .navigationDestination(isPresented: $presentingStep) {
            if let opened { opened.destination.toolbar(.hidden, for: .tabBar) }
        }
        .onChange(of: presentingStep) { _, visible in
            if !visible, let opened { model.review(opened) }
        }
        .onChange(of: gatt.phase) { _, _ in
            if !gattBusy && !presentingStep, let opened { model.review(opened) }
        }
        .confirmationDialog("另建采集计划？", isPresented: $replacing, titleVisibility: .visible) {
            Button("新建计划") { if let goal = newGoal { model.start(goal); showGoals = false; opened = nil }; newGoal = nil }
            Button("取消", role: .cancel) { newGoal = nil }
        } message: { Text("只替换任务清单及本轮候选范围，之前保存的采集文件和 ZIP 均保留。") }
    }
    private func currentCard(_ step: StudioBatchStep, plan: StudioBatchPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("当前任务 · " + step.guide.content.title, systemImage: step.guide.content.symbol).font(.title2.bold())
            let content = step.guide.content
            if let first = content.steps.first, model.reviewedStep != step { TraceUXGuide(title: first.0, detail: first.1) }
            if model.reviewedStep != step { Text(step.optionalNote).font(.caption).foregroundStyle(.secondary) }
            if gattBusy {
                TraceUXGuide(title: "蓝牙直连尚未结束", detail: "先结束并等候保存完成，再继续其他步骤。", symbol: "antenna.radiowaves.left.and.right", tint: .orange)
                Button("结束蓝牙直连并保存") { gatt.stopAll(reason: "batch_transition") }.disabled(gatt.finalizing).frame(minHeight: 44)
            }
            if model.reviewing { ProgressView("正在核对本轮保存的文件…") }
            if model.reviewedStep == step {
                if let error = model.reviewError {
                    TraceUXGuide(title: "暂未核对", detail: error, symbol: "exclamationmark.circle", tint: .orange)
                } else if !model.reviewedFiles.isEmpty {
                    TraceUXGuide(title: "找到 \(model.reviewedFiles.count) 份本轮相关文件", detail: "核对后确认本项；其中 \(model.reviewedFiles.filter(\.incomplete).count) 份标记不完整。文件关联不是硬件成功证明。", symbol: "doc.badge.checkmark", tint: TraceAppearance.accent)
                    DisclosureGroup("查看相关文件") { ForEach(model.reviewedFiles) { file in Text(file.name).font(.caption).textSelection(.enabled) } }
                } else {
                    TraceUXGuide(title: "未找到本轮相关文件", detail: "可以返回测试页重做，或按实际情况选择无结果。", symbol: "exclamationmark.circle", tint: .orange)
                }
            }
            if model.reviewedStep == step && !model.reviewedFiles.isEmpty && model.reviewError == nil {
                Button("确认记录，继续下一项") { model.set(.operated, for: step); if model.plan?.outcomes[step] == .operated { opened = nil } }
                    .buttonStyle(.borderedProminent).frame(maxWidth: .infinity, minHeight: 44).disabled(model.busy || model.restoreFailed || model.reviewing || gattBusy).accessibilityIdentifier("batch.operated")
            }
            Button {
                guard !presentingStep else { return }
                model.invalidateReview(); opened = step; presentingStep = true
            } label: {
                Label(opened == step ? "返回本项 / 重测" : "打开本项", systemImage: "arrow.right.circle").frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.borderedProminent).tint(model.reviewedStep == step && !model.reviewedFiles.isEmpty && model.reviewError == nil ? .secondary : TraceAppearance.accent).disabled(model.busy || model.restoreFailed || model.reviewing || (gattBusy && step != .gatt)).accessibilityIdentifier("batch.openStep")
            Button(opened == step || model.reviewedStep == step ? "刷新核对结果" : "已测试过？核对本轮文件") { model.review(step) }.disabled(model.busy || model.reviewing || gattBusy).frame(minHeight: 44)
            if opened == step || model.reviewedStep == step {
                Button("未取得结果，继续") { model.set(.noResult, for: step); if model.plan?.outcomes[step] == .noResult { opened = nil } }.frame(minHeight: 44).disabled(model.busy || model.restoreFailed || model.reviewing || gattBusy).accessibilityIdentifier("batch.noResult")
            }
            Button("暂不测试，跳过") { model.set(.skipped, for: step); if model.plan?.outcomes[step] == .skipped { opened = nil } }.frame(minHeight: 44).disabled(model.busy || model.restoreFailed || model.reviewing || gattBusy).accessibilityIdentifier("batch.skip")
            TraceTaskHelp(task: step.guide)
        }.studioCard()
    }
}

@MainActor
struct CaptureStudioView: View {
    @State private var tab = 0
    @State private var capturePath: [StudioRoute] = []
    @State private var preferredSessionID: UUID?
    @StateObject private var batch = StudioBatchModel()
    @State private var didCheckAutomaticSpeed = false
    @State private var tools = false
    @State private var homeVisible = true
    @Environment(\.scenePhase) private var autoConnectScenePhase
    @State private var automaticRetryCount = 0
    @State private var protectedDataGeneration = 0
    @AppStorage("trace.speed.autoConnectOnLaunch") private var autoConnectSpeed = true
    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $capturePath) {
                StudioHomeView(path: $capturePath, batch: batch, tools: $tools, homeVisible: $homeVisible, openRecords: { preferredSessionID = nil; capturePath = []; tab = 1 })
                    .navigationDestination(for: StudioRoute.self) { route in
                        if route == .buttons || route == .fullCapture || route == .automatic {
                            OneButtonWizardView(launchMode: route == .automatic ? .automatic : route == .buttons ? .buttons : .full, studioMode: true, onOpenRecords: { sessionID in
                                preferredSessionID = sessionID; capturePath = []; tab = 1
                            }).toolbar(.hidden, for: .tabBar)
                        } else { route.destination.toolbar(.hidden, for: .tabBar) }
                    }
            }
                .tabItem { Label("采集", systemImage: "waveform") }.tag(0)
                .accessibilityIdentifier("studio.tab.capture")
            NavigationStack { StudioDataCenterView(batch: batch, preferredSessionID: $preferredSessionID) }
                .tabItem { Label("记录", systemImage: "tray.full") }.tag(1)
                .accessibilityIdentifier("studio.tab.records")
        }.tint(TraceAppearance.accent)
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            protectedDataGeneration += 1
        }
        // Automatic entry is a launch convenience, not an interruption of a user-selected task.
        .onChange(of: tab) { _, value in if value != 0 { didCheckAutomaticSpeed = true } }
        .onChange(of: tools) { _, value in if value { didCheckAutomaticSpeed = true } }
        .onChange(of: homeVisible) { _, value in if !value { didCheckAutomaticSpeed = true } }
        .onChange(of: capturePath) { _, value in if !value.isEmpty { didCheckAutomaticSpeed = true } }
        .task(id:"\(autoConnectScenePhase)-\(protectedDataGeneration)") { await checkAutomaticSpeed() }
    }
    @MainActor private func checkAutomaticSpeed() async {
        guard !ProcessInfo.processInfo.arguments.contains("--ui-testing"), autoConnectScenePhase == .active,!didCheckAutomaticSpeed,autoConnectSpeed,tab==0,capturePath.isEmpty,homeVisible,!tools else {return}
        // Temporary Keychain failure gets bounded retries, plus another active
        // scene opportunity. No automatic enrollment or replacement of keys.
        automaticRetryCount=0
        while !Task.isCancelled && automaticRetryCount<4 && capturePath.isEmpty && tab==0 && autoConnectSpeed && homeVisible && !tools && !didCheckAutomaticSpeed {
            if SpeedVehicleConnection.hasPendingAuthorization { didCheckAutomaticSpeed=true; return }
            switch SpeedVehicleConnection.automaticEntryStatus {
            case .missing,.corrupt: didCheckAutomaticSpeed=true;return
            case .available:
                guard !GATTObservationController.shared.blocksOtherCapture,!BluetoothSurveyController.radioInUse else {break}
                didCheckAutomaticSpeed=true;capturePath.append(.vehicleLink);return
            case .unavailable: break
            }
            automaticRetryCount += 1
            do {try await Task.sleep(nanoseconds:1_000_000_000)} catch {return}
        }
    }
}

@MainActor
private struct StudioHomeView: View {
    @Binding var path: [StudioRoute]
    @ObservedObject var batch: StudioBatchModel
    var openRecords: () -> Void
    @ObservedObject private var gatt = GATTObservationController.shared
    @Binding var tools: Bool
    @Binding var homeVisible: Bool
    @State private var pendingAuthorization = false
    @State private var speedBusy = SpeedVehicleConnection.radioInUse
    @Environment(\.scenePhase) private var homeScenePhase
    private var gattBusy: Bool { gatt.blocksOtherCapture }
    init(path: Binding<[StudioRoute]>, batch: StudioBatchModel, tools: Binding<Bool>, homeVisible: Binding<Bool>, openRecords: @escaping () -> Void) {
        self._path = path
        self._batch = ObservedObject(wrappedValue: batch)
        self._tools = tools
        self._homeVisible = homeVisible
        self.openRecords = openRecords
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                homeHeading
                busyNotice
                connectionEntry
                speedEntry
                handlebarEntry
                secondaryEntries
                Text("原始数据仅保留在本机，按需导出。")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(TraceAppearance.canvas)
        .navigationTitle("NineBotTrace").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if path.isEmpty && homeVisible {
                ToolbarItem(placement: .primaryAction) {
                    Button { tools = true } label: { Label("工具", systemImage: "slider.horizontal.3") }
                        .accessibilityLabel("工具与设置").accessibilityIdentifier("home.tools")
                }
            }
        }
        .onReceive(SpeedVehicleConnection.shared.$claimed.removeDuplicates()) { _ in refreshSpeedBusy() }
        .onReceive(SpeedVehicleConnection.shared.$phase.removeDuplicates()) { _ in refreshSpeedBusy() }
        .onReceive(SpeedVehicleConnection.shared.$clearingCredentials.removeDuplicates()) { _ in refreshSpeedBusy() }
        .onAppear { homeVisible = true; pendingAuthorization = SpeedVehicleConnection.hasPendingAuthorization; speedBusy = SpeedVehicleConnection.radioInUse }
        .onChange(of: homeScenePhase) { _, phase in if phase == .active { pendingAuthorization = SpeedVehicleConnection.hasPendingAuthorization } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            pendingAuthorization = SpeedVehicleConnection.hasPendingAuthorization
        }
        .onDisappear { homeVisible = false }
        .sheet(isPresented: $tools, onDismiss: { pendingAuthorization = SpeedVehicleConnection.hasPendingAuthorization }) { UnifiedAdvancedTools() }
    }

    private func refreshSpeedBusy() {
        // @Published emits before its value is stored; read the combined state on the next main-actor turn.
        DispatchQueue.main.async { speedBusy = SpeedVehicleConnection.radioInUse }
    }

    private var homeHeading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("车辆采集").font(.system(.largeTitle, design: .rounded).weight(.bold)).accessibilityAddTraits(.isHeader)
            Text("停车通电，选择需要的任务。")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var speedEntry: some View {
        NavigationLink(value: StudioRoute.vehicleSpeed) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    Image(systemName: "speedometer").font(.system(size: 32, weight: .semibold)).accessibilityHidden(true)
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.right").font(.headline).accessibilityHidden(true)
                }
                Text("开始车速采集").font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                Text("原厂车速 · GPS · 运动传感器").font(.subheadline).foregroundStyle(Color.white.opacity(0.90)).fixedSize(horizontal: false, vertical: true)
                Text("连接 · 停车测试 · 骑行 · 保存").font(.caption.weight(.medium)).foregroundStyle(Color.white.opacity(0.90)).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(Color.white).padding(16).frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                .background(LinearGradient(colors: [TraceAppearance.primaryBlue, Color(red: 0.045, green: 0.21, blue: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false) }
        }.buttonStyle(TracePressStyle()).disabled(gattBusy || BluetoothSurveyController.radioInUse)
            .accessibilityIdentifier("studio.home.speedBenchmark")
    }

    private var handlebarEntry: some View {
        NavigationLink(value: StudioRoute.automatic) {
            StudioDestinationCard(title: "开始车把采集", detail: "跟着动效按实体键，自动保存。", symbol: "gamecontroller.fill", tint: TraceAppearance.accent)
        }.buttonStyle(TracePressStyle()).disabled(gattBusy || BluetoothSurveyController.radioInUse)
            .accessibilityIdentifier("studio.home.keys")
    }

    @ViewBuilder
    private var busyNotice: some View {
        if speedBusy || SpeedVehicleConnection.radioInUse {
            TraceUXGuide(title: "车速连接或保存尚未结束", detail: "等待本轮结束，再开始新任务。", symbol: "clock", tint: .orange)
        } else if gattBusy || BluetoothSurveyController.radioInUse {
            TraceUXGuide(title: "蓝牙实验正在运行", detail: "先结束并保存当前实验，再开始其他采集。", symbol: "pause.circle", tint: .orange)
            NavigationLink(value: StudioRoute.bluetooth) {
                Label("查看蓝牙实验", systemImage: "antenna.radiowaves.left.and.right").frame(minHeight: 44)
            }.accessibilityIdentifier("studio.activeBluetooth")
        }
    }

    @ViewBuilder private var connectionEntry: some View {
        if pendingAuthorization {
            NavigationLink { SpeedCaptureView(connectionOnly: true, preferDraft: true).toolbar(.hidden, for: .tabBar) } label: {
                StudioDestinationCard(title: "继续未完成授权", detail: "保留原授权候选，停车后确认。", symbol: "lock.shield", tint: .orange)
            }.buttonStyle(TracePressStyle()).disabled(gattBusy || BluetoothSurveyController.radioInUse)
                .accessibilityIdentifier("studio.home.resumeDraft")
        } else {
            NavigationLink(value: StudioRoute.vehicleLink) {
                StudioDestinationCard(title: "连接车辆", detail: "仅验证连接、授权与车速。", symbol: "antenna.radiowaves.left.and.right", tint: TraceAppearance.accent)
            }.buttonStyle(TracePressStyle()).disabled(gattBusy || BluetoothSurveyController.radioInUse)
                .accessibilityIdentifier("studio.home.vehicleBLE")
        }
    }

    private var secondaryEntries: some View {
        VStack(alignment: .leading, spacing: 2) {
            NavigationLink { StudioBatchView(model: batch, openRecords: openRecords).toolbar(.hidden, for: .tabBar) } label: {
                Label(batch.plan == nil ? "按步骤完成一轮" : "继续本轮任务", systemImage: "checklist")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }.accessibilityIdentifier("studio.home.batch")
                .disabled(gattBusy || BluetoothSurveyController.radioInUse)
            Divider()
            NavigationLink { StudioGuideView().toolbar(.hidden, for: .tabBar) } label: {
                Label("使用指南", systemImage: "questionmark.circle")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }.accessibilityIdentifier("studio.home.help")
        }.font(.subheadline.weight(.medium)).studioCard()
    }
}

private struct StudioReturnEntryView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("停车通电，保持车机连接。先测确认键，再测返回键，最后保存。")
                    .font(.subheadline).foregroundStyle(.secondary)
                ReturnLabLaunchButton().frame(minHeight: 62)
                TraceTaskHelp(task: .returnLab).studioCard()
                NavigationLink { ReturnKeyLabEntryView(historyOnly: true) } label: {
                    Label("查看返回键历史记录", systemImage: "clock.arrow.circlepath")
                }
                Text("切到九号出行时前台监听会暂停；原始经典蓝牙 HID 需导入同一轮系统日志。高级定时实验仍可选。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("返回键实验").navigationBarTitleDisplayMode(.inline)
    }
}

private struct StudioBluetoothEntryView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("选择蓝牙数据来源").font(.title2.bold())
                Text("不确定选哪个？先用广播确认自己的设备；需要看连接后的通知再用 GATT。两者分轮运行。")
                    .font(.subheadline).foregroundStyle(.secondary)
                NavigationLink { BluetoothSurveyView() } label: {
                    StudioDestinationCard(title: "原始蓝牙广播", detail: "发现附近设备，选中自己的目标，记录广告字节与信号变化。", symbol: "dot.radiowaves.left.and.right", tint: .teal)
                }.buttonStyle(.plain).accessibilityIdentifier("studio.bluetooth.survey")
                NavigationLink { GATTHandlebarLabView() } label: {
                    StudioDestinationCard(title: "GATT 原始通知", detail: "连接选定设备，选择可通知特征，保存系统交付的原始值。", symbol: "point.3.connected.trianglepath.dotted", tint: .blue)
                }.buttonStyle(.plain).accessibilityIdentifier("home.gattLab")
                Text("先结束当前蓝牙实验，再切换通道。系统蓝牙日志可从「记录」→「导入文件」加入。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("蓝牙数据").navigationBarTitleDisplayMode(.inline)
    }
}

private struct StudioDestinationCard: View {
    let title: String
    let detail: String
    let symbol: String
    let tint: Color
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2.weight(.semibold)).foregroundStyle(tint).frame(width: 44, height: 44)
                .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 13)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }.studioCard()
    }
}

// The UI never reads or hashes large originals on the main actor.
@MainActor
private final class StudioEvidenceModel: ObservableObject {
    @Published private(set) var records: [EvidenceCatalog.Record] = []
    @Published private(set) var inventory: EvidenceCatalog.Inventory?
    @Published private(set) var loading = false
    @Published private(set) var inventoryFresh = false
    @Published private(set) var working = false
    @Published private(set) var lastImportRetainedCount = 0
    @Published private(set) var exportProgress: StudioExportProgress?
    private var exportID = UUID()
    @Published private(set) var message = ""
    @Published private(set) var errorMessage: String?
    @Published private(set) var archiveURL: URL?
    @Published private(set) var archiveNeedsRebuild = false
    @Published var selection: Set<String> = []
    private var scanTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    @Published private(set) var preparedProblem = false
    @Published private(set) var checkingArchive = false
    private var archiveCheckTask: Task<Void, Never>?
    private var archiveCheckID = UUID()
    private var validatedArchiveToken: String?
    private var archiveErrorMessage: String?
    private var scanID = UUID()
    var canExport: Bool { inventoryFresh && !working && !loading && !checkingArchive && !selection.isEmpty && archiveURL == nil && !preparedProblem }
    func showError(_ error: Error) { errorMessage = error.localizedDescription }
    func refresh(clearError: Bool = true) {
        guard !working else { return }
        scanTask?.cancel(); loading = true; inventoryFresh = false
        if clearError { errorMessage = nil }
        let root = StudioStorage.applicationSupport, token = UUID(); scanID = token
        scanTask = Task { [weak self] in
            let job = Task.detached(priority: .utility) { try EvidenceCatalog.scan(applicationSupport: root) }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                guard !Task.isCancelled, let self, self.scanID == token else { return }
                self.records = result.records; self.inventory = result; self.inventoryFresh = true
                self.selection.formIntersection(Set(result.records.filter(StudioEvidenceLabels.selectable).map(\.id)))
                self.loading = false; self.scanTask = nil
            } catch {
                guard !Task.isCancelled, let self, self.scanID == token else { return }
                self.loading = false; self.scanTask = nil; self.errorMessage = error.localizedDescription
            }
        }
    }
    // Manage a separately scanned inventory; export selection and ZIP delivery are untouched.
    @Published private(set) var deletionGroups: [EvidenceCatalog.DeletionGroup] = []
    @Published private(set) var managementReady = false
    @Published private(set) var deleting = false
    @Published private(set) var deletionNotice = ""
    func loadManagement(keepNotice: Bool = false) {
        guard !working, !checkingArchive else { return }
        managementReady = false
        if !keepNotice { deletionNotice = "" }
        scanTask?.cancel(); scanID = UUID(); loading = true; inventoryFresh = false
        let root = StudioStorage.applicationSupport, token = scanID
        let pending = Set(SpeedVehicleConnection.pendingExportIDs)
        let protectedCopy = SpeedVehicleConnection.shared.exportURL.map { "PreparedExports-v1/" + $0.lastPathComponent }
        scanTask = Task { [weak self] in
            let job = Task.detached(priority: .utility) {
                let inventory = try EvidenceCatalog.managementInventory(applicationSupport: root)
                return EvidenceCatalog.deletionGroups(inventory, root: root, pendingSpeedIDs: pending, protectedCopy: protectedCopy)
            }
            do {
                let groups = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                guard let self, !Task.isCancelled, self.scanID == token else { return }
                self.deletionGroups = groups; self.managementReady = true
                self.loading = false; self.scanTask = nil
            } catch {
                guard let self, !Task.isCancelled, self.scanID == token else { return }
                self.deletionGroups = []; self.loading = false; self.scanTask = nil
                self.deletionNotice = "记录读取失败：" + error.localizedDescription
            }
        }
    }
    func deleteRecords(_ groups: [EvidenceCatalog.DeletionGroup]) {
        guard managementReady, !loading, !working, !checkingArchive, !groups.isEmpty,
              UIApplication.shared.isProtectedDataAvailable, UIApplication.shared.applicationState == .active,
              !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else {
            deletionNotice = "请先结束采集、解锁手机并刷新记录。"; return
        }
        guard groups.allSatisfy({ $0.protectedReason == nil }) else { deletionNotice = "所选包含受保护记录，请刷新。"; return }
        managementReady = false; deleting = true; working = true; inventoryFresh = false
        deletionNotice = "正在删除本机原件…"
        let root = StudioStorage.applicationSupport, pending = Set(SpeedVehicleConnection.pendingExportIDs)
        let protectedCopy = SpeedVehicleConnection.shared.exportURL.map { "PreparedExports-v1/" + $0.lastPathComponent }
        operation = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .utility) {
                    // Persist staleness before deleting originals; the prepared ZIP is a
                    // separate snapshot, which the user can clear in the existing export center.
                    try StudioExportArchive.withDeletionLock {
                        let archive = try StudioExportArchive.destination(root: root)
                        let hasArchive = FileManager.default.fileExists(atPath: archive.path)
                        let deletesFixedCopy = groups.contains { $0.id == "PreparedExports-v1/NineBotTrace-Evidence.zip" }
                        let deletesOriginals = groups.contains { !$0.id.hasPrefix("PreparedExports-v1/") }
                        if hasArchive && deletesOriginals && !deletesFixedCopy { try StudioExportArchive.markNeedsRebuild(root: root) }
                        let result = try EvidenceCatalog.deleteConfirmed(groups, applicationSupport: root, pendingSpeedIDs: pending, protectedCopy: protectedCopy)
                        let stillExists = FileManager.default.fileExists(atPath: archive.path)
                        // If a selected fixed-copy deletion fails, the core stops before deleting originals.
                        // An unselected fixed ZIP was already persistently marked stale.
                        return (result, stillExists && deletesOriginals && !deletesFixedCopy, stillExists)
                    }
                }.value
                guard let self else { return }
                self.archiveNeedsRebuild = self.archiveNeedsRebuild || result.1
                if !result.2 { self.archiveURL = nil; self.validatedArchiveToken = nil; self.preparedProblem = false; self.archiveNeedsRebuild = false }
                self.selection = []
                let removed = result.0
                let size = ByteCountFormatter.string(fromByteCount: removed.deletedBytes, countStyle: .file)
                self.deletionNotice = "已删除 \(removed.deletedGroups) 组完整记录，共 \(removed.deletedFiles) 份文件（\(size)）。"
                if !removed.failures.isEmpty { self.deletionNotice += " 部分所选未完整删除；剩余文件会在刷新后显示，可重试。" + removed.failures.prefix(2).joined(separator: "；") }
                if result.1 { self.deletionNotice += " 未选中的上次 ZIP 仍保留，可继续在管理记录中删除。" }
                self.message = self.deletionNotice
                if removed.failures.isEmpty { TraceUXFeedback.saved() } else { TraceUXFeedback.issue() }
            } catch {
                guard let self else { return }
                // The archive marker can already have been written even if validation failed.
                self.archiveNeedsRebuild = self.archiveNeedsRebuild || ((try? StudioExportArchive.needsRebuild(root: root)) == true)
                self.deletionNotice = "未开始删除或未能核验：" + error.localizedDescription + " 请重新选择。"
                TraceUXFeedback.issue()
            }
            guard let self else { return }
            self.working = false; self.deleting = false; self.operation = nil
            self.loadManagement(keepNotice: true)
        }
    }
    func selectAll() { selection = Set(EvidenceCatalog.visibleRecords(records).filter(StudioEvidenceLabels.selectable).map(\.id)) }
    func selectLatest() { selection = Set(EvidenceCatalog.latestExportRecords(records).map(\.id)) }
    func selectWizardSession(_ id: UUID) { selection = Set(EvidenceCatalog.wizardExportRecords(session: id, records: records).map(\.id)) }
    func importFiles(_ urls: [URL]) {
        guard !working, !checkingArchive, !urls.isEmpty else { return }
        guard urls.count <= 16 else { errorMessage = "一次最多导入 16 份原件，请分批选择。"; return }
        scanTask?.cancel(); scanID = UUID(); loading = false; inventoryFresh = false; working = true; errorMessage = nil
        lastImportRetainedCount = 0
        message = "正在保留原始文件"; let root = StudioStorage.applicationSupport
        operation = Task { [weak self] in
            var succeeded = 0, failures: [String] = [], cancelled = false
            var rebuildWarning: String?
            for url in urls {
                if Task.isCancelled { cancelled = true; break }
                let accessed = url.startAccessingSecurityScopedResource()
                let job = Task.detached(priority: .utility) { () throws -> (needsRebuild: Bool, warning: String?) in
                    var readError: NSError?, outcome: Result<(needsRebuild: Bool, warning: String?), Error>?
                    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &readError) { coordinated in
                        outcome = Result {
                            _ = try EvidenceCatalog.retainExternal(from: coordinated, applicationSupport: root)
                            // This file is committed. Check the disk rather than
                            // this view's restore state, and persist the marker
                            // before another import or a cancelled UI can run.
                            // Do not add a cancellation check after this commit.
                            do {
                                let archive = try StudioExportArchive.destination(root: root)
                                guard FileManager.default.fileExists(atPath: archive.path) else { return (false, nil) }
                                do {
                                    try StudioExportArchive.markNeedsRebuild(root: root)
                                    return (true, nil)
                                } catch {
                                    return (true, "原件已保留，但未能保存待重建提醒。请到「记录」清除旧导出副本并重新生成；关闭 App 后可能无法继续显示本次提醒。")
                                }
                            } catch {
                                return (false, "原件已保留，但暂时无法检查已有证据包。请到「记录」重新校验；需要加入新文件时，请清除旧副本后重新生成。")
                            }
                        }
                    }
                    if let readError { throw readError }
                    guard let outcome else { throw CocoaError(.fileReadUnknown) }
                    return try outcome.get()
                }
                do {
                    let update = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                    succeeded += 1
                    let previousWarning = rebuildWarning
                    rebuildWarning = update.warning
                    if let self {
                        self.lastImportRetainedCount = succeeded
                        if update.needsRebuild || self.archiveURL != nil || self.preparedProblem { self.archiveNeedsRebuild = true }
                        if let warning = update.warning { self.errorMessage = warning }
                        else if self.errorMessage == previousWarning { self.errorMessage = nil }
                    }
                } catch is CancellationError { cancelled = true }
                catch { failures.append(error.localizedDescription) }
                if accessed { url.stopAccessingSecurityScopedResource() }
                if Task.isCancelled { cancelled = true }
                self?.message = "已保留 \(succeeded) / \(urls.count) 份原件"
                if cancelled { break }
            }
            guard let self else { return }
            self.working = false; self.operation = nil
            self.message = cancelled ? "已取消；已保留 \(succeeded) 份。" : "已保留 \(succeeded) 份。"
            if succeeded > 0 && self.archiveNeedsRebuild {
                self.message += "现有证据包未加入新文件；清除导出副本后可重新生成。"
            } else if !cancelled { self.message += "可与采集记录一起导出。" }
            if !cancelled && failures.isEmpty && succeeded > 0 { TraceUXFeedback.saved() }
            self.refresh(clearError: false)
            if !failures.isEmpty { self.errorMessage = "\(failures.count) 份未能导入：" + failures.prefix(2).joined(separator: "；") }
            if let rebuildWarning, self.errorMessage != rebuildWarning {
                self.errorMessage = [self.errorMessage, rebuildWarning].compactMap { $0 }.joined(separator: "；")
            }
        }
    }
    private func clearArchiveError() {
        // A successful ZIP check must not erase a newer inventory/import error.
        if errorMessage == archiveErrorMessage { errorMessage = nil }
        archiveErrorMessage = nil
    }
    private func reportArchiveError(_ detail: String) {
        let message = "证据包暂不可用：" + detail + " 可解锁手机后重新校验；原件仍保留。"
        archiveErrorMessage = message; errorMessage = message
    }
    func restorePrepared(recoveringExportError: String? = nil) {
        guard !working, !checkingArchive else { return }
        do {
            let url = try StudioExportArchive.destination(root: StudioStorage.applicationSupport)
            guard FileManager.default.fileExists(atPath: url.path) else {
                archiveURL = nil; validatedArchiveToken = nil; preparedProblem = false; archiveNeedsRebuild = false; clearArchiveError(); return
            }
            if !archiveNeedsRebuild { archiveNeedsRebuild = try StudioExportArchive.needsRebuild(root: StudioStorage.applicationSupport) }
            let fileToken = try StudioExportArchive.identity(root: StudioStorage.applicationSupport)
            if archiveURL == url, validatedArchiveToken == fileToken, !preparedProblem {
                return
            }
            // Do not make a damaged ZIP shareable merely because its header and trailer exist.
            archiveURL = nil; preparedProblem = false; checkingArchive = true
            let token = UUID(), startingMessage = message
            archiveCheckID = token
            archiveCheckTask = Task { [weak self] in
                let job = Task.detached(priority: .utility) {
                    try TraceStoredZIP.verifyContents(url, requireManifest: true)
                    guard try StudioExportArchive.identity(root: StudioStorage.applicationSupport) == fileToken else { throw EvidenceCatalog.Failure.sourceChanged }
                }
                var failure: String?
                do {
                    try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                } catch { failure = error.localizedDescription }
                guard let self, !Task.isCancelled, self.archiveCheckID == token else { return }
                self.checkingArchive = false; self.archiveCheckTask = nil
                self.archiveURL = failure == nil ? url : nil; self.validatedArchiveToken = failure == nil ? fileToken : nil; self.preparedProblem = failure != nil
                if let failure { self.reportArchiveError(failure) }
                else {
                    self.clearArchiveError()
                    if let recoveringExportError, self.errorMessage == recoveringExportError { self.errorMessage = nil }
                    // Preserve an actual save/share result that arrived while
                    // this independent integrity check was running.
                    if self.message == startingMessage && !self.archiveNeedsRebuild {
                        self.message = "已恢复通过校验的证据包。可继续存储或分享。"
                    }
                }
            }
        } catch { reportArchiveError(error.localizedDescription); preparedProblem = true; archiveURL = nil }
    }
    func validateDelivery(_ url: URL) -> Bool {
        guard archiveURL == url, let token = validatedArchiveToken,
              (try? StudioExportArchive.identity(root: StudioStorage.applicationSupport)) == token else {
            restorePrepared()
            return false
        }
        return true
    }
    func clearPrepared() {
        guard !working, !checkingArchive else { return }
        do {
            let url = try StudioExportArchive.destination(root: StudioStorage.applicationSupport)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try? StudioExportArchive.clearRebuildMarker(root: StudioStorage.applicationSupport)
            archiveURL = nil; validatedArchiveToken = nil; preparedProblem = false; archiveNeedsRebuild = false; clearArchiveError()
            message = "已清除导出副本。原始记录仍保留。"
        } catch { errorMessage = error.localizedDescription }
    }
    func noteDelivery(_ result: String) { message = result; TraceUXFeedback.step() }
    func exportSelection(rebuildingSpeed id:UUID? = nil) {
        if let id {
            guard SpeedVehicleConnection.pendingExportIDs.contains(id), inventoryFresh, !working, !loading,
                  !checkingArchive, archiveURL == nil, !preparedProblem else { return }
        } else { guard canExport else { return } }
        guard !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else {
            errorMessage = "先结束蓝牙采集并保存，再生成 ZIP。"; return
        }
        let handoffSeal = id.flatMap { SpeedVehicleConnection.rawSeal(for:$0) }
        let chosen = id == nil ? records.filter { selection.contains($0.id) } : []
        guard id != nil || chosen.count == selection.count else { errorMessage = "选择已变化，请刷新后重试。"; return }
        let selectedBytes = chosen.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        guard selectedBytes < Int64(UInt32.max) - 1024 * 1024 else {
            errorMessage = "所选原件接近 ZIP 上限，请分批选择后再导出。"; return
        }
        working = true; errorMessage = nil; message = "正在准备证据包"
        let root = StudioStorage.applicationSupport, token = UUID()
        exportID = token; exportProgress = .init(stage: 0, completed: 0, total: 0)
        operation = Task { [weak self] in
            let job = Task.detached(priority: .utility) {
                let files: [EvidenceCatalog.Record]
                if let id { files = [try SpeedStreamArchive.queuedExportRecord(id,root:root,expectedSeal:handoffSeal)] }
                else { files = chosen }
                return try StudioExportArchive.prepare(records: files, root: root) { update in
                    Task { @MainActor [weak self] in
                        guard let self, self.exportID == token, self.working,
                              let previous = self.exportProgress, update.follows(previous) else { return }
                        self.exportProgress = update
                    }
                }
            }
            do {
                let url = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                guard let self else { return } // committed archive remains on disk
                self.exportProgress = nil; self.exportID = UUID()
                self.working = false; self.operation = nil
                self.archiveURL = url; self.validatedArchiveToken = try? StudioExportArchive.identity(root: root); self.preparedProblem = false; self.archiveNeedsRebuild = false
                var exportedPaths = Set(chosen.map(\.relativePath))
                if let id { exportedPaths.insert("SessionDiagnostics-v1/speed-" + id.uuidString + ".json") }
                SpeedVehicleConnection.shared.retireRebuiltExports(paths:exportedPaths)
                self.message = "证据包已准备好。选择存储到文件或分享。"
                TraceUXFeedback.saved()
            } catch is CancellationError {
                guard let self else { return }
                self.exportProgress = nil; self.exportID = UUID()
                self.working = false; self.operation = nil
                self.message = "已取消，原始记录保持不变。"
                self.restorePrepared()
            } catch {
                guard let self else { return }
                self.exportProgress = nil; self.exportID = UUID()
                self.working = false; self.operation = nil
                let failure = error.localizedDescription
                self.errorMessage = failure; self.message = "未完成导出，原始记录仍保留。"
                self.restorePrepared(recoveringExportError: failure)
            }
        }
    }
    func cancel() {
        if checkingArchive {
            archiveCheckID = UUID(); archiveCheckTask?.cancel(); archiveCheckTask = nil
            checkingArchive = false; archiveURL = nil; preparedProblem = true
            clearArchiveError()
            message = "已取消校验。证据包仍保留，重新校验后可存储或分享。"
            return
        }
        guard working else { return }
        exportProgress = nil; exportID = UUID()
        operation?.cancel(); message = "正在取消；原始记录保持不变。"
    }
    func leave() {
        scanTask?.cancel(); scanTask = nil; scanID = UUID(); loading = false
        operation?.cancel()
        if checkingArchive { cancel() }
    }
    deinit { scanTask?.cancel(); operation?.cancel(); archiveCheckTask?.cancel() }
}

private struct StudioDataCenterView: View {
    @ObservedObject var batch: StudioBatchModel
    @Binding var preferredSessionID: UUID?
    @StateObject private var model = StudioEvidenceModel()
    @ObservedObject private var gatt = GATTObservationController.shared
    @State private var filter = "all"
    @State private var query = ""
    @State private var importer = false
    private enum Destination {
        case detail(EvidenceCatalog.Record)
        case manage
        case save(URL)
        case share(URL)
    }
    private struct Presentation: Identifiable {
        let id = UUID()
        let destination: Destination
    }
    @State private var presentation: Presentation?
    @State private var modalGate = StudioModalGate()
    @State private var confirmClear = false
    @State private var selectBatchAfterClear = false
    @State private var refreshPending = false
    @State private var archiveCheckPending = false
    @State private var appliedPreferredSessionID: UUID?
    @Environment(\.scenePhase) private var scenePhase
    private var filtered: [EvidenceCatalog.Record] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let batchIDs = filter == "batch" ? Set(batchCandidates.map(\.id)) : []
        return EvidenceCatalog.visibleRecords(model.records).filter { record in
            let categoryMatch = filter == "all" || (filter == "batch" ? batchIDs.contains(record.id) : filter == "capture" ? record.source != "EvidenceImports-v1" : record.source == "EvidenceImports-v1")
            return categoryMatch && (term.isEmpty || record.name.localizedCaseInsensitiveContains(term) || StudioEvidenceLabels.title(record).localizedCaseInsensitiveContains(term))
        }
    }
    private var hiddenSelectionCount: Int { model.selection.subtracting(Set(filtered.map(\.id))).count }
    private var attachedFileIDs: Set<String> {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let visible = filtered
        let parents = Set(visible.filter { $0.category == "speedBenchmark" && StudioEvidenceLabels.selectable($0) }.map(\.id))
        return Set(visible.filter { record in
            record.category == "speedStream" && !record.incomplete && StudioEvidenceLabels.selectable(record)
                && record.relatedOriginalPath.map { parents.contains($0) } == true
        }.map(\.id))
    }
    private var selectedSize: String {
        let bytes = model.records.filter { model.selection.contains($0.id) }.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    private var readySize: String {
        guard let url = model.archiveURL, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return "大小未知" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
    private var locked: Bool { model.working || model.checkingArchive || importer || modalGate.isLocked || confirmClear }
    private var selectionLocked: Bool { locked || !model.inventoryFresh || model.archiveURL != nil || model.preparedProblem }
    private var captureBusy: Bool { gatt.blocksOtherCapture || BluetoothSurveyController.radioInUse }
    private var quickCandidates: [EvidenceCatalog.Record] {
        if let id = preferredSessionID { return EvidenceCatalog.wizardExportRecords(session: id, records: model.records) }
        if batch.plan != nil { return batchEligible }
        return EvidenceCatalog.latestExportRecords(model.records)
    }
    private var canQuickExport: Bool { !selectionLocked && !model.loading && !captureBusy && !quickCandidates.isEmpty }
    private var archiveOutdated: Bool {
        if model.archiveNeedsRebuild { return true }
        guard let url = model.archiveURL, let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
        return EvidenceCatalog.visibleRecords(model.records).contains { !EvidenceCatalog.isAuxiliary($0) && ($0.modifiedEpoch ?? 0) > date.timeIntervalSince1970 + 0.001 }
    }
    private var batchCandidates: [EvidenceCatalog.Record] { guard let plan = batch.plan else { return [] }; return plan.candidates(in: model.records) }
    private var batchEligible: [EvidenceCatalog.Record] { EvidenceCatalog.visibleRecords(batchCandidates).filter(StudioEvidenceLabels.selectable) }
    private func selectBatch() {
        guard !selectionLocked, batch.plan != nil else { return }
        modalGate.discardDismissedDelivery()
        filter = "batch"; query = ""
        model.selection = Set(batchEligible.map(\.id)); TraceUXFeedback.step()
    }
    private var refreshBlocked: Bool { locked || model.loading }
    private func applyPreferredSession() {
        guard !locked, preferredSessionID != appliedPreferredSessionID else { return }
        appliedPreferredSessionID = preferredSessionID
        if preferredSessionID != nil { model.selection = []; query = ""; filter = "all" }
    }
    private func requestRefresh(checkArchive: Bool = false) {
        refreshPending = true
        archiveCheckPending = archiveCheckPending || checkArchive
        flushPendingRefresh()
    }
    private func flushPendingRefresh() {
        guard refreshPending, !refreshBlocked, scenePhase == .active else { return }
        let checkArchive = archiveCheckPending
        refreshPending = false; archiveCheckPending = false
        // A foreground notification must not start verification while a
        // document picker, delivery sheet or destructive confirmation is open.
        // Coalesce notifications so a completed capture is not lost while busy.
        if checkArchive { model.restorePrepared() }
        model.refresh(clearError: false)
    }
    private func present(_ destination: Destination) {
        guard !locked else { return }
        let request = Presentation(destination: destination)
        let delivery: Bool
        switch destination {
        case .detail, .manage: delivery = false
        case .save(let url), .share(let url):
            guard model.validateDelivery(url) else { return }
            delivery = true
        }
        guard modalGate.begin(request.id, delivery: delivery) else { return }
        presentation = request
    }
    private func deliveryFinished(_ id: UUID, result: String) {
        guard modalGate.receive(id) else { return }
        model.noteDelivery(result); presentation = nil
        // Keep the presentation gate locked until onDismiss, not just until
        // the UIKit delegate reports a result.
    }
    private func presentationDismissed() {
        if modalGate.dismiss() { model.noteDelivery("已关闭系统窗口。证据包仍保留，可再次存储或分享。") }
        presentation = nil
        requestRefresh(checkArchive: true)
    }
    private var nextRecordGuide: String {
        if captureBusy && model.archiveURL == nil && !model.working { return "蓝牙实验尚未结束。先回采集页结束并保存，再生成本轮 ZIP。" }
        if model.checkingArchive { return "等待上次证据包校验，或在下方取消校验。" }
        if model.working { return "等待文件处理完成；需要中止可点取消处理。" }
        if model.loading { return "正在读取本机文件，完成后即可选择。" }
        if model.preparedProblem { return "先重新校验旧副本；确认损坏后清除副本再重建。" }
        if model.archiveURL != nil { return "这是生成时的 ZIP 快照，不会自动加入之后的记录。可存储、分享或重新准备本轮导出。" }
        if model.errorMessage != nil { return "查看错误提示，再刷新记录或重试原操作。" }
        if model.records.isEmpty { return "先完成一轮采集，或点导入文件。" }
        if !model.inventoryFresh { return "先刷新记录再导出；上次列表可能不是最新内容。" }
        if model.selection.isEmpty {
            if preferredSessionID != nil { return quickCandidates.isEmpty ? "本轮文件暂不可用，请刷新或手动勾选记录。" : "底部可直接导出刚完成的测试及关联原件。" }
            return batch.plan != nil ? "底部可直接导出本轮候选；也可勾选指定文件。" : "底部可直接导出已列出的最新记录及关联原件；多轮记录请勾选。"
        }
        if hiddenSelectionCount > 0 { return "含筛选外已选文件；确认选择范围后再生成 ZIP。" }
        return "已选记录，点底部生成 ZIP 证据包。"
    }
    @ViewBuilder private var overviewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.inventory == nil ? "本机记录" : "本机 · \(model.records.count) 份文件")
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(nextRecordGuide).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("guide.records.next")
            }.padding(.vertical, 4)
            Button { modalGate.discardDismissedDelivery(); importer = true } label: {
                Label("导入文件", systemImage: "square.and.arrow.down").frame(minHeight: 44)
            }.disabled(locked || model.loading).accessibilityIdentifier("studio.records.import")
            if !locked && !model.loading {
                NavigationLink { StudioLogImportView().toolbar(.hidden, for: .tabBar) } label: {
                    Label("系统日志帮助", systemImage: "questionmark.circle").font(.subheadline).frame(minHeight: 44)
                }.accessibilityIdentifier("studio.records.logHelp")
            }
        }
        if batch.plan != nil || !SpeedVehicleConnection.pendingExportIDs.isEmpty {
            Section {
                DisclosureGroup("本轮任务与恢复") {
                    ForEach(SpeedVehicleConnection.pendingExportIDs,id:\.self) { id in
                        Button("恢复并导出测速记录 · " + String(id.uuidString.prefix(8))) {
                            model.exportSelection(rebuildingSpeed:id)
                        }.disabled(selectionLocked || model.loading || captureBusy).frame(minHeight: 44)
                    }
                    if batch.plan != nil {
                        Text("本轮候选 · \(model.inventoryFresh ? String(batchCandidates.count) : "—") 份").font(.headline)
                        if batchCandidates.count > batchEligible.count { Text("部分文件暂不可导出，原件保留。") .font(.caption).foregroundStyle(.orange) }
                        Button { selectBatch() } label: {
                            Label("选择本轮 \(batchEligible.count) 份", systemImage: "checklist").frame(minHeight: 44)
                        }.disabled(selectionLocked || model.loading || batchEligible.isEmpty).accessibilityIdentifier("studio.records.selectBatch")
                        if model.archiveURL != nil || model.preparedProblem {
                            Button("清除旧副本，准备本轮导出") { selectBatchAfterClear = true; confirmClear = true }.disabled(locked || !model.inventoryFresh || batchEligible.isEmpty).frame(minHeight: 44)
                        }
                    }
                }.accessibilityIdentifier("studio.records.recovery")
            }
        }
    }
    @ViewBuilder private var exportSection: some View {
        if model.archiveURL != nil {
            Section("导出中心") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        TraceStateIcon(symbol: model.archiveNeedsRebuild || model.checkingArchive ? "archivebox" : "checkmark.circle.fill", tint: model.archiveNeedsRebuild || model.checkingArchive ? .orange : .green, token: model.archiveNeedsRebuild || model.checkingArchive ? 0 : 1)
                        Text(model.checkingArchive ? "正在核对证据包" : model.archiveNeedsRebuild ? "上次证据包仍保留" : "证据包已准备好")
                    }.font(.headline).foregroundStyle(model.archiveNeedsRebuild || model.checkingArchive ? Color.orange : Color.green)
                    Text("ZIP · \(readySize) · 含生成时选中的原件与校验清单").font(.subheadline).foregroundStyle(.secondary)
                    Text("原始 ZIP 可能含位置、车辆身份或其他设备通信，仅发给可信接收方。").font(.caption).foregroundStyle(.secondary)
                    if archiveOutdated {
                        TraceUXGuide(title: "有新记录尚未加入此包", detail: "旧 ZIP 保留生成时的内容。点击下方新建导出，再选择最新记录。", symbol: "exclamationmark.circle", tint: .orange)
                            .accessibilityIdentifier("studio.records.archiveNeedsRebuild")
                    }
                    Button { if let url = model.archiveURL { present(.share(url)) } } label: {
                        Label(archiveOutdated ? "分享上次证据包" : "分享 ZIP", systemImage: "square.and.arrow.up").frame(minHeight: 44)
                    }.disabled(locked).accessibilityIdentifier("studio.records.shareReady")
                    Button("新建导出（原件保留）", role: .destructive) { selectBatchAfterClear = false; confirmClear = true }
                        .disabled(locked).accessibilityIdentifier("studio.records.clearExport")
                }.padding(.vertical, 6)
            }
        } else if model.preparedProblem {
            Section("导出中心") {
                Label("证据包暂不可用", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("先解锁手机并重试校验。若确认副本损坏，可清除后重建；原件仍保留。").font(.subheadline).foregroundStyle(.secondary)
                Button("重新校验证据包") { modalGate.discardDismissedDelivery(); model.restorePrepared() }.disabled(locked)
                    .accessibilityIdentifier("studio.records.retryArchive")
                Button("清除导出副本", role: .destructive) { selectBatchAfterClear = false; confirmClear = true }.disabled(locked)
                    .accessibilityIdentifier("studio.records.clearExport")
            }
        }
    }
    @ViewBuilder private var progressSections: some View {
        if model.checkingArchive {
            Section {
                ProgressView("正在复核上次 ZIP 的完整性")
                Button("取消校验") { archiveCheckPending = false; modalGate.discardDismissedDelivery(); model.cancel() }
                    .accessibilityIdentifier("studio.records.cancelArchiveCheck")
            }
        } else if model.working {
            Section {
                if let progress = model.exportProgress {
                    VStack(alignment: .leading, spacing: 12) {
                        StudioStepStrip(titles: ["复制原件", "生成 ZIP", "最终校验"], current: min(2, progress.stage), completed: Set(0..<min(2, progress.stage)))
                        Text(progress.title).font(.headline)
                        if progress.total > 0 && progress.stage < 2 {
                            ProgressView(value: Double(progress.completed), total: Double(progress.total))
                            Text("\(progress.completed) / \(progress.total) 份文件").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        } else { ProgressView().accessibilityLabel("正在处理，完成时间未知") }
                        Text("最终校验通过才显示证据包已就绪；原件保留。文件计数不是剩余时间。") .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 5).accessibilityIdentifier("studio.records.exportProgress")
                } else { ProgressView(model.message.isEmpty ? "正在处理" : model.message) }
                Button("取消处理") { model.cancel() }.accessibilityIdentifier("studio.records.cancel")
            }
        } else if model.loading {
            Section { ProgressView("正在读取本机记录") }
        }
        if let error = model.errorMessage {
            Section {
                TraceUXGuide(title: "未能完成", detail: error, symbol: "exclamationmark.circle.fill", tint: .orange)
                Button("刷新记录") { model.refresh() }.disabled(locked || model.loading)
                    .accessibilityHint("重新读取本机文件列表；导入或导出需要再次选择对应操作")
            }
        }
        if !model.message.isEmpty && !model.working && model.archiveURL == nil {
            Section { Text(model.message).font(.subheadline).accessibilityIdentifier("studio.records.status") }
        }
        if let inventory = model.inventory, inventory.omittedRecords > 0 || inventory.unreadableFiles > 0 || !inventory.warnings.isEmpty {
            Section {
                DisclosureGroup {
                    Text("无法读取 \(inventory.unreadableFiles) 份。盘点限额遗漏数为下界；原文件保留。")
                    ForEach(Array(inventory.warnings.prefix(12).enumerated()), id: \.offset) { Text($0.element).textSelection(.enabled) }
                } label: { Label("部分记录需要检查", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }.font(.caption)
            }
        }
    }
    private func recordRow(_ record: EvidenceCatalog.Record) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                if model.selection.contains(record.id) { model.selection.remove(record.id) } else { model.selection.insert(record.id) }
                TraceUXFeedback.step()
            } label: {
                TraceStateIcon(symbol: model.selection.contains(record.id) ? "checkmark.circle.fill" : "circle",
                    tint: TraceAppearance.accent, token: model.selection.contains(record.id) ? 1 : 0)
                    .font(.title2).frame(width: 44, height: 44)
            }.buttonStyle(TracePressStyle()).disabled(selectionLocked || model.loading || !StudioEvidenceLabels.selectable(record))
                .accessibilityLabel((model.selection.contains(record.id) ? "取消选择 " : "选择 ") + record.name)
                .accessibilityValue(model.selection.contains(record.id) ? "已选择" : "未选择")
                .accessibilityAddTraits(model.selection.contains(record.id) ? .isSelected : [])
                .accessibilityHint(!StudioEvidenceLabels.selectable(record) ? "此文件暂不可导出，请查看记录详情" : model.archiveURL != nil || model.preparedProblem ? "先清除导出副本，再调整选择" : "添加或移出本次导出")
            Button { present(.detail(record)) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(StudioEvidenceLabels.title(record)).font(.headline).foregroundStyle(.primary)
                    if !query.isEmpty || record.category == "speedStream" || record.source == "EvidenceImports-v1" { Text(record.name).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    Text(StudioEvidenceLabels.date(record) + " · " + StudioEvidenceLabels.summary(record)).font(.caption).foregroundStyle(.secondary)
                    if !StudioEvidenceLabels.selectable(record) { Text("暂不可导出：请刷新或检查文件；单文件超限请在电脑处理").font(.caption).foregroundStyle(.orange) }
                    if record.incomplete { Label("记录可能不完整", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).disabled(locked)
                .accessibilityHint("查看记录详情与完整文件名")
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
        }.padding(.vertical, 5)
    }
    @ViewBuilder private var recordsSection: some View {
        Section {
            Picker("记录类型", selection: $filter) {
                Text("全部").tag("all"); if batch.plan != nil { Text("本轮").tag("batch") }; Text("采集").tag("capture"); Text("导入").tag("imports")
            }.pickerStyle(.segmented)
            if !model.loading && model.records.isEmpty && (model.inventory != nil || model.errorMessage != nil) {
                VStack(spacing: 10) {
                    Image(systemName: "tray").font(.system(size: 36)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(model.inventory == nil && model.errorMessage != nil ? "记录暂未读出" : "还没有本机记录").font(.headline)
                    Text(model.inventory == nil && model.errorMessage != nil ? "请检查上方原因并刷新。读取失败不表示本机没有文件。" : "开始采集或导入文件后，记录会出现在这里。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 28).accessibilityIdentifier("studio.records.empty")
            }
            let attachments = attachedFileIDs
            ForEach(filtered.filter { !attachments.contains($0.id) }) { record in recordRow(record) }
            if !attachments.isEmpty {
                DisclosureGroup("关联原始流 · \(attachments.count) 份（已选 \(model.selection.intersection(attachments).count)）") {
                    ForEach(filtered.filter { attachments.contains($0.id) }) { record in recordRow(record) }
                }.accessibilityIdentifier("studio.records.rawFiles")
            }
            if !model.records.isEmpty && filtered.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("未找到匹配记录").font(.headline)
                    Button("清除筛选") { query = ""; filter = "all" }.frame(minHeight: 44)
                }
            }
        } header: {
            HStack {
                Text("本机记录"); Spacer()
                Menu {
                    Button("选中当前结果（含关联原始流）") { model.selection.formUnion(filtered.filter(StudioEvidenceLabels.selectable).map(\.id)) }
                    Button("选中全部可导出记录") { model.selectAll() }
                    Button("清空选择") { model.selection = [] }
                } label: { Label("选择", systemImage: "checklist").frame(minHeight: 44) }
                .disabled(selectionLocked || model.loading).accessibilityIdentifier("studio.records.selectAll")
            }
        } footer: {
            Text(hiddenSelectionCount > 0 ? "另有 \(hiddenSelectionCount) 份已选文件不在当前筛选结果中。" : "选择同一轮数据；测速关联文件会自动加入 ZIP。")
        }
    }
    var body: some View {
        List {
            progressSections
            overviewSection
            exportSection
            recordsSection
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(TraceAppearance.canvas)
        .navigationTitle("记录").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "查找文件或采集类型")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(model.archiveURL != nil ? (archiveOutdated ? "上次证据包" : "证据包已就绪") : "已选 \(model.selection.count) 份").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(model.archiveURL != nil ? readySize : "已选大小 " + selectedSize).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if model.archiveURL != nil {
                    Button { if let url = model.archiveURL { present(.save(url)) } } label: {
                        Label(archiveOutdated ? "存储上次证据包" : "存储到文件", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(TracePressStyle(primary: true)).disabled(locked).accessibilityIdentifier("studio.records.primarySave")
                    if !model.message.isEmpty { Text(model.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("studio.records.deliveryStatus") }
                } else {
                    Button {
                        guard !captureBusy else { return }
                        modalGate.discardDismissedDelivery()
                        if model.selection.isEmpty {
                            if let id = preferredSessionID { query = ""; filter = "all"; model.selectWizardSession(id) }
                            else if batch.plan != nil { selectBatch() }
                            else { query = ""; filter = "all"; model.selectLatest() }
                        }
                        model.exportSelection()
                    } label: {
                        Label(model.checkingArchive ? "正在校验上次证据包…" : model.preparedProblem ? "先校验或清除副本" : model.working ? "正在处理…" : model.selection.isEmpty ? (preferredSessionID != nil || batch.plan != nil ? "导出本轮 ZIP" : "导出已列出最新 ZIP") : "生成 ZIP 证据包", systemImage: "archivebox")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(TracePressStyle(primary: true)).disabled(!(model.canExport || (model.selection.isEmpty && canQuickExport)) || locked || captureBusy).accessibilityIdentifier("studio.records.export")
                }
            }.padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
        }
        .toolbar(locked ? .hidden : .visible, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("管理") { present(.manage) }.disabled(locked || model.loading || captureBusy).accessibilityIdentifier("studio.records.manageToolbar")
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("刷新记录").disabled(locked || model.loading)
            }
        }
        .onAppear {
            applyPreferredSession()
            requestRefresh(checkArchive: true)
        }
        .onChange(of: preferredSessionID) { _, _ in
            applyPreferredSession(); requestRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("NineBotTrace.ReturnLab.saved"))) { _ in requestRefresh() }
        .onChange(of: scenePhase) { _, value in
            if value == .active { requestRefresh(checkArchive: true) }
        }
        .onChange(of: refreshBlocked) { _, blocked in if !blocked { applyPreferredSession(); flushPendingRefresh() } }
        .onChange(of: model.errorMessage) { _, value in if value != nil { TraceUXFeedback.issue() } }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.data, .archive, .json], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): model.importFiles(urls)
            case .failure(let error):
                let failure = error as NSError
                if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError { model.showError(error) }
            }
        }
        .sheet(item: $presentation, onDismiss: presentationDismissed) { request in
            switch request.destination {
            case .detail(let record): StudioRecordDetail(record: record)
            case .manage: StudioManageRecords(model: model)
            case .share(let url):
                StudioArchiveShareSheet(url: url) { result in deliveryFinished(request.id, result: result) }
            case .save(let url):
                StudioFileExportSheet(url: url) { result in deliveryFinished(request.id, result: result) }
            }
        }
        .confirmationDialog("只清除上次生成的 ZIP 副本？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除导出副本", role: .destructive) {
                modalGate.discardDismissedDelivery(); model.clearPrepared()
                if model.archiveURL == nil && !model.preparedProblem { model.selection = [] }
                if selectBatchAfterClear && model.archiveURL == nil && !model.preparedProblem && model.inventoryFresh {
                    query = ""; filter = "batch"; model.selection = Set(batchEligible.map(\.id)); TraceUXFeedback.step()
                }
                selectBatchAfterClear = false
            }
            Button("取消", role: .cancel) { selectBatchAfterClear = false }
        } message: { Text("所有采集记录和导入原件都会保留。清除后可以调整选择并重新生成。") }
    }
}

// Separate destructive selection prevents an export selection from being reused as deletion consent.
private struct StudioManageRecords: View {
    @ObservedObject var model: StudioEvidenceModel
    @ObservedObject private var gatt = GATTObservationController.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    @State private var confirmed: [EvidenceCatalog.DeletionGroup] = []
    @State private var confirmDelete = false
    @State private var search = ""
    @State private var kind = "all"
    private var busy: Bool { model.working || model.loading || !model.managementReady || gatt.blocksOtherCapture || BluetoothSurveyController.radioInUse }
    private var displayed: [EvidenceCatalog.DeletionGroup] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.deletionGroups.filter { group in
            let isCopy = group.representative.category == "preparedCopy"
            let kindMatches = kind == "all" || (kind == "copies" ? isCopy : !isCopy)
            return kindMatches && (term.isEmpty || StudioEvidenceLabels.title(group.representative).localizedCaseInsensitiveContains(term) || group.records.contains { $0.name.localizedCaseInsensitiveContains(term) })
        }
    }
    private var eligible: [EvidenceCatalog.DeletionGroup] { displayed.filter { $0.protectedReason == nil } }
    private var chosen: [EvidenceCatalog.DeletionGroup] { displayed.filter { selected.contains($0.id) && $0.protectedReason == nil } }
    private var allSelected: Bool { !eligible.isEmpty && eligible.allSatisfy { selected.contains($0.id) } }
    private var chosenFiles: Int { chosen.reduce(0) { $0 + $1.records.count } }
    private var chosenSize: String { ByteCountFormatter.string(fromByteCount: chosen.reduce(0) { $0 + $1.bytes }, countStyle: .file) }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("文件类型", selection: $kind) {
                        Text("全部").tag("all"); Text("采集原件").tag("originals"); Text("ZIP 副本").tag("copies")
                    }.pickerStyle(.segmented).disabled(model.working || model.loading || confirmDelete)
                    HStack {
                        Button(allSelected ? "取消全选" : "全选") {
                            selected = allSelected ? [] : Set(eligible.map(\.id))
                            TraceUXFeedback.step()
                        }.buttonStyle(.borderless).disabled(busy || eligible.isEmpty).accessibilityIdentifier("studio.manage.selectAll")
                        if !selected.isEmpty && !allSelected {
                            Button("取消选择") { selected = [] }.buttonStyle(.borderless).disabled(busy).accessibilityIdentifier("studio.manage.clear")
                        }
                        Spacer()
                        Text("可删除 \(eligible.count) 组 · 已选 \(chosen.count) 组").font(.caption).foregroundStyle(.secondary)
                    }.frame(minHeight: 44)
                    Text("同一轮报告、原始流及校验文件合并为一组；生成的 ZIP 副本单独列出。全选仅选中当前结果中的可删除记录。").font(.caption).foregroundStyle(.secondary)
                }
                if model.loading { Section { ProgressView("正在读取记录…") } }
                if model.deleting { Section { ProgressView("正在删除本机原件…") } }
                if !model.deletionNotice.isEmpty { Section { Text(model.deletionNotice).font(.footnote).accessibilityIdentifier("studio.manage.status") } }
                if !model.loading && model.managementReady && displayed.isEmpty {
                    Section { Text(search.isEmpty && kind == "all" ? "暂无本机采集记录" : "没有匹配记录").foregroundStyle(.secondary) }
                }
                Section("本机记录 · 最新在前") {
                    ForEach(displayed) { group in
                        Button {
                            if selected.contains(group.id) { selected.remove(group.id) } else { selected.insert(group.id) }
                            TraceUXFeedback.step()
                        } label: {
                            HStack(spacing: 12) {
                                TraceStateIcon(symbol: group.protectedReason != nil ? "lock.circle" : selected.contains(group.id) ? "checkmark.circle.fill" : "circle",
                                    tint: group.protectedReason == nil ? TraceAppearance.accent : .secondary, token: selected.contains(group.id) && group.protectedReason == nil ? 1 : 0)
                                    .font(.title2).frame(width: 30)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(StudioEvidenceLabels.title(group.representative)).font(.headline).foregroundStyle(.primary)
                                    Text(group.representative.name).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    Text(StudioEvidenceLabels.date(group.representative) + " · \(group.records.count) 份 · " + ByteCountFormatter.string(fromByteCount: group.bytes, countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let reason = group.protectedReason { Text(reason).font(.caption).foregroundStyle(.orange) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(TracePressStyle()).disabled(busy || group.protectedReason != nil)
                            .accessibilityLabel(group.representative.name)
                            .accessibilityValue(group.protectedReason ?? (selected.contains(group.id) ? "已选择" : "未选择"))
                            .accessibilityAddTraits(selected.contains(group.id) ? .isSelected : [])
                            .accessibilityIdentifier("studio.manage.row." + group.id)
                    }
                }
            }
            .navigationTitle("管理记录").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索文件或采集类型")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() }.disabled(model.working || model.loading) }
                ToolbarItem(placement: .primaryAction) { Button { selected = []; model.loadManagement() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("刷新记录").disabled(model.working || model.loading) }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    HStack { Text("已选 \(chosenFiles) 份文件"); Spacer(); Text(chosenSize).monospacedDigit() }.font(.subheadline).foregroundStyle(.secondary)
                    Button(role: .destructive) {
                        confirmed = chosen; confirmDelete = !confirmed.isEmpty
                    } label: {
                        Label("删除所选", systemImage: "trash").frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.borderedProminent).tint(.red).disabled(busy || chosen.isEmpty).accessibilityIdentifier("studio.manage.delete")
                }.padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
            }
            .confirmationDialog("永久删除 \(confirmed.reduce(0) { $0 + $1.records.count }) 份本机文件？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("确认删除", role: .destructive) {
                    model.deleteRecords(confirmed); selected = []; confirmed = []
                }.accessibilityIdentifier("studio.manage.confirmDelete")
                Button("取消", role: .cancel) { confirmed = [] }
            } message: { Text("永久删除所选原件或 ZIP 副本；未选中的记录、系统「文件」中另存的文件和车辆授权不受影响。") }
            .onAppear { selected = []; model.loadManagement() }
            .onChange(of: search) { _, _ in selected = [] }
            .onChange(of: kind) { _, _ in selected = [] }
            .onChange(of: model.managementReady) { _, ready in if !ready { selected = [] } }
            .interactiveDismissDisabled(model.working || model.loading)
        }
    }
}

private enum StudioEvidenceLabels {
    static func selectable(_ record: EvidenceCatalog.Record) -> Bool {
        EvidenceCatalog.isExportable(record)
    }
    static func title(_ record: EvidenceCatalog.Record) -> String {
        switch record.category {
        case "preparedCopy": return "本机 ZIP 导出副本"
        case "wizard": return "综合采集"
        case "returnLab": return "车把采集"
        case "gatt": return "GATT 原始通知"
        case "legacyGATT": return "旧版 GATT 原件"
        case "radioSurvey": return "蓝牙原始广播"
        case "projectionSurvey": return "投屏与网络"
        case "batchChecklist": return "本轮任务清单（人工标记）"
        case "rideTelemetry": return "手机测速与 IMU 原始采样"
        case "speedBenchmark": return "原厂速度专项证据"
        case "networkCheck": return "网络端点检查"
        case "pklgAnalysis": return "PKLG 离线分析摘要"
        case "integrity": return "文件校验记录"
        case "localCapture", "trace": return "历史诊断记录"
        default: return record.source == "EvidenceImports-v1" ? "导入原件" : "本机原始文件"
        }
    }
    static func date(_ record: EvidenceCatalog.Record) -> String {
        guard let value = record.startEpoch ?? record.modifiedEpoch, value.isFinite else { return "时间未识别" }
        return Date(timeIntervalSince1970: value).formatted(date: .abbreviated, time: .shortened)
    }
    static func summary(_ record: EvidenceCatalog.Record) -> String {
        let size = record.bytes < 0 ? "大小未读取" : ByteCountFormatter.string(fromByteCount: record.bytes, countStyle: .file)
        let count = record.eventCount.map { "已解析 \($0) 条" } ?? "未识别事件数量"
        return size + " · " + count + (record.incomplete ? " · 不完整或仍在记录" : "")
    }
}

private struct StudioRecordDetail: View {
    let record: EvidenceCatalog.Record
    @Environment(\.dismiss) private var dismiss
    private var resolvedRecordURL: URL? {
        guard StudioEvidenceLabels.selectable(record),
              let root = try? EvidenceFileIO.canonicalDirectory(StudioStorage.applicationSupport) else { return nil }
        let url = root.appendingPathComponent(record.relativePath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    var body: some View {
        NavigationStack {
            List {
                Section("记录信息") {
                    LabeledContent("板块", value: StudioEvidenceLabels.title(record))
                    LabeledContent("时间", value: StudioEvidenceLabels.date(record))
                    Text(StudioEvidenceLabels.summary(record))
                    Text(record.name).font(.caption).textSelection(.enabled)
                }
                if let fileURL = resolvedRecordURL {
                    Section("单独导出") {
                        ShareLink(item: fileURL) {
                            Label("单独分享此文件", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                Section("数据解释") {
                    Text(record.eventCount == nil ? "这份文件已保留，但不能从当前格式可靠提取事件数量。" : "数量来自可解析的已保留记录，不代表完整无线链路中的全部数据包。")
                    if let omitted = record.omittedEvents, omitted > 0 { Text("记录报告了 \(omitted) 条遗漏，请结合覆盖区间判断。") }
                    if record.incomplete { Label("请检查中断、保存状态或解析范围。", systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
                }
                DisclosureGroup("原始来源与解析详情") {
                    Text(record.relativePath).textSelection(.enabled)
                    Text(record.parseStatus).textSelection(.enabled)
                    if let basis = record.countBasis { Text(basis).textSelection(.enabled) }
                    ForEach(Array(record.notes.enumerated()), id: \.offset) { Text($0.element).textSelection(.enabled) }
                }.font(.caption)
            }.navigationTitle("记录详情").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

private struct StudioLogImportView: View {
    @StateObject private var model = StudioEvidenceModel()
    @State private var importer = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                StudioStepStrip(titles: ["取得日志", "选择并保留", "记录页导出"],
                                current: model.working ? 1 : model.lastImportRetainedCount > 0 ? 2 : 0)
                TraceUXGuide(title: model.working ? "正在保留原件" : model.lastImportRetainedCount > 0 ? "本轮已保留 \(model.lastImportRetainedCount) 份" : "先取得同轮日志",
                             detail: model.working ? "可等待完成或取消；已成功写入的原件保留。" : model.lastImportRetainedCount > 0 ? "继续其他测试即可；最后到记录选择本轮文件并统一导出。若有错误请先查看原因。" : "已有文件就点下方选择；还没有请打开 Apple 日志获取说明。", symbol: !model.working && model.lastImportRetainedCount > 0 && model.errorMessage == nil ? "checkmark.circle.fill" : "arrow.right.circle.fill", tint: !model.working && model.lastImportRetainedCount > 0 && model.errorMessage == nil ? .green : TraceAppearance.accent)
                Button { importer = true } label: { Label("选择并保留原件", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent).disabled(model.working).accessibilityIdentifier("studio.logs.import")
                if model.working { ProgressView(model.message); Button("取消导入") { model.cancel() } }
                if !model.message.isEmpty { Text(model.message).font(.subheadline) }
                if let error = model.errorMessage { Label(error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.orange) }
                if !model.working {
                TraceTaskHelp(task: .logs).studioCard()
                DisclosureGroup("支持的文件与获取方式") {
                VStack(alignment: .leading, spacing: 12) {
                    Label("系统蓝牙：PKLG / sysdiagnose", systemImage: "antenna.radiowaves.left.and.right")
                    Label("网络原件：PCAP / PCAPNG", systemImage: "network")
                    Label("诊断与查询：JSON / JSONL / NBTSDK", systemImage: "doc.text")
                    Text("网络抓包在本版保留原件，交给电脑工具分析；不会显示为本 App 实时抓取。")
                        .font(.caption).foregroundStyle(.secondary)
                }.font(.subheadline) 
                NavigationLink { PKLGQuickFilterView() } label: { Label("快速检查系统蓝牙日志", systemImage: "doc.text.magnifyingglass") }
                    .disabled(model.working)
                Link("Apple 系统日志获取说明", destination: URL(string: "https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
                Link("Mac 采集 iPhone 网络包", destination: URL(string: "https://developer.apple.com/documentation/network/recording-a-packet-trace")!)
                Text("最多一次选择 16 份，每份原件不超过 2 GiB。支持范围内的压缩包保留整体原件，导入失败不会改动来源文件。")
                    .font(.footnote).foregroundStyle(.secondary)
                }.studioCard()
                }
            }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("系统日志").navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(model.working)
            .interactiveDismissDisabled(model.working)
            .onDisappear { if !importer { model.leave() } }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.data, .archive, .json], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): model.importFiles(urls)
                case .failure(let error):
                    let failure = error as NSError
                    if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError { model.showError(error) }
                }
            }
    }
}

struct StudioGuideView: View {
    @State private var showSpecialist = false
    @State private var showData = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("选择你的采集目标").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("连接、采集、保存。其他工具按需查看。")
                    .font(.subheadline).foregroundStyle(.secondary)
                guideStep("1", "连接车辆", "停车通电，打开蓝牙。首次授权按提示确认；以后自动复用。", icon: "antenna.radiowaves.left.and.right")
                guideStep("2", "选择采集", "车速：停车测频后固定手机，等出发提示，正常加减速和稳速；车把：停车后逐键操作。", icon: "speedometer")
                guideStep("3", "保存导出", "结束后等待本机保存并导出完整 ZIP；速度精度需复核原始证据，保存不等于校准。", icon: "archivebox")
                DisclosureGroup("怎样判断结果") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("收到事件：公开接口或原始日志中实际存在的记录。")
                        Text("手动标记：你确认进行了操作或看到了仪表画面。")
                        Text("软件自检：用来检查观察页面和数据通路，不代表实体按键。")
                        Text("未收到／未覆盖：没有事件和没有观察条件是两件事，需结合正对照与覆盖区间。")
                        Text("非 Root 范围：公开接口实时观察本 App 可见的数据，系统级蓝牙与其他 App 网络流量通过导入日志补充。")
                    }.font(.subheadline).foregroundStyle(.secondary).padding(.top, 12)
                }.studioCard()
                Text("常用操作").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ForEach([TraceTaskGuide.vehicleLink, .speed, .handlebar, .records]) { task in
                    TraceTaskHelp(task: task).studioCard()
                }
                DisclosureGroup("专项采集指南", isExpanded: $showSpecialist) {
                    ForEach([TraceTaskGuide.full, .buttons, .returnLab, .radio, .gatt, .projection]) { task in TraceTaskHelp(task: task) }
                }.studioCard()
                DisclosureGroup("分析、设置与旧版工具指南", isExpanded: $showData) {
                    ForEach(TraceTaskGuide.allCases.filter { ![.vehicleLink, .speed, .handlebar, .records, .full, .buttons, .returnLab, .radio, .gatt, .projection].contains($0) }) { task in TraceTaskHelp(task: task) }
                }.studioCard()
                Text("版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · B\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Color(uiColor: .systemGroupedBackground)).navigationTitle("操作指南").navigationBarTitleDisplayMode(.inline)
    }
    private func guideStep(_ number: String, _ title: String, _ detail: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(number).font(.title3.bold()).foregroundStyle(TraceAppearance.accent)
                .frame(width: 38, height: 38).background(TraceAppearance.accent.opacity(0.1), in: Circle())
            VStack(alignment: .leading, spacing: 7) { Label(title, systemImage: icon).font(.headline); Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }.studioCard()
    }
}

struct StudioFileExportSheet: UIViewControllerRepresentable {
    let url: URL
    let finished: (String) -> Void
    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let expectedName: String
        private let finished: (String) -> Void
        private var delivered = false
        init(expectedName: String, finished: @escaping (String) -> Void) { self.expectedName = expectedName; self.finished = finished }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !delivered else { return }; delivered = true
            // A returned URL is not independent verification of a cloud copy.
            if urls.count == 1, let returned = urls.first, returned.pathExtension.lowercased() == "zip" {
                let renamed = returned.lastPathComponent != expectedName
                finished(renamed ? "系统返回了重命名后的 ZIP。请在目标文件夹核对名称；本机证据包仍保留。" : "系统已返回 ZIP 存储结果。请在所选文件夹确认；本机证据包仍保留。")
            } else { finished("系统未返回预期文件，请核对目标文件夹；可重新存储。") }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !delivered else { return }; delivered = true
            finished("已取消存储。证据包仍可分享或再次存储。")
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(expectedName: url.lastPathComponent, finished: finished) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}


struct StudioArchiveShareSheet: UIViewControllerRepresentable {
    let url: URL
    let finished: (String) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, error in
            DispatchQueue.main.async {
                finished(error != nil ? "分享失败，证据包仍保留，可重新尝试。" : completed ? "系统已完成分享操作，请核对接收结果。" : "已取消分享，证据包仍保留。")
            }
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct StudioMetric: View {
    let value: String
    let title: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View { VStack(alignment: .leading, spacing: 5) { Text(value).font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit()
        .contentTransition(.numericText()).animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: value)
        Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary) } }
}

struct StudioStepStrip: View {
    let titles: [String]
    let current: Int
    var completed: Set<Int> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                HStack(alignment: .top, spacing: 6) {
                    Group {
                        if completed.contains(index) {
                            TraceStateIcon(symbol: "checkmark.circle.fill", tint: .green, token: 1).transition(.scale.combined(with: .opacity))
                        } else {
                            Text(String(index + 1)).font(.caption.bold())
                                .background(index == current ? TraceAppearance.accent.opacity(0.16) : Color.secondary.opacity(0.12), in: Circle())
                                .foregroundStyle(index == current ? TraceAppearance.accent : Color.secondary)
                        }
                    }.frame(width: 24, height: 24)
                    Text(title).font(.caption.weight(index == current ? .semibold : .regular)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(completed.contains(index) ? "已处理：" + title : index == current ? "当前步骤：" + title : title)
                }.frame(maxWidth: typeSize.isAccessibilitySize ? nil : .infinity, alignment: .leading)
            }
        }.accessibilityElement(children: .combine)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: completed)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: current)
    }
}

enum StudioIllustrationKind { case overview, input, radio, projection, files }
struct StudioPathIllustration: View {
    let kind: StudioIllustrationKind
    @Environment(\.dynamicTypeSize) private var typeSize
    private var items: [(String, String)] {
        switch kind {
        case .overview: return [("handlebar", "操作车辆"), ("phone", "手机观察"), ("archive", "保存证据")]
        case .input: return [("handlebar", "车把按键"), ("phone", "逐组对照"), ("archive", "独立记录")]
        case .radio: return [("radio", "发现设备"), ("phone", "选择目标"), ("archive", "保存原始值")]
        case .projection: return [("phone", "手机状态"), ("display", "仪表画面"), ("archive", "时间线记录")]
        case .files: return [("file", "系统原件"), ("phone", "本机保留"), ("archive", "统一导出")]
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
            layout {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    VStack(spacing: 10) {
                        StudioGlyph(name: item.0).frame(width: 70, height: 70).accessibilityHidden(true)
                        Text(item.1).font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity)
                    if index != items.count - 1 && !typeSize.isAccessibilitySize { Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(TraceAppearance.accent.opacity(0.35)).accessibilityHidden(true) }
                }
            }
        }.padding(18).background(TraceAppearance.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 22))
            .accessibilityElement(children: .combine).accessibilityLabel("操作示意：" + items.map(\.1).joined(separator: "，"))
    }
}

// Native vector illustrations scale with the interface and need no network assets.
private struct StudioGlyph: View {
    let name: String
    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            ZStack {
                switch name {
                case "handlebar":
                    SwiftUI.Path { p in p.move(to: CGPoint(x: 3, y: h * 0.30)); p.addLine(to: CGPoint(x: w * 0.25, y: h * 0.30)); p.addQuadCurve(to: CGPoint(x: w * 0.75, y: h * 0.30), control: CGPoint(x: w * 0.5, y: h * 0.12)); p.addLine(to: CGPoint(x: w - 3, y: h * 0.30)); p.move(to: CGPoint(x: w * 0.5, y: h * 0.25)); p.addLine(to: CGPoint(x: w * 0.5, y: h * 0.85)) }
                        .stroke(TraceAppearance.accent.opacity(0.65), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: .secondarySystemGroupedBackground)).frame(width: 33, height: 36).overlay(Image(systemName: "dpad.fill").font(.title2).foregroundStyle(TraceAppearance.accent)).offset(x: -12, y: 2)
                case "phone":
                    RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: .secondarySystemGroupedBackground)).overlay(RoundedRectangle(cornerRadius: 12).stroke(TraceAppearance.accent, lineWidth: 2.5)).frame(width: 39, height: 64)
                    VStack(spacing: 8) { Capsule().fill(TraceAppearance.accent.opacity(0.35)).frame(width: 13, height: 3); Image(systemName: "waveform.path").font(.title2).foregroundStyle(TraceAppearance.accent); Capsule().fill(TraceAppearance.accent.opacity(0.15)).frame(width: 20, height: 4) }
                case "display":
                    RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .secondarySystemGroupedBackground)).overlay(RoundedRectangle(cornerRadius: 14).stroke(TraceAppearance.accent, lineWidth: 2.5)).frame(width: 67, height: 43)
                    Image(systemName: "arrow.turn.up.right").font(.title2.bold()).foregroundStyle(TraceAppearance.accent)
                default:
                    RoundedRectangle(cornerRadius: 20).fill(Color(uiColor: .secondarySystemGroupedBackground)).frame(width: 62, height: 62)
                    Image(systemName: name == "radio" ? "antenna.radiowaves.left.and.right" : (name == "file" ? "doc.text" : "archivebox"))
                        .font(.system(size: 32, weight: .regular)).foregroundStyle(TraceAppearance.accent)
                }
            }.frame(width: w, height: h)
        }
    }
}

private struct StudioCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(TraceAppearance.panel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(TraceAppearance.hairline, lineWidth: 1))
    }
}
extension View { func studioCard() -> some View { modifier(StudioCardModifier()) } }

// Foundation-only ZIP STORE encoder. Uses bounded memory and does not ask
// NSFileCoordinator to create an opaque temporary archive.
// Foundation-only ZIP STORE encoder. Uses bounded memory and does not ask
// NSFileCoordinator to create an opaque temporary archive.
struct TraceStoredZIP {
    struct Entry {
        let relativePath: String
        let source: URL
        let bytes: Int64
        let sha256: String?
    }
    enum Failure: LocalizedError {
        case invalidEntry, archiveTooLarge, sourceChanged, invalidArchive, exists, manifestMismatch, hashUnavailable
        var errorDescription: String? {
            switch self {
            case .invalidEntry: return "导出文件路径或大小无效。"
            case .archiveTooLarge: return "单个证据包超过 ZIP 大小上限，请分批导出。"
            case .sourceChanged: return "导出副本在打包时发生变化，请重新生成。"
            case .invalidArchive: return "ZIP 写入或结构校验失败，请重试。"
            case .exists: return "已有导出副本，请先保存或清除它。"
            case .manifestMismatch: return "证据清单与原件的 SHA-256 或长度不一致。"
            case .hashUnavailable: return "当前环境无法执行 SHA-256 证据校验。"
            }
        }
    }
    private struct Central {
        let name: Data
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
    }
    private static let maxZip = UInt64(UInt32.max) - 1
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? (value >> 1) ^ 0xEDB88320 : value >> 1 }
        return value
    }
    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
    private static func validName(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return !value.isEmpty && !value.contains("\\") && !value.contains(":") &&
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) &&
            parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." } && value.utf8.count <= Int(UInt16.max)
    }
    // Only call while the archive-preparation lock is held, before starting a
    // new writer. A process termination cannot execute write()'s defer, so its
    // uncommitted copies otherwise accumulate indefinitely across launches.
    static func removeAbandonedPartials(in directory: URL) throws {
        let fm = FileManager.default
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalidEntry }
        for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            try Task.checkCancellation()
            let name = file.lastPathComponent
            guard name.hasPrefix(".partial-"),
                  let identifier = UUID(uuidString: String(name.dropFirst(".partial-".count))),
                  name == ".partial-" + identifier.uuidString else { continue }
            let item = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard item.isRegularFile == true, item.isSymbolicLink != true else { continue }
            try fm.removeItem(at: file)
        }
    }
    static func predictedSize(_ entries: [Entry]) throws -> UInt64 {
        guard !entries.isEmpty, entries.count < Int(UInt16.max) else { throw Failure.invalidEntry }
        var size: UInt64 = 22
        var names = Set<String>()
        for entry in entries {
            guard validName(entry.relativePath), entry.bytes >= 0,
                  names.insert(entry.relativePath.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Failure.invalidEntry }
            guard UInt64(entry.bytes) <= maxZip else { throw Failure.archiveTooLarge }
            size += UInt64(entry.bytes) + 76 + 2 * UInt64(entry.relativePath.utf8.count)
            guard size <= maxZip else { throw Failure.archiveTooLarge }
        }
        return size
    }
    // A cheap structural readiness check, not a replacement for SHA/CRC audit.
    static func isReady(_ url: URL) -> Bool {
        do {
            let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true, let n = v.fileSize, n >= 22 else { return false }
            let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
            guard try h.read(upToCount: 4) == Data([0x50,0x4b,0x03,0x04]) else { return false }
            try h.seek(toOffset: UInt64(n - 22))
            guard let tail = try h.read(upToCount: 22), tail.count == 22,
                  tail.prefix(4) == Data([0x50,0x4b,0x05,0x06]) else { return false }
            func u16(_ i: Int) -> UInt64 { UInt64(tail[i]) | UInt64(tail[i+1]) << 8 }
            func u32(_ i: Int) -> UInt64 { u16(i) | u16(i+2) << 16 }
            return u16(4) == 0 && u16(6) == 0 && u16(8) == u16(10) && u16(10) > 0 &&
                u16(20) == 0 && u32(12) > 0 && u32(16) + u32(12) + 22 == UInt64(n)
        } catch { return false }
    }
    // Check our bounded, STORE-only ZIP format end to end. Run off the UI actor.
    struct VerifiedEntry: Equatable {
        let bytes: UInt64
        let sha256: String
    }
    private struct EvidenceIndex: Decodable {
        struct Item: Decodable {
            let relativePath: String
            let originalRelativePath: String
            let bytes: UInt64
            let sha256: String
        }
        let schema: String
        let entries: [Item]
    }
    static func verifyManifest(_ data: Data, originals: [String: VerifiedEntry]) throws {
        guard data.count <= 8 * 1024 * 1024,
              let manifest = try? JSONDecoder().decode(EvidenceIndex.self, from: data),
              manifest.schema == "EvidenceBundle-v1", !manifest.entries.isEmpty,
              manifest.entries.count == originals.count else { throw Failure.manifestMismatch }
        var names = Set<String>()
        for entry in manifest.entries {
            let name = entry.relativePath
            guard validName(entry.originalRelativePath), name == "evidence/" + entry.originalRelativePath,
                  names.insert(name).inserted, let actual = originals[name],
                  entry.sha256.utf8.count == 64,
                  entry.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  actual == VerifiedEntry(bytes: entry.bytes, sha256: entry.sha256) else { throw Failure.manifestMismatch }
        }
    }
    static func verifyContents(_ url: URL, requireManifest: Bool = false) throws {
        #if !canImport(CryptoKit)
        if requireManifest { throw Failure.hashUnavailable }
        #endif
        guard isReady(url) else { throw Failure.invalidArchive }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let count = values.fileSize, count >= 22 else { throw Failure.invalidArchive }
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        func read(_ at: UInt64, _ length: Int) throws -> Data {
            guard length >= 0, at <= UInt64(count), UInt64(length) <= UInt64(count) - at else { throw Failure.invalidArchive }
            try file.seek(toOffset: at)
            guard let data = try file.read(upToCount: length), data.count == length else { throw Failure.invalidArchive }
            return data
        }
        func u16(_ d: Data, _ i: Int) -> UInt64 { UInt64(d[i]) | UInt64(d[i+1]) << 8 }
        func u32(_ d: Data, _ i: Int) -> UInt64 { u16(d, i) | u16(d, i+2) << 16 }
        let tail = try read(UInt64(count - 22), 22)
        let limit = UInt64(count - 22), start = u32(tail, 16), centralLength = u32(tail, 12)
        guard start + centralLength == limit, u16(tail, 10) > 0 else { throw Failure.invalidArchive }
        var cursor = start, nextLocal: UInt64 = 0, names = Set<String>()
        var verifiedOriginals: [String: VerifiedEntry] = [:]
        var manifestData: Data?
        for _ in 0..<Int(u16(tail, 10)) {
            try Task.checkCancellation()
            guard cursor <= limit, limit - cursor >= 46 else { throw Failure.invalidArchive }
            let c = try read(cursor, 46)
            guard u32(c, 0) == 0x02014b50, u16(c, 8) == 0x0800, u16(c, 10) == 0,
                  u16(c, 30) == 0, u16(c, 32) == 0, u16(c, 34) == 0,
                  u32(c, 20) == u32(c, 24) else { throw Failure.invalidArchive }
            let nameLength = Int(u16(c, 28)), size = u32(c, 24), offset = u32(c, 42)
            guard nameLength > 0, UInt64(nameLength) <= limit - cursor - 46, offset == nextLocal,
                  offset <= start, start - offset >= 30 else { throw Failure.invalidArchive }
            let name = try read(cursor + 46, nameLength)
            guard let path = String(data: name, encoding: .utf8), validName(path),
                  names.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Failure.invalidArchive }
            let local = try read(offset, 30)
            guard u32(local, 0) == 0x04034b50, u16(local, 6) == 0x0800, u16(local, 8) == 0,
                  u32(local, 14) == u32(c, 16), u32(local, 18) == size, u32(local, 22) == size,
                  u16(local, 26) == UInt64(nameLength), u16(local, 28) == 0 else { throw Failure.invalidArchive }
            let dataOffset = offset + 30 + UInt64(nameLength)
            guard dataOffset <= start, size <= start - dataOffset,
                  try read(offset + 30, nameLength) == name else { throw Failure.invalidArchive }
            var pos = dataOffset, remaining = size, crc = UInt32.max
            let isManifest = path == "evidence-manifest.json"
            if requireManifest && isManifest {
                guard size > 0, size <= 8 * 1024 * 1024 else { throw Failure.manifestMismatch }
                manifestData = Data()
            }
            #if canImport(CryptoKit)
            var hash = SHA256()
            #endif
            while remaining > 0 {
                try Task.checkCancellation()
                let n = Int(min(remaining, 1024 * 1024)), bytes = try read(pos, n)
                crc = bytes.withUnsafeBytes { raw in
                    var value = crc
                    for byte in raw { value = (value >> 8) ^ crcTable[Int((value ^ UInt32(byte)) & 0xff)] }
                    return value
                }
                if requireManifest {
                    if isManifest { manifestData?.append(bytes) }
                    #if canImport(CryptoKit)
                    if !isManifest { hash.update(data: bytes) }
                    #endif
                }
                pos += UInt64(n); remaining -= UInt64(n)
            }
            guard UInt64(crc ^ UInt32.max) == u32(c, 16) else { throw Failure.invalidArchive }
            #if canImport(CryptoKit)
            if requireManifest && !isManifest {
                verifiedOriginals[path] = VerifiedEntry(bytes: size, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
            }
            #endif
            nextLocal = dataOffset + size; cursor += 46 + UInt64(nameLength)
        }
        guard cursor == limit, nextLocal == start else { throw Failure.invalidArchive }
        if requireManifest {
            guard let manifestData else { throw Failure.manifestMismatch }
            try verifyManifest(manifestData, originals: verifiedOriginals)
        }
        let after = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard after.fileSize == values.fileSize, after.contentModificationDate == values.contentModificationDate else { throw Failure.sourceChanged }
    }
    static func write(_ entries: [Entry], to destination: URL, requireManifest: Bool = false, progress: ((Int, Int) -> Void)? = nil) throws {
        try Task.checkCancellation()
        #if !canImport(CryptoKit)
        // Never silently omit a requested hash check on a Foundation-only host.
        if requireManifest || entries.contains(where: { $0.sha256 != nil }) { throw Failure.hashUnavailable }
        #endif
        let expected = try predictedSize(entries)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw Failure.exists }
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".partial-" + UUID().uuidString)
        guard fm.createFile(atPath: partial.path, contents: nil) else { throw Failure.invalidArchive }
        var committed = false
        defer { if !committed { try? fm.removeItem(at: partial) } }
        #if os(iOS)
        try EvidenceCatalog.protectLocalEvidence(partial)
        #endif
        let output = try FileHandle(forWritingTo: partial)
        defer { try? output.close() }
        var central = [Central]()
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let values = try entry.source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let actual = values.fileSize, Int64(actual) == entry.bytes else { throw Failure.sourceChanged }
            let name = Data(entry.relativePath.utf8), offset = UInt32(try output.offset())
            let size = UInt32(entry.bytes)
            var local = Data()
            append(UInt32(0x04034b50), to: &local); append(UInt16(20), to: &local)
            append(UInt16(0x0800), to: &local); append(UInt16(0), to: &local)
            append(UInt16(0), to: &local); append(UInt16(33), to: &local)
            append(UInt32(0), to: &local); append(size, to: &local); append(size, to: &local)
            append(UInt16(name.count), to: &local); append(UInt16(0), to: &local); local.append(name)
            try output.write(contentsOf: local)
            let input = try FileHandle(forReadingFrom: entry.source)
            var bytes: Int64 = 0, crc = UInt32.max
            #if canImport(CryptoKit)
            var hash = SHA256()
            #endif
            do {
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    bytes += Int64(chunk.count)
                    guard bytes <= entry.bytes else { throw Failure.sourceChanged }
                    crc = chunk.withUnsafeBytes { raw in
                        var c = crc
                        for byte in raw { c = (c >> 8) ^ crcTable[Int((c ^ UInt32(byte)) & 0xff)] }
                        return c
                    }
                    #if canImport(CryptoKit)
                    hash.update(data: chunk)
                    #endif
                    try output.write(contentsOf: chunk)
                }
            }
            guard bytes == entry.bytes else { throw Failure.sourceChanged }
            #if canImport(CryptoKit)
            if let expectedHash = entry.sha256 {
                guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expectedHash.lowercased() else { throw Failure.sourceChanged }
            }
            #endif
            crc ^= UInt32.max
            let end = try output.offset()
            try output.seek(toOffset: UInt64(offset) + 14)
            var checksum = Data(); append(crc, to: &checksum); try output.write(contentsOf: checksum)
            try output.seek(toOffset: end)
            central.append(Central(name: name, crc: crc, size: size, offset: offset))
            progress?(index + 1, entries.count)
        }
        let centralStart = UInt32(try output.offset())
        for item in central {
            try Task.checkCancellation()
            var data = Data()
            append(UInt32(0x02014b50), to: &data); append(UInt16(20), to: &data); append(UInt16(20), to: &data)
            append(UInt16(0x0800), to: &data); append(UInt16(0), to: &data)
            append(UInt16(0), to: &data); append(UInt16(33), to: &data)
            append(item.crc, to: &data); append(item.size, to: &data); append(item.size, to: &data)
            append(UInt16(item.name.count), to: &data)
            for _ in 0..<4 { append(UInt16(0), to: &data) }
            append(UInt32(0), to: &data); append(item.offset, to: &data); data.append(item.name)
            try output.write(contentsOf: data)
        }
        let centralSize = UInt32(try output.offset()) - centralStart
        var end = Data(); append(UInt32(0x06054b50), to: &end)
        append(UInt16(0), to: &end); append(UInt16(0), to: &end)
        append(UInt16(central.count), to: &end); append(UInt16(central.count), to: &end)
        append(centralSize, to: &end); append(centralStart, to: &end); append(UInt16(0), to: &end)
        try output.write(contentsOf: end)
        guard try output.offset() == expected else { throw Failure.invalidArchive }
        try output.synchronize(); try output.close()
        try verifyContents(partial, requireManifest: requireManifest)
        try Task.checkCancellation()
        // Same-directory move commits only the finished archive. Never overwrite.
        try fm.moveItem(at: partial, to: destination)
        committed = true
    }
}

// A durable, explicitly cleared local export. Do not delete it when a share
// sheet disappears: file providers may still need the URL, and users may retry.
// A stage-local file count, not a byte or time estimate. Late updates cannot
// regress the displayed stage or arrive after cancellation/completion.
struct StudioExportProgress: Sendable, Equatable {
    let stage: Int
    let completed: Int
    let total: Int
    var title: String { stage == 0 ? "正在复制并核验原件" : stage == 1 ? "正在生成 ZIP" : "正在收尾并校验 ZIP" }
    func follows(_ previous: Self) -> Bool {
        guard (0...2).contains(stage), total >= 0, completed >= 0, completed <= total else { return false }
        if stage > previous.stage { return true }
        return stage == previous.stage && completed >= previous.completed && (previous.total == 0 || previous.total == total)
    }
}
enum StudioExportArchive {
    private static let preparationLock = NSLock()
    static func withDeletionLock<T>(_ work: () throws -> T) throws -> T {
        guard preparationLock.try() else { throw Failure.busy }
        defer { preparationLock.unlock() }
        return try work()
    }
    private enum Failure: LocalizedError {
        case busy
        var errorDescription: String? { "另一项导出正在处理，请稍后重试。" }
    }
    // EvidenceCatalog.export creates only derived snapshot copies under this
    // exact temporary-directory prefix. Never visit a source-record directory.
    static func removeAbandonedBundles(in temporaryRoot: URL) throws {
        let fm = FileManager.default
        try EvidenceFileIO.validateDirectory(temporaryRoot)
        let prefix = "NineBotTrace-Evidence-"
        for directory in try fm.contentsOfDirectory(at: temporaryRoot, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            try Task.checkCancellation()
            let name = directory.lastPathComponent
            guard name.hasPrefix(prefix), let identifier = UUID(uuidString: String(name.dropFirst(prefix.count))),
                  name == prefix + identifier.uuidString else { continue }
            let item = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard item.isDirectory == true, item.isSymbolicLink != true else { continue }
            try fm.removeItem(at: directory)
        }
    }
    static func destination(root: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let checkedRoot = try EvidenceFileIO.canonicalDirectory(root)
        var dir = checkedRoot.appendingPathComponent("PreparedExports-v1", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        try EvidenceFileIO.validateDirectory(dir)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
        #endif
        return dir.appendingPathComponent("NineBotTrace-Evidence.zip")
    }
    static func identity(root: URL) throws -> String {
        let archive = try destination(root: root)
        // destination validates the fixed prepared directory; it is intentionally
        // NOT a source-directory entry. Open the single generated file without
        // following a final symlink, rather than widening the evidence whitelist.
        let input = try EvidenceFileIO.openExternal(archive)
        defer { try? input.close() }
        return try EvidenceFileIO.snapshot(input).token
    }
    static func needsRebuild(root: URL) throws -> Bool {
        FileManager.default.fileExists(atPath: try destination(root: root).appendingPathExtension("rebuild-needed").path)
    }
    static func markNeedsRebuild(root: URL) throws {
        let archive = try destination(root: root)
        guard FileManager.default.fileExists(atPath: archive.path) else { return }
        try Data([1]).write(to: archive.appendingPathExtension("rebuild-needed"), options: .atomic)
    }
    static func clearRebuildMarker(root: URL) throws {
        let marker = try destination(root: root).appendingPathExtension("rebuild-needed")
        if FileManager.default.fileExists(atPath: marker.path) { try FileManager.default.removeItem(at: marker) }
    }
    static func prepare(records: [EvidenceCatalog.Record], root: URL, isolatedID: UUID? = nil, progress: ((StudioExportProgress) -> Void)? = nil) throws -> URL {
        // Multiple scenes can own different models. Serialize the whole
        // transaction so recovery never removes another live writer's partial.
        guard preparationLock.try() else { throw Failure.busy }
        defer { preparationLock.unlock() }
        try Task.checkCancellation()
        let fixed = try destination(root: root)
        let destination = isolatedID.map { fixed.deletingLastPathComponent().appendingPathComponent("NineBotTrace-" + $0.uuidString + ".zip") } ?? fixed
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw TraceStoredZIP.Failure.exists }
        if isolatedID == nil { try clearRebuildMarker(root: root) }
        try TraceStoredZIP.removeAbandonedPartials(in: destination.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: FileManager.default.temporaryDirectory, withIntermediateDirectories: true)
        let temporaryRoot = try EvidenceFileIO.canonicalDirectory(FileManager.default.temporaryDirectory)
        try removeAbandonedBundles(in: temporaryRoot)
        let bundle = try EvidenceCatalog.export(records: records, applicationSupport: root, temporaryRoot: temporaryRoot) { done, total in
            progress?(.init(stage: 0, completed: done, total: total))
        }
        defer { try? FileManager.default.removeItem(at: bundle.directory) }
        var entries = bundle.manifest.entries.map { entry in
            TraceStoredZIP.Entry(relativePath: entry.relativePath,
                                 source: bundle.directory.appendingPathComponent(entry.relativePath),
                                 bytes: entry.bytes, sha256: entry.sha256)
        }
        let size = try bundle.manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size > 0 else { throw TraceStoredZIP.Failure.invalidEntry }
        entries.append(.init(relativePath: "evidence-manifest.json", source: bundle.manifestURL, bytes: Int64(size), sha256: nil))
        let required = try TraceStoredZIP.predictedSize(entries) + 64 * 1024 * 1024
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: destination.deletingLastPathComponent().path)
        if let free = attributes[.systemFreeSize] as? NSNumber, free.uint64Value < required {
            throw EvidenceCatalog.Failure.insufficientSpace
        }
        progress?(.init(stage: 1, completed: 0, total: entries.count))
        try TraceStoredZIP.write(entries, to: destination, requireManifest: true) { done, total in
            progress?(.init(stage: 1, completed: done, total: total))
            if done == total { progress?(.init(stage: 2, completed: 0, total: 0)) }
        }
        // From here on, even cancellation must leave the committed file available.
        return destination
    }
}

// Shared, independently testable modal lifecycle. One request at a time;
// an old delegate result cannot unlock or alter a newer request. UIKit may
// deliver a share result after SwiftUI has reported the sheet's dismissal.
struct StudioModalGate {
    private(set) var id: UUID?
    private var awaitsDelivery = false
    private var dismissedDeliveryID: UUID?
    var isLocked: Bool { id != nil }
    mutating func begin(_ request: UUID, delivery: Bool) -> Bool {
        guard id == nil else { return false }
        dismissedDeliveryID = nil
        id = request; awaitsDelivery = delivery
        return true
    }
    mutating func receive(_ request: UUID) -> Bool {
        if id == request, awaitsDelivery {
            awaitsDelivery = false
            return true
        }
        guard id == nil, dismissedDeliveryID == request else { return false }
        dismissedDeliveryID = nil
        return true
    }
    // A new import, export, or clear action supersedes any delayed old result.
    mutating func discardDismissedDelivery() { dismissedDeliveryID = nil }
    // Returns true only if a delivery was dismissed without a delegate result.
    mutating func dismiss() -> Bool {
        guard let request = id else { return false }
        let cancelled = awaitsDelivery
        dismissedDeliveryID = cancelled ? request : nil
        id = nil; awaitsDelivery = false
        return cancelled
    }
}

// Automatic wizard delivery, independent of the old single prepared ZIP slot.
// It never clears old archives or source data and only prepares this round.
struct StudioAutomaticExportView: View {
    let sessionID: UUID
    @State private var jobID = UUID()
    @State private var url: URL?
    @State private var identity: String?
    @State private var failure: String?
    @State private var status = "正在整理本轮记录…"
    private enum Delivery: String, Identifiable { case save, share; var id: String { rawValue } }
    @State private var delivery: Delivery?
    private func fileIdentity(_ url: URL) throws -> String {
        let file = try EvidenceFileIO.openExternal(url); defer { try? file.close() }
        return try EvidenceFileIO.snapshot(file).token
    }
    private func validDelivery() -> Bool {
        guard let url, let identity, (try? fileIdentity(url)) == identity else {
            failure = "证据包发生变化，请重新生成。"; return false
        }
        return true
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let url, failure == nil {
                HStack(spacing: 10) { TraceStateIcon(symbol: "checkmark.circle.fill", tint: .green, token: 1); Text("本轮 ZIP 已准备好").font(.headline) }
                    .foregroundStyle(.green).accessibilityElement(children: .combine)
                Button { if validDelivery() { delivery = .save } } label: { Text("存储到文件").font(.headline).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(TracePressStyle(primary: true)).accessibilityIdentifier("wizard.auto.save")
                Button("分享 ZIP") { if validDelivery() { delivery = .share } }.buttonStyle(.bordered).frame(minHeight:44).accessibilityIdentifier("wizard.auto.share")
                Text(status).font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("ZIP 副本管理") {
                Button("清除本轮 ZIP 副本") {
                    // Only the UUID-named derived copy this view owns.
                    guard validDelivery() else { return }
                    do { try FileManager.default.removeItem(at: url); self.url = nil; identity = nil; failure = "已清除副本，采集原件保留。" }
                    catch { failure = error.localizedDescription }
                }.font(.caption)
                }
            } else if let failure {
                Text(failure).font(.subheadline).foregroundStyle(.orange)
                Button("重新生成本轮 ZIP") { self.failure = nil; url = nil; identity = nil; jobID = UUID() }.buttonStyle(.borderedProminent)
            } else { ProgressView(status).frame(maxWidth: .infinity) }
        }
        .task(id: jobID) {
            guard url == nil, failure == nil else { return }
            let root = StudioStorage.applicationSupport, run = sessionID, ticket = jobID
            let worker = Task.detached(priority: .utility) {
                let inventory = try EvidenceCatalog.scan(applicationSupport: root)
                guard inventory.omittedRecords == 0, inventory.unreadableFiles == 0 else { throw EvidenceCatalog.Failure.ioFailure }
                let files = EvidenceCatalog.wizardExportRecords(session: run, records: inventory.records)
                guard files.contains(where: { $0.relativePath == "WizardDiagnostics/" + run.uuidString + ".json" }) else { throw EvidenceCatalog.Failure.invalidSelection }
                let archive = try StudioExportArchive.prepare(records: files, root: root, isolatedID: ticket)
                try TraceStoredZIP.verifyContents(archive, requireManifest: true)
                let handle = try EvidenceFileIO.openExternal(archive); defer { try? handle.close() }
                return (archive, try EvidenceFileIO.snapshot(handle).token)
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, jobID == ticket else { return }
                url = result.0; identity = result.1; status = "原件与校验清单已保存；分享或存储由你确认。"
            } catch is CancellationError { }
            catch { if !Task.isCancelled && jobID == ticket { failure = "自动导出未完成：" + error.localizedDescription + "。采集原件仍保留。" } }
        }
        .sheet(item: $delivery) { kind in
            if let url {
                switch kind {
                case .save: StudioFileExportSheet(url: url) { result in status = result; delivery = nil }
                case .share: StudioArchiveShareSheet(url: url) { result in status = result; delivery = nil }
                }
            }
        }
    }
}
