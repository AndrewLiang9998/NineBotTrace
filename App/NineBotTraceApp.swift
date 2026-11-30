import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine
import Network
import CoreBluetooth
import NetworkExtension
import Darwin
import GameController

@main struct NineBotTraceApp: App {
    init() {
        GATTObservationController.shared.activateRestorationCentralIfNeeded()
    }
    var body:some Scene { WindowGroup { TraceHome() } }
}
// Shared presentation tokens. System surfaces remain adaptive to light/dark mode.
enum TraceAppearance {
    static let primaryBlue = Color(red: 0.09, green: 0.33, blue: 0.87)
    static let panelUI = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.085, green: 0.113, blue: 0.162, alpha: 1) : .white
    }
    static let canvasUI = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.045, green: 0.060, blue: 0.090, alpha: 1) : UIColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1)
    }
    static let hairlineUI = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.10) : UIColor.black.withAlphaComponent(0.065)
    }
    static let panel = Color(uiColor: panelUI)
    static let canvas = Color(uiColor: canvasUI)
    static let hairline = Color(uiColor: hairlineUI)
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.47, green: 0.68, blue: 1, alpha: 1)
            : UIColor(red: 0.04, green: 0.32, blue: 0.76, alpha: 1)
    })
    static let ink = Color(red: 0.055, green: 0.10, blue: 0.18)
}
// R5: procedural feedback is distinct from observations. No audio session is
// opened here, so feedback cannot take Now Playing ownership from a test.
@MainActor enum TraceUXFeedback {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "trace.stepFeedback") as? Bool ?? true }
    static var dataEnabled: Bool { UserDefaults.standard.object(forKey: "trace.dataFeedback") as? Bool ?? true }
    static func step() { if enabled && UIApplication.shared.applicationState == .active { UISelectionFeedbackGenerator().selectionChanged() } }
    static func saved() { if enabled && UIApplication.shared.applicationState == .active { UINotificationFeedbackGenerator().notificationOccurred(.success) } }
    static func issue() { if enabled && UIApplication.shared.applicationState == .active { UINotificationFeedbackGenerator().notificationOccurred(.warning) } }
    private static var lastDataFeedback: TimeInterval = -100
    static func data() {
        let now = ProcessInfo.processInfo.systemUptime
        guard dataEnabled, UIApplication.shared.applicationState == .active, now - lastDataFeedback >= 0.25 else { return }
        lastDataFeedback = now; UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
struct TraceUXGuide: View {
    let title: String
    let detail: String
    var symbol = "arrow.right.circle.fill"
    var tint: Color = TraceAppearance.accent
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.headline.weight(.semibold)).foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 12).accessibilityElement(children: .combine)
    }
}
private struct TraceFeatureRow: View {
    let title: String
    let subtitle: String
    let icon: String
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 42

    init(title: String, subtitle: String, icon: String) {
        self.title = title; self.subtitle = subtitle; self.icon = icon
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon)
                .font(.system(.title3, design: .default, weight: .semibold))
                .foregroundStyle(TraceAppearance.accent)
                .frame(width: min(iconSize, 58), height: min(iconSize, 58))
                .background(TraceAppearance.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
    }
}

struct TraceHome: View {
    var body: some View {
        CaptureStudioView()
            .tint(TraceAppearance.accent)
    }
}

// Specialist pages are intentionally not collection shortcuts. Keep legacy
// stores reachable without listing their overlapping workflows on this screen.
struct UnifiedAdvancedTools: View {
    @AppStorage("trace.stepFeedback") private var stepFeedback = true
    @AppStorage("trace.dataFeedback") private var dataFeedback = true
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("补充采集") {
                    ForEach([StudioRoute.fullCapture, .buttons, .bluetooth, .projection]) { route in
                        NavigationLink { route.destination } label: {
                            TraceFeatureRow(title: route.title, subtitle: route == .fullCapture ? "连接、按键与投屏的完整对照" : route == .buttons ? "逐键与媒体回调" : route == .bluetooth ? "广播或只读通知" : "仪表出画与连接变化", icon: route.symbol)
                        }.accessibilityIdentifier("studio." + route.rawValue)
                    }
                }
                Section("离线分析") {
                    NavigationLink { PKLGQuickFilterView() } label: {
                        TraceFeatureRow(title: "检查蓝牙日志", subtitle: "选择 PKLG，查看 HID 与完整性", icon: "doc.text.magnifyingglass")
                    }.accessibilityIdentifier("home.pklgFilter")
                    NavigationLink { DashboardLANProbeView() } label: {
                        TraceFeatureRow(title: "网络检查", subtitle: "仅测试已授权的单个端点", icon: "network")
                    }.accessibilityIdentifier("home.lanProbe")
                }
                Section("反馈") {
                    Toggle("步骤提示震动", isOn: $stepFeedback)
                    Toggle("收到数据时震动", isOn: $dataFeedback)
                    Text("两种震动独立设置，跨采集保留。媒体测试不额外播放提示音。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("记录管理") {
                    NavigationLink { ReturnKeyLabEntryView(historyOnly: true) } label: {
                        TraceFeatureRow(title: "管理车把记录", subtitle: "查看或删除已备份的旧记录", icon: "archivebox")
                    }.accessibilityIdentifier("home.returnHistory")
                }
                Section("其他") {
                    Link(destination: URL(string: "https://developer.apple.com/videos/play/wwdc2019/901/")!) {
                        TraceFeatureRow(title: "Mac 实时蓝牙采集", subtitle: "PacketLogger 实时记录；与本机标记配合", icon: "laptopcomputer")
                    }
                    Link(destination: URL(string: "https://developer.apple.com/documentation/network/recording-a-packet-trace")!) {
                        TraceFeatureRow(title: "Mac 网络采集", subtitle: "通过 USB 记录本人 iPhone 的网络诊断", icon: "network")
                    }
                    NavigationLink { StudioGuideView() } label: {
                        Label("使用帮助", systemImage: "questionmark.circle").frame(minHeight: 44)
                    }.accessibilityIdentifier("studio.help")
                    Link(destination: URL(string: "https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!) {
                        Label("Apple 日志说明", systemImage: "doc.text").frame(minHeight: 44)
                    }
                    NavigationLink { TraceLegacyTools() } label: {
                        Label("旧版兼容工具", systemImage: "archivebox").frame(minHeight: 44)
                    }.accessibilityIdentifier("home.legacyTools")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("高级工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() }.accessibilityIdentifier("advanced.close") } }
        }.tint(TraceAppearance.accent)
    }
}

private struct TraceLegacyTools: View {
    var body: some View {
        List {
            Section {
                Text("新采集请使用首页。这里保留旧版记录和必要的分步工具，不会自动开始采集。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("兼容工具") {
                NavigationLink { DiagnosticPage(purpose:.buttons,method:.systemWindow,guided:true) } label: {
                    TraceFeatureRow(title: "旧版按键时间线", subtitle: "手动标记，供系统日志对照", icon: "gamecontroller")
                }.accessibilityIdentifier("home.buttons")
                NavigationLink { CaptureGuide() } label: {
                    TraceFeatureRow(title: "旧版分步诊断", subtitle: "MMAX2 本机日志及操作记录", icon: "waveform.path.ecg")
                }.accessibilityIdentifier("home.capture")
                NavigationLink { DiagnosticPage(purpose:.projection,method:.systemWindow,guided:true) } label: {
                    TraceFeatureRow(title: "旧版投屏时间线", subtitle: "标记仪表出画与结束时间", icon: "display")
                }.accessibilityIdentifier("home.projection")
                NavigationLink { DiagnosticPage(purpose:.legacy,method:.live) } label: {
                    TraceFeatureRow(title: "旧版报告管理", subtitle: "不开始新采集", icon: "doc.on.doc")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("旧版工具")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DiagnosticPage:View {
    @StateObject private var trace:TraceController
    @Environment(\.scenePhase) private var phase
    let guided:Bool
    init(purpose:TracePurpose,method:Source,guided:Bool=false) {
        self.guided=guided;_trace=StateObject(wrappedValue:TraceController(purpose:purpose,method:method))
    }
    var body:some View {
        Group { if guided { GuidedTrace(trace:trace) } else { TraceView(trace:trace) } }
            .navigationBarBackButtonHidden(trace.busy)
            .onChange(of:phase) { _,new in
                if new == .background { trace.background() }
                else if new == .active { trace.foreground() }
            }.onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in trace.protectedDataAvailable() }
            .onAppear {trace.foreground()}
            .onDisappear { trace.leave() }
    }
}
// The standard path never asks an operator to identify an ATT link or interpret
// packet counts. It uses exactly the same recorder and sanitized import core.
struct GuidedTrace:View {
    @ObservedObject var trace:TraceController
    @State private var ready=false
    @State private var ownOnly=false
    @State private var importer=false
    @State private var upload=false
    private enum Confirmation {case stop, restart}
    @State private var confirmation:Confirmation = .stop
    @State private var showingConfirmation=false
    @State private var chosen:Marker = .up
    @State private var didUpload=false
    @State private var linkChoice:PacketLogger.Link?
    @State private var showLinkConfirm=false
    private var projection:Bool {trace.purpose == .projection}
    private var marks:[Marker] {trace.report?.events.compactMap(\.marker) ?? []}
    private var hasAction:Bool {marks.contains(.navigationOn)}
    private var hasResult:Bool {marks.contains(.navigationVisible) || marks.contains(.navigationNotVisible)}
    private var endStarted:Bool {marks.contains(.navigationOff)}
    private var endDone:Bool {marks.contains(.navigationEnded)}
    private var lastButton:Marker? {
        marks.reversed().first(where:{$0 != .baseline})
    }
    private func tries(_ marker:Marker)->Int {trace.report?.confirmedCount(marker) ?? 0}
    private var wait:Int {trace.nextMarkIn}
    var body:some View {
        Group {
            if trace.systemReferenceOpen && !projection, let trial=trace.report?.pendingTrial {
                pendingTrialPage(trial)
            } else {
            List {
            Section {
                let currentStep = trace.systemReferenceOpen ? 2 : (trace.report == nil ? 1 : 3)
                HStack(spacing: 8) {
                    ForEach(GuidedStepBadge.all) { stepItem in
                        HStack(spacing: 4) {
                            Text("\(stepItem.id)").font(.caption2.bold())
                            Text(stepItem.name).font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(currentStep == stepItem.id ? Color.accentColor : Color.secondary.opacity(0.14))
                        .foregroundStyle(currentStep == stepItem.id ? .white : .secondary)
                        .clipShape(Capsule())
                    }
                }
                TraceUXGuide(title: trace.saveFailed ? "需要保存" : trace.systemReferenceOpen ? "跟随当前测试" : trace.report == nil ? "准备并开始" : "补充日志并导出",
                             detail: trace.systemReferenceOpen ? "仅记录操作时间，实际协议由系统日志核对。" : trace.report == nil ? "确认停车和日志准备状态。" : "可从记录或分享入口保留本轮文件。")
                Text(trace.status).font(.footnote).foregroundStyle(.secondary)
                if trace.saveFailed {
                    Text("报告还没保存好，请先重新保存。").foregroundStyle(.orange)
                    Button(trace.report==nil ? "重新读取":"重新保存"){trace.retrySave()}.buttonStyle(.borderedProminent)
                }
            }
            if trace.systemReferenceOpen {running}
            else if trace.report != nil {completed}
            else {preparation}
            }
            }
        }
        .navigationTitle(projection ? "投屏测试":"按键测试").navigationBarTitleDisplayMode(.inline)
        .onChange(of: trace.saveFailed) { _, failed in if failed { TraceUXFeedback.issue() } }
        .onChange(of: trace.systemReferenceOpen) { old, new in if old && !new && !trace.saveFailed { TraceUXFeedback.step() } }
        .onAppear {
            if let lastButton {chosen=lastButton}
        }
        .fileImporter(isPresented:$importer,allowedContentTypes:[.data]) { result in
            if case .success(let url)=result {
                didUpload=false
                trace.loadPacketLogger(url,includeCandidateSummaries:ownOnly)
            }
        }
        .sheet(isPresented:$upload) {
            if let report=trace.report {UploadView(report:report,onSuccess:{trace.markUploaded(report);didUpload=true})}
        }
        .confirmationDialog(confirmation == .stop ? "立即停止？未确认的这次按键将标记为中断，不计入完成次数。":"重新开始将替换这个入口上一次报告。请先发送或保存旧报告。",isPresented:$showingConfirmation,titleVisibility:.visible) {
            if confirmation == .stop {
                Button("停止并保存",role:.destructive){trace.finishSystemWindow()}
                Button("继续测试",role:.cancel){}
            } else {
                Button("重新测试"){ready=false;ownOnly=false;didUpload=false;trace.erase()}
                Button("取消",role:.cancel){}
            }
        }
        .alert("确认这是自己的车辆链路",isPresented:$showLinkConfirm) {
            Button("确认加入"){if let linkChoice{trace.selectLink(linkChoice.id);self.linkChoice=nil;didUpload=false}}
            Button("取消",role:.cancel){linkChoice=nil}
        } message:{Text("只有已经独立确认设备身份时才可加入详细脱敏元数据。时序吻合不能证明身份；不确定请取消。")}
    }
    @ViewBuilder private var preparation:some View {
        Section("第 1 步 · 准备") {
            Text(projection ? "停车并连好车辆蓝牙，先不要开导航投屏。" : "停车并保持车辆蓝牙正常连接。")
                .font(.subheadline)
            setupHelp
            Button {
                ready.toggle()
            } label: {
                Label(ready ? "已确认：停车与日志准备完成":"确认已停车、已开启蓝牙日志",
                    systemImage:ready ? "checkmark.circle.fill":"circle")
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.vertical,6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("guided.ready")
            .accessibilityValue(ready ? "confirmed":"unconfirmed")
            Button("开始测试"){trace.systemWindow()}.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("guided.start")
                .disabled(!ready || trace.busy || trace.saveFailed)
        }
    }
    private var setupHelp:some View {
        DisclosureGroup("第一次怎么设置？") {
            Link("打开 Apple 官方蓝牙日志设置",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
            Text("找到 Bluetooth for iOS/iPadOS，先读 Instructions，再下载官方 Profile。")
            Text("打开设置 → 已下载描述文件；若没有，去通用 → VPN 与设备管理。按 Apple 提示安装，完成官方说明里的重启或开始记录步骤。")
            Text("日志可能有有效期限，每次测试前确认仍在记录。不要关闭系统安全机制。")
        }.font(.subheadline)
    }
    @ViewBuilder private var running:some View {
        Section("2 · 跟着提示操作") {
            ProgressView(value:Double(trace.systemSeconds),total:180)
            Text("剩余 \(max(0,180-trace.systemSeconds)) 秒").font(.subheadline.monospacedDigit())
            if projection {projectionSteps}
            else {buttonSteps}
            if wait>0 {Text("请等待 \(wait) 秒").font(.title2.monospacedDigit())}
            Button("完成测试并保存"){trace.finishSystemWindow()}.accessibilityIdentifier("guided.finish").disabled(!trace.canFinishGuided)
            Text("切到九号出行是正常操作；本工具只记录操作时间，真正的蓝牙记录由 Apple 系统完成。").font(.caption).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var projectionSteps:some View {
        if !hasAction {
            Text(wait>0 ? "先静止，不操作车辆或手机。":"现在准备打开投屏。").font(.title3.bold())
            Button("我现在去开启投屏"){trace.markSystem(.navigationOn)}.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("projection.start").disabled(wait>0 || trace.saveFailed)
        } else if !hasResult {
            Text("切换到九号出行，按平时方式开启导航投屏，然后回到这里。").font(.title3.bold())
            Button("仪表已经出画"){trace.markSystem(.navigationVisible)}.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("projection.visible").disabled(wait>0 || trace.saveFailed)
            Button("仪表没有出画"){trace.markSystem(.navigationNotVisible)}.buttonStyle(.bordered).accessibilityIdentifier("projection.notVisible").disabled(wait>0 || trace.saveFailed)
        } else if !endStarted {
            Text("开启结果已经记录。可以结束测试；也可以再记录一次关闭投屏。")
            Button("我现在去结束投屏"){trace.markSystem(.navigationOff)}.buttonStyle(.bordered).disabled(wait>0 || trace.saveFailed)
        } else if !endDone {
            Text("回到九号出行，正常结束投屏，再返回本页。")
            Button("已正常结束投屏"){trace.markSystem(.navigationEnded)}.buttonStyle(.borderedProminent).disabled(wait>0 || trace.saveFailed)
        } else { Text("操作已记录，点击结束测试。").font(.headline) }
    }
    // Keep confirmation controls outside lazy List rows. They remain visible
    // throughout an active trial, even on a compact display.
    private func pendingTrialPage(_ trial:ButtonTrial)->some View {
        ScrollView {
            VStack(spacing:16) {
                Text("剩余 \(max(0,180-trace.systemSeconds)) 秒").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName:"hand.tap").font(.system(size:32)).foregroundStyle(Color.accentColor)
                Text(wait>0 ? "请短按一次":"刚才倒计时内按过了吗？")
                    .font(.title2.bold()).accessibilityIdentifier("button.pending")
                Text(trial.marker.title).font(.title.bold())
                Text("第 \(tries(trial.marker)+1) / 3 次").font(.subheadline).foregroundStyle(.secondary)
                Text(String(format:"00:%02d",max(0,wait))).font(.system(size:44,weight:.semibold,design:.rounded).monospacedDigit())
                ProgressView(value:Double(10-min(10,wait)),total:10)
                Text(wait>0 ? "只按一次，然后等待倒计时结束。":"确认刚才是否实际按过。")
                    .font(.callout).multilineTextAlignment(.center)
                if trace.saveFailed {
                    Text(trace.status).foregroundStyle(.orange)
                    Button("重新保存"){trace.retrySave()}.buttonStyle(.bordered)
                }
                Text("确认是你的实际操作记录，不代表软件已识别车键。")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.frame(maxWidth:.infinity).padding(24)
        }
        .safeAreaInset(edge:.bottom) {
            VStack(spacing:10) {
                Button {trace.resolveButtonTrial(confirmed:true)} label:{
                    Text("我已按下").frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityIdentifier("button.confirm").disabled(wait>0 || trace.saveFailed)
                Button {trace.resolveButtonTrial(confirmed:false)} label:{
                    Text("没按到，重试本次").frame(maxWidth:.infinity)
                }.buttonStyle(.bordered).controlSize(.large)
                    .accessibilityIdentifier("button.retry").disabled(wait>0 || trace.saveFailed)
                Button("停止测试",role:.destructive){confirmation = .stop;showingConfirmation=true}
                    .accessibilityIdentifier("guided.stop")
            }.padding().background(.regularMaterial)
        }
    }
    @ViewBuilder private var buttonSteps:some View {
        Text("只测试显示和音乐键。没有的按键可跳过。").font(.subheadline)
        Text(marks.count<=1 && wait>0 ? "先静止，不按任何键。":"选择要测试的车键。").font(.callout)
        Picker("选择车上按键",selection:$chosen) {
            ForEach(trace.purpose.markers.filter{$0 != .baseline},id:\.self){m in Text(m.title).tag(m)}
        }.disabled(wait>0)
        Text("「\(chosen.title)」已确认 \(tries(chosen))/3 次").font(.headline).accessibilityIdentifier("button.count")
        if tries(chosen)<3 {
            Button("开始第 \(tries(chosen)+1) 次"){trace.markSystem(chosen)}
                .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("button.start")
                .disabled(wait>0 || trace.saveFailed || trace.systemSeconds>=167)
        } else {Text("这组已完成。选下一键，或完成测试。")}
        if trace.systemSeconds>=167 {Text("剩余时间不足以完成观察和确认，请结束本次测试。").font(.caption)}
        Text("确认只表示你实际操作过，不代表软件已经识别车键。").font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder private var completed:some View {
        Section("3 · 把本次记录发给我们") {
            if let report=trace.report {
                if report.stop == .clockChanged {
                    Text("手机时间变化，本次时间记录无效，请重新测试。").foregroundStyle(.orange)
                } else {
                    if projection && !hasResult {Text("本次没有记录出画结果，仍可发送已有记录；必要时重新测试。").foregroundStyle(.orange)}
                    Text(report.archiveEvidence == nil ? "测试操作已保存。还需导入 Apple 生成的蓝牙日志。":"日志已在手机上整理完成，不用挑选或解释技术数据。")
                    if report.archiveEvidence == nil {fileHelp}
                    if !projection,let trials=report.buttonTrials {
                        Text("已确认操作 \(trials.filter{$0.outcome == .confirmed}.count) 次；未完成或重试 \(trials.filter{$0.outcome != .confirmed}.count) 次。").font(.caption).accessibilityIdentifier("button.summary")
                    }
                    if let e=report.archiveEvidence {
                        if e.retainedEvents==0 {Text("这份日志没有找到时间范围内的可读事件；可以发送情况报告，但不能当作抓包成功。").foregroundStyle(.orange)}
                        else if report.candidateSummaries?.isEmpty == false {Text("已整理与测试时间有关的匿名候选摘要，来源还需研究确认。")}
                        else {Text("暂时无法确认相关信号。已保留覆盖摘要，不能宣称没有通信。")}
                    }
                    Button {ownOnly.toggle()} label:{
                        Label(ownOnly ? "已确认：仅整理自己的测试记录":"确认这是自己的手机和车辆",
                            systemImage:ownOnly ? "checkmark.circle.fill":"circle")
                            .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6).contentShape(Rectangle())
                    }.buttonStyle(.bordered).disabled(trace.importing)
                    .accessibilityIdentifier("guided.ownData").accessibilityValue(ownOnly ? "confirmed":"unconfirmed")
                    Button(trace.importing ? "正在整理，请保持本页":"导入本次日志"){importer=true}
                        .buttonStyle(.bordered).controlSize(.large).disabled(!trace.canImport || trace.saveFailed || !ownOnly)
                    if let e=report.archiveEvidence {
                        DisclosureGroup("技术详情（一般不用）") {
                            if let p=e.parserCoverage {Text("窗口内 \(p.inWindowRecords) 条记录；完整ATT \(p.completeATT)；分片 \(p.fragmentedACL)；其他通道 \(p.otherChannelACL)；格式异常 \(p.malformedACL)；其他记录 \(p.otherRecords)。").font(.caption)}
                            Text("系统日志并非完整抓包，未解析部分不会推定为零通信。")
                            ForEach(trace.links){link in Button("候选链路 \(link.id) · \(link.events.count) 条"){linkChoice=link;showLinkConfirm=true}}
                        }.font(.caption)
                    }
                }
                Button(trace.currentUploaded ? "已发送（可重新发送）":"发送脱敏报告"){upload=true}
                    .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("guided.send").disabled(trace.importing || trace.saveFailed || trace.exportURL==nil)
                Text("支持手机流量或普通 Wi-Fi。若车机 Wi-Fi 无法联网，停车结束测试后可暂时断开该热点，再点发送。不会丢失本机报告。").font(.caption).foregroundStyle(.secondary)
                if let txtURL=trace.exportTextURL {ShareLink(item:txtURL){Label("分享报告（支持微信 · .txt）",systemImage:"square.and.arrow.up")}}
                    if let url=trace.exportURL {ShareLink(item:url){Label("另存 JSON 报告",systemImage:"doc.badge.arrow.up")}}
                Button("重新测试"){confirmation = .restart;showingConfirmation=true}.disabled(trace.importing || trace.saveFailed)
            }
        }
    }
    private var fileHelp:some View {
        DisclosureGroup("怎样取得日志文件？") {
            Text("1. 按 Apple Bluetooth Instructions 中适合你手机的步骤生成系统诊断。不要随意尝试组合键。")
            Link("查看官方操作说明",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
            Text("2. 等待生成后，通常在 设置 → 隐私与安全性 → 分析与改进 → 分析数据 中找到本次 sysdiagnose。")
            Text("3. 打开文件 → 分享 → 存储到“文件”。返回这里，点导入本次日志，选择刚保存的文件。")
            Text("找不到文件或无法读取时，不必自己分析；先发送已有的情况报告。")
        }.font(.subheadline)
    }
}
struct TraceView:View {
    @ObservedObject var trace:TraceController
    @State private var parked=false
    @State private var systemReady=false
    @State private var importer=false
    @State private var uploadSheet=false
    @State private var beginConfirm=false
    @State private var eraseConfirm=false
    @State private var linkID:Int?
    @State private var linkConfirm=false
    @FocusState private var focus:Bool
    private var projection:Bool { trace.purpose == .projection }
    private var system:Bool { trace.method == .systemWindow }
    private var legacy:Bool { trace.purpose == .legacy }
    private var steps:[String] {
        if system {
            if projection {
                return [
                    "停车。先打开 Apple 官方诊断页面，找到 Bluetooth for iOS/iPadOS，按其 Profile 与 Instructions 安装和启用日志；如官方要求重启，先完成。不要上传描述文件或原始日志。",
                    "保持正常车辆蓝牙连接，九号出行暂时不要开启投屏。确认日志已经按官方说明开始，回到本页。",
                    "点「建立时间窗」，静止约10秒。点「准备开启投屏」，立即切换九号出行并正常点击导航投屏。",
                    "看到画面或等待失败后，返回本页点「已看到仪表画面」或「仪表未出画」。如果要测试结束，再标记「准备结束投屏」，到官方App正常结束，返回标记「已结束投屏」。",
                    "结束时间窗（最长180秒）。按 Apple Instructions 生成蓝牙诊断归档；保存到 iPhone 的文件 App（.pklg、.tar 或 .tar.gz），再回本页导入。不要把系统归档直接发给别人。",
                    "核对匿名链路与标记的相对时序。能确认是自己的车辆才选择；无法确认时保留未选状态，也可以导出覆盖摘要。最后预览并上传脱敏JSON。"
                ]
            }
            return [
                "停车。正常连接自己的九号车机并开启所需的显示/媒体场景。按 Apple Bluetooth 官方 Profile 与 Instructions 启用系统日志；不要改车机配置。",
                "点「建立时间窗」，先静止10秒，不按任何按钮。",
                "选一个真实存在的显示或媒体键，点对应标记，10秒内只短按一次；尽量保持官方App原来所需的场景。每10秒最多一个标记。",
                "同一个按钮重复3次，再测下一个。不测试车辆通电、制动、油门、锁车等功能；无需刻意寻找不存在的按键。",
                "结束时间窗，按 Apple Instructions 生成日志并存入文件 App。返回本页导入 .pklg 或 .tar.gz。",
                "对照各匿名链路的入站通知、方向、属性别名与长度；相关性不证明来源。只在能确认属于自己车辆时选入，预览并上传脱敏JSON。"
            ]
        }
        if projection {
            return ["停车，正常在九号出行开启导航投屏并连好Wi-Fi。此方式仅观察已开启后的状态，切到其他App即停止。",
                    "发现并选择自己的车辆。找不到广播也可继续，仅记录系统网络状态。",
                    "开始观察，静止10秒。根据仪表真实表现标记已出画/未出画；不要切到官方App测试启动。停留30秒左右后停止并保存。",
                    "导出或上传JSON。如果需要开启投屏瞬间的证据，返回记录与工具，选择系统日志时间线。"]
        }
        return ["停车，保持原车正常连接。发现并选择自己的车辆，可选启用已确认属于车辆的唯一标准控制器。",
                "开始观察，先静止5—10秒。点一个按键标记，然后5秒内只短按一次原车对应的显示/媒体按钮。",
                "每隔至少5秒重复同一键3次，再测下一键。标准键只统计按下，不重复计数长按自动重复。未观察到标准键不代表车辆没有发信号。",
                "停止并保存，预览JSON。如果标准键与广播没有变化，返回记录与工具，选择系统日志时间线。"]
    }
    var body:some View {
        List {
            Section {
                TraceUXGuide(title: legacy ? "旧版记录" : trace.recording || trace.systemReferenceOpen ? "正在观察" : "准备诊断",
                             detail: legacy ? "查阅或分享已有记录，不会自动开始。" : "按下方提示操作；已有数据可在结束后保存。")
                Text(trace.method.title).font(.headline)
                Text(trace.status).font(.callout)
                if trace.saveFailed {Button("重新保存"){trace.retrySave()}.buttonStyle(.borderedProminent)}
                if !legacy {
                    Toggle("我已停车，只测试显示与媒体",isOn:$parked).disabled(trace.recording || trace.systemReferenceOpen)
                    Text("只读观测；不发送车辆命令。出现导航异常立即停止。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !legacy {
                Section("按步骤操作") {
                    ForEach(Array(steps.enumerated()),id:\.offset) { i,step in
                        HStack(alignment:.top,spacing:10) {
                            Text("\(i+1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                            Text(step).font(.subheadline)
                        }.padding(.vertical,3)
                    }
                }
                if system { systemHelp; systemSection } else { liveSection }
                if system && !trace.systemReferenceOpen { importSection }
            }
            if let report=trace.report,!trace.recording,!trace.systemReferenceOpen { reportSection(report) }
            else if legacy { Text("未找到旧版报告。").foregroundStyle(.secondary) }
        }
        .navigationTitle(trace.purpose.title).navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented:$importer,allowedContentTypes:[.data]) { result in
            if case .success(let url)=result { trace.loadPacketLogger(url) }
        }
        .confirmationDialog("开始新诊断？只会替换此入口中上一份本机报告；其他诊断不受影响。建议先导出旧报告。",isPresented:$beginConfirm,titleVisibility:.visible) {
            Button("确认开始"){begin()}
            Button("取消",role:.cancel){}
        }
        .confirmationDialog("仅在确认该匿名链路属于自己的车辆时选择。不能仅凭事件数或时间吻合确认身份。",isPresented:$linkConfirm,titleVisibility:.visible) {
            Button("确认选入"){if let id=linkID{trace.selectLink(id)}}
            Button("取消",role:.cancel){}
        }
        .confirmationDialog("删除当前本机报告？已上传至GitHub的历史不会删除。",isPresented:$eraseConfirm,titleVisibility:.visible) {
            Button("删除",role:.destructive){trace.erase()}
            Button("取消",role:.cancel){}
        }
        .sheet(isPresented:$uploadSheet) { if let report=trace.report { UploadView(report:report,onSuccess:{trace.markUploaded(report)}) } }
    }
    private func begin() {
        guard parked, !trace.busy, !legacy else { return }
        if system { guard systemReady else {return};trace.systemWindow() }
        else {trace.start();focus=true}
    }
    private func requestBegin() { if trace.report != nil {beginConfirm=true} else {begin()} }
    @ViewBuilder private var systemHelp:some View {
        Section("一次性准备与导出路径（手机操作）") {
            DisclosureGroup("A · 怎样启用 Apple 系统蓝牙日志") {
                Text("1. 用 Safari 打开下方 Apple 官方页面，找到 Bluetooth for iOS/iPadOS。先阅读 Instructions，再下载该项 Profile；可能需要登录 Apple 开发者页面。")
                Text("2. 打开 iPhone 设置 → 已下载描述文件 → 安装。如果没有该入口，检查设置 → 通用 → VPN 与设备管理。确认来源为 Apple，按官方说明操作。")
                Text("3. 如官方要求重启或有其他采集准备，请先完成，再正常连接车辆。若无法安装配置或系统不支持，不要强行绕过；返回使用实时观察。")
                Link("Apple 官方 Profile 与 Instructions",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
                Link("Apple：安装描述文件的官方帮助",destination:URL(string:"https://support.apple.com/102400")!)
            }.font(.subheadline)
            DisclosureGroup("B · 完成实验后怎样拿到文件") {
                Text("1. 先在本页结束时间窗；然后按 Bluetooth Instructions 中与你手机型号、系统匹配的步骤生成 sysdiagnose。不要随意长按组合键，以免触发紧急呼叫或关机。")
                Text("2. 等系统生成归档。通常在设置 → 隐私与安全性 → 分析与改进 → 分析数据，查找与本次操作时间对应的新 sysdiagnose 文件。")
                Text("3. 打开该文件 → 分享 → 存储到“文件”。回到本诊断页点“选择文件”。只在本机导入，不将原件上传 GitHub。")
                Text("4. 完成全部诊断后，按官方说明结束系统记录；如需移除，设置 → 通用 → VPN 与设备管理，只移除本次自己安装的蓝牙日志配置，不碰其他描述文件。")
                Link("Apple 官方：收集系统诊断的演示",destination:URL(string:"https://developer.apple.com/videos/play/wwdc2022/10119/")!)
            }.font(.subheadline)
            DisclosureGroup("C · 找不到文件或没有有效事件") {
                Text("等日志生成后再查看；若系统没有提供归档、日志中没有可读的 .pklg，或时间窗不匹配，本工具无法凭空恢复通信内容。")
                Text("直接导入上限：单份 .pklg 32 MiB；.tar/.tar.gz 512 MiB，解压扫描上限 1 GiB。超限请保留原件在自己手机或电脑，勿提交整个归档；可只导入时间窗内支持的 .pklg，或使用实时观察先补充证据。")
                Text("没有发现可解析的事件不代表车辆没有发送。系统日志的原始载荷、密钥、账号信息一律不导出。")
            }.font(.subheadline)
        }
    }
    @ViewBuilder private var systemSection:some View {
        Section("系统日志时间窗") {
            if !trace.systemReferenceOpen {
                Link("打开 Apple 官方 Bluetooth Profile / Instructions",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
                Toggle("我已按官方说明启用系统日志",isOn:$systemReady).disabled(!parked || trace.importing)
                Button("建立180秒时间窗"){requestBegin()}.buttonStyle(.borderedProminent).disabled(!parked || !systemReady || trace.importing)
                Text("此按钮只记录时间，不会启动系统抓包；请先完成官方日志设置。").font(.caption)
            } else {
                Text("已过 \(trace.systemSeconds) / 180 秒").font(.title3.monospacedDigit())
                ProgressView(value:Double(trace.systemSeconds),total:180)
                Text("系统采集状态未由本App验证；可正常切换九号出行。").font(.caption)
                markerGrid(system:true)
                Button("结束时间窗并保存",role:.destructive){trace.finishSystemWindow()}
            }
        }
    }
    @ViewBuilder private var liveSection:some View {
        if !trace.recording {
            Section("选择车辆与开始") {
                if WiFiIdentityCapability.enabled {
                    Button("授权 Wi-Fi 身份读取（可选）"){trace.authorizeWiFi()}.disabled(!parked || trace.discovering)
                } else {
                    Text("个人自签版仅观察网络路径，Wi-Fi 名称不可读；无需额外授权位置。").font(.caption).foregroundStyle(.secondary)
                }
                Button(trace.discovering ? "停止发现":"发现附近及部分已连接设备"){
                    if trace.discovering{trace.stopDiscovery()}else{trace.discover()}
                }.disabled(!parked)
                ForEach(trace.candidates) { item in
                    Button {trace.selected=trace.selected==item.id ? nil:item.id} label:{
                        HStack {
                            VStack(alignment:.leading){
                                Text(item.name)
                                Text((item.systemConnected ? "系统已连接 · ":"")+(item.rssi.map{"RSSI \($0) dBm"} ?? "无广播RSSI")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if trace.selected==item.id{Image(systemName:"checkmark.circle.fill")}
                        }
                    }.foregroundStyle(.primary)
                }
                Text("名单仅本机显示；同名或已连接都不能证明车型。").font(.caption)
                if !projection {
                    Toggle("观察已确认属于车辆的唯一标准控制器",isOn:$trace.observeStandardController).disabled(!parked)
                }
                Button("开始180秒实时观察"){requestBegin()}.buttonStyle(.borderedProminent).disabled(!parked || trace.discovering)
            }
        } else {
            Section("实时观察 · 保持本App前台") {
                ProgressView(value:Double(trace.seconds),total:180)
                Text("\(trace.seconds) 秒 · \(trace.count) 条事件 · \(trace.advCount) 次广播")
                Text("Wi-Fi："+trace.wifiStatus).font(.caption)
                if !projection {
                    Text("标准键 \(trace.keyCount) 次 · "+trace.controllerStatus).font(.caption)
                }
                markerGrid(system:false)
                if !projection {
                    Text("点此保持按键监听焦点（仅标准硬件键）")
                        .focusable().focused($focus)
                        .onKeyPress(.upArrow,phases:.down){_ in trace.key(.up);return .ignored}
                        .onKeyPress(.downArrow,phases:.down){_ in trace.key(.down);return .ignored}
                        .onKeyPress(.leftArrow,phases:.down){_ in trace.key(.left);return .ignored}
                        .onKeyPress(.rightArrow,phases:.down){_ in trace.key(.right);return .ignored}
                        .onKeyPress(.return,phases:.down){_ in trace.key(.enter);return .ignored}
                        .onKeyPress(.escape,phases:.down){_ in trace.key(.escape);return .ignored}
                        .onKeyPress(.space,phases:.down){_ in trace.key(.space);return .ignored}
                        .onTapGesture{focus=true}
                }
                Button("停止并保存",role:.destructive){trace.stop()}
            }
        }
    }
    private func markerGrid(system:Bool)->some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:100))],spacing:8) {
            ForEach(trace.purpose.markers.filter { system || !projection || [.baseline,.navigationVisible,.navigationNotVisible].contains($0) },id:\.self) { marker in
                Button(marker.title) {
                    if system{trace.markSystem(marker)}else{trace.mark(marker);focus=true}
                }.buttonStyle(.bordered)
            }
        }
    }
    @ViewBuilder private var importSection:some View {
        Section("导入本机系统日志") {
            Button(trace.importing ? "分析中…":"选择文件：.pklg / .tar.gz"){importer=true}.disabled(!trace.canImport)
            Text(trace.archiveStatus).font(.caption)
            Text("原件只在本机解析；仅支持有界的固定ATT元数据，不解密、不导出载荷。文件过大、格式不匹配或时间窗不符可能得不到数据。").font(.caption).foregroundStyle(.secondary)
            ForEach(trace.links){link in
                DisclosureGroup("匿名链路 \(link.id) · \(link.events.count) 事件") {
                    Text("未保留 \(link.omitted) 条（截断）").font(.caption)
                    if let report=trace.report {
                        ForEach(Array(report.windows(for:link.selection).enumerated()),id:\.offset){_,w in
                            windowRow(w,hasATT:true)
                        }
                    }
                    Button("选入本报告"){linkID=link.id;linkConfirm=true}
                }
            }
        }
    }
    private func windowRow(_ w:Report.Window,hasATT:Bool)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text("\(w.marker.title) · +\(w.ms)ms · \(w.durationMs)ms").font(.subheadline.bold())
            Text("广播 \(w.advertisements) / 变化 \(w.changes) / 标准键 \(w.keys) / 网络变化 \(w.networkChanges)").font(.caption)
            if hasATT {
                Text("ATT 入 \(w.attInbound) / 出 \(w.attOutbound) / 入站通知 \(w.notificationCount)").font(.caption)
            } else { Text("ATT：尚无已选系统日志链路，未采集/未确认，不是零通信。").font(.caption).foregroundStyle(.secondary) }
            ForEach(Array(w.signatures.prefix(3).enumerated()),id:\.offset){_,s in
                Text("\(s.direction == .peerToPhone ? "入":"出") \(s.kind.rawValue) · 属性#\(s.attributeAlias.map(String.init) ?? "—") · \(s.valueBytes)字节 ×\(s.count)").font(.caption2.monospaced())
            }
        }.padding(.vertical,3)
    }
    @ViewBuilder private func reportSection(_ report:Report)->some View {
        Section("本入口脱敏报告") {
            Text("来源：\(report.source.title) · \(report.durationMs/1000) 秒")
            Text("本App事件 \(report.events.count) · 已选ATT \(report.hci?.events.count ?? 0) 条")
            if report.stop == .background {Text("实时观察因后台切换提前结束。").font(.caption).foregroundStyle(.orange)}
            if report.stop == .clockChanged {Text("时间窗无效，不可作时序证据。").font(.caption).foregroundStyle(.orange)}
            if let e=report.archiveEvidence {
                Text("导入 \(e.parsedLogs) 份支持日志；\(e.unsupportedLogs) 份不支持；候选 \(e.candidateLinks)；截断 \(e.omittedEvents)。").font(.caption)
            }
            if report.hci == nil && system {Text("未选择可确认的车辆链路；标记和覆盖摘要不是通信内容。").font(.caption).foregroundStyle(.secondary)}
            if report.events.compactMap(\.advertisement).isEmpty && !system {Text("没有观察到目标广播。").font(.caption)}
            if !projection && !system && !report.events.contains(where:{$0.key != nil}) {Text("没有观察到标准按键，不等于车辆没有发送信号。").font(.caption)}
            ForEach(Array(report.windows.enumerated()),id:\.offset){_,w in windowRow(w,hasATT:report.hci != nil)}
            if let txtURL=trace.exportTextURL {ShareLink(item:txtURL){Label("分享脱敏报告（支持微信 · .txt）",systemImage:"square.and.arrow.up")}}
                    if let url=trace.exportURL {ShareLink(item:url){Label("导出脱敏JSON",systemImage:"doc.badge.arrow.up")}}
            Button("预览并上传私有GitHub"){uploadSheet=true}.disabled(trace.importing || trace.discovering || trace.saveFailed)
            Text("GitHub：仅NineBotTrace私有仓库。自动使用本机钥匙串上传凭据，需互联网；车机热点无互联网时，结束诊断后再正常联网上传。").font(.caption).foregroundStyle(.secondary)
            Button("删除此入口本机报告",role:.destructive){eraseConfirm=true}.disabled(trace.importing)
        }
    }
}
struct UploadView:View {
    let report:Report
    var onSuccess:()->Void = {}
    @State private var token=PersonalUploadCredential.value
    @State private var agreed=false
    @State private var busy=false
    @State private var message=""
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            Form {
                Section("唯一上传目标") {
                    Text(UploadPolicy.repo)
                    Text(report.effectivePurpose.title+" · "+report.source.title).font(.subheadline)
                    Text("仅发送下方脱敏报告。上传前再次验证仓库ID及私有状态。不同诊断和修订采用独立路径，不覆盖之前报告。不会上传原始日志或设备名称。GitHub提交会保留历史。").font(.caption)
                    Link("创建仅此仓库 Contents 读写的细粒度令牌",destination:URL(string:"https://github.com/settings/personal-access-tokens/new")!)
                    Text("自动使用已保存的本机钥匙串凭据。可在专业采集页的「可选：设置脱敏摘要上传」导入配置；若凭据失效，可在下方临时替换。").font(.caption)
                    SecureField("github_pat_…（临时替换）",text:$token).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy).accessibilityIdentifier("upload.token")
                    Button {agreed.toggle()} label:{
                        Label(agreed ? "已同意发送这份脱敏报告":"确认同意发送这份脱敏报告",systemImage:agreed ? "checkmark.circle.fill":"circle")
                            .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6).contentShape(Rectangle())
                    }.buttonStyle(.bordered).disabled(busy)
                    .accessibilityIdentifier("upload.consent").accessibilityValue(agreed ? "confirmed":"unconfirmed")
                    Button(busy ? "提交中…":"确认上传") {
                        let credential=token.trimmingCharacters(in:.whitespacesAndNewlines)
                        token=""; busy=true; agreed=false; message="正在连接 GitHub；报告已保存在手机。若网络不通，请稍后重试。"
                        Task {
                            do { try await GitHubUploader.upload(report,token:credential); try PersonalUploadCredential.save(credential); message="已发送成功，可以关闭页面。";onSuccess() }
                            catch let GitHubUploader.Failure.status(code) {
                                if code==401 || code==403 {message="GitHub令牌无效、过期或权限不足。请检查之前创建的令牌。"}
                                else if code==404 {message="无法访问指定私有仓库，请检查令牌的仓库授权。"}
                                else {message="发送未确认（HTTP \(code)）；报告仍在手机，可稍后重试。"}
                            }
                            catch let error as URLError {
                                if [.notConnectedToInternet,.networkConnectionLost,.timedOut,.dataNotAllowed,.cannotFindHost,.cannotConnectToHost,.dnsLookupFailed].contains(error.code) {
                                    message="暂时无法连接 GitHub。请检查手机的蜂窝网络权限和互联网；必要时结束车辆连接后断开仪表 Wi-Fi 再重试。本机报告仍保留。"
                                } else {message="网络发送未确认，报告仍保存在手机，可重新发送。"}
                            }
                            catch { message="上传未确认成功：仓库身份、令牌或响应异常；本机报告仍保留。" }
                            busy=false
                        }
                    }.disabled(!agreed || !UploadPolicy.validToken(token.trimmingCharacters(in:.whitespacesAndNewlines)) || busy).accessibilityIdentifier("upload.send")
                    Text(message).font(.caption)
                }
                Section("报告内容（脱敏）") {
                    DisclosureGroup("展开查看完整JSON"){
                    ScrollView(.vertical) {
                        Text((try? String(decoding:report.json(),as:UTF8.self)) ?? "无法编码")
                            .font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(height:320)
                    }
                }
            }.navigationTitle("发送报告")
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { token=""; dismiss() }.disabled(busy) } }
                .interactiveDismissDisabled(busy)
        }
    }
}



private struct GuidedStepBadge: Identifiable {
    let id: Int
    let name: String
    static let all: [GuidedStepBadge] = [
        .init(id: 1, name: "准备"),
        .init(id: 2, name: "操作"),
        .init(id: 3, name: "完成")
    ]
}

