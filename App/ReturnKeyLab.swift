import SwiftUI
import UIKit
import WebKit
import AVFoundation

// The normal SwiftUI application entry and CoreBluetooth restoration are left
// intact. Only the explicitly opened lab window uses this dispatch observer.
@MainActor
private final class ReturnLabObservationWindow: UIWindow {
    var onEvent: ((UIEvent) -> Void)?
    override func sendEvent(_ event: UIEvent) {
        onEvent?(event) // Synchronous scalar copy only; no event escapes this call.
        super.sendEvent(event)
    }
}

@MainActor
private final class ReturnLabPresenter {
    static let shared = ReturnLabPresenter()
    private var window: ReturnLabObservationWindow?
    private weak var previousWindow: UIWindow?
    func open(from source: UIWindow) {
        guard window == nil, let scene = source.windowScene, scene.activationState == .foregroundActive else { return }
        if GATTObservationController.shared.blocksOtherCapture || BluetoothSurveyController.radioInUse {
            let alert = UIAlertController(title: "请先结束并保存蓝牙实验", message: "返回实验单独运行，避免多个实验同时占用输入与音频状态。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "知道了", style: .default))
            source.rootViewController?.topPresented.present(alert, animated: true); return
        }
        do {
            let model = try ReturnLabModel()
            let controller = ReturnLabViewController(model: model)
            let lab = ReturnLabObservationWindow(windowScene: scene)
            lab.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
            lab.rootViewController = controller
            previousWindow = scene.windows.first(where: { $0.isKeyWindow }) ?? source
            window = lab
            model.window = lab
            lab.onEvent = { [weak model] event in model?.observeDispatch(event) }
            controller.closeAction = { [weak self] in self?.close() }
            lab.makeKeyAndVisible()
        } catch {
            let alert = UIAlertController(title: "暂时无法开始实验", message: "未能准备本机记录。请检查可用空间；最多保留 64 份实验，可在下方导出并删除旧记录。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "知道了", style: .default))
            source.rootViewController?.topPresented.present(alert, animated: true)
        }
    }
    private func close() {
        guard let lab = window else { return }
        (lab.rootViewController as? ReturnLabViewController)?.disposeUI()
        let scene = lab.windowScene
        lab.onEvent = nil; lab.isHidden = true; lab.rootViewController = nil
        window = nil
        if let old = previousWindow, old.windowScene === scene, !old.isHidden { old.makeKey() }
        else { scene?.windows.first(where: { $0 !== lab && !$0.isHidden && $0.windowLevel == .normal })?.makeKey() }
        previousWindow = nil
        NotificationCenter.default.post(name: .returnLabSaved, object: nil)
    }
}
private extension UIViewController {
    var topPresented: UIViewController { presentedViewController?.topPresented ?? self }
}
private extension Notification.Name {
    static let returnLabSaved = Notification.Name("NineBotTrace.ReturnLab.saved")
}
struct ReturnLabLaunchButton: UIViewRepresentable {
    var enabled = true
    var circular = false
    @MainActor final class Coordinator: NSObject {
        @objc func open(_ sender: UIButton) {
            guard sender.isEnabled, let window = sender.window else { return }
            ReturnLabPresenter.shared.open(from: window)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled()
        configuration.title = circular ? "开始采集" : "开始返回键测试"
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.image = UIImage(systemName: circular ? "waveform" : "arrow.uturn.backward.circle")
        configuration.imagePadding = circular ? 12 : 8
        configuration.cornerStyle = circular ? .capsule : .large
        if circular {
            configuration.imagePlacement = .top
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 38, weight: .medium)
        }
        configuration.buttonSize = .large
        configuration.baseBackgroundColor = UIColor(TraceAppearance.primaryBlue)
        configuration.baseForegroundColor = .white
        button.configuration = configuration
        button.accessibilityIdentifier = "returnLab.open"; button.isEnabled = enabled
        button.addTarget(context.coordinator, action: #selector(Coordinator.open(_:)), for: .touchUpInside)
        return button
    }
    func updateUIView(_ uiView: UIButton, context: Context) { uiView.isEnabled = enabled }
}
struct ReturnKeyLabEntryView: View {
    var historyOnly = false
    @State private var records: [URL] = []
    @State private var pendingDelete: URL?
    @State private var showDelete = false
    @State private var fileError: String?
    var body: some View {
        List {
            if !historyOnly {
                Section {
                    Text("停车通电，保持车辆正常连接。打开即开始；先按已知有效键，再标记返回键并按几次。原始系统日志需另外导入。")
                    ReturnLabLaunchButton().frame(height: 50)
                }
            }
            Section {
                TraceTaskHelp(task: historyOnly ? .history : .returnLab)
            }
            Section("本机已保存的实验") {
                if records.isEmpty { Text("完成一组后即可导出；再次打开 App 也能在这里找到记录。") }
                if records.count > 1 {
                    ShareLink(items: records) { Label("一键分享全部返回键记录", systemImage: "square.and.arrow.up.on.square") }
                }
                ForEach(records, id: \.path) { url in
                    ShareLink(item: url) {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.uturn.backward.circle").font(.title2).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("返回键测试").font(.headline).foregroundStyle(.primary)
                                Text(recordDate(url)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
                        }.padding(.vertical, 6)
                    }
                        .swipeActions { Button("删除", role: .destructive) { pendingDelete = url; showDelete = true } }
                }
                if let fileError { Text(fileError).foregroundStyle(.red) }
            }
        }.navigationTitle(historyOnly ? "返回键历史记录" : "返回键测试")
            .onAppear(perform: refresh)
            .onReceive(NotificationCenter.default.publisher(for: .returnLabSaved)) { _ in refresh() }
            .confirmationDialog("删除这份本机实验记录？", isPresented: $showDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let url = pendingDelete {
                        do { try FileManager.default.removeItem(at: url); refresh() }
                        catch { fileError = "删除失败，记录仍保留。" }
                    }
                    pendingDelete = nil
                }
            }
    }
    private func recordDate(_ url: URL) -> String {
        let filename = url.deletingPathExtension().lastPathComponent
        let parts = filename.split(separator: "-")
        if parts.count >= 4, let seconds = Double(parts[2]), seconds.isFinite, seconds > 0 {
            return Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .shortened)
        }
        return filename
    }
    private func refresh() {
        do { records = try ReturnLabStore.records(); fileError = nil }
        catch { fileError = "暂时无法读取实验目录。" }
    }
}

// Isolated local JSON snapshots. This does not share or modify GATT persistence.
private final class ReturnLabStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ninebottrace.returnlab.files", qos: .utility)
    let url: URL
    static func directory() throws -> URL {
        let base = StudioStorage.applicationSupport
        var directory = base.appendingPathComponent("ReturnKeyLab-v2", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory
    }
    static func records() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("return-lab-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    init(report: ReturnLabReport) throws {
        let all = try Self.records()
        guard all.count < 64 else { throw CocoaError(.fileWriteOutOfSpace) }
        url = try Self.directory().appendingPathComponent("return-lab-\(Int(report.createdEpoch))-\(report.id.prefix(8)).json")
        // Check writeability before starting observation, without touching old files.
        try JSONEncoder().encode(report).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func write(_ report: ReturnLabReport, completion: @escaping @Sendable (Bool) -> Void) {
        let destination = url
        queue.async {
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(report)
                guard data.count <= 8 * 1024 * 1024 else { completion(false); return }
                try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                completion(true)
            } catch { completion(false) }
        }
    }
    func export(_ report: ReturnLabReport, completion: @escaping @Sendable (URL?, Bool) -> Void) {
        let stored = url
        queue.async {
            var directory: URL?
            var originalSaved = false
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(report)
                guard data.count <= 8 * 1024 * 1024 else { completion(nil, false); return }
                try data.write(to: stored, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                originalSaved = true
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReturnLabExport-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); directory = folder
                let destination = folder.appendingPathComponent(stored.lastPathComponent)
                try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                completion(destination, true)
            } catch {
                if let directory { try? FileManager.default.removeItem(at: directory) }
                completion(nil, originalSaved)
            }
        }
    }
    static func removeExport(_ url: URL) {
        let directory = url.deletingLastPathComponent()
        guard directory.lastPathComponent.hasPrefix("ReturnLabExport-"),
              directory.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path else { return }
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: directory) }
    }
}

@MainActor
private final class ReturnLabModel {
    static let navigationKeys: [Int: String] = [
        0x28: "Enter", 0x29: "Escape", 0x2a: "Backspace", 0x49: "Insert", 0x4a: "Home", 0x4b: "PageUp",
        0x4c: "Delete", 0x4d: "End", 0x4e: "PageDown", 0x4f: "ArrowRight", 0x50: "ArrowLeft",
        0x51: "ArrowDown", 0x52: "ArrowUp", 0x58: "Enter", 0x2b: "Tab",
        0x65: "Application", 0x74: "Execute", 0x75: "Help", 0x76: "Menu", 0x77: "Select",
        0x78: "Stop", 0x7a: "Undo", 0x7e: "Find", 0x9b: "Cancel",
        0x9a: "SysReq", 0x9c: "Clear", 0x9d: "Prior", 0x9e: "Return",
        0xa0: "Out", 0xa1: "Oper", 0xa2: "ClearAgain", 0xa3: "CrSel", 0xa4: "ExSel"
    ]
    weak var window: UIWindow?
    private(set) var report: ReturnLabReport
    private let store: ReturnLabStore
    private var timer: Timer?
    private var notifications: [NSObjectProtocol] = []
    private var coverageStart: ReturnLabClock
    private var foreground = false
    private var started = false
    private var finished = false
    private var previousIdleTimerDisabled: Bool?
    private var lastTick: Double?
    private var lastSave: Double = 0
    private var savePending = false
    private var saveAgain = false
    private var lastMask: Int = 0
    private var contextSnapshot: [String: String] = [:]
    private let input = ReturnLabInputProbe()
    private var probe: B50MediaProbe?
    var onUpdate: (() -> Void)?
    var onSceneDisconnect: (() -> Void)?
    var surface: ReturnLabSurface = .uikit
    var key: ReturnLabKey = .escape
    var mode = "home"
    var scope: ReturnLabScope = .foregroundWindow
    var pattern: ReturnLabPattern = .short
    var priority = false
    private(set) var projection = "unknown"
    var focused = false
    var webFocused = false
    var webReady = false
    var webSelfTest = false
    private(set) var saveFailed = false
    private(set) var finalWritePending = false
    private(set) var notice = "公开输入 · 系统日志事后导入"
    var freeCapture = true { didSet { updateScreenAwake() } }
    private(set) var liveDashboardMode = "unknown"
    private(set) var liveDashboardReaction = "unknown"
    var currentLiveMarker: ReturnLabEvent? {
        guard let marker = report.lastLiveMarker, marker.uptime >= coverageStart.uptime else { return nil }
        return marker
    }
    func setLiveDashboardMode(_ value: String) {
        guard freeCapture, canObserve, !finished, !saveFailed, !finalWritePending, ReturnLabDashboardMode(rawValue: value) != nil, value != liveDashboardMode else { return }
        liveDashboardMode = value; liveDashboardReaction = "unknown"
        markFreeAction("observationChange")
    }
    func markLiveDashboardReaction(_ value: String) {
        guard freeCapture, canObserve, !finished, !saveFailed, !finalWritePending, ReturnLabDashboardReaction(rawValue: value) != nil,
              let marker = currentLiveMarker, ["knownKey", "physicalBack"].contains(marker.code) else { return }
        flushInput(); liveDashboardReaction = value
        record(channel: "manual", phase: "dashboardReaction", code: value, source: .manual,
               details: ["meaning": "operatorReportedDashboardState", "scope": "freeCapture",
                         "markerID": String(marker.id), "dashboardMode": liveDashboardMode])
        save(); onUpdate?()
    }
    private var lastFeedback: Double = -100
    private let liveHaptic = UIImpactFeedbackGenerator(style: .light)
    var hapticsEnabled: Bool {
        get { TraceUXFeedback.dataEnabled }
        set { UserDefaults.standard.set(newValue, forKey: "trace.dataFeedback") }
    }
    private(set) var mediaObservationAvailable = false
    var liveInputAvailable: Bool { canObserve && input.isRunning }
    var liveDevices: [String: String] { liveInputAvailable ? input.liveAvailability : [:] }
    func testFeedback() {
        guard freeCapture, canObserve, !finished else { return }
        record(channel: "context", phase: "selfTest", code: "hapticRequested", source: .softwareSelfTest,
               details: ["meaning": "requestedNotPhysicalInput"])
        liveHaptic.impactOccurred(); liveHaptic.prepare(); notice = "已请求软件测试震动；这不是车把信号。"; save(); onUpdate?()
    }
    func markFreeAction(_ action: String) {
        guard freeCapture, canObserve, !finished, !saveFailed, !finalWritePending else { return }
        flushInput(); liveDashboardReaction = "unknown"
        record(channel: "manual", phase: "marker", code: action, source: .manual,
               details: ["meaning": "operatorIntentionOnly", "scope": "freeCapture", "surface": surface.rawValue,
                         "dashboardMode": liveDashboardMode, "dashboardReaction": "unknown",
                         "priority": String(priority), "mediaActive": String(mediaActive), "foreground": String(canObserve)])
        if hapticsEnabled { liveHaptic.prepare() }
        save(); onUpdate?()
    }
    var mediaActive: Bool { probe?.testActive == true }
    var mediaRemaining: Double { probe?.testRemainingSeconds ?? 0 }
    var busy: Bool { report.activeGroupIndex != nil }
    var canObserve: Bool { foreground && window?.isKeyWindow == true && UIApplication.shared.applicationState == .active && !finished }
    var ready: Bool { canObserve && (surface == .uikit ? focused : (webReady && webFocused)) }
    var activeGroup: ReturnLabGroup? { report.activeGroupIndex.map { report.groups[$0] } }
    private static var now: ReturnLabClock { ReturnLabClock(epochSeconds: Date().timeIntervalSince1970, uptime: ProcessInfo.processInfo.systemUptime) }
    private var traceNow: ReturnLabClock {
        let time = ProcessInfo.processInfo.systemUptime
        return ReturnLabClock(epochSeconds: report.clockAnchor.epoch(at: time), uptime: time)
    }
    init() throws {
        let now = Self.now
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown") + "-B" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")
        report = ReturnLabReport(build: build, createdEpoch: now.epochSeconds, clockAnchor: now)
        coverageStart = now
        store = try ReturnLabStore(report: report)
    }
    func start() {
        guard !started else { return }; started = true
        let nc = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIApplication.didBecomeActiveNotification, UIScreen.capturedDidChangeNotification,
                     UIScreen.didConnectNotification, UIScreen.didDisconnectNotification,
                     UIWindow.didBecomeKeyNotification, UIWindow.didResignKeyNotification,
                     UIApplication.protectedDataDidBecomeAvailableNotification] {
            notifications.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                // Notification payloads are not retained or written.
                let inactive = notification.name == UIApplication.willResignActiveNotification || notification.name == UIApplication.didEnterBackgroundNotification
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.finished else { return }
                    self.setForeground(inactive ? false : UIApplication.shared.applicationState == .active)
                    self.snapshotContext()
                }
            })
        }
        for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            notifications.append(nc.addObserver(forName: name, object: window?.windowScene, queue: .main) { [weak self] notification in
                let active = notification.name == UIScene.didActivateNotification
                DispatchQueue.main.async { [weak self] in self?.setForeground(active); self?.snapshotContext() }
            })
        }
        notifications.append(nc.addObserver(forName: UIScene.didDisconnectNotification, object: window?.windowScene, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.finish { [weak self] _ in self?.onSceneDisconnect?() }
            }
        })
        setForeground(UIApplication.shared.applicationState == .active)
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        record(channel: "context", phase: "started", code: "lab-window", source: .context,
               details: ["scope": "lab-window", "os": UIDevice.current.systemVersion, "physicalBackConfirmed": "false", "candidateRevision": "MultiEndpoint-r14-polish-origin"])
        snapshotContext(); save()
    }
    private func updateScreenAwake() {
        let needed = canObserve && (freeCapture || (activeGroup?.scope == .foregroundWindow && activeGroup?.status == "running"))
        if needed && previousIdleTimerDisabled == nil {
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        } else if !needed, let previous = previousIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = previous
            previousIdleTimerDisabled = nil
        }
    }
    private func setForeground(_ value: Bool) {
        guard !finished else { return }
        let next = value && !GATTObservationController.shared.blocksOtherCapture && !BluetoothSurveyController.radioInUse && window?.windowScene?.activationState == .foregroundActive && window?.isKeyWindow == true
        guard foreground != next else { return }
        let now = traceNow
        report.cover(from: coverageStart, to: now, active: foreground, reason: foreground ? "foregroundWindow" : "appInactive")
        coverageStart = now; foreground = next; lastTick = nil
        flushInput()
        updateScreenAwake()
        lastMask = 0
        record(channel: "context", phase: "reset", code: "pointerBaseline", source: .context)
        if next {
            _ = input.start()
            if probe == nil {
                probe = B50MediaProbe(clock: { ProcessInfo.processInfo.systemUptime }) { [weak self] kind, time, before, after, routes, level, seek, skip in
                    guard let self, !self.finished else { return }
                    var details: [String: String] = [:]
                    if let before { details["before"] = String(before) }
                    if let after { details["after"] = String(after) }
                    if let routes { details["routes"] = routes.joined(separator: ",") }
                    if let level { details["volume"] = String(level) }
                    if let seek { details["seekPhase"] = seek }
                    if let skip { details["skipSeconds"] = String(skip) }
                    let isInput = (kind.remote || kind == .volume) && self.observedForeground(at: time)
                    self.record(channel: "media", phase: "callback", code: kind.rawValue,
                                source: isInput ? .observedInput : .context,
                                uptime: time, details: details)
                    if kind == .route { self.snapshotContext() }
                }
            }
            mediaObservationAvailable = probe?.beginObservation() == true
            if !mediaObservationAvailable { notice = "媒体观察不可用；请结束其他实验后重新打开。" }
            if freeCapture && hapticsEnabled { liveHaptic.prepare() }
        } else {
            // Planned external timelines survive, foreground capture does not.
            report.interruptRunningForeground("appInactive")
            input.stop(); flushInput(); probe?.suspend(); mediaObservationAvailable = false; focused = false; webFocused = false
        }
        record(channel: "context", phase: next ? "foreground" : "inactive", code: "coverage", source: .context)
        save(); onUpdate?()
    }
    func record(channel: String, phase: String, code: String, source: ReturnLabSource,
                uptime: Double? = nil, native: Double? = nil, dispatchID: String? = nil, details: [String: String] = [:]) {
        guard !finished else { return }
        let now = Self.now, time = uptime ?? now.uptime
        guard time.isFinite, abs(now.uptime - time) <= 30 else {
            report.totalEvents += 1; report.droppedEvents += 1; return
        }
        // Use one anchor for queued callbacks, while retaining original timestamps.
        report.append(channel: channel, phase: phase, code: code, source: source,
                      epoch: report.clockAnchor.epoch(at: time), uptime: time,
                      nativeTimestamp: native, dispatchID: dispatchID, details: details)
        // Only direct, fresh observed callbacks can trigger the live pulse.
        // Volume, navigation side effects, manual marks and self-tests never do.
        if freeCapture, hapticsEnabled, canObserve, !finalWritePending, time >= coverageStart.uptime, now.uptime - time <= 1,
           time <= now.uptime + 0.1, let event = report.events.last, event.id == report.totalEvents,
           event.liveFeedbackEligible, now.uptime - lastFeedback >= 0.20 {
            lastFeedback = now.uptime
            liveHaptic.impactOccurred(); liveHaptic.prepare()
        }
    }
    func observedForeground(at time: Double) -> Bool {
        (canObserve && coverageStart.uptime <= time) || report.coverage.contains { $0.active && $0.startUptime <= time && time < $0.endUptime }
    }
    func observeDispatch(_ event: UIEvent) {
        guard canObserve else { return }
        if let presses = event as? UIPressesEvent {
            for press in presses.allPresses { observe(press, channel: "windowDispatch") }
        }
        let mask = event.buttonMask.rawValue
        let pointerEvent = event.type == .hover || event.type == .scroll || event.type == .transform ||
            (event.type == .touches && (event.allTouches?.contains { $0.type == .indirectPointer } == true || mask != 0))
        if pointerEvent && mask != lastMask {
            record(channel: "windowDispatch", phase: mask == 0 ? "ended" : "buttons", code: "pointer.buttonMask",
                   source: .observedInput, uptime: event.timestamp, native: event.timestamp,
                   dispatchID: "pointer-\(event.timestamp)-\(mask)", details: ["buttonMask": String(mask), "eventType": String(event.type.rawValue)])
        }
        if pointerEvent { lastMask = mask }
    }
    func observe(_ press: UIPress, channel: String) {
        guard canObserve else { return }
        var details: [String: String] = ["pressType": String(press.type.rawValue), "scope": "lab-window"]
        var code: String?
        if let key = press.key {
            let raw = Int(key.keyCode.rawValue), mods = key.modifierFlags
            var name = Self.navigationKeys[raw]
            if raw == 0x2f && mods.contains(.command) { name = "CommandBracketLeft" }
            if raw == 0x50 && mods.contains(.command) { name = "command+left" }
            if raw == 0x50 && mods.contains(.alternate) && !mods.contains(.command) { name = "alt+left" }
            if let name {
                code = name; details["key"] = name; details["keyCode"] = String(raw)
                details["modifiers"] = String(mods.rawValue)
            }
        }
        // A non-whitelisted key must not suppress an independent menu/select type.
        if code == nil {
            switch press.type {
            case .menu: code = "menu"
            case .select: code = "select"
            case .playPause: code = "playPause"
            case .upArrow: code = "ArrowUp"
            case .downArrow: code = "ArrowDown"
            case .leftArrow: code = "ArrowLeft"
            case .rightArrow: code = "ArrowRight"
            // Keep unknown press types in context, not as a returned key.
            default: break
            }
        }
        // Never record printable keys or typed text. Retain unknown non-keyboard
        // press metadata and out-of-page numeric values as unclassified candidates.
        // A numeric value alone does not identify a HID usage page or physical key.
        if code == nil, let raw = press.key.map({ Int($0.keyCode.rawValue) }), raw > 0xff, raw < 0xffff {
            code = "unknownNonKeyboardUsage"; details["keyCode"] = String(raw)
        }
        if code == nil, press.key == nil { code = "unknownPressType" }
        guard let code else { return }
        let phase: String
        switch press.phase { case .began: phase = "began"; case .ended: phase = "ended"; case .cancelled: phase = "cancelled"; case .changed: phase = "changed"; default: phase = "stationary" }
        record(channel: channel, phase: phase, code: code, source: .observedInput,
               uptime: press.timestamp, native: press.timestamp, dispatchID: "press-\(press.timestamp)-\(press.type.rawValue)-\(phase)-\(code)", details: details)
    }
    func focusChanged(_ value: Bool) {
        guard focused != value else { return }; focused = value
        if !value, activeGroup?.status == "running", activeGroup?.scope == .foregroundWindow, activeGroup?.surface == .uikit {
            report.interrupt("uikitFocusLost"); save()
        }
        record(channel: "context", phase: value ? "gained" : "lost", code: "uikit.focus", source: .context)
    }
    @discardableResult
    func beginGroup(guided: Bool = false) -> Bool {
        guard !busy, !saveFailed, report.status == "recording" else { return false }
        if scope == .foregroundWindow && surface == .webkit && webSelfTest {
            notice = "请重新准备观察页面后再开始。"; onUpdate?(); return false
        }
        if scope == .foregroundWindow && mediaActive && mediaRemaining < (guided ? 30 : 20) {
            notice = "测试音剩余时间不足，请重新开始本组。"; onUpdate?(); return false
        }
        if scope == .foregroundWindow && !ready { notice = "请轻点观察区，再开始本组。"; onUpdate?(); return false }
        let now = traceNow
        guard report.begin(key: key, mode: mode, surface: surface, priority: priority, scope: scope,
                           pattern: pattern, projection: projection, media: mediaActive,
                           epoch: now.epochSeconds, uptime: now.uptime, guided: guided) else {
            notice = "本次实验已达到 48 组上限，请导出并开启新的实验。"; onUpdate?(); return false
        }
        lastTick = now.uptime
        updateScreenAwake()
        record(channel: "manual", phase: "start", code: "group", source: .manual)
        notice = scope == .externalTimeline ? "已保存计划：20 秒后开始。按下方绝对时间操作，再回本页确认。" : "跟随倒计时操作；每次按完请松开。"
        save(); onUpdate?(); return true
    }
    @discardableResult
    func confirm(_ performed: Bool) -> Bool {
        flushInput()
        guard report.confirm(performed) else { return false }
        updateScreenAwake()
        notice = performed ? "已记录本组三次操作。" : "本组已取消，可以重测。"
        record(channel: "manual", phase: "confirmed", code: performed ? "performed" : "cancelled", source: .manual)
        save(); onUpdate?(); return true
    }
    // The operator explicitly opts into sound. At a new group boundary we
    // extend an existing finite test, never activate sound in the background.
    func prepareGuidedMedia(allowed: Bool) {
        guard canObserve, !busy else { return }
        if !allowed || scope == .externalTimeline { if mediaActive { probe?.endTest() }; return }
        if mediaActive, mediaRemaining < 35 { probe?.renewTest() }
        if !mediaActive { probe?.beginTest() }
        if mediaActive && mediaRemaining < 30 { probe?.endTest() }
        if !mediaActive { record(channel: "context", phase: "unavailable", code: "guidedTestAudioUnavailable", source: .context) }
    }
    func webFocusChanged(_ value: Bool) {
        webFocused = value
        if !value, activeGroup?.status == "running", activeGroup?.surface == .webkit, activeGroup?.scope == .foregroundWindow {
            report.interrupt("webFocusLost"); save()
        }
    }
    func markProjection(_ state: String) {
        projection = state
        report.projection(state: state, source: "manual", at: traceNow,
                          details: ["meaning": "userReportedDashboardState"])
        record(channel: "manual", phase: "projection", code: state, source: .manual)
        snapshotContext(); save(); onUpdate?()
    }
    func toggleMedia() {
        guard canObserve, !busy else { return }
        if mediaActive { probe?.endTest() } else { probe?.beginTest() }
        onUpdate?()
    }
    func renewMedia() { guard canObserve, !busy else { return }; probe?.renewTest(); onUpdate?() }
    func failWeb(_ reason: String) {
        webReady = false; webFocused = false; webSelfTest = false
        if activeGroup?.surface == .webkit { report.interruptRunningForeground(reason) }
        record(channel: "context", phase: "unavailable", code: reason, source: .context)
        notice = "网页观察已中断；本组不会算作有效对照，可取消后重新准备网页。"; save(); onUpdate?()
    }
    private func tick() {
        guard !finished else { return }
        if GATTObservationController.shared.blocksOtherCapture || BluetoothSurveyController.radioInUse {
            notice = "另一个蓝牙实验已恢复，本实验正在停止并保存。请先结束蓝牙实验。"
            finish(); return
        }
        setForeground(UIApplication.shared.applicationState == .active)
        let now = Self.now
        if !report.clockAnchor.consistent(epoch: now.epochSeconds, uptime: now.uptime) {
            report.interrupt("clockDiscontinuity"); report.clockDiscontinuities += 1
            notice = "系统时间或休眠时钟发生变化，实验已结束，请导出后重新打开。"
            finish(); return
        }
        flushInput()
        if window?.isKeyWindow != true { report.interruptRunningForeground("windowNotKey") }
        let continuous = lastTick.map { now.uptime - $0 < 1.0 } ?? true
        report.advance(uptime: now.uptime, foregroundReady: ready, schedulerContinuous: continuous)
        updateScreenAwake()
        lastTick = now.uptime
        if now.uptime - report.clockAnchor.uptime > 1800 { notice = "本次实验已达到 30 分钟上限，请导出并关闭。"; finish(); return }
        if now.uptime - lastSave >= 2 { snapshotContext(); save() }
        onUpdate?()
    }
    private func flushInput() {
        let batch = input.drain()
        for sample in batch.samples {
            let isDirect = sample.channel != "context" && sample.phase != "move" && sample.phase != "scroll" && observedForeground(at: sample.uptime)
            let source: ReturnLabSource = isDirect ? .observedInput : .context
            record(channel: sample.channel, phase: sample.phase, code: sample.code,
                   source: source, uptime: sample.uptime, details: sample.details)
        }
        if batch.dropped > 0 {
            report.droppedEvents += batch.dropped; report.totalEvents += batch.dropped
            record(channel: "context", phase: "dropped", code: "inputBuffer", source: .context, details: ["count": String(batch.dropped)])
        }
    }
    private var sceneCaptureDescription: String {
        #if compiler(>=6.0)
        if #available(iOS 17.0, *) { return window.map { String(describing: $0.traitCollection.sceneCaptureState) } ?? "unavailable" }
        #endif
        return "unavailable"
    }
    private func snapshotContext() {
        guard !finished else { return }
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.sorted()
        let snapshot: [String: String] = ["appActive": String(foreground), "keyWindow": String(window?.isKeyWindow == true),
            "screenCaptured": String(window?.screen.isCaptured == true), "screenCount": String(UIScreen.screens.count),
            "sceneCaptureState": sceneCaptureDescription,
            "audioPortTypes": ports.joined(separator: ","), "scope": "systemVisibleSignalsOnly"]
        guard snapshot != contextSnapshot else { return }; contextSnapshot = snapshot
        report.projection(state: "systemSnapshot", source: "system", at: traceNow, details: snapshot)
        record(channel: "context", phase: "snapshot", code: "projectionSignals", source: .context, details: snapshot)
    }
    private func snapshot() -> ReturnLabReport {
        if finished { return report }
        var copy = report
        copy.cover(from: coverageStart, to: traceNow, active: canObserve, reason: canObserve ? "foregroundWindow" : "appInactive")
        return copy
    }
    func save() {
        guard !finished else { return }
        if savePending { saveAgain = true; return }
        savePending = true; lastSave = Self.now.uptime
        store.write(snapshot()) { [weak self] success in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }; self.savePending = false
                guard !self.finished else { return }
                self.saveFailed = !success
                if !success { self.notice = "记录保存失败，请检查空间；恢复保存前不能开始新的组。" }
                if self.saveAgain { self.saveAgain = false; self.save() }
                self.onUpdate?()
            }
        }
    }
    func noteExport(_ message: String) { notice = message; onUpdate?() }
    func export(completion: @escaping (URL?) -> Void) {
        guard !busy, !finalWritePending else { notice = "请先确认或取消当前组，或等待保存完成。"; onUpdate?(); completion(nil); return }
        flushInput()
        store.export(snapshot()) { [weak self] url, originalSaved in
            DispatchQueue.main.async { [weak self] in
                guard let self else { if let url { ReturnLabStore.removeExport(url) }; completion(nil); return }
                self.saveFailed = !originalSaved
                if url == nil { self.notice = originalSaved ? "记录已保存，分享副本生成失败，请重试或到记录页导出。" : "本机记录写入失败，请检查空间后重试。" }
                self.onUpdate?(); completion(url)
            }
        }
    }
    func finish(completion: ((Bool) -> Void)? = nil) {
        if finalWritePending { completion?(false); return }
        finalWritePending = true
        if finished {
            store.write(report) { [weak self] success in DispatchQueue.main.async {
                self?.finalWritePending = false; self?.saveFailed = !success; self?.onUpdate?(); completion?(success)
            } }; return
        }
        input.stop(); flushInput(); probe?.suspend(); probe = nil; mediaObservationAvailable = false
        let now = traceNow
        report.cover(from: coverageStart, to: now, active: canObserve, reason: "sessionClosed")
        report.close(); finished = true; updateScreenAwake(); timer?.invalidate(); timer = nil
        for token in notifications { NotificationCenter.default.removeObserver(token) }; notifications.removeAll()
        store.write(report) { [weak self] success in DispatchQueue.main.async { [weak self] in
            self?.finalWritePending = false; self?.saveFailed = !success
            if !success { self?.notice = "保存失败，窗口保留；检查空间后请重试导出或关闭。" }
            NotificationCenter.default.post(name: .returnLabSaved, object: nil)
            self?.onUpdate?(); completion?(success)
        } }
        onUpdate?()
    }
    deinit { timer?.invalidate(); for token in notifications { NotificationCenter.default.removeObserver(token) } }
}

@MainActor
private final class ReturnLabResponderView: UIView {
    weak var model: ReturnLabModel?
    override var canBecomeFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        let value = super.becomeFirstResponder(); model?.focusChanged(isFirstResponder); return value
    }
    override func resignFirstResponder() -> Bool {
        let value = super.resignFirstResponder(); model?.focusChanged(isFirstResponder); return value
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { model?.observe(press, channel: "responder") }; super.pressesBegan(presses, with: event)
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { model?.observe(press, channel: "responder") }; super.pressesEnded(presses, with: event)
    }
    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { model?.observe(press, channel: "responder") }; super.pressesChanged(presses, with: event)
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { model?.observe(press, channel: "responder") }; super.pressesCancelled(presses, with: event)
    }
    override var keyCommands: [UIKeyCommand]? {
        guard model?.priority == true else { return nil }
        let commands = [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(command(_:))),
                        UIKeyCommand(input: "[", modifierFlags: .command, action: #selector(command(_:))),
                        UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: .command, action: #selector(command(_:)))]
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return commands
    }
    @objc private func command(_ command: UIKeyCommand) {
        let code = command.input == UIKeyCommand.inputEscape ? "Escape" : (command.input == "[" ? "CommandBracketLeft" : "command+left")
        model?.record(channel: "keyCommand", phase: "command", code: code, source: .observedInput,
                      details: ["priorityEnabled": "true", "key": code])
    }
    override func accessibilityPerformEscape() -> Bool {
        model?.record(channel: "context", phase: "escape", code: "accessibilityPerformEscape", source: .context,
                      details: ["meaning": "accessibilityActionNotPhysicalKeyProof"])
        return super.accessibilityPerformEscape()
    }
}

@MainActor
private final class ReturnLabWeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var owner: ReturnLabViewController?
    init(_ owner: ReturnLabViewController) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}

@MainActor
private final class ReturnLabViewController: UIViewController, WKNavigationDelegate, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    let model: ReturnLabModel
    var closeAction: (() -> Void)?
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private let status = UILabel(), counts = UILabel(), guide = UILabel(), eventLog = UILabel(), focusLabel = UILabel()
    private let surface = UISegmentedControl(items: ["UIKit 分发", "WebKit 返回"])
    private let scope = UISegmentedControl(items: ["本 App 前台", "官方 App 时段"])
    private let key = UISegmentedControl(items: ["上", "下", "左", "右", "确认", "返回"])
    private let pattern = UISegmentedControl(items: ["短按", "长按 2 秒", "双击"])
    private let priority = UISwitch()
    private let mode = UIButton(type: .system), projection = UIButton(type: .system)
    private let startButton = UIButton(type: .system), confirmButton = UIButton(type: .system), cancelButton = UIButton(type: .system)
    private let mediaButton = UIButton(type: .system), renewButton = UIButton(type: .system)
    private let resetWeb = UIButton(type: .system), selfTest = UIButton(type: .system), exportButton = UIButton(type: .system)
    private let responder = ReturnLabResponderView()
    private var web: WKWebView?
    private var webToken = ""
    private var htmlURL: URL?
    private var pendingStart = false
    private var requestID = UUID()
    private var disposing = false
    private var controls: [UIControl] = []
    private var guidedPlan: ReturnLabGuidePlan?
    private var manualMode = false
    private var chosenDashboard = false
    private var webCheckAttempted = false
    private var automaticWebCheck = false
    private var finalSaving = false
    private var exporting = false
    private var pickerExportURL: URL?
    private let saveToFilesButton = UIButton(type: .system)
    private var exportIsPrimary = false
    private var closing = false
    private var quickMode = true
    private let quickPanel = UIStackView()
    private let liveSummary = UILabel(), liveLatest = UILabel()
    private let quickFinish = UIButton(type: .system), quickMedia = UIButton(type: .system)
    private let liveChannels = UILabel(), liveStage = UILabel()
    private let liveModeButton = UIButton(type: .system), liveReactionButton = UIButton(type: .system)
    private let quickDetails = UIStackView()
    private let liveMarkerControls = UIStackView()
    private let quickDetailsButton = UIButton(type: .system)
    private let liveClock = UILabel()
    private let liveState = UILabel()
    private let liveCoverage = UILabel()
    private let liveSignalProgress = UIProgressView(progressViewStyle: .default)
    private let liveNext = UILabel()
    private var quickKnownButton: UIButton?
    private var quickBackButton: UIButton?
    private let liveOptionsButton = UIButton(type: .system)
    private var quickDetailControls: [UIButton] = []
    private var quickDetailsExpanded = false
    private var quickClosing = false
    private var liveWasObserving = false
    private var lastAnimatedSignalID: Int?
    private var lastSignalAnimationUptime = -100.0
    private var showedSavedMark = false
    private let sound = UISwitch()
    private let setup = UIStackView()
    private let manualOptions = UIStackView()
    private let guidePanel = UIStackView()
    private let advancedButton = UIButton(type: .system), skipButton = UIButton(type: .system)
    private let progress = UIProgressView(progressViewStyle: .default)
    private let stepTitle = UILabel(), intro = UILabel(), resultLabel = UILabel()
    private var groupControlsLocked: Bool { guidedPlan != nil || model.busy || pendingStart || finalSaving || closing || exporting }
    private var guidedRunning: Bool { !manualMode && guidedPlan != nil }

    init(model: ReturnLabModel) { self.model = model; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = TraceAppearance.canvasUI; view.tintColor = UIColor(TraceAppearance.accent)
        scroll.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(scroll)
        stack.axis = .vertical; stack.spacing = 16; stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        let title = label("车把采集", style: .title1)
        title.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 27, weight: .bold))
        let close = makeButton("保存并关闭", id: "returnLab.close", action: #selector(closePressed))
        var closeStyle = UIButton.Configuration.plain(); closeStyle.title = "保存并关闭"; closeStyle.titleLineBreakMode = .byWordWrapping; close.configuration = closeStyle
        let header = UIStackView(arrangedSubviews: [title, close])
        header.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        header.alignment = .center; header.spacing = 8
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(header)
        intro.text = "停车通电，保持手机与车辆连接。每一轮只测一种仪表画面；建议先测九号导航出画，再测音乐页。"
        intro.numberOfLines = 0; intro.font = .preferredFont(forTextStyle: .subheadline)
        intro.adjustsFontForContentSizeCategory = true; intro.textColor = .secondaryLabel
        stack.addArrangedSubview(intro)
        stepTitle.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold)); stepTitle.adjustsFontForContentSizeCategory = true
        stepTitle.numberOfLines = 0; stepTitle.accessibilityIdentifier = "returnLab.stepTitle"
        stack.addArrangedSubview(stepTitle); progress.progressTintColor = UIColor(TraceAppearance.accent); stack.addArrangedSubview(progress)
        status.numberOfLines = 0; status.font = .preferredFont(forTextStyle: .subheadline); status.adjustsFontForContentSizeCategory = true; status.accessibilityIdentifier = "returnLab.status"
        counts.font = .preferredFont(forTextStyle: .caption1); counts.numberOfLines = 0
        stack.addArrangedSubview(status)
        quickPanel.axis = .vertical; quickPanel.spacing = 12; stylePanel(quickPanel)
        liveClock.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 17, weight: .semibold))
        liveState.font = .preferredFont(forTextStyle: .headline); liveState.adjustsFontForContentSizeCategory = true
        liveState.textAlignment = .center; liveState.numberOfLines = 0
        liveState.accessibilityIdentifier = "returnLab.liveState"
        liveCoverage.font = .preferredFont(forTextStyle: .caption1); liveCoverage.adjustsFontForContentSizeCategory = true
        liveCoverage.textAlignment = .center; liveCoverage.numberOfLines = 0; liveCoverage.textColor = .secondaryLabel
        liveCoverage.accessibilityIdentifier = "returnLab.liveCoverage"
        liveClock.textAlignment = .center; liveClock.textColor = .secondaryLabel
        liveClock.adjustsFontForContentSizeCategory = true
        quickPanel.addArrangedSubview(liveClock)
        liveSummary.numberOfLines = 0
        liveSummary.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .monospacedDigitSystemFont(ofSize: 34, weight: .bold))
        liveSummary.textAlignment = .center; liveSummary.adjustsFontForContentSizeCategory = true
        liveSummary.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .monospacedDigitSystemFont(ofSize: 52, weight: .bold))
        liveSummary.accessibilityIdentifier = "returnLab.liveSummary"; quickPanel.addArrangedSubview(liveSummary)
        let countCaption = label("系统收到的输入回调", style: .caption1)
        countCaption.textColor = .secondaryLabel; countCaption.textAlignment = .center
        quickPanel.addArrangedSubview(countCaption)
        quickPanel.addArrangedSubview(liveState)
        quickPanel.addArrangedSubview(liveCoverage)
        liveLatest.numberOfLines = 0; liveLatest.font = .preferredFont(forTextStyle: .subheadline)
        liveLatest.textAlignment = .center; liveLatest.adjustsFontForContentSizeCategory = true
        liveLatest.accessibilityIdentifier = "returnLab.liveLatest"; quickPanel.addArrangedSubview(liveLatest)
        liveNext.numberOfLines = 0; liveNext.font = .preferredFont(forTextStyle: .body)
        liveNext.adjustsFontForContentSizeCategory = true; liveNext.textColor = .label
        liveNext.accessibilityIdentifier = "returnLab.liveNext"; quickPanel.addArrangedSubview(liveNext)
        let markerCaption = label("选择要测试的实体键", style: .caption1); markerCaption.textColor = .secondaryLabel
        liveMarkerControls.axis = .vertical; liveMarkerControls.spacing = 6
        liveMarkerControls.addArrangedSubview(markerCaption)
        let known = makeButton("测确认键", id: "returnLab.liveKnown", action: #selector(quickKnownPressed))
        let back = makeButton("测返回键", id: "returnLab.liveBack", action: #selector(quickBackPressed))
        quickKnownButton = known; quickBackButton = back
        let markerRow = UIStackView(arrangedSubviews: [known, back]); markerRow.spacing = 8
        markerRow.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        markerRow.distribution = .fillEqually; liveMarkerControls.addArrangedSubview(markerRow)
        quickPanel.addArrangedSubview(liveMarkerControls)
        liveStage.numberOfLines = 0; liveStage.font = .preferredFont(forTextStyle: .caption1); liveStage.adjustsFontForContentSizeCategory = true
        liveStage.accessibilityIdentifier = "returnLab.liveStage"; quickPanel.addArrangedSubview(liveStage)
        liveSignalProgress.progressTintColor = UIColor(TraceAppearance.accent)
        liveSignalProgress.accessibilityLabel = "本阶段已观察的时间（不是按键完成进度）"
        quickPanel.addArrangedSubview(liveSignalProgress)
        configure(quickDetailsButton, "采集详情", id: "returnLab.liveDetails", action: #selector(quickDetailsPressed))
        quickDetailsButton.configuration?.image = UIImage(systemName: "chevron.down")
        quickPanel.addArrangedSubview(quickDetailsButton)
        quickDetails.axis = .vertical; quickDetails.spacing = 9; quickDetails.isHidden = true
        liveChannels.numberOfLines = 0; liveChannels.font = .preferredFont(forTextStyle: .caption1)
        liveChannels.textColor = .secondaryLabel; liveChannels.adjustsFontForContentSizeCategory = true
        quickDetails.addArrangedSubview(liveChannels)
        liveModeButton.configuration = .tinted(); liveModeButton.configuration?.title = "仪表画面：不确定"
        liveModeButton.showsMenuAsPrimaryAction = true; liveModeButton.accessibilityIdentifier = "returnLab.liveDashboardMode"
        liveModeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        liveModeButton.menu = UIMenu(children: ReturnLabDashboardMode.allCases.map { entry in
            UIAction(title: entry.title) { [weak self] _ in
                guard let self, self.quickMode, !self.quickClosing, !self.exporting else { return }
                self.model.setLiveDashboardMode(entry.rawValue); self.focusQuickSurface()
            }
        }); if let index = quickPanel.arrangedSubviews.firstIndex(of: liveMarkerControls) { quickPanel.insertArrangedSubview(liveModeButton, at: index) } else { quickPanel.addArrangedSubview(liveModeButton) }
        let baseline = makeButton("标记静置", id: "returnLab.liveBaseline", action: #selector(quickBaselinePressed))
        quickDetails.addArrangedSubview(baseline)
        liveReactionButton.configuration = .tinted(); liveReactionButton.configuration?.title = "仪表反应（人工）"
        liveReactionButton.showsMenuAsPrimaryAction = true; liveReactionButton.accessibilityIdentifier = "returnLab.liveDashboardReaction"
        liveReactionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        liveReactionButton.menu = UIMenu(children: ReturnLabDashboardReaction.allCases.map { entry in
            UIAction(title: entry.title) { [weak self] _ in
                guard let self, self.quickMode, !self.quickClosing, !self.exporting else { return }
                self.model.markLiveDashboardReaction(entry.rawValue); self.focusQuickSurface()
            }
        }); if let index = quickPanel.arrangedSubviews.firstIndex(of: liveStage) { quickPanel.insertArrangedSubview(liveReactionButton, at: index + 1) } else { quickPanel.addArrangedSubview(liveReactionButton) }
        configure(quickMedia, "播放测试音", id: "returnLab.liveMedia", action: #selector(mediaPressed)); quickPanel.insertArrangedSubview(quickMedia, at: 0)
        liveOptionsButton.configuration = .tinted(); liveOptionsButton.configuration?.title = "观察与反馈设置"
        liveOptionsButton.showsMenuAsPrimaryAction = true; liveOptionsButton.accessibilityIdentifier = "returnLab.liveOptions"
        liveOptionsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        liveOptionsButton.menu = UIMenu(children: [
            UIAction(title: "切换 UIKit / 网页观察") { [weak self] _ in self?.quickWebPressed() },
            UIAction(title: "切换优先键盘命令") { [weak self] _ in self?.quickPriorityPressed() },
            UIAction(title: "开关输入震动") { [weak self] _ in self?.quickHapticPressed() },
            UIAction(title: "体验震动（软件自检）") { [weak self] _ in self?.quickHapticTestPressed() }
        ]); quickDetails.addArrangedSubview(liveOptionsButton)
        quickDetailControls = [known, back, liveModeButton, baseline, liveReactionButton, quickMedia, liveOptionsButton]
        quickPanel.addArrangedSubview(quickDetails)
        configure(quickFinish, "停止并保存", id: "returnLab.liveFinish", action: #selector(quickFinishPressed))
        quickFinish.configuration = prominent("停止并保存")
        stack.addArrangedSubview(quickPanel)
        guidePanel.axis = .vertical; guidePanel.spacing = 8
        stylePanel(guidePanel)
        let guideCaption = label("当前操作", style: .subheadline); guideCaption.textColor = .secondaryLabel
        guidePanel.addArrangedSubview(guideCaption)
        guide.numberOfLines = 0
        guide.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 20, weight: .semibold))
        guide.adjustsFontForContentSizeCategory = true; guide.accessibilityIdentifier = "returnLab.guide"
        guidePanel.addArrangedSubview(guide); stack.addArrangedSubview(guidePanel)
        setup.axis = .vertical; setup.spacing = 12; stylePanel(setup); stack.addArrangedSubview(setup)
        setup.addArrangedSubview(label("1  选择仪表画面", style: .headline))
        manualOptions.axis = .vertical; manualOptions.spacing = 12; stylePanel(manualOptions); stack.addArrangedSubview(manualOptions)
        manualOptions.addArrangedSubview(label("输入观察（手动）", style: .headline))
        surface.selectedSegmentIndex = 0; surface.accessibilityIdentifier = "returnLab.surface"
        surface.addTarget(self, action: #selector(surfaceChanged), for: .valueChanged); manualOptions.addArrangedSubview(surface)
        scope.selectedSegmentIndex = 0; scope.accessibilityIdentifier = "returnLab.scope"
        scope.setTitle("留在本页", forSegmentAt: 0); scope.setTitle("需切到九号出行", forSegmentAt: 1)
        scope.addTarget(self, action: #selector(settingsChanged), for: .valueChanged)
        key.selectedSegmentIndex = 5; key.addTarget(self, action: #selector(settingsChanged), for: .valueChanged); manualOptions.addArrangedSubview(key)
        pattern.selectedSegmentIndex = 0; pattern.addTarget(self, action: #selector(settingsChanged), for: .valueChanged); manualOptions.addArrangedSubview(pattern)
        var modeStyle = UIButton.Configuration.tinted(); modeStyle.title = "点此选择当前仪表画面"; modeStyle.titleLineBreakMode = .byWordWrapping; modeStyle.cornerStyle = .large; modeStyle.buttonSize = .large
        mode.configuration = modeStyle; mode.showsMenuAsPrimaryAction = true; mode.accessibilityIdentifier = "returnLab.dashboard"
        mode.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        let states: [(String, String, String)] = [("home", "未投屏 · 仪表主页", "notStarted"), ("music", "未投屏 · 音乐页", "notStarted"), ("menu", "未投屏 · 其他菜单", "notStarted"), ("officialProjection", "九号导航已出画", "visible"), ("ninebotPlay", "NineBotPlay 已出画", "visible"), ("home", "已退出投屏 · 仪表主页", "ended"), ("other", "其他画面 / 不确定", "unknown")]
        mode.menu = UIMenu(children: states.map { value, title, state in
            UIAction(title: title) { [weak self] _ in
                guard let self, !self.groupControlsLocked else { return }
                self.chosenDashboard = true; self.model.mode = value; self.mode.configuration?.title = title
                self.model.markProjection(state); self.render()
            }
        })
        setup.addArrangedSubview(mode)
        setup.addArrangedSubview(label("2  手机留在哪个页面？", style: .headline))
        setup.addArrangedSubview(label("仪表能持续出画时选「留在本页」；必须让九号出行保持前台时选右侧。后者需配合同次系统日志。", style: .subheadline))
        setup.addArrangedSubview(scope)
        sound.isOn = true; sound.accessibilityIdentifier = "returnLab.sound"
        sound.addTarget(self, action: #selector(settingsChanged), for: .valueChanged)
        let soundRow = UIStackView(arrangedSubviews: [label("播放轻微测试音（建议开启）", style: .subheadline), sound]); soundRow.alignment = .center; soundRow.spacing = 8
        setup.addArrangedSubview(soundRow)
        setup.addArrangedSubview(label("先暂停手机里的音乐，音量调至一半。测试中仪表画面改变，请恢复原画面；无法恢复就结束本轮，换画面再测。", style: .subheadline))
        let priorityLabel = label("UIKit 优先 Escape / ⌘[（可改变系统处理；默认关闭）", style: .footnote)
        let priorityRow = UIStackView(arrangedSubviews: [priorityLabel, priority]); priorityRow.spacing = 10
        priority.addTarget(self, action: #selector(settingsChanged), for: .valueChanged); manualOptions.addArrangedSubview(priorityRow)
        responder.model = model; responder.backgroundColor = .secondarySystemGroupedBackground; responder.layer.cornerRadius = 20
        let responderHeight = responder.heightAnchor.constraint(greaterThanOrEqualToConstant: 48); responderHeight.priority = .defaultHigh; responderHeight.isActive = true
        responder.accessibilityIdentifier = "returnLab.focusSurface"
        let hint = label("轻点恢复输入焦点", style: .subheadline); hint.textAlignment = .center; hint.translatesAutoresizingMaskIntoConstraints = false
        responder.addSubview(hint)
        NSLayoutConstraint.activate([hint.centerXAnchor.constraint(equalTo: responder.centerXAnchor), hint.centerYAnchor.constraint(equalTo: responder.centerYAnchor), hint.widthAnchor.constraint(lessThanOrEqualTo: responder.widthAnchor, constant: -20), hint.topAnchor.constraint(greaterThanOrEqualTo: responder.topAnchor, constant: 8), hint.bottomAnchor.constraint(lessThanOrEqualTo: responder.bottomAnchor, constant: -8)])
        responder.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(focusPressed)))
        stack.addArrangedSubview(responder)
        focusLabel.font = .preferredFont(forTextStyle: .footnote); focusLabel.numberOfLines = 0; stack.addArrangedSubview(focusLabel)
        manualOptions.addArrangedSubview(label("网页及声音对照", style: .headline))
        configure(resetWeb, "重新准备网页", id: "returnLab.webReset", action: #selector(resetWebPressed))
        configure(selfTest, "软件回退自检", id: "returnLab.webSelfTest", action: #selector(selfTestPressed))
        let webActions = UIStackView(arrangedSubviews: [resetWeb, selfTest]); webActions.axis = .vertical; webActions.spacing = 8; manualOptions.addArrangedSubview(webActions)
        configure(mediaButton, "启动 60 秒媒体对照", id: "returnLab.media", action: #selector(mediaPressed))
        configure(renewButton, "续时 60 秒", id: "returnLab.renew", action: #selector(renewPressed))
        let media = UIStackView(arrangedSubviews: [mediaButton, renewButton]); media.axis = .vertical; media.spacing = 8; manualOptions.addArrangedSubview(media)
        configure(startButton, "开始测试", id: "returnLab.start", action: #selector(startPressed))
        startButton.configuration = prominent("开始测试"); stack.addArrangedSubview(startButton)
        configure(confirmButton, "三次都已按完", id: "returnLab.confirm", action: #selector(confirmPressed))
        configure(cancelButton, "没按齐 / 重测", id: "returnLab.cancel", action: #selector(cancelPressed))
        confirmButton.configuration = prominent("三次都已按完")
        let confirmation = UIStackView(arrangedSubviews: [confirmButton, cancelButton]); confirmation.axis = .vertical; confirmation.spacing = 8; stack.addArrangedSubview(confirmation)
        projection.setTitle("标记投屏状态（本人观察）", for: .normal); projection.showsMenuAsPrimaryAction = true
        projection.menu = UIMenu(children: [("notStarted", "尚未开启"), ("starting", "准备去开启"), ("visible", "仪表已出画"), ("notVisible", "仪表未出画"), ("stopping", "准备去关闭"), ("ended", "已结束"), ("unknown", "状态不确定")].map { value, title in
            UIAction(title: title) { [weak self] _ in self?.model.markProjection(value); self?.projection.setTitle("投屏：" + title + "（手动）", for: .normal) }
        }); manualOptions.addArrangedSubview(projection)
        configure(skipButton, "跳过这一组", id: "returnLab.skip", action: #selector(skipPressed)); stack.addArrangedSubview(skipButton)
        resultLabel.numberOfLines = 0; resultLabel.font = .preferredFont(forTextStyle: .subheadline); resultLabel.adjustsFontForContentSizeCategory = true
        resultLabel.accessibilityIdentifier = "returnLab.result"; stack.addArrangedSubview(resultLabel)
        stack.addArrangedSubview(quickFinish)
        configure(exportButton, "分享本轮记录", id: "returnLab.export", action: #selector(exportPressed)); stack.addArrangedSubview(exportButton)
        configure(saveToFilesButton, "存储到文件", id: "returnLab.saveFile", action: #selector(saveFilePressed)); stack.addArrangedSubview(saveToFilesButton)
        configure(advancedButton, "手动诊断（可选）", id: "returnLab.advanced", action: #selector(advancedPressed))
        var advancedStyle = UIButton.Configuration.plain(); advancedStyle.title = "手动诊断（可选）"; advancedStyle.titleLineBreakMode = .byWordWrapping; advancedButton.configuration = advancedStyle
        stack.addArrangedSubview(advancedButton)
        manualOptions.addArrangedSubview(label("原始诊断详情", style: .headline))
        counts.font = .preferredFont(forTextStyle: .caption1); manualOptions.addArrangedSubview(counts)
        eventLog.font = .monospacedSystemFont(ofSize: 11, weight: .regular); eventLog.numberOfLines = 0
        eventLog.accessibilityIdentifier = "returnLab.events"; manualOptions.addArrangedSubview(eventLog)
        controls = [surface, scope, key, pattern, priority, mode, projection, sound]
        model.onUpdate = { [weak self] in self?.render() }
        model.onSceneDisconnect = { [weak self] in self?.closeAction?() }
        render()
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated); model.start(); if model.surface == .uikit { _ = responder.becomeFirstResponder() }; render()
    }
    private func label(_ text: String, style: UIFont.TextStyle) -> UILabel {
        let label = UILabel(); label.text = text; label.numberOfLines = 0; label.font = .preferredFont(forTextStyle: style); label.adjustsFontForContentSizeCategory = true; return label
    }
    private func stylePanel(_ panel: UIStackView) {
        panel.isLayoutMarginsRelativeArrangement = true
        panel.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 18, leading: 18, bottom: 18, trailing: 18)
        panel.backgroundColor = TraceAppearance.panelUI
        panel.layer.cornerRadius = 22
        panel.layer.cornerCurve = .continuous
    }
    private func prominent(_ title: String) -> UIButton.Configuration {
        var config = UIButton.Configuration.filled(); config.title = title; config.titleLineBreakMode = .byWordWrapping
        config.cornerStyle = .large; config.buttonSize = .large
        config.baseBackgroundColor = UIColor(TraceAppearance.primaryBlue); config.baseForegroundColor = .white
        return config
    }
    private func configure(_ button: UIButton, _ title: String, id: String, action: Selector) {
        var config = UIButton.Configuration.tinted(); config.title = title; config.titleLineBreakMode = .byWordWrapping
        config.cornerStyle = .large; config.buttonSize = .large; button.configuration = config
        button.accessibilityIdentifier = id; button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }
    private func makeButton(_ title: String, id: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system); configure(button, title, id: id, action: action); return button
    }
    @objc private func settingsChanged() {
        guard !groupControlsLocked else { return }
        model.key = ReturnLabKey.allCases[key.selectedSegmentIndex]
        model.pattern = ReturnLabPattern.allCases[pattern.selectedSegmentIndex]
        model.scope = ReturnLabScope.allCases[scope.selectedSegmentIndex]
        model.priority = priority.isOn && model.surface == .uikit
        _ = responder.resignFirstResponder(); if model.surface == .uikit { _ = responder.becomeFirstResponder() }; render()
    }
    @objc private func surfaceChanged() {
        guard !groupControlsLocked else { return }; pendingStart = false; requestID = UUID()
        model.surface = surface.selectedSegmentIndex == 0 ? .uikit : .webkit
        responder.isHidden = model.surface == .webkit
        if model.surface == .webkit {
            _ = responder.resignFirstResponder(); model.priority = false; priority.isOn = false; prepareWeb()
        } else { destroyWeb(); _ = responder.becomeFirstResponder() }
        render()
    }
    @objc private func focusPressed() {
        if model.surface == .uikit { _ = responder.becomeFirstResponder() }
        else { focusWeb { _ in } }; render()
    }
    private func focusQuickSurface() {
        guard quickMode, model.canObserve, !quickClosing, !exporting, !closing, presentedViewController == nil else { return }
        if model.surface == .webkit {
            if model.webReady, let web, web.window != nil, !web.isHidden { focusWeb { _ in } }
        } else if responder.window != nil, !responder.isHidden {
            if !responder.isFirstResponder { _ = responder.becomeFirstResponder() }
            model.focusChanged(responder.isFirstResponder)
        }
    }
    @objc private func quickDetailsPressed() {
        guard quickMode, !quickClosing, !exporting, !closing else { return }
        quickDetailsExpanded.toggle(); render(); focusQuickSurface()
    }
    @objc private func quickBaselinePressed() { model.markFreeAction("baseline"); focusQuickSurface() }
    @objc private func quickKnownPressed() { model.markFreeAction("knownKey"); focusQuickSurface() }
    @objc private func quickBackPressed() { model.markFreeAction("physicalBack"); focusQuickSurface() }
    @objc private func quickWebPressed() {
        guard quickMode, model.canObserve, !quickClosing, !exporting else { return }
        model.markFreeAction("observationChange")
        if model.surface == .uikit {
            model.surface = .webkit; model.priority = false; priority.isOn = false
            _ = responder.resignFirstResponder(); prepareWeb()
        } else { destroyWeb(); model.surface = .uikit; responder.isHidden = false; _ = responder.becomeFirstResponder() }
        model.record(channel: "context", phase: "mode", code: "liveSurface", source: .context, details: ["surface": model.surface.rawValue])
        model.save(); render()
    }
    @objc private func quickPriorityPressed() {
        guard quickMode, model.canObserve, model.surface == .uikit, !quickClosing, !exporting else { return }
        model.markFreeAction("observationChange")
        model.priority.toggle(); priority.isOn = model.priority
        _ = responder.resignFirstResponder(); _ = responder.becomeFirstResponder()
        model.record(channel: "context", phase: "mode", code: "livePriority", source: .context, details: ["enabled": String(model.priority)])
        model.save(); render()
    }
    @objc private func quickHapticPressed() {
        guard quickMode, model.canObserve, !quickClosing, !exporting else { return }
        model.hapticsEnabled.toggle(); render()
    }
    @objc private func quickHapticTestPressed() {
        guard quickMode, !quickClosing, !exporting else { return }; model.testFeedback()
    }
    @objc private func quickFinishPressed() {
        guard quickMode, !quickClosing, !closing, !exporting, !model.finalWritePending else { return }
        quickDetailsExpanded = false; quickClosing = true; render()
        model.finish { [weak self] success in
            guard let self else { return }
            self.quickClosing = false; self.render()
            if success { TraceUXFeedback.saved() } else { TraceUXFeedback.issue() }
        }
    }
    @objc private func advancedPressed() {
        guard !groupControlsLocked, model.report.status == "recording" else { return }
        if quickMode {
            model.markFreeAction("observationChange"); quickMode = false; model.freeCapture = false
            advancedButton.configuration?.title = "手动诊断（可选）"
            destroyWeb(); model.surface = .uikit; model.priority = false; priority.isOn = false
            surface.selectedSegmentIndex = 0; responder.isHidden = false; _ = responder.becomeFirstResponder()
            model.record(channel: "manual", phase: "mode", code: "advancedGuide", source: .manual)
            model.save(); render(); return
        }
        manualMode.toggle(); advancedButton.configuration?.title = manualMode ? "返回自动引导" : "手动诊断（可选）"
        if !manualMode {
            model.priority = false; priority.isOn = false; model.surface = .uikit; surface.selectedSegmentIndex = 0
            destroyWeb(); responder.isHidden = false; _ = responder.becomeFirstResponder()
        }
        render()
    }
    @objc private func startPressed() {
        guard !model.busy, !pendingStart, !finalSaving, !closing, !exporting, model.report.status == "recording", !model.saveFailed else { return }
        if !manualMode {
            guard chosenDashboard else { return }
            if guidedPlan == nil {
                guidedPlan = ReturnLabGuidePlan(scope: model.scope)
                model.record(channel: "manual", phase: "start", code: "guidedPlan", source: .manual,
                             details: ["scope": model.scope.rawValue, "steps": String(guidedPlan?.steps.count ?? 0), "dashboard": model.mode])
            }
            guard let step = guidedPlan?.current, guidedPlan?.pendingGroup == nil else { return }
            model.key = step.key; model.pattern = step.pattern; model.surface = step.surface
            model.priority = false; priority.isOn = false
            surface.selectedSegmentIndex = step.surface == .uikit ? 0 : 1
            key.selectedSegmentIndex = ReturnLabKey.allCases.firstIndex(of: step.key) ?? 5
            pattern.selectedSegmentIndex = ReturnLabPattern.allCases.firstIndex(of: step.pattern) ?? 0
            responder.isHidden = step.surface == .webkit || model.scope == .externalTimeline
            if step.surface == .uikit { destroyWeb() }
        }
        if model.surface == .webkit && model.scope == .foregroundWindow {
            // Reset history before each real group. First guided web group also
            // runs a segregated software self-test on a disposable document.
            pendingStart = true; requestID = UUID(); prepareWeb()
        } else {
            if model.surface == .uikit && model.scope == .foregroundWindow { _ = responder.becomeFirstResponder() }
            beginPreparedGroup()
        }
        render()
    }
    private func beginPreparedGroup() {
        guard !closing, !finalSaving, !disposing, !model.busy, model.canObserve else { return }
        if guidedRunning { model.prepareGuidedMedia(allowed: sound.isOn) }
        let began = model.beginGroup(guided: guidedRunning)
        if began, guidedRunning, let group = model.activeGroup {
            if guidedPlan?.bind(group) != true { _ = model.confirm(false) }
        }
        render()
        if began, model.activeGroup != nil, !guidePanel.isHidden {
            view.layoutIfNeeded()
            scroll.scrollRectToVisible(guidePanel.convert(guidePanel.bounds, to: scroll), animated: false)
        }
    }
    @objc private func confirmPressed() {
        guard let group = model.activeGroup, model.confirm(true) else { return }
        if guidedRunning, let confirmed = model.report.groups.first(where: { $0.id == group.id }) {
            _ = guidedPlan?.accept(confirmed)
            finishGuidedIfDone()
        }
        render()
    }
    @objc private func cancelPressed() {
        pendingStart = false; requestID = UUID(); automaticWebCheck = false
        if model.busy { _ = model.confirm(false) }
        if let pending = guidedPlan?.pendingGroup, let group = model.report.groups.first(where: { $0.id == pending }) { guidedPlan?.abandon(group) }
        if model.surface == .webkit { destroyWeb() }
        render()
    }
    @objc private func skipPressed() {
        guard guidedRunning, !model.busy, !pendingStart, !finalSaving, !exporting, !closing, let step = guidedPlan?.current else { return }
        guard guidedPlan?.skip() == true else { return }
        model.record(channel: "manual", phase: "skipped", code: "guidedStep", source: .manual,
                     details: ["key": step.key.rawValue, "surface": step.surface.rawValue, "pattern": step.pattern.rawValue])
        model.save(); finishGuidedIfDone(); render()
    }
    private func finishGuidedIfDone() {
        guard guidedPlan?.done == true, !finalSaving else { return }
        finalSaving = true
        model.record(channel: "manual", phase: "finished", code: "guidedPlan", source: .manual,
                     details: ["confirmed": String(guidedPlan?.completed ?? 0), "skipped": String(guidedPlan?.skipped ?? 0)])
        model.finish { [weak self] _ in self?.finalSaving = false; self?.render() }
    }
    @objc private func mediaPressed() {
        if quickMode { model.markFreeAction("observationChange") }
        model.toggleMedia(); if quickMode { focusQuickSurface() } else if model.surface == .uikit { _ = responder.becomeFirstResponder() }
    }
    @objc private func renewPressed() { model.renewMedia() }
    @objc private func resetWebPressed() { guard !model.busy else { return }; pendingStart = false; prepareWeb(); render() }
    @objc private func selfTestPressed() {
        guard !model.busy, !pendingStart, model.webReady, let web else { return }
        model.webSelfTest = true
        model.record(channel: "webkit", phase: "selfTest", code: "softwareBack", source: .softwareSelfTest)
        let token = webToken
        web.evaluateJavaScript("window.returnLab.softwareBack()") { [weak self] _, error in
            guard let self, token == self.webToken, web === self.web else { return }
            if error != nil { self.model.failWeb("softwareSelfTestFailed") }; self.render()
        }
        render()
    }
    @objc private func exportPressed() { beginExport(saveToFiles: false) }
    @objc private func saveFilePressed() { beginExport(saveToFiles: true) }
    private func beginExport(saveToFiles: Bool) {
        guard !model.busy, !pendingStart, !finalSaving, !exporting, !closing, !quickClosing, !model.finalWritePending else { return }
        exporting = true; model.noteExport("正在准备分享文件…"); render()
        model.export { [weak self] url in
            guard let self else { if let url { ReturnLabStore.removeExport(url) }; return }
            guard let url else {
                self.exporting = false; self.model.noteExport("未能生成分享文件。检查空间后重试；已有记录可从记录页查看。")
                TraceUXFeedback.issue(); self.render(); return
            }
            guard !self.disposing, self.view.window != nil, self.presentedViewController == nil,
                  UIApplication.shared.applicationState == .active else {
                ReturnLabStore.removeExport(url); self.exporting = false
                self.model.noteExport("分享窗口未打开。请返回本页后重试，已保存记录仍在本机。"); self.render(); return
            }
            if saveToFiles {
                let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
                self.pickerExportURL = url
                picker.delegate = self
                picker.presentationController?.delegate = self
                self.present(picker, animated: true) { [weak self, weak picker] in picker?.presentationController?.delegate = self }
                return
            }
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            activity.popoverPresentationController?.sourceView = self.exportButton
            activity.popoverPresentationController?.sourceRect = self.exportButton.bounds
            activity.completionWithItemsHandler = { [weak self] _, completed, _, error in
                ReturnLabStore.removeExport(url)
                let message = error != nil ? "分享未完成，可重新分享或从记录页生成证据包。" : completed ? "系统分享操作已完成。原记录仍保留。" : "已取消分享，可再次尝试。"
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.exporting = false; self.model.noteExport(message)
                    if error != nil { TraceUXFeedback.issue() }
                    self.render()
                }
            }
            self.present(activity, animated: true)
        }
    }
    private func finishPickerExport(_ message: String) {
        guard let url = pickerExportURL else { return }
        pickerExportURL = nil; ReturnLabStore.removeExport(url)
        exporting = false; model.noteExport(message); render()
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let valid = urls.count == 1 && urls.first?.pathExtension.lowercased() == "json"
        finishPickerExport(valid ? "系统已返回存储结果，请在文件 App 核对。原记录仍保留。" : "系统未返回预期文件，可再次存储；原记录仍保留。")
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finishPickerExport("已取消存储，原记录仍保留。")
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController is UIDocumentPickerViewController { finishPickerExport("已关闭存储窗口，原记录仍保留。") }
    }
    @objc private func closePressed() {
        guard !closing, !quickClosing, !finalSaving, !model.finalWritePending, !exporting else { return }
        if model.busy || pendingStart {
            let alert = UIAlertController(title: "结束本轮？", message: "尚未完成的测试会标记为中断，已记录的数据仍会保存。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "继续测试", style: .cancel))
            alert.addAction(UIAlertAction(title: "保存并结束", style: .destructive) { [weak self] _ in self?.closeNow() })
            present(alert, animated: true); return
        }
        closeNow()
    }
    private func closeNow() {
        guard !closing, !finalSaving, !model.finalWritePending, !exporting else { return }
        closing = true; pendingStart = false; automaticWebCheck = false; requestID = UUID()
        model.finish { [weak self] success in
            guard let self else { return }; self.closing = false
            if success { self.closeAction?() } else { self.render() }
        }
    }
    private func render() {
        guard isViewLoaded, !disposing else { return }
        if pendingStart && !model.canObserve { pendingStart = false; automaticWebCheck = false; requestID = UUID() }
        if let pending = guidedPlan?.pendingGroup, let group = model.report.groups.first(where: { $0.id == pending }) {
            guidedPlan?.abandon(group)
        }
        let running = model.busy || pendingStart
        let recording = model.report.status == "recording"
        let blocked = running || finalSaving || model.finalWritePending || exporting || closing || quickClosing
        let done = guidedPlan?.done == true || !recording
        status.text = model.saveFailed ? "保存失败，请检查空间后重试导出或关闭。" : ((finalSaving || model.finalWritePending) ? "正在保存本轮记录…" : model.notice)
        status.textColor = model.saveFailed ? .systemRed : .secondaryLabel
        counts.text = "已记录 \(model.report.totalEvents) 条；保留 \(model.report.events.count) 条；丢弃 \(model.report.droppedEvents) 条"
        // The live and timed renderers must not alternately hide the first responder.
        // Hiding it resigns input focus, even if it is immediately shown again.
        if !quickMode {
        setup.isHidden = guidedPlan != nil || !recording
        intro.isHidden = guidedPlan != nil || manualMode || !recording
        manualOptions.isHidden = !manualMode || !recording
        advancedButton.isHidden = guidedPlan != nil || !recording
        advancedButton.isEnabled = !blocked
        for control in controls { control.isEnabled = !blocked && recording && (manualMode || guidedPlan == nil) }
        priority.isEnabled = manualMode && !blocked && model.surface == .uikit && recording
        progress.isHidden = manualMode || guidedPlan == nil
        if let plan = guidedPlan { let value = Float(plan.index) / Float(plan.steps.count); if progress.progress != value { progress.setProgress(value, animated: true) } }
        stepTitle.text = done ? "本轮测试结束" : (guidedPlan.flatMap { plan in plan.current.map { "第 \(plan.index + 1) / \(plan.steps.count) 组 · \($0.title)" } } ?? (manualMode ? "手动诊断" : "开始前的准备"))
        startButton.isHidden = done || running
        startButton.isEnabled = !blocked && !model.saveFailed && recording && (manualMode || chosenDashboard) && model.canObserve
        startButton.configuration?.title = guidedPlan == nil ? (manualMode ? "开始三次按键" : "开始测试") : "开始本组"
        confirmButton.isHidden = model.activeGroup?.canConfirm != true
        confirmButton.isEnabled = model.activeGroup?.canConfirm == true && !closing
        cancelButton.isHidden = !running; cancelButton.isEnabled = running && !closing
        skipButton.isHidden = !guidedRunning || done || running; skipButton.isEnabled = !blocked
        exportButton.isHidden = running || (model.report.groups.isEmpty && recording && !model.saveFailed)
        exportButton.isEnabled = !blocked
        // Keep one prominent next action while running the guide; export takes
        // priority only when the session ends. Avoid repeated configuration churn.
        let exportTitle = done ? "导出本轮全部记录" : "先导出已有记录"
        if exportButton.configuration?.title != exportTitle || exportIsPrimary != done {
            exportIsPrimary = done
            if done { exportButton.configuration = prominent(exportTitle) }
            else {
                var style = UIButton.Configuration.tinted(); style.title = exportTitle; style.titleLineBreakMode = .byWordWrapping
                style.cornerStyle = .large; style.buttonSize = .large; exportButton.configuration = style
            }
        }
        mediaButton.isEnabled = manualMode && !blocked && model.canObserve; renewButton.isEnabled = mediaButton.isEnabled && model.mediaActive
        mediaButton.configuration?.title = model.mediaActive ? "停止测试音（\(Int(model.mediaRemaining)) 秒）" : "播放测试音（60 秒）"
        resetWeb.isHidden = model.surface != .webkit; selfTest.isHidden = model.surface != .webkit
        resetWeb.isEnabled = manualMode && !blocked && recording
        selfTest.isEnabled = resetWeb.isEnabled && model.webReady && !model.webSelfTest && model.canObserve
        responder.isHidden = done || model.scope == .externalTimeline || model.surface == .webkit || (!manualMode && guidedPlan == nil)
        web?.isHidden = done || model.scope == .externalTimeline || model.surface != .webkit
        focusLabel.isHidden = done || model.scope == .externalTimeline || (!manualMode && guidedPlan == nil)
        focusLabel.text = model.ready ? "可以开始按键" : "请轻点上方区域，准备好后继续。"
        resultLabel.isHidden = !done
        if done {
            let n = model.report.groups.filter { $0.status == "confirmed" }.count
            let skipped = guidedPlan?.skipped ?? 0
            let saved = (finalSaving || model.finalWritePending) ? "正在保存，请稍候。" : model.saveFailed ? "保存尚未成功，请重试导出或关闭。" : "记录已保存在手机中。"
            let hits = model.report.backCandidateWindowCount
            let incomplete = model.report.droppedEvents > 0 || model.report.droppedCoverage > 0 || model.report.clockDiscontinuities > 0
            let evidence = model.scope == .externalTimeline ? "本轮只记录外部操作时间，需结合系统日志。" : hits > 0 ? "观察到 \(hits) 个返回相关候选时段，尚需核实来源。" : "暂未观察到符合条件的返回相关回调；不代表车把没有发送。"
            resultLabel.text = "已确认完成 \(n) 组，跳过 \(skipped) 组。\n\(saved)\n\(evidence)" + (incomplete ? "\n部分记录或时钟存在缺口，请保留原件供分析。" : "") + "\n请导出记录；如尚未测投屏，可在仪表出画后另开一轮。"
        }
        guide.textColor = .label
        if let group = model.activeGroup {
            let now = ProcessInfo.processInfo.systemUptime
            let name = group.key == .enter ? "确认键" : group.key == .escape ? "返回键" : ([ReturnLabKey.up:"上键", .down:"下键", .left:"左键", .right:"右键"][group.key] ?? "指定按键")
            let action = group.pressPattern == .hold ? "长按「\(name)」2秒后松开" : group.pressPattern == .double ? "快速按两次「\(name)」并松开" : "按一下「\(name)」后松开"
            if group.status == "awaitingConfirmation" { guide.text = "三次提示结束。请点下方「三次都已按完」；没按齐就重测。" }
            else if group.scope == .externalTimeline {
                let format = DateFormatter(); format.dateFormat = "HH:mm:ss"
                guide.text = "\(action) · 共三次\n请截图下面时间，再切换到九号出行；完成后回来确认。外部时段只记录计划，不代表已收到按键。\n" + group.windows.map { "\($0.attempt)：\(format.string(from: Date(timeIntervalSince1970: $0.startEpoch))) – \(format.string(from: Date(timeIntervalSince1970: $0.endEpoch)))" }.joined(separator: "\n")
            } else if let window = group.windows.first(where: { now < $0.endUptime }) {
                guide.text = now < window.startUptime ? "第 \(window.attempt) 次 · 先等待 \(max(1, Int(ceil(window.startUptime - now)))) 秒" : "第 \(window.attempt) 次 · 现在\(action)\n剩余 \(max(1, Int(ceil(window.endUptime - now)))) 秒"
                guide.textColor = .label
            }
        } else {
            guide.textColor = .label
            guide.text = pendingStart ? (model.webReady ? "请轻点下方观察页面，准备好后自动开始。" : "正在准备补充观察，请稍等…") : (done ? "" : (guidedPlan == nil ? "" : "请确认仪表仍是本轮选定的画面，然后开始下一组。"))
        }
        guidePanel.isHidden = guide.text?.isEmpty != false
        eventLog.text = model.report.events.suffix(10).map { "#\($0.id) \($0.channel) · \($0.phase) · \($0.code) [\($0.source.rawValue)]" }.joined(separator: "\n")
        }
        quickPanel.isHidden = !quickMode
        if quickMode {
            let signals = model.report.liveEvents
            let direct = signals.filter { $0.liveKind == .input }
            let indirect = signals.filter { $0.liveKind == .indirect }
            let nav = signals.filter { $0.liveKind == .navigation }
            let availability = model.liveDevices
            let observing = recording && model.canObserve
            let liveEnabled = observing && !blocked && !model.saveFailed
            let state = !recording ? (model.finalWritePending ? "正在保存" : model.saveFailed ? "保存失败，可重试" : "已停止 · 已保存") : observing ? "前台观察中" : "前台输入已暂停"
            let deviceState = model.liveInputAvailable ? "手柄 \(availability["controllers"] ?? "?") · 键盘 \(availability["keyboards"] ?? "?") · 鼠标 \(availability["mice"] ?? "?")" : "公开设备监听不可用或暂停"
            let now = ProcessInfo.processInfo.systemUptime
            let recent = direct.contains { now >= $0.uptime && now - $0.uptime <= 2 && $0.liveFeedbackEligible }
            let elapsed = max(0, Int(now - model.report.clockAnchor.uptime))
            let endTime = model.report.coverage.map(\.endUptime).max() ?? now
            let displayedTime = recording ? elapsed : max(0, Int(endTime - model.report.clockAnchor.uptime))
            liveClock.text = String(format: "%02d:%02d", displayedTime / 60, displayedTime % 60)
            liveSummary.text = String(direct.count)
            liveState.text = state
            liveState.textColor = model.saveFailed ? .systemRed : model.finalWritePending ? .secondaryLabel : !recording ? .systemGreen : !observing ? .systemOrange : recent ? UIColor(TraceAppearance.accent) : .label
            let covered = model.report.coverage.filter(\.active).reduce(0.0) { $0 + max(0, $1.endUptime - $1.startUptime) }
            // Only closed coverage spans are counted here; current open interval is not fabricated.
            liveCoverage.text = "已登记前台覆盖 \(Int(covered)) 秒 · \(observing ? (model.ready ? "输入焦点就绪" : "焦点待恢复") : "未实时观察")"
            if model.report.droppedEvents > 0 { liveCoverage.text = (liveCoverage.text ?? "") + " · 有遗漏" }
            liveSummary.accessibilityLabel = "\(state) · 直接输入回调：\(direct.count)"
            liveSummary.textColor = .label
            let latest = direct.max { $0.uptime < $1.uptime }
            liveLatest.text = latest.map { "最近：\($0.code) · \($0.phase)" } ?? "尚未收到公开输入"
            if observing, let latest, now - latest.uptime >= 2 { liveLatest.text = (liveLatest.text ?? "") + " · \(Int(max(0, now - latest.uptime))) 秒前" }
            if observing && direct.isEmpty && !indirect.isEmpty { liveLatest.text = "收到 \(indirect.count) 次间接变化 · 尚无直接输入" }
            if observing && direct.isEmpty && indirect.isEmpty && !nav.isEmpty { liveLatest.text = "收到 \(nav.count) 次导航候选 · 尚无直接输入" }
            liveLatest.textColor = recent ? UIColor(TraceAppearance.accent) : .secondaryLabel
            if observing, let event = direct.last(where: { $0.liveFeedbackEligible }), event.id != lastAnimatedSignalID {
                lastAnimatedSignalID = event.id
                if recent && now - lastSignalAnimationUptime >= 0.75 && !UIAccessibility.isReduceMotionEnabled {
                    lastSignalAnimationUptime = now
                    liveSummary.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                    UIView.animate(withDuration: 0.24, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { self.liveSummary.transform = .identity }
                }
            }
            if !recording && !model.finalWritePending && !model.saveFailed {
                liveState.text = "✓ 本机记录已保存"
                if !showedSavedMark {
                    showedSavedMark = true
                    if !UIAccessibility.isReduceMotionEnabled { liveState.alpha = 0.35; UIView.animate(withDuration: 0.25) { self.liveState.alpha = 1 } }
                }
            }
            let loss = model.report.droppedEvents > 0 ? "\n部分事件丢失：\(model.report.droppedEvents)" : ""
            let mediaStatus = !observing ? "暂停" : model.mediaActive ? "测试音运行" : model.mediaObservationAvailable ? "观察可用" : "不可用"
            let markers: [String: String] = ["baseline":"静置", "knownKey":"已知键", "physicalBack":"返回键"]
            let currentMarker = model.currentLiveMarker
            let stageHits = currentMarker.map { model.report.liveEventsSinceMarker($0).filter { $0.liveFeedbackEligible }.count } ?? 0
            if recording, let marker = currentMarker, let stage = markers[marker.code] {
                let hits = stageHits
                let seconds = max(0, Int(now - marker.uptime))
                let result = !observing ? "已暂停" : hits > 0 ? "\(hits) 个回调候选" : seconds >= 5 ? "尚无回调 · 检查连接" : "等待输入"
                liveStage.text = "\(stage) · \(result)（非实体确认）"
                liveStage.textColor = hits > 0 && observing ? UIColor(TraceAppearance.accent) : .secondaryLabel
                liveStage.isHidden = false
            } else { liveStage.text = nil; liveStage.isHidden = true }
            let stageCode = currentMarker?.code ?? ""
            let stageSeconds = currentMarker.map { max(0, Int(now - $0.uptime)) } ?? 0
            let timedHint = recording && observing && ["knownKey", "physicalBack"].contains(stageCode) && stageHits == 0
            liveSignalProgress.isHidden = !timedHint
            if timedHint { liveSignalProgress.setProgress(Float(min(5, stageSeconds)) / 5, animated: false) }
            let prompt: String
            if model.saveFailed { prompt = "保存未完成。重试保存，或导出当前记录。" }
            else if model.finalWritePending { prompt = "正在保存，请勿关闭。" }
            else if !recording { prompt = direct.isEmpty ? "记录已保存。关闭本页，回任务清单继续；需要时导入同轮系统蓝牙日志。" : "记录已保存。关闭本页继续下一项；最后到「记录」统一导出。" }
            else if !observing { prompt = "输入观察已暂停。回到此页后重新标记。" }
            else if !model.ready { prompt = "轻点下方观察区恢复输入焦点。" }
            else if stageCode == "knownKey" { prompt = stageHits > 0 ? "收到回调候选。点「测返回键」，再实际按车把返回键。" : stageSeconds >= 5 ? "尚无直接回调。检查连接与焦点；仍无回调可继续测返回键并保存。" : "现在按车把确认键，重复三次，每次松开。" }
            else if stageCode == "physicalBack" { prompt = stageHits > 0 ? "收到回调候选。记录仪表实际反应，再停止保存。" : stageSeconds >= 5 ? "未收到直接回调。记录仪表是否返回，再停止保存；零回调也有对照价值。" : "现在按实体返回键，重复三次，每次松开。" }
            else if stageCode == "baseline" { prompt = "保持不操作，完成后测确认键。" }
            else { prompt = "先暂停其他音乐，播放测试音；点「测确认键」后按实体确认键三次。" }
            liveNext.text = prompt
            let waitingTooLong = stageSeconds >= 5 && stageHits == 0 && ["knownKey", "physicalBack"].contains(stageCode)
            let needsAttention = recording && (!observing || !model.ready || waitingTooLong)
            liveNext.textColor = model.saveFailed ? .systemRed : (needsAttention ? .systemOrange : .label)
            liveModeButton.isHidden = !recording
            liveReactionButton.isHidden = !recording || !["knownKey", "physicalBack"].contains(stageCode)
            if let known = quickKnownButton, let back = quickBackButton {
                known.configuration?.baseBackgroundColor = stageCode == "knownKey" ? UIColor.systemBlue.withAlphaComponent(0.2) : nil
                back.configuration?.baseBackgroundColor = stageCode == "physicalBack" || stageCode == "knownKey" && stageHits > 0 ? UIColor.systemBlue.withAlphaComponent(0.2) : nil
            }
            liveChannels.text = "\(deviceState)\n绑定 \(availability["boundButtons"] ?? "?") · 占用 \(availability["blockedButtons"] ?? "?")\n间接变化 \(indirect.count) · 导航候选 \(nav.count)\n媒体：\(mediaStatus) · 震动：\(model.hapticsEnabled ? "开" : "关")\n观察：\(model.surface == .webkit ? "网页" : "UIKit") · 优先命令 \(model.priority ? "开" : "关")\n回调来源未确认；经典 HID 原件需 Mac / 系统日志。" + loss
            liveMarkerControls.isHidden = !recording
            quickDetails.isHidden = !quickDetailsExpanded
            quickDetailsButton.configuration?.title = quickDetailsExpanded ? "收起详情" : "采集详情"
            quickDetailsButton.configuration?.image = UIImage(systemName: quickDetailsExpanded ? "chevron.up" : "chevron.down")
            // Critical save/coverage status is never hidden in the details panel.
            status.text = model.saveFailed ? "保存失败 · 请重试" : model.finalWritePending ? "正在保存…" : recording && !observing ? "前台采集已暂停" : model.report.droppedEvents > 0 ? "有事件丢失 · 查看详情" : model.notice
            setup.isHidden = true; intro.isHidden = true; manualOptions.isHidden = true; progress.isHidden = true; stepTitle.isHidden = true
            guidePanel.isHidden = true; startButton.isHidden = true; confirmButton.isHidden = true; cancelButton.isHidden = true; skipButton.isHidden = true; resultLabel.isHidden = true
            let hideResponder = !recording || model.surface == .webkit
            if responder.isHidden != hideResponder { responder.isHidden = hideResponder }
            if let web {
                let hideWeb = !recording || model.surface != .webkit
                if web.isHidden != hideWeb { web.isHidden = hideWeb }
            }
            focusLabel.isHidden = !recording
            if observing && model.surface == .uikit { model.focusChanged(responder.isFirstResponder) }
            let restoreFocus = observing && !liveWasObserving
            liveWasObserving = observing
            if restoreFocus {
                DispatchQueue.main.async { [weak self] in self?.focusQuickSurface() }
            }
            focusLabel.text = model.ready ? "输入观察已就绪" : model.surface == .webkit ? "请轻点网页观察区" : "请轻点观察区恢复焦点"
            focusLabel.textColor = model.ready ? .secondaryLabel : .systemOrange
            advancedButton.isHidden = !recording || !quickDetailsExpanded; advancedButton.isEnabled = liveEnabled
            advancedButton.configuration?.title = "高级定时实验（可选）"
            exportButton.isHidden = recording && !model.saveFailed; exportButton.isEnabled = !blocked
            let liveExportTitle = exporting ? "正在准备分享…" : recording ? "导出当前记录" : "分享记录"
            if exportButton.configuration?.title != liveExportTitle { exportButton.configuration = prominent(liveExportTitle) }
            quickFinish.isHidden = !recording && !model.saveFailed
            quickFinish.isEnabled = !quickClosing && !model.finalWritePending && !exporting && !closing
            quickFinish.configuration?.title = model.saveFailed ? "重试保存" : "停止并保存"
            for button in quickDetailControls { button.isEnabled = liveEnabled }
            quickDetailsButton.isEnabled = !quickClosing && !exporting && !closing
            let modeName = (ReturnLabDashboardMode(rawValue: model.liveDashboardMode) ?? .unknown).title
            let reactionName = (ReturnLabDashboardReaction(rawValue: model.liveDashboardReaction) ?? .unknown).title
            liveModeButton.configuration?.title = "仪表画面：\(modeName)"
            liveReactionButton.configuration?.title = "仪表反应（人工）：\(reactionName)"
            liveReactionButton.isEnabled = liveEnabled && (model.currentLiveMarker.map { ["knownKey", "physicalBack"].contains($0.code) } ?? false)
            quickMedia.isHidden = !recording
            quickMedia.configuration?.title = model.mediaActive ? "停止测试音（\(Int(model.mediaRemaining)) 秒）" : "播放测试音（先暂停其他音乐）"
        } else { liveWasObserving = false; quickFinish.isHidden = true; stepTitle.isHidden = false }
        saveToFilesButton.isHidden = exportButton.isHidden
        saveToFilesButton.isEnabled = exportButton.isEnabled
    }
    private func prepareWeb() {
        guard !model.busy else { return }
        destroyWeb(); webToken = UUID().uuidString; model.webReady = false; model.webFocused = false; model.webSelfTest = false
        guard let url = Bundle.main.url(forResource: "ReturnKeyLab", withExtension: "html") else { pendingStart = false; model.failWeb("missingBundledPage"); return }
        htmlURL = url
        let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = .nonPersistent()
        let content = WKUserContentController()
        content.add(ReturnLabWeakScriptHandler(self), name: "returnLab")
        content.addUserScript(WKUserScript(source: "window.__returnLabToken='\(webToken)';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController = content
        let page = WKWebView(frame: .zero, configuration: configuration)
        page.navigationDelegate = self; page.allowsBackForwardNavigationGestures = false
        page.scrollView.isScrollEnabled = false
        page.accessibilityIdentifier = "returnLab.webView"; page.layer.cornerRadius = 12; page.clipsToBounds = true
        page.heightAnchor.constraint(equalToConstant: 176).isActive = true
        if let index = stack.arrangedSubviews.firstIndex(of: focusLabel) { stack.insertArrangedSubview(page, at: index) }
        else { stack.addArrangedSubview(page) }
        web = page
        model.record(channel: "webkit", phase: "setup", code: "prepareLocalHistory", source: .softwareSelfTest)
        page.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        let token = webToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, token == self.webToken, !self.model.webReady, !self.disposing else { return }
            self.pendingStart = false; self.model.failWeb("webReadyTimeout")
        }
    }
    private func focusWeb(completion: @escaping (Bool) -> Void) {
        guard let web, model.canObserve else { completion(false); return }
        _ = web.becomeFirstResponder()
        let token = webToken
        web.evaluateJavaScript("window.returnLab.focus(); document.hasFocus()") { [weak self] value, error in
            guard let self, token == self.webToken else { completion(false); return }
            self.model.webFocusChanged(error == nil && (value as? Bool == true))
            completion(self.model.webFocused); self.render()
        }
    }
    func receive(_ message: WKScriptMessage) {
        guard !disposing, let currentWeb = web, message.webView === currentWeb, message.frameInfo.isMainFrame, message.name == "returnLab",
              let body = message.body as? [String: Any], body.count <= 10,
              body["token"] as? String == webToken, let kind = body["kind"] as? String else { return }
        let allowed = Set(["ready", "focus", "blur", "visibility", "keydown", "keyup", "mousedown", "mouseup", "auxclick",
                           "pointerdown", "pointerup", "pointercancel", "pointermove", "popstate", "hashchange",
                           "selfTestUnavailable", "selfTestStarted", "selfTestTimeout", "historyUnavailable", "historyExhausted"])
        guard allowed.contains(kind) else { return }
        let raw = body["details"] as? [String: Any] ?? [:]
        var details: [String: String] = [:]
        for field in ["key", "repeat", "alt", "ctrl", "meta", "shift", "button", "buttons", "pointerType", "detail", "step", "historyLength", "historyReady", "focused", "visible", "auxiliaryEventAPI", "pointerEventAPI"] {
            if let value = raw[field] as? String { details[field] = String(value.prefix(40)) }
            else if let value = raw[field] as? NSNumber { details[field] = value.stringValue }
        }
        let trusted = (body["trusted"] as? Bool) == true
        details["isTrusted"] = trusted ? "true" : "false"
        var source: ReturnLabSource = model.webSelfTest ? .softwareSelfTest : .context
        if ["keydown", "keyup", "mousedown", "mouseup", "auxclick", "pointerdown", "pointerup", "pointercancel", "pointermove"].contains(kind), !model.webSelfTest {
            source = trusted ? .observedInput : .synthetic
            if kind == "pointermove" || details["pointerType"] == "touch" || (details["pointerType"] == "unknown" && (Int(details["button"] ?? "-1") ?? -1) < 3) { source = .context }
        }
        if body["source"] as? String == "softwareSelfTest" { source = .softwareSelfTest }
        let code = details["key"] ?? (details["button"].map { "mouse.button." + $0 } ?? kind)
        let native = (body["eventEpochMilliseconds"] as? NSNumber)?.doubleValue
        let arrival = Date().timeIntervalSince1970
        var uptime: Double?
        if let native, native.isFinite, arrival - native / 1000 >= -0.5, arrival - native / 1000 <= 30 {
            uptime = model.report.clockAnchor.uptime + native / 1000 - model.report.clockAnchor.epochSeconds
            details["timeBasis"] = "DOMEventEpochCalibrated"
            details["nativeClock"] = "epochMilliseconds"
        } else {
            details["timeBasis"] = "callbackArrival"
            if source == .observedInput { source = .context }
        }
        if let performance = body["performanceMilliseconds"] as? NSNumber { details["performanceMilliseconds"] = performance.stringValue }
        if !model.canObserve, source == .observedInput {
            // Late delivery is retained, but cannot extend foreground coverage.
            details["deliveryAfterInactive"] = "true"
            let observedBefore = uptime.map { model.observedForeground(at: $0) } ?? false
            if !observedBefore { source = .context }
        }
        model.record(channel: "webkit", phase: kind, code: code, source: source, uptime: uptime, native: native, details: details)
        if kind == "ready" {
            model.webReady = (raw["historyReady"] as? Bool) == true && (raw["step"] as? Int ?? 0) == 16
            model.webFocusChanged((raw["focused"] as? Bool) == true)
            if quickMode && model.webReady && model.canObserve { focusWeb { _ in } }
            if pendingStart && model.webReady && guidedRunning && !webCheckAttempted {
                webCheckAttempted = true; automaticWebCheck = true; model.webSelfTest = true
                model.record(channel: "webkit", phase: "selfTest", code: "automaticSoftwareBack", source: .softwareSelfTest)
                let token = webToken
                currentWeb.evaluateJavaScript("window.returnLab.softwareBack()") { [weak self] _, error in
                    guard let self, token == self.webToken, self.automaticWebCheck else { return }
                    if error != nil { self.completeWebCheck(success: false) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, token == self.webToken, self.automaticWebCheck else { return }
                    self.completeWebCheck(success: false)
                }
                render(); return
            }
            if pendingStart && !automaticWebCheck {
                let request = requestID
                focusWeb { [weak self] success in
                    guard let self, request == self.requestID, self.pendingStart else { return }
                    if success { self.pendingStart = false; self.beginPreparedGroup() }; self.render()
                }
            }
        } else if ["focus", "blur", "visibility"].contains(kind) {
            model.webFocusChanged((raw["focused"] as? Bool) == true && (raw["visible"] as? Bool) == true)
            if pendingStart && !automaticWebCheck && model.webReady && model.webFocused && model.canObserve { pendingStart = false; beginPreparedGroup() }
        } else if automaticWebCheck && ["popstate", "selfTestTimeout", "selfTestUnavailable"].contains(kind) {
            completeWebCheck(success: kind == "popstate" && (raw["step"] as? Int) == 15); return
        } else if kind == "historyUnavailable" || kind == "historyExhausted" { pendingStart = false; automaticWebCheck = false; model.failWeb(kind) }
        render()
    }
    private func completeWebCheck(success: Bool) {
        guard automaticWebCheck, pendingStart, !disposing, !closing, model.canObserve else { return }
        automaticWebCheck = false
        model.record(channel: "webkit", phase: "selfTest", code: success ? "softwareBackObserved" : "softwareBackNotObserved", source: .softwareSelfTest)
        // Fresh token and history; no synthetic/late callback can enter a physical test.
        prepareWeb()
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === web, navigationAction.targetFrame?.isMainFrame == true,
              let url = navigationAction.request.url, let expected = htmlURL,
              url.isFileURL, url.standardizedFileURL.path == expected.standardizedFileURL.path else {
            decisionHandler(.cancel); return
        }
        model.record(channel: "webkit", phase: "navigation", code: "localHistory", source: model.webSelfTest ? .softwareSelfTest : .context,
                     details: ["navigationType": String(navigationAction.navigationType.rawValue)])
        decisionHandler(.allow)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === web else { return }; pendingStart = false; model.failWeb("webProcessTerminated")
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === web else { return }; pendingStart = false; model.failWeb("webNavigationFailed")
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === web else { return }; pendingStart = false; model.failWeb("webLoadFailed")
    }
    private func destroyWeb() {
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "returnLab")
        web?.navigationDelegate = nil; web?.stopLoading(); web?.resignFirstResponder()
        if let web { stack.removeArrangedSubview(web); web.removeFromSuperview() }
        web = nil; model.webFocused = false; model.webReady = false; model.webSelfTest = false
        webToken = UUID().uuidString // Every teardown invalidates outstanding JS completions.
    }
    func disposeUI() { disposing = true; pendingStart = false; automaticWebCheck = false; requestID = UUID(); destroyWeb(); model.onUpdate = nil; model.onSceneDisconnect = nil }
}
