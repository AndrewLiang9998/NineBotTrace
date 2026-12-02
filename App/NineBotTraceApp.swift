import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine
import Network
import CoreBluetooth
import NetworkExtension
import Darwin
import GameController

@MainActor
final class NineBotTraceAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Only activate CoreBluetooth synchronously at launch if iOS relaunched the app for BLE restoration.
        if CBCentralManager.authorization == .allowedAlways {
            SpeedVehicleConnection.shared.activateRestorationIfNeeded()
        }
        if launchOptions?[.bluetoothCentrals] != nil {
            GATTObservationController.shared.activateRestorationCentralIfNeeded()
        }
        return true
    }
    func applicationProtectedDataDidBecomeAvailable(_ application:UIApplication) {
        SpeedVehicleConnection.shared.protectedDataBecameAvailable()
    }
}

@main struct NineBotTraceApp: App {
    @UIApplicationDelegateAdaptor(NineBotTraceAppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup {
            TraceHome()
                .task {
                    // Defer BLE restoration activation until after the first SwiftUI frame renders,
                    // and avoid triggering a Bluetooth permission prompt on first launch.
                    if CBCentralManager.authorization == .allowedAlways {
                        GATTObservationController.shared.activateRestorationCentralIfNeeded()
                    }
                }
        }
    }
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
        guard dataEnabled, UIApplication.shared.applicationState == .active, now - lastDataFeedback >= 0.75 else { return }
        lastDataFeedback = now; UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
private struct TraceSuccessTick: Shape {
    func path(in rect: CGRect) -> SwiftUI.Path {
        var p = SwiftUI.Path()
        p.move(to: CGPoint(x: rect.width * 0.25, y: rect.height * 0.52))
        p.addLine(to: CGPoint(x: rect.width * 0.43, y: rect.height * 0.69))
        p.addLine(to: CGPoint(x: rect.width * 0.75, y: rect.height * 0.34))
        return p
    }
}
private struct TraceSuccessMark: View {
    let tint: Color
    let animate: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .headline) private var side: CGFloat = 22
    @State private var fraction: CGFloat = 0
    var body: some View {
        ZStack {
            Circle().fill(tint)
            TraceSuccessTick().trim(from: 0, to: animate && !reduceMotion ? fraction : 1)
                .stroke(.white, style: StrokeStyle(lineWidth: max(1.8, side * 0.095), lineCap: .round, lineJoin: .round))
        }.frame(width: side, height: side)
            .task {
                guard animate, !reduceMotion else { fraction = 1; return }
                fraction = 0
                await Task.yield()
                guard !Task.isCancelled, !reduceMotion else { fraction = 1; return }
                withAnimation(.easeOut(duration: 0.32)) { fraction = 1 }
            }
            .onChange(of: reduceMotion) { _, reduced in if reduced { fraction = 1 } }
            .accessibilityHidden(true)
    }
}
struct TraceStateIcon: View {
    let symbol: String
    let tint: Color
    var token: Int = 0
    @State private var entrance = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if symbol == "checkmark.circle.fill" { TraceSuccessMark(tint: tint, animate: token > 0) }
            else if reduceMotion { Image(systemName: symbol) }
            else { Image(systemName: symbol).symbolEffect(.bounce, value: token + entrance).contentTransition(.symbolEffect(.replace)) }
        }.foregroundStyle(tint).accessibilityHidden(true)
        .onAppear { if !reduceMotion && symbol == "checkmark.circle.fill" && token > 0 { entrance = 1 } }
    }
}
struct TraceActivityFeedback: View {
    let count: Int
    let label: String
    var active = true
    @State private var pulse = 0
    @State private var lastPulse = -100.0
    @State private var lastArrival: Double?
    var body: some View {
        HStack(spacing: 12) {
            TraceStateIcon(symbol: active ? (count > 0 ? "waveform.circle.fill" : "waveform.circle") : "pause.circle",
                tint: active && count > 0 ? TraceAppearance.accent : .secondary, token: pulse).font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text(active ? (count > 0 ? "已收到 " + String(count) + " " + label : "等待" + label) : "本轮保留 \(count) \(label)")
                    .font(.headline).monospacedDigit()
                if active && count > 0, let arrival = lastArrival {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let seconds = max(0, Int(ProcessInfo.processInfo.systemUptime - arrival))
                        Text(seconds < 2 ? "刚刚收到新增数据" : "最近一次新增反馈 · \(seconds) 秒前")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                } else {
                    Text(active ? (count > 0 ? "本轮已有记录，等待新增数据。" : "等待实际数据，不会自动增加计数。") : "观察已停止或暂停。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("原始回调不等于实体按键确认。").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.accessibilityElement(children: .combine)
        .onChange(of: count) { old, new in
            let now = ProcessInfo.processInfo.systemUptime
            if new < old { lastArrival = nil }
            if active && new > old {
                lastArrival = now
                if now - lastPulse >= 0.75 { pulse = (pulse + 1) % 100000; lastPulse = now }
            }
        }
        .onChange(of: active) { _, value in if !value { lastArrival = nil } }
    }
}
// B108 presentation-only motion system. These views never dispatch capture actions.
// A real state drives each animation. No animation completion triggers protocol work.
struct TracePressStyle: ButtonStyle {
    var primary = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, primary ? 16 : 0)
            .padding(.vertical, primary ? 3 : 0)
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background {
                if primary {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(LinearGradient(colors: [TraceAppearance.primaryBlue, Color(red: 0.05, green: 0.23, blue: 0.64)], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? 0.975 : 1)
            .opacity(!enabled ? 0.48 : configuration.isPressed ? 0.84 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct TraceMotionOrb: View {
    let symbol: String
    var tint: Color = TraceAppearance.accent
    var side: CGFloat = 96
    var active = false
    var doublePress = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        // The periodic timeline exists only while this visible indicator is active.
        Group {
            if active && !reduceMotion && scenePhase == .active {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                    let wave = (1 - cos(phase * 2 * Double.pi)) / 2
                    face(wave: wave, phase: phase)
                }
            } else { face(wave: 0, phase: 0) }
        }
        .frame(width: side, height: side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private func face(wave: Double, phase: Double) -> some View {
        ZStack {
            Circle().fill(tint.opacity(0.055))
            Circle().strokeBorder(tint.opacity(0.12), lineWidth: 1)
            Circle().strokeBorder(tint.opacity(0.20 - 0.10 * wave), lineWidth: 2)
                .scaleEffect(CGFloat(0.76 + wave * 0.20))
            Circle().fill(tint.opacity(0.12)).padding(side * 0.17)
            if active {
                Circle().trim(from: 0, to: 0.22).stroke(tint.opacity(0.75), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(phase * 360 - 90)).padding(3)
            }
            if symbol == "checkmark.circle.fill" {
                TraceSuccessMark(tint: tint, animate: true).scaleEffect(max(1, side / 56))
            } else {
                Image(systemName: symbol).font(.system(size: side * 0.35, weight: .semibold))
                    .foregroundStyle(tint).scaleEffect(CGFloat(1 + 0.035 * wave))
            }
            if doublePress {
                Text("2×").font(.caption.bold()).foregroundStyle(.white)
                    .padding(5).background(TraceAppearance.primaryBlue, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
    }
}

struct TraceProgressRail: View {
    let value: Double
    var total: Double = 1
    let label: String
    var tint: Color = TraceAppearance.accent
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var fraction: Double { total.isFinite && total > 0 && value.isFinite ? min(1, max(0, value / total)) : 0 }
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Capsule().fill(tint).frame(width: max(0, proxy.size.width * CGFloat(fraction)))
                    .animation(reduceMotion || !animated ? nil : .easeOut(duration: 0.22), value: fraction)
            }
        }.frame(height: 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(Text("\(Int(fraction * 100))%"))
    }
}

struct TraceCandidateFeedback: View {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var pulse = 0
    @State private var lastPulse = -100.0
    var body: some View {
        HStack(spacing: 10) {
            TraceStateIcon(symbol: count > 0 ? "waveform.circle.fill" : "waveform.circle",
                tint: count > 0 ? TraceAppearance.accent : .secondary, token: pulse).font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text(count > 0 ? "本组收到 \(count) 条输入回调（候选）" : "本组尚未收到输入回调")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText()).animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: count)
                Text("回调不等于实体按键确认").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(12)
            .background(TraceAppearance.accent.opacity(count > 0 ? 0.08 : 0.025), in: RoundedRectangle(cornerRadius: 14))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: count > 0)
            .accessibilityElement(children: .combine)
            .onChange(of: count) { old, new in
                let now = ProcessInfo.processInfo.systemUptime
                if new > old && !reduceMotion && scenePhase == .active && now - lastPulse >= 0.75 {
                    pulse = (pulse + 1) % 100000; lastPulse = now
                }
            }
    }
}

struct TraceUXGuide: View {
    let title: String
    let detail: String
    var symbol = "arrow.right.circle.fill"
    var tint: Color = TraceAppearance.accent
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TraceStateIcon(symbol: symbol, tint: tint, token: symbol == "checkmark.circle.fill" ? 1 : 0).font(.headline.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(12)
            .background(tint.opacity(0.045), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint.opacity(0.15), lineWidth: 1).allowsHitTesting(false) }
            .accessibilityElement(children: .combine)
    }
}
// R11 contextual operating help. No capture, permission or navigation side effects.
struct TraceTaskGuideContent {
    let title: String
    let symbol: String
    let steps: [(String, String)]
    let recovery: String
}
enum TraceTaskGuide: String, CaseIterable, Identifiable {
    case speed, vehicleLink, handlebar, full, buttons, returnLab, radio, gatt, projection, logs, pklg, network, records, history, legacyKeys, legacyProjection, legacyCapture, upload, uploadSetup, feedback, mac
    var id: String { rawValue }
    var content: TraceTaskGuideContent {
        switch self {
        case .speed: return .init(title: "车速采集", symbol: "speedometer", steps: [
            ("连接", "停车通电，打开蓝牙。选择自己的 MMAX2；首次按提示授权，以后自动验证已有授权。"),
            ("停车测试", "进入车速采集后，连接与存储验证成功自动开始停车测试。按提示允许精确定位和运动权限；车、手机保持静止，自动测频。无需选择 Hz。"),
            ("骑行采集", "默认 3 分钟，可选 30 或 120 分钟。固定手机，等出发提示；正常停车、缓慢加减速与稳速，保持前台，不操作手机。"),
            ("保存导出", "安全停车后点「下一步 · 存储到文件」。保存完整 ZIP，供电脑复核原始车速和 GPS 对照；取消不删本机原件。"),
        ], recovery: "断线时原厂车速显示 —，手机数据尽量继续保存。GPS 是对照，不是真值；采集中不等于已校准。摘要、目标 Hz 和 ZIP 校验不代表实车精度。数据不足可保留部分证据，停车后重试。")
        case .vehicleLink: return .init(title: "车辆 BLE 连接", symbol: "antenna.radiowaves.left.and.right", steps: [
            ("进入", "首页点「连接车辆」；有待确认授权时选择「继续未完成授权」。"),
            ("确认车辆", "核对自己的 MMAX2。旧绑定可能需要确认一次车型，首次授权需按提示短按 P 键。"),
            ("连接验证", "蓝色扫描环表示正在处理；五个状态点按实际验证点亮。认证、长期授权和车速验证完成后才能继续。存储不可用时只验证连接。"),
        ], recovery: "普通超时保留凭据。若有未确认授权，停车后选择继续同一份授权或仅重试凭据；更换授权才生成新候选。仅车机提示时短按 P 键。新授权可能影响其他 App 绑定。不要为测试清理正常的 Keychain 授权。")
        case .handlebar: return .init(title: "车把采集", symbol: "gamecontroller", steps: [
            ("准备车辆", "停车通电，确认系统蓝牙媒体连接，暂停其他音乐，音量适中。"),
            ("开始车把采集", "在首页进入「开始车把采集」，等待连接基线及测试音准备。"),
            ("按提示逐键测试", "跟随蓝色提示环：准备、按键、松开。2× 表示双击中键；三个圆点表示提示次数。回调数字只统计候选输入，不代表实体键确认；零回调也保留。"),
            ("保存证据", "七组提示完成后自动保存并校验 ZIP；绿色勾只表示本机证据准备完成。补充对照及返回键复测位于工具 → 专项采集 → 专业实验。"),
        ], recovery: "没有回调：停车后核对媒体连接及焦点，按提示保留零事件或复测。人工确认不等于实体输入。")
        case .full: return .init(title: "综合采集", symbol: "waveform.path.ecg", steps: [
            ("准备", "停车通电，保持正常车辆连接；车型资料可选。"),
            ("记录初始状态", "点蓝色圆形按钮，保持本页，等初始观察结束。"),
            ("操作车辆", "按提示逐键测试；需要测投屏时按平时方式开启并记录仪表实际结果。"),
            ("结束与保存", "点结束，等本机保存完成；在本轮任务中点返回任务清单，最后统一导出。"),
        ], recovery: "切换 App 只记录可见状态及时间线，公开输入观察可能暂停。保存失败先重试，勿把未覆盖时段当作零事件。")
        case .buttons: return .init(title: "按键与媒体", symbol: "gamecontroller", steps: [
            ("准备", "停车，保持车把与手机的正常连接。"),
            ("静置对照", "开始后等初始观察完成，不操作车把。"),
            ("逐键测试", "根据每组提示在车把上按键；三次都实际完成后才确认。媒体对照可选，不必开启。"),
            ("保存", "结束后保存本轮记录；导入同轮系统蓝牙日志可进一步核验。"),
        ], recovery: "没有输入时检查焦点、连接和仪表画面；间接音量变化、人工确认及软件自检都不是实体键证据。")
        case .returnLab: return .init(title: "返回键对照", symbol: "arrow.uturn.backward", steps: [
            ("选仪表画面", "先记录当前仪表画面，例如原车主页或官方导航。"),
            ("测试确认键", "点击测试标记后，实际按车把确认键三次。"),
            ("测试返回键", "保持同一画面，标记返回键并实际按三次；记下是否返回。"),
            ("保存比较", "停止保存；不同画面分别采集并导入对应系统日志。"),
        ], recovery: "若确认键有回调而返回键无回调，也保留该组和实际仪表反应；这不等于返回键未在车内产生事件。")
        case .radio: return .init(title: "蓝牙广播", symbol: "antenna.radiowaves.left.and.right", steps: [
            ("查找", "停车通电，点「查找附近设备」，允许蓝牙权限。"),
            ("选目标", "只选已确认是自己车辆的设备；同名时核对短编号，不确定先停止。"),
            ("记录", "选择车辆后自动记录 60 秒；如需 30 / 120 秒，可在选车前调整时长。保持本页。"),
            ("保存", "等时限结束或点「停止并保存」；返回任务清单，无需单独分享。"),
        ], recovery: "找不到：检查电源、距离及蓝牙权限，再查找。广播零样本仍是有效观察结果，不代表车辆没有发送。")
        case .gatt: return .init(title: "GATT 通知采集", symbol: "point.3.connected.trianglepath.dotted", steps: [
            ("准备", "停车通电，结束其他蓝牙直连实验，关闭正在占用车辆连接的 App。"),
            ("选择设备", "点「搜索车辆」，选已确认属于自己的设备。"),
            ("订阅并静置", "仅勾选获准观察的通知特征，确认订阅；静置 20 秒或按页面允许的时限提前结束。"),
            ("测试并保存", "标记已知键、返回键，实际操作；点「断开并保存」，等原件与校验保存完成再继续。"),
        ], recovery: "连接失败：先结束冲突连接，再重搜。订阅成功不等于收到通知；原始通知也不等于已识别实体键。")
        case .projection: return .init(title: "投屏与网络", symbol: "display", steps: [
            ("开始观察", "停车，点「开始观察」记录手机初始状态。"),
            ("实际操作投屏", "切换九号出行，按平时方式开启投屏。"),
            ("标记结果", "回到本页，点一次「已出画 · 保存」「未出画 · 保存」或「不确定 · 保存」。"),
            ("结束保存", "确认结果后自动结束并保存；需要连续标记时，开始前展开专业选项。"),
        ], recovery: "切换应用期间前台观察有缺口；人工出画标记不是协议成功证明。本页不会启动投屏或读取其他 App 网络包。")
        case .logs: return .init(title: "系统日志导入", symbol: "doc.text.magnifyingglass", steps: [
            ("取得日志", "按 Apple 官方说明获取本轮系统蓝牙日志，或在 Mac 上采集自己的网络记录。"),
            ("存储原件", "在系统分享菜单选「存储到文件」，确认日期与采集轮次一致。"),
            ("选择文件", "回到本页点「选择并保留原件」；也可从「记录」导入。"),
            ("统一导出", "原件导入成功后返回任务清单；全部完成后到记录页选择本轮文件，生成 ZIP。"),
        ], recovery: "没有日志：查看 Apple 官方获取说明；不必猜测快捷键。格式不支持时仍可保留原件用于电脑分析。")
        case .pklg: return .init(title: "蓝牙日志离线分析", symbol: "doc.text.magnifyingglass", steps: [
            ("取得文件", "准备同一轮、来自自己设备的 .pklg 原件；sysdiagnose 归档可先从系统日志页保留。"),
            ("选择文件", "选择 .pklg 文件或已保留的原件，等待分析与本机保存。"),
            ("读结果", "先看完整性，再看 HID、ATT 和候选通道统计；需要时关闭仅显示九号帧的筛选。"),
            ("保存摘要", "摘要与原件自动保留；失败先重试保存，最后通过记录页统一导出。"),
        ], recovery: "分析失败可重新选文件；上次有效分析仍保留。预览最多 60 条，不代表整个日志范围。")
        case .network: return .init(title: "网络检查", symbol: "network", steps: [
            ("准备端点", "确认自己的车载局域网及已知 IPv4、TCP 服务端口；不要猜测或扫描。"),
            ("投屏前", "填地址和端口，确认本人端点与车辆静止，点「记录投屏前连通性」。"),
            ("投屏后", "正常开启投屏，返回本页；保持同一网络、地址和端口，重新确认后点「记录投屏后连通性」。"),
            ("查看对比", "每次检查完成后结果自动保存；端点改变时重新建立对照。回任务清单继续。"),
        ], recovery: "无 Wi-Fi、权限拒绝或超时：检查设置、网络和已知端点。TCP 可达不代表投屏成功；此页不发送业务载荷。")
        case .records: return .init(title: "记录与导出", symbol: "archivebox", steps: [
            ("找记录", "切到「记录」；如有同轮系统日志，先点「导入文件」。"),
            ("勾选", "任务完成后可在「本轮任务与恢复」选择本轮；也可在「选择」菜单全选，或手动勾选。关联原始流随所属测速记录导出。"),
            ("生成", "点底部「生成 ZIP 证据包」，等待复制与校验。"),
            ("存储或分享", "点底部「存储到文件」，或在导出区点「分享 ZIP」；要加入新文件，清除旧副本后重建。"),
            ("管理记录", "在「记录」右上角点「管理」，单选、多选或全选后确认删除；采集原件与本机 ZIP 副本分开，受保护记录不会误删。"),
        ], recovery: "取消、错误或空间不足时原件保留；先检查原因再重试。仅清除 ZIP 副本不会删除原件；筛选外的已选文件也会纳入。")
        case .history: return .init(title: "历史记录管理", symbol: "clock.arrow.circlepath", steps: [
            ("查找", "查看日期、板块及记录状态，找到对应一轮。"),
            ("备份", "点记录或分享按钮，将文件保存到自己的「文件」。"),
            ("管理", "仅在已确认备份后，使用可用的删除入口清理选中的旧记录。"),
        ], recovery: "找不到记录：先检查当前页面的来源或筛选，回「记录」刷新；不完整记录仍可保留供分析。")
        case .legacyKeys: return .init(title: "旧版按键时间线", symbol: "gamecontroller", steps: [
            ("准备", "停车，按 Apple 官方说明开启系统蓝牙日志。"),
            ("建立时间窗", "确认准备完成后开始，记录的是时间窗，不会启动系统抓包。"),
            ("实际按键", "依屏幕提示完成三次实体按键；没按完就重测或跳过。"),
            ("补充证据", "结束测试，导入同轮 .pklg 后保存报告。"),
        ], recovery: "系统日志未取得时只能保留时间线。不可用自检或手动确认替代真实物理输入。")
        case .legacyProjection: return .init(title: "旧版投屏时间线", symbol: "display", steps: [
            ("准备", "停车，按 Apple 说明启用系统日志。"),
            ("开始时间窗", "确认后开始；切到官方 App 正常开启投屏。"),
            ("记录结果", "回到本页，记录实际出画或未出画；需要时再记录关闭过程。"),
            ("保存报告", "结束测试，再导入同轮系统日志。"),
        ], recovery: "只记录你确认的动作与时间；没有系统日志时不代表协议已取得。")
        case .legacyCapture: return .init(title: "认证 / 启动 / 保活", symbol: "waveform.path.ecg", steps: [
            ("准备日志", "按 Apple 官方说明开启蓝牙日志并确认停车。"),
            ("选采集目标", "选择认证、启动或保活；根据当前准备说明操作。"),
            ("跟随提示", "按当前步骤去九号出行操作，返回记录真实结果。"),
            ("保留原件", "结束本轮，按 Apple 说明取得日志；导入或单独转存本轮时间线。"),
        ], recovery: "上传摘要不是采集所必需；不要解绑车辆或强制停止正常服务来代替对照。")
        case .upload: return .init(title: "脱敏报告上传", symbol: "square.and.arrow.up", steps: [
            ("检查报告", "仅维护者启用上传的构建可使用。普通公开版使用本地导出和系统分享。"),
            ("确认发送", "使用已保存凭据或本人有效的临时令牌，勾选同意后上传。"),
            ("确认结果", "只有明确显示发送成功才结束；失败时保留本机报告再重试。"),
        ], recovery: "没有凭据也可以使用本机导出。不要分享令牌、上传配置文件或原始敏感日志。")
        case .uploadSetup: return .init(title: "上传配置", symbol: "lock.shield", steps: [
            ("准备文件", "仅维护者启用上传的构建可使用此功能。普通公开版不需要配置。"),
            ("选择配置", "点「选择上传配置文件」，选择自己的配置文件。"),
            ("完成", "确认设置成功，再关闭；之后仅在明确确认上传时使用。"),
        ], recovery: "若失败，解锁手机并检查正确配置文件；上传不是必需步骤，不影响本机采集。")
        case .feedback: return .init(title: "反馈设置", symbol: "waveform", steps: [
            ("步骤震动", "操作阶段变化、保存成功等程序状态可使用震动。"),
            ("数据震动", "真实公开输入或通知出现时可短震，受限频与系统设置影响。"),
            ("按需关闭", "两种反馈可独立关闭，设置保留；媒体测试不额外播放提示音。"),
        ], recovery: "震动、指示灯和软件自检不证明车辆发送了实体按键；以实际数据及记录为准。")
        case .mac: return .init(title: "Mac 系统采集", symbol: "laptopcomputer", steps: [
            ("选择方案", "蓝牙使用 Apple PacketLogger 等官方工具；网络使用 Apple 支持的连接设备诊断。"),
            ("同步记录", "在停车状态完成同一轮操作并保留时间标记。"),
            ("导入分析", "将取得的系统日志或网络原件保留在本机；可在「记录」中导入。"),
        ], recovery: "工具可用性因系统及权限而异；按官方说明操作，NoRoot App 本身不能读取全机原始通信。")
        }
    }
}
struct TraceTaskHelp: View {
    let task: TraceTaskGuide
    @State private var expanded = false
    init(task: TraceTaskGuide) { self.task = task }
    var body: some View {
        let content = task.content
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(content.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)").font(.caption.bold())
                            .frame(minWidth: 24, minHeight: 24)
                            .foregroundStyle(TraceAppearance.accent)
                            .background(TraceAppearance.accent.opacity(0.10), in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.0).font(.subheadline.weight(.semibold))
                            Text(step.1).font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.accessibilityElement(children: .combine)
                }
                Divider()
                Label("遇到问题", systemImage: "questionmark.circle").font(.subheadline.weight(.semibold))
                Text(content.recovery).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.top, 10)
        } label: {
            Label("如何使用 · " + content.title, systemImage: content.symbol)
                .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                .frame(minHeight: 44, alignment: .leading)
        }.accessibilityIdentifier("guide." + task.rawValue)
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

@MainActor
struct TraceHome: View {
    var body: some View {
        CaptureStudioView()
            .tint(TraceAppearance.accent)
    }
}

struct TraceProjectAboutView: View {
    private let identity = TraceProjectIdentity.current
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "waveform.path.ecg").font(.system(size: 34, weight: .semibold)).foregroundStyle(TraceAppearance.accent)
                    Text(identity.project).font(.largeTitle.bold())
                    Text(identity.displayVersion + " · NoRoot").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Text("原项目 · " + identity.maintainer).font(.headline)
                    Text("独立研究工具，非九号官方 App。来源声明不代表本版本经过设备厂商认证。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 12)
            }
            Section("项目来源") {
                if let url = URL(string: identity.repository) {
                    Link(destination: url) { Label("GitHub 原项目", systemImage: "arrow.up.right.square").frame(minHeight: 44) }
                }
                Button { UIPasteboard.general.string = identity.citation; TraceUXFeedback.step() } label: {
                    Label("复制完整引用", systemImage: "doc.on.doc").frame(minHeight: 44)
                }
                Text(identity.repository).font(.caption).textSelection(.enabled)
            }
            Section("引用与授权") {
                Text("项目拟按 AGPL-3.0 发布，详见源码 LICENSE 与第三方许可；推荐引用原项目，公开分发前须核实素材和代码权利。")
                Text("证据包保留生成工具声明和原始文件哈希；这些不是数字签名，也不证明数据来自官方版本。")
            }.font(.subheadline)
        }.navigationTitle("关于与来源").navigationBarTitleDisplayMode(.inline)
    }
}

// Each category owns a short task list. Opening or returning from a category
// must not start hardware, and the sheet close is only offered at its root.
@MainActor
struct UnifiedAdvancedTools: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rootVisible = true
    var body: some View {
        NavigationStack {
            List {
                Section("诊断") {
                    NavigationLink { TraceSpecialistTasks() } label: { Label("专项采集", systemImage: "waveform.path.ecg") }.accessibilityIdentifier("tools.capture")
                    NavigationLink { TraceLogTools() } label: { Label("日志与网络", systemImage: "doc.text.magnifyingglass") }.accessibilityIdentifier("tools.analysis")
                }
                Section("管理") {
                    NavigationLink { TraceToolSettings() } label: { Label("连接与反馈设置", systemImage: "slider.horizontal.3") }.accessibilityIdentifier("tools.settings")
                    NavigationLink { TraceHistoryTools() } label: { Label("历史与兼容工具", systemImage: "archivebox") }.accessibilityIdentifier("tools.history")
                }
                Section("帮助") {
                    NavigationLink { StudioGuideView() } label: { Label("操作指南", systemImage: "questionmark.circle") }.accessibilityIdentifier("guide.directory")
                    NavigationLink { TraceMacHelp() } label: { Label("Mac 与系统日志说明", systemImage: "laptopcomputer") }.accessibilityIdentifier("tools.mac")
                    NavigationLink { TraceProjectAboutView() } label: { Label("关于与来源", systemImage: "info.circle") }.accessibilityIdentifier("home.aboutSource")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("工具与设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { rootVisible = true }
            .onDisappear { rootVisible = false }
            .toolbar { if rootVisible { ToolbarItem(placement: .confirmationAction) { Button("关闭") { if rootVisible { dismiss() } }.accessibilityIdentifier("advanced.close") } } }
        }.interactiveDismissDisabled(true).tint(TraceAppearance.accent)
    }
}

@MainActor
private struct TraceSpecialistTasks: View {
    var body: some View {
        List {
            Section("自动采集") {
                NavigationLink { StudioRoute.automatic.destination } label: { Label("自动车把采集", systemImage: "gamecontroller") }.accessibilityIdentifier("studio.autoKeys")
                NavigationLink { StudioRoute.projection.destination } label: { Label("投屏观察", systemImage: "display") }.accessibilityIdentifier("studio.projection")
                NavigationLink { BluetoothSurveyView() } label: { Label("自动广播采集", systemImage: "antenna.radiowaves.left.and.right") }.accessibilityIdentifier("studio.autoRadio")
            }
            Section { NavigationLink { TraceManualExperiments() } label: { Label("专业实验", systemImage: "slider.horizontal.3") }.accessibilityIdentifier("tools.manualExperiments") }
        }.listStyle(.insetGrouped).navigationTitle("专项采集").navigationBarTitleDisplayMode(.inline)
    }
}
private struct TraceManualExperiments: View {
    var body: some View {
        List {
            NavigationLink { StudioRoute.buttons.destination } label: { Label("逐键复测", systemImage: "gamecontroller") }.accessibilityIdentifier("studio.buttons")
            NavigationLink { StudioRoute.returnLab.destination } label: { Label("返回键实验", systemImage: "arrow.uturn.backward") }.accessibilityIdentifier("studio.returnLab")
            NavigationLink { StudioRoute.bluetooth.destination } label: { Label("蓝牙数据与 GATT", systemImage: "antenna.radiowaves.left.and.right") }.accessibilityIdentifier("studio.bluetooth")
            NavigationLink { StudioRoute.fullCapture.destination } label: { Label("综合采集", systemImage: "waveform.path.ecg") }.accessibilityIdentifier("studio.fullCapture")
            NavigationLink { OneButtonWizardView(launchMode: .automatic, studioMode: true, automaticSupplemental: true) } label: { Label("车把与补充对照", systemImage: "waveform") }.accessibilityIdentifier("studio.supplemental")
        }.listStyle(.insetGrouped).navigationTitle("专业实验").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct TraceLogTools: View {
    var body: some View {
        List {
            Section("离线文件") {
                NavigationLink { StudioRoute.logs.destination } label: { Label("系统日志导入", systemImage: "folder.badge.plus") }.accessibilityIdentifier("studio.logs")
                NavigationLink { PKLGQuickFilterView() } label: { Label("蓝牙日志分析（PKLG）", systemImage: "doc.text.magnifyingglass") }.accessibilityIdentifier("home.pklgFilter")
            }
            Section("网络") {
                NavigationLink { DashboardLANProbeView() } label: { Label("检查已知网络端点", systemImage: "network") }.accessibilityIdentifier("home.lanProbe")
            }
        }.listStyle(.insetGrouped).navigationTitle("日志与网络").navigationBarTitleDisplayMode(.inline)
    }
}

private struct TraceToolSettings: View {
    @AppStorage("trace.speed.autoConnectOnLaunch") private var autoConnectSpeed = true
    @AppStorage("trace.stepFeedback") private var stepFeedback = true
    @AppStorage("trace.dataFeedback") private var dataFeedback = true
    var body: some View {
        List {
            Section {
                Toggle("启动时自动连接车辆", isOn: $autoConnectSpeed).accessibilityIdentifier("studio.home.autoConnectSpeed")
            } header: { Text("连接") } footer: { Text("仅已确认授权可自动连接；不会自动开始骑行。") }
            Section {
                Toggle("步骤提示震动", isOn: $stepFeedback)
                Toggle("收到数据时震动", isOn: $dataFeedback)
            } header: { Text("震动反馈") } footer: { Text("两种反馈独立保存。系统「减少动态效果」会关闭重复动画。媒体测试不额外播放提示音。") }
            Section { TraceTaskHelp(task: .feedback) }
        }.listStyle(.insetGrouped).navigationTitle("连接与反馈设置").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct TraceHistoryTools: View {
    var body: some View {
        List {
            Section {
                NavigationLink { ReturnKeyLabEntryView(historyOnly: true) } label: { Label("管理车把记录", systemImage: "archivebox") }.accessibilityIdentifier("home.returnHistory")
                NavigationLink { TraceLegacyTools() } label: { Label("旧版兼容工具", systemImage: "clock.arrow.circlepath") }.accessibilityIdentifier("home.legacyTools")
            } footer: { Text("日常记录请在底部「记录」中统一管理。") }
        }.listStyle(.insetGrouped).navigationTitle("历史与兼容工具").navigationBarTitleDisplayMode(.inline)
    }
}

private struct TraceMacHelp: View {
    var body: some View {
        List {
            Section("官方操作说明") {
                Link(destination: URL(string: "https://developer.apple.com/videos/play/wwdc2019/901/")!) { Label("Mac 实时蓝牙采集", systemImage: "laptopcomputer") }
                Link(destination: URL(string: "https://developer.apple.com/documentation/network/recording-a-packet-trace")!) { Label("Mac 网络采集", systemImage: "network") }
                Link(destination: URL(string: "https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!) { Label("Apple 日志说明", systemImage: "doc.text") }
            }
            Section { TraceTaskHelp(task: .mac) }
        }.listStyle(.insetGrouped).navigationTitle("Mac 与系统日志说明").navigationBarTitleDisplayMode(.inline)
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
    @ObservedObject private var gatt = GATTObservationController.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var confirmLeaveUnsaved = false
    let guided:Bool
    init(purpose:TracePurpose,method:Source,guided:Bool=false) {
        self.guided=guided;_trace=StateObject(wrappedValue:TraceController(purpose:purpose,method:method))
    }
    var body:some View {
        Group { if guided { GuidedTrace(trace:trace) } else { TraceView(trace:trace) } }
            .navigationBarBackButtonHidden(trace.busy || trace.saveFailed)
            .interactiveDismissDisabled(trace.busy || trace.saveFailed)
            .toolbar {
                if trace.saveFailed && !trace.importing {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("暂时返回") { confirmLeaveUnsaved = true }
                            .accessibilityIdentifier("trace.leaveUnsaved")
                    }
                }
            }
            .alert("当前变化尚未保存", isPresented: $confirmLeaveUnsaved) {
                Button("重试保存") { trace.retrySave() }
                Button("留在本页", role: .cancel) { }
                Button("保留已有文件并返回", role: .destructive) { dismiss() }
            } message: {
                Text("已经写入的报告会保留；未成功写入的变化可能丢失。可以先检查空间或解锁手机后重试。")
            }
            .onChange(of:phase) { _,new in
                if new == .background { trace.background() }
                else if new == .active { trace.foreground() }
            }.onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in trace.protectedDataAvailable() }
            .onAppear {trace.foreground(); trace.gattOwnershipChanged()}
            .onChange(of: gatt.phase) { _, _ in trace.gattOwnershipChanged() }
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
                        .background { currentStep == stepItem.id ? Color.accentColor : Color.secondary.opacity(0.14) }
                        .foregroundStyle(currentStep == stepItem.id ? Color.white : Color.secondary)
                        .clipShape(Capsule())
                    }
                }
                TraceUXGuide(title: trace.saveFailed ? "需要保存" : trace.systemReferenceOpen ? "跟随当前测试" : trace.report == nil ? "准备并开始" : "补充日志并导出",
                             detail: trace.systemReferenceOpen ? "仅记录操作时间，实际协议由系统日志核对。" : trace.report == nil ? "确认停车和日志准备状态。" : "可从记录或分享入口保留本轮文件。")
                Text(trace.status).font(.footnote).foregroundStyle(.secondary)
                if !trace.systemReferenceOpen { TraceTaskHelp(task: projection ? .legacyProjection : .legacyKeys) }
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
            } else if case .failure(let error)=result {
                trace.reportPickerFailure(error)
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
                if UploadPolicy.maintainerUploadEnabled {
                Button(trace.currentUploaded ? "已发送（可重新发送）":"发送脱敏报告"){upload=true}
                    .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("guided.send").disabled(trace.importing || trace.saveFailed || trace.exportURL==nil)
                Text("支持手机流量或普通 Wi-Fi。若车机 Wi-Fi 无法联网，停车结束测试后可暂时断开该热点，再点发送。不会丢失本机报告。").font(.caption).foregroundStyle(.secondary)
                }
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
                if legacy { TraceTaskHelp(task: .history) }
                if trace.saveFailed {Button("重新保存"){trace.retrySave()}.buttonStyle(.borderedProminent)}
                if !legacy {
                    Toggle("我已停车，只测试显示与媒体",isOn:$parked).disabled(trace.recording || trace.systemReferenceOpen)
                    Text("只读观测；不发送车辆命令。出现导航异常立即停止。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !legacy {
                Section {
                    DisclosureGroup("按步骤操作") {
                    ForEach(Array(steps.enumerated()),id:\.offset) { i,step in
                        HStack(alignment:.top,spacing:10) {
                            Text("\(i+1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                            Text(step).font(.subheadline)
                        }.padding(.vertical,3)
                    }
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
            else if case .failure(let error)=result { trace.reportPickerFailure(error) }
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
            if UploadPolicy.maintainerUploadEnabled {
            Button("预览并上传私有GitHub"){uploadSheet=true}.disabled(trace.importing || trace.discovering || trace.saveFailed)
            Text("GitHub：仅NineBotTrace私有仓库。自动使用本机钥匙串上传凭据，需互联网；车机热点无互联网时，结束诊断后再正常联网上传。").font(.caption).foregroundStyle(.secondary)
            }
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
                    TraceUXGuide(title: "先检查报告，再确认发送", detail: "上传可选；不影响本机采集和文件导出。")
                    TraceTaskHelp(task: .upload)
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
                            var uploaded = false
                            do {
                                try await GitHubUploader.upload(report,token:credential)
                                uploaded = true; onSuccess()
                                do {
                                    try PersonalUploadCredential.save(credential)
                                    message="已发送成功，可以关闭页面。"
                                } catch {
                                    message="报告已发送成功；本机凭据未能保存，下次上传需要重新输入令牌。无需重复上传本报告。"
                                }
                            }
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
                            if !uploaded { token=credential }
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

