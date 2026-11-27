import Foundation

/// Records explicit owner observations only. Does not discover, authorize, or invoke any vehicle API.
struct ProjectionTrial {
    enum Mode: String, Codable, CaseIterable { case coldStart, officialBaseline }
    enum Stage: String, Codable { case baseline, requested, firstPicture, updating, stopped }
    enum End: String, Codable { case observed, failed, cancelled, timedOut, invalidClock, baselineCompromised }
    struct Event: Codable { let stage: Stage; let offsetMs: Int }
    struct Receipt: Encodable {
        let schema = 1
        let source = "manual_stationary_display_observation"
        let evidenceVerified = false
        let officialAuthorizationEstablished = false
        let vehicleCommandSentByRecorder = false
        let mode: Mode
        let sessionID: UUID
        let model: String
        let firmware: String
        let end: End
        let coldStartConfirmedByOwner: Bool
        let officialAppUnusedConfirmedByOwner: Bool
        let independentDisplayObservedByOwner: Bool
        let events: [Event]
    }
    static let deadline: Double = 300
    static let minimumUpdatingSeconds: Double = 10
    let id = UUID()
    let mode: Mode
    let model: String
    let firmware: String
    private let start: Double
    private let coldStartConfirmed: Bool
    private var previous: Double
    private var firstPicture: Double?
    private(set) var events: [Event] = [.init(stage: .baseline, offsetMs: 0)]
    private(set) var end: End?
    private var officialUnused = false
    var stage: Stage { events.last?.stage ?? .baseline }
    init?(mode: Mode, model: String, firmware: String, stationary: Bool, coldStartConfirmed: Bool, now: Double) {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let fw = firmware.trimmingCharacters(in: .whitespacesAndNewlines)
        guard stationary, !name.isEmpty, name.utf8.count <= 128, fw.utf8.count <= 128,
              now.isFinite, now >= 0, mode != .coldStart || coldStartConfirmed else { return nil }
        self.mode = mode; self.model = name; self.firmware = fw; self.coldStartConfirmed = mode == .coldStart && coldStartConfirmed
        self.start = now; self.previous = now
    }
    @discardableResult mutating func tick(_ now: Double) -> Bool {
        guard end == nil else { return false }
        guard now.isFinite, now >= previous else { end = .invalidClock; return false }
        previous = now
        if now - start >= Self.deadline { end = .timedOut; return false }
        return true
    }
    @discardableResult mutating func mark(_ next: Stage, now: Double, officialAppUnused: Bool = false) -> Bool {
        guard tick(now) else { return false }
        switch (stage, next) {
        case (.baseline, .requested): break
        case (.requested, .firstPicture): firstPicture = now
        case (.firstPicture, .updating):
            guard let firstPicture, now - firstPicture >= Self.minimumUpdatingSeconds else { return false }
        case (.updating, .stopped):
            officialUnused = mode == .coldStart && officialAppUnused
            end = mode == .coldStart && !officialUnused ? .baselineCompromised : .observed
        default: return false
        }
        events.append(Event(stage: next, offsetMs: Int((now - start) * 1000)))
        return true
    }
    mutating func abort(_ reason: End, now: Double) {
        guard tick(now) else { return }
        end = reason == .failed ? .failed : .cancelled
    }
    func receipt() -> Receipt? {
        guard let end else { return nil }
        return Receipt(mode: mode, sessionID: id, model: model, firmware: firmware, end: end,
                       coldStartConfirmedByOwner: coldStartConfirmed, officialAppUnusedConfirmedByOwner: officialUnused,
                       independentDisplayObservedByOwner: mode == .coldStart && end == .observed && officialUnused && stage == .stopped,
                       events: events)
    }
}

#if os(iOS)
import SwiftUI
import Combine
struct ProjectionTrialScreen: View {
    @State private var model = ""
    @State private var firmware = ""
    @State private var mode: ProjectionTrial.Mode = .coldStart
    @State private var stationary = false
    @State private var resetConfirmed = false
    @State private var unused = false
    @State private var trial: ProjectionTrial?
    @State private var recorder = CompanionRecorder()
    @State private var hint = ""
    @State private var url: URL?
    @Environment(\.scenePhase) private var phase
    // This recorder intentionally allows the user to switch to their existing player.
    // The clock is monotonic, not a background sampling promise. All markers are manual.
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private func advance(_ stage: ProjectionTrial.Stage) {
        guard var current = trial else { return }
        let ok = current.mark(stage, now: now, officialAppUnused: unused)
        trial = current
        if ok {
            let stages:[ProjectionTrial.Stage] = [.baseline,.requested,.firstPicture,.updating,.stopped]
            if !recorder.record(.observation,value:stages.firstIndex(of:stage)) {
                if current.end == nil {current.abort(.failed,now:now);trial=current}
                hint = "过程记录保存失败；不认定本轮有效。";saveIfFinished();return
            }
        }
        hint = ok ? "已保存本轮观察步骤" : "未达到下一步条件；请检查步骤顺序、持续时间或是否超时。"
        saveIfFinished()
    }
    private func saveIfFinished() {
        guard url == nil, let receipt = trial?.receipt() else { return }
        if !recorder.failed {
            let reasons:[ProjectionTrial.End] = [.observed,.failed,.cancelled,.timedOut,.invalidClock,.baselineCompromised]
            _ = recorder.record(.finished,value:reasons.firstIndex(of:receipt.end) ?? 1)
        }
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let file = base.appendingPathComponent("projection-observation-\(receipt.sessionID.uuidString).json")
            try JSONEncoder().encode(receipt).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]); url = file
        } catch { hint = "本地保存失败；不可将观察结果视为已保存。" }
    }
    private func checkClock() {
        guard var current = trial, current.end == nil else { return }
        _ = current.tick(now); trial = current; saveIfFinished()
    }
    private func abort(_ reason: ProjectionTrial.End) {
        guard var current = trial else { return }; current.abort(reason, now: now); trial = current; saveIfFinished()
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("实车观察（停车操作）") {
                    Text("本工具不启动车辆、不发送控制命令，也不验证授权。仅记录你使用现有合法投屏入口时看到的仪表变化；切换 App 后返回再记录，不声称后台实时监听。")
                    if trial == nil {
                        TextField("车型（不要填写车架号）", text: $model)
                        TextField("仪表固件版本（可选）", text: $firmware)
                        Picker("测试组", selection: $mode) { Text("无官方会话的冷启动").tag(ProjectionTrial.Mode.coldStart); Text("官方正常开启的基准组").tag(ProjectionTrial.Mode.officialBaseline) }
                        Toggle("车辆停放安全，按厂商要求正常操作", isOn: $stationary)
                        if mode == .coldStart { Toggle("已按厂商正常方法结束旧会话并重启仪表，确认初始状态无投屏", isOn: $resetConfirmed) }
                        Button("开始记录") {
                            trial = ProjectionTrial(mode: mode, model: model, firmware: firmware, stationary: stationary, coldStartConfirmed: resetConfirmed, now: now)
                            if let current=trial {if !recorder.begin(.projectionObservation,id:current.id){trial=nil;hint="无法建立持久记录；未开始。"}}
                            else { hint = "请填写车型并确认初始条件。" }
                        }.disabled(!stationary || (mode == .coldStart && !resetConfirmed) || model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else if let current = trial, current.end == nil {
                        switch current.stage {
                        case .baseline: Button("准备通过现有合法入口尝试投屏") { advance(.requested) }
                        case .requested: Button("我已看到仪表真实出画（非手机预览）") { advance(.firstPicture) }
                        case .firstPicture: Button("画面已连续更新至少10秒") { advance(.updating) }
                        case .updating:
                            if current.mode == .coldStart { Toggle("从正常重启前起已退出九号出行，整轮没有打开或使用九号出行", isOn: $unused) }
                            Button("我已正常停止投屏") { advance(.stopped) }
                        case .stopped: EmptyView()
                        }
                        Button("本轮失败", role: .destructive) { abort(.failed) }
                        Button("取消记录", role: .cancel) { abort(.cancelled) }
                    } else if let result = trial?.receipt() {
                        Text("本轮结果：\(result.end.rawValue)")
                        if recorder.failed {Text("过程记录未完整写入，不计为完整证据。 ").foregroundStyle(.orange)}
                        Text(result.independentDisplayObservedByOwner ? "车主自报观察到无官方投屏入口启动的显示；未独立验证" : "没有可判为车主自报独立显示的完整观察记录")
                        Text("不是独立唤醒授权证明，也不是车辆协议已取得。") .font(.caption)
                    }
                    if !hint.isEmpty { Text(hint).font(.caption) }
                    if let url { ShareLink(item: url) { Label("保存本地观察记录", systemImage: "square.and.arrow.up") } }
                    else if trial?.receipt() != nil { Button("重新保存本地记录") { saveIfFinished() } }
                }
                Section("试验边界") { Text("每轮最长5分钟。两组结果分开保存；无官方入口操作不等于 SDK 或仪表鉴权已验证。请勿在骑行中测试。") .font(.caption) }
            }.navigationTitle("独立投屏实车验收")
        }.onChange(of: phase) { _, value in
            if trial?.end == nil, trial != nil {
                if value == .background {_ = recorder.record(.background)}
                if value == .active {_ = recorder.record(.foreground);checkClock()}
                if recorder.failed {abort(.failed)}
            }
        }.onDisappear {if trial?.end == nil && trial != nil {abort(.cancelled)}}
         .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in if phase == .active { checkClock() } }
    }
}
#endif
