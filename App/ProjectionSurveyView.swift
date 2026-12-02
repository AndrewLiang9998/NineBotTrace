import SwiftUI
import Combine
import UIKit
import Network
import AVFoundation

private struct ProjectionSavedRecord: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    var url: URL
    var reportID: String
    var createdEpoch: Double
    var retainedEvents: Int
    var status: String
    var bytes: Int
    var modified: Date?
}

// History reads and explicit single-file deletions never run on the UI thread.
// They are independent of the existing per-record snapshot save queue.
private enum ProjectionHistoryFiles {
    private static let queue = DispatchQueue(label: "ninebottrace.projection.history", qos: .utility)
    private static func directory(_ base: URL) -> URL {
        base.appendingPathComponent("ProjectionSurvey-v1", isDirectory: true).standardizedFileURL
    }
    private static func validatedDirectory(_ base: URL) throws -> URL {
        var folder = directory(base); folder.removeAllCachedResourceValues()
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        return folder
    }
    private static func read(_ url: URL, base: URL) throws -> ProjectionSavedRecord {
        let folder = try validatedDirectory(base)
        guard url.isFileURL, url.deletingLastPathComponent().standardizedFileURL == folder,
              url.lastPathComponent.hasPrefix("projection-"), url.pathExtension == "json" else { throw CocoaError(.fileReadNoPermission) }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var fresh = url; fresh.removeAllCachedResourceValues()
        let before = try fresh.resourceValues(forKeys: keys)
        guard before.isRegularFile == true, before.isSymbolicLink != true,
              let bytes = before.fileSize, bytes > 0, bytes <= 4 * 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let data = try input.read(upToCount: 4 * 1024 * 1024 + 1) ?? Data()
        guard data.count == bytes else { throw CocoaError(.fileReadUnknown) }
        let report = try JSONDecoder().decode(ProjectionSurveyReport.self, from: data)
        guard report.schema == "ProjectionSurvey-v1", UUID(uuidString: report.id) != nil, report.validClockAnchor,
              ["recording", "finished", "interrupted"].contains(report.status),
              report.totalEvents >= 0, report.droppedEvents >= 0,
              report.totalEvents - report.droppedEvents == report.events.count else { throw CocoaError(.fileReadCorruptFile) }
        fresh.removeAllCachedResourceValues()
        let after = try fresh.resourceValues(forKeys: keys)
        guard after.isRegularFile == true, after.isSymbolicLink != true, after.fileSize == bytes,
              after.contentModificationDate == before.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
        return ProjectionSavedRecord(url: url, reportID: report.id, createdEpoch: report.createdEpoch,
            retainedEvents: report.events.count, status: report.status, bytes: bytes, modified: after.contentModificationDate)
    }
    static func list(base: URL, completion: @escaping @Sendable ([ProjectionSavedRecord], Int) -> Void) {
        queue.async {
            do {
                let folder = directory(base)
                guard FileManager.default.fileExists(atPath: folder.path) else { completion([], 0); return }
                let verified = try validatedDirectory(base)
                let urls = try FileManager.default.contentsOfDirectory(at: verified,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles])
                    .filter { $0.lastPathComponent.hasPrefix("projection-") && $0.pathExtension == "json" }
                    .sorted { $0.lastPathComponent > $1.lastPathComponent }
                var records: [ProjectionSavedRecord] = [], omitted = max(0, urls.count - 128)
                for url in urls.prefix(128) {
                    do { records.append(try read(url, base: base)) }
                    catch { omitted += 1 }
                }
                completion(records, omitted)
            } catch { completion([], 1) }
        }
    }
    static func delete(_ record: ProjectionSavedRecord, base: URL, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            do {
                // Refuse a file that changed after the confirmation list loaded.
                guard try read(record.url, base: base) == record else { completion(false); return }
                try FileManager.default.removeItem(at: record.url)
                completion(true)
            } catch { completion(false) }
        }
    }
}

@MainActor
private final class ProjectionWriteLease {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    init() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Projection boundary save") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }
    func end() {
        guard identifier != .invalid else { return }
        let owned = identifier; identifier = .invalid
        UIApplication.shared.endBackgroundTask(owned)
    }
}

private final class ProjectionSurveyStore: @unchecked Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "ninebottrace.projection-survey.save", qos: .utility)
    init(report: ProjectionSurveyReport) throws {
        var directory = StudioStorage.applicationSupport.appendingPathComponent("ProjectionSurvey-v1", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try directory.setResourceValues(values)
        let count = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }.count
        guard count < 128 else { throw CocoaError(.fileWriteOutOfSpace) }
        url = directory.appendingPathComponent("projection-\(Int(report.createdEpoch))-\(report.id.prefix(8)).json")
    }
    func save(_ report: ProjectionSurveyReport, completion: @escaping @Sendable (Bool) -> Void) {
        let destination = url
        queue.async {
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let bytes = try encoder.encode(report)
                guard bytes.count <= 4 * 1024 * 1024 else { completion(false); return }
                try bytes.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                completion(true)
            } catch { completion(false) }
        }
    }
}

@MainActor
private final class ProjectionSurveyModel: ObservableObject {
    @Published private(set) var report: ProjectionSurveyReport?
    @Published private(set) var saving = false
    @Published private(set) var saveFailed = false
    @Published private(set) var savedEvents = 0
    @Published private(set) var status = "准备开始"
    @Published private(set) var network = "开始后观察"
    @Published private(set) var screen = "开始后观察"
    @Published private(set) var audio = "开始后观察"
    @Published private(set) var foreground = true
    @Published private(set) var finalURL: URL?
    @Published private(set) var history: [ProjectionSavedRecord] = []
    @Published private(set) var historyLoading = false
    @Published private(set) var historyOmitted = 0
    @Published private(set) var deleting = false
    @Published private(set) var historyMessage = ""
    private var store: ProjectionSurveyStore?
    private var monitor: NWPathMonitor?
    private var generation = UUID()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var lastSnapshots: [String: [String: String]] = [:]
    private var lastSaveUptime: Double = 0
    private var pendingSave = false
    private var starting = false
    private var visible = false
    private var sceneActive = false
    private var finalSaveQueued = false
    private var saveID = UUID()
    private var launchID = UUID()
    private var historyID = UUID()
    var recording: Bool { report?.status == "recording" && !starting }
    var count: Int { report?.totalEvents ?? 0 }
    var readyForNew: Bool { !recording && !saving && !starting && !saveFailed && !deleting }
    var canManageHistory: Bool { !recording && !saving && !starting && !finalSaveQueued && !historyLoading && !deleting }

    init() {
        let center = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification,
                     UIScreen.capturedDidChangeNotification, UIScreen.didConnectNotification, UIScreen.didDisconnectNotification,
                     AVAudioSession.routeChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, self.visible else { return }
                    if note.name == UIApplication.willResignActiveNotification { self.pause() }
                    else if note.name == UIApplication.didBecomeActiveNotification { self.resume() }
                    else if self.recording && self.foreground && self.sceneActive { self.sampleSystem() }
                }
            })
        }
    }
    func appear(active: Bool) {
        visible = true; sceneActive = active; foreground = active && UIApplication.shared.applicationState == .active
        refreshHistory()
    }
    func refreshHistory() {
        guard !deleting else { return }
        let token = UUID(); historyID = token; historyLoading = true
        ProjectionHistoryFiles.list(base: StudioStorage.applicationSupport) { [weak self] records, omitted in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.historyID == token else { return }
                self.history = records; self.historyOmitted = omitted; self.historyLoading = false
            }
        }
    }
    func deleteHistory(_ record: ProjectionSavedRecord) {
        guard canManageHistory, history.contains(record) else { return }
        deleting = true; historyMessage = "正在删除选定记录…"
        ProjectionHistoryFiles.delete(record, base: StudioStorage.applicationSupport) { [weak self] success in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }; self.deleting = false
                guard success else {
                    self.historyMessage = "未能删除，文件可能已变化；原文件保留，请刷新后重试。"
                    self.refreshHistory(); return
                }
                if self.finalURL == record.url { self.finalURL = nil }
                if self.store?.url == record.url {
                    self.savedEvents = 0
                    if self.saveFailed {
                        // A failed final save may still have newer in-memory
                        // data. Keep it available for an explicit retry.
                        self.status = "已删除旧快照；未保存变化仍在本页，可以重试保存。"
                    } else {
                        self.report = nil; self.store = nil
                        self.status = "记录已删除，可以开始新一轮。"
                    }
                }
                self.historyMessage = "已删除这一份投屏记录。"; self.refreshHistory()
            }
        }
    }
    func sceneChanged(_ phase: ScenePhase) {
        sceneActive = phase == .active
        if sceneActive { resume() } else { pause() }
    }
    func start() {
        guard readyForNew, visible, sceneActive, UIApplication.shared.applicationState == .active else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let build = "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown")-B\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown")"
        let initial = ProjectionSurveyReport(build: build, epoch: Date().timeIntervalSince1970, uptime: now)
        do {
            let nextStore = try ProjectionSurveyStore(report: initial)
            store = nextStore; report = initial; starting = true; saving = true; saveFailed = false
            finalURL = nil; savedEvents = 0; lastSnapshots = [:]; status = "正在准备本机记录"
            network = "等待新一轮网络状态"; screen = "等待新一轮屏幕状态"; audio = "等待新一轮音频状态"
            let token = UUID(); launchID = token
            nextStore.save(initial) { [weak self] success in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.launchID == token else { return }
                    self.saving = false; self.starting = false
                    guard success else {
                        self.saveFailed = true; self.status = "未能准备记录，请检查空间后重试"
                        self.report?.finish(reason: "initialSaveFailed", uptime: ProcessInfo.processInfo.systemUptime, interrupted: true)
                        return
                    }
                    guard self.visible, self.sceneActive, UIApplication.shared.applicationState == .active else { self.finish(reason: "leftBeforeStart"); return }
                    self.foreground = true; self.resume()
                    self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                        Task { @MainActor [weak self] in self?.tick() }
                    }
                }
            }
        } catch { status = "无法准备保存目录；请检查空间或先导出旧记录，然后再次开始" }
    }
    private func checkClock() -> Bool {
        guard report?.status == "recording" else { return false }
        if report?.validateClock(epoch: Date().timeIntervalSince1970, uptime: ProcessInfo.processInfo.systemUptime) != true {
            stopObservers(); status = report?.endReason == "durationLimit" ? "已到观察时限，正在保存" : "时间基准变化，已结束观察"
            finish(reason: report?.endReason ?? "clockDiscontinuity"); return false
        }
        return true
    }
    private func tick() {
        guard recording, checkClock() else { return }
        if foreground && sceneActive && UIApplication.shared.applicationState == .active {
            report?.setCoverage(active: true, reason: "foreground", uptime: ProcessInfo.processInfo.systemUptime)
            sampleSystem()
        }
        if ProcessInfo.processInfo.systemUptime - lastSaveUptime >= 2 { requestSave() }
    }
    private func pause() {
        let wasForeground = foreground
        foreground = false
        guard recording, wasForeground else { return }
        generation = UUID(); monitor?.cancel(); monitor = nil
        let now = ProcessInfo.processInfo.systemUptime
        report?.setCoverage(active: false, reason: "appInactive", uptime: now)
        _ = report?.append(kind: "lifecycle", source: "system", details: ["state": "inactive", "observation": "paused"], uptime: now)
        // Persist the coverage boundary now, even if a periodic snapshot is in
        // flight. Queue order preserves chronology without a UI callback.
        status = "已离开前台；回来后继续观察"; requestSave(force: true, protectInBackground: true)
    }
    private func resume() {
        guard sceneActive, visible, UIApplication.shared.applicationState == .active else { return }
        if foreground && monitor != nil { return }
        foreground = true
        guard recording, checkClock() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        report?.setCoverage(active: true, reason: "foreground", uptime: now)
        _ = report?.append(kind: "lifecycle", source: "system", details: ["state": "active"], uptime: now)
        status = "正在观察手机状态"; lastSnapshots = [:]
        monitor?.cancel()
        let next = NWPathMonitor(), token = UUID(); generation = token; monitor = next
        next.pathUpdateHandler = { [weak self] path in
            let uptime = ProcessInfo.processInfo.systemUptime
            let state = path.status == .satisfied ? "satisfied" : (path.status == .requiresConnection ? "requiresConnection" : "unsatisfied")
            let types = path.availableInterfaces.map { String(describing: $0.type) }.sorted().joined(separator: ",")
            let wifiUsed = path.usesInterfaceType(.wifi)
            let details = ["status": state, "interfaceTypes": types, "expensive": String(path.isExpensive),
                           "constrained": String(path.isConstrained), "wifiUsed": String(wifiUsed),
                           "cellularUsed": String(path.usesInterfaceType(.cellular))]
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token, self.recording, self.foreground, self.visible,
                      self.sceneActive, UIApplication.shared.applicationState == .active else { return }
                self.network = state == "satisfied" ? (wifiUsed ? "Wi-Fi 路径可用" : "网络路径可用") : "网络路径暂不可用"
                self.recordSystem(kind: "network", details: details, uptime: uptime)
            }
        }
        next.start(queue: DispatchQueue(label: "ninebottrace.projection.path", qos: .utility))
        sampleSystem(); requestSave()
    }
    private func recordSystem(kind: String, details: [String: String], uptime: Double) {
        guard recording, foreground, sceneActive, UIApplication.shared.applicationState == .active,
              lastSnapshots[kind] != details else { return }
        lastSnapshots[kind] = details
        _ = report?.append(kind: kind, source: "system", details: details, uptime: uptime)
    }
    private func sampleSystem() {
        guard recording, foreground, sceneActive, UIApplication.shared.applicationState == .active else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
        let window = windows.first(where: \.isKeyWindow)
        let captured = window?.screen.isCaptured ?? UIScreen.main.isCaptured
        var details = ["screenCaptured": String(captured), "screenCount": String(UIScreen.screens.count), "scope": "systemScreenContext"]
        #if compiler(>=6.0)
        if #available(iOS 17.0, *) { details["sceneCaptureState"] = window.map { String(describing: $0.traitCollection.sceneCaptureState) } ?? "unavailable" }
        #else
        details["sceneCaptureState"] = "sdkUnavailable_screenLevelFallback"
        #endif
        screen = captured ? "系统正在录制或镜像屏幕" : "未观察到系统录屏或镜像"
        recordSystem(kind: "screen", details: details, uptime: now)
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.sorted()
        audio = ports.isEmpty ? "没有可见输出端口" : ports.joined(separator: " · ")
        recordSystem(kind: "audio", details: ["outputPortTypes": ports.joined(separator: ",")], uptime: now)
        if let address = WiFiObservation.currentWiFiIPv4() {
            recordSystem(kind: "network", details: ["localWiFiIPv4": address, "sample": "interfaceAddress"], uptime: now)
        }
    }
    func mark(state: String, title: String, finishAfter: Bool = false) {
        guard recording, foreground, sceneActive, UIApplication.shared.applicationState == .active, checkClock() else { return }
        let allowed = ["notStarted", "starting", "visible", "notVisible", "stopping", "ended", "unknown"]
        guard allowed.contains(state) else { return }
        let appended = report?.append(kind: "manual", source: "manual", details: ["dashboardState": state, "label": title], uptime: ProcessInfo.processInfo.systemUptime) ?? false
        if appended { status = "已标记：\(title)"; TraceUXFeedback.step(); if finishAfter { finish(); return } }
        else { status = "记录达到上限或不可写；本次操作未确认保存。"; TraceUXFeedback.issue() }
        requestSave()
    }
    func finish(reason: String = "userFinished") {
        guard report != nil, !finalSaveQueued, !deleting else { return }
        stopObservers()
        if report?.status == "recording" {
            _ = report?.append(kind: "lifecycle", source: "system", details: ["state": "stopped", "reason": reason], uptime: ProcessInfo.processInfo.systemUptime)
            report?.finish(reason: reason, uptime: ProcessInfo.processInfo.systemUptime, interrupted: reason != "userFinished")
        }
        launchID = UUID(); starting = false; pendingSave = false
        guard let final = report, let store else { return }
        finalSaveQueued = true; saveID = UUID(); saving = true; status = "正在保存"
        let lease = ProjectionWriteLease()
        // Queue the closed snapshot immediately. It must not depend on a weak
        // periodic-save callback after navigation has released this model.
        store.save(final) { [weak self] success in
            DispatchQueue.main.async { [weak self] in
                lease.end()
                guard let self, self.report?.id == final.id else { return }
                self.finalSaveQueued = false; self.saving = false; self.saveFailed = !success
                if success {
                    self.savedEvents = final.events.count; self.finalURL = store.url; self.status = "本轮已保存"
                    self.refreshHistory()
                } else { self.status = "保存失败，已有成功快照保留，请重试" }
            }
        }
    }
    func retry() {
        guard !deleting else { return }
        if report == nil { saveFailed = false; start() }
        else if report?.status != "recording" { finish(reason: report?.endReason ?? "retry") }
        else { requestSave() }
    }
    private func requestSave(force: Bool = false, protectInBackground: Bool = false) {
        guard let report, let store, !finalSaveQueued else { return }
        if saving && !force { pendingSave = true; return }
        saving = true; pendingSave = false; lastSaveUptime = ProcessInfo.processInfo.systemUptime
        let reportID = report.id, eventCount = report.events.count, token = UUID()
        saveID = token
        let lease = protectInBackground ? ProjectionWriteLease() : nil
        store.save(report) { [weak self] success in
            DispatchQueue.main.async { [weak self] in
                lease?.end()
                guard let self, self.report?.id == reportID, self.saveID == token, !self.finalSaveQueued else { return }
                self.saving = false; self.saveFailed = !success
                if success { self.savedEvents = eventCount }
                if self.pendingSave { self.requestSave(); return }
                if !success { self.status = "保存失败，已有成功快照保留，请重试" }
                else if self.report?.status != "recording" { self.status = "本轮已保存"; self.finalURL = store.url }
            }
        }
    }
    private func stopObservers() { generation = UUID(); monitor?.cancel(); monitor = nil; timer?.invalidate(); timer = nil }
    func leaveKeepingLastSnapshot() {
        visible = false; stopObservers()
        report?.finish(reason: "unsavedChangesOnLeave", uptime: ProcessInfo.processInfo.systemUptime, interrupted: true)
    }
    func leave() { visible = false; if report?.status == "recording" { finish(reason: "leftPage") }; stopObservers() }
    deinit { timer?.invalidate(); monitor?.cancel(); observers.forEach { NotificationCenter.default.removeObserver($0) } }
}

struct ProjectionSurveyView: View {
    @StateObject private var model = ProjectionSurveyModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var returnAfterSave = false
    @State private var confirmLeaveWithoutSaving = false
    @State private var historyExpanded = false
    @State private var pendingDelete: ProjectionSavedRecord?
    @State private var confirmDelete = false
    @State private var dashboard = "notStarted"
    @State private var continuousMarks = false
    private var hasDashboardMark: Bool { model.report?.events.contains { $0.source == "manual" && $0.kind == "manual" && $0.details["dashboardState"] != nil } ?? false }
    private let states = [("notStarted", "未开始投屏"), ("starting", "正在开启"), ("visible", "仪表已经出画"),
                          ("notVisible", "仍未出画"), ("stopping", "正在结束"), ("ended", "投屏已结束"), ("unknown", "暂不确定")]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                TraceUXGuide(title: model.saveFailed ? "保存未完成" : model.saving ? "正在保存" : model.recording ? "2 · 操作投屏并记录结果" : model.finalURL != nil ? "3 · 记录已保存" : "1 · 开始观察",
                             detail: model.saveFailed ? "先重试保存。" : model.saving ? "请保持本页打开。" : model.recording ? (!model.foreground ? "前台观察已暂停，返回此页后再标记。" : hasDashboardMark ? "已记录人工观察，等待保存。" : "切换九号出行开启投屏，回来确认一次仪表画面，即可保存。") : model.finalURL != nil ? "本机已保存；可返回任务清单，最后与系统日志统一导出。" : "停车后点开始观察；此页不会替你启动投屏。",
                             symbol: model.saveFailed ? "exclamationmark.circle" : model.finalURL != nil && !model.saving ? "checkmark.circle.fill" : "display", tint: model.saveFailed ? .orange : model.finalURL != nil && !model.saving ? .green : TraceAppearance.accent)
                StudioStepStrip(titles: ["开始观察", "操作并标记", "本机保存"], current: model.saveFailed || model.saving || model.finalURL != nil ? 2 : model.recording ? 1 : 0,
                    completed: model.finalURL != nil && !model.saveFailed && !model.saving ? (hasDashboardMark ? [0, 1, 2] : [0, 2]) : model.recording ? (hasDashboardMark ? [0, 1] : [0]) : [])
                VStack(alignment: .leading, spacing: 12) {
                    TraceMotionOrb(symbol: model.saveFailed ? "exclamationmark.circle" : model.finalURL != nil && !model.saving ? "checkmark.circle.fill" : model.saving ? "archivebox" : "display",
                        tint: model.saveFailed ? .orange : model.finalURL != nil && !model.saving ? .green : TraceAppearance.accent,
                        side: 88, active: model.recording && model.foreground || model.saving).frame(maxWidth: .infinity)
                    Label(model.status, systemImage: model.saveFailed ? "exclamationmark.circle" : model.finalURL != nil && !model.saving ? "checkmark.circle.fill" : model.recording ? "record.circle" : "circle")
                        .font(.headline).accessibilityIdentifier("survey.projection.status")
                    HStack {
                        StudioMetric(value: String(model.count), title: "已接收事件")
                        Spacer()
                        StudioMetric(value: String(model.savedEvents), title: "已保存明细")
                    }
                    if model.recording, let report = model.report {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            let elapsed = max(0, min(ProjectionSurveyReport.durationLimit, ProcessInfo.processInfo.systemUptime - report.clockAnchor.uptime))
                            VStack(alignment: .leading, spacing: 5) {
                                Text("已过 \(Int(elapsed) / 60):\(String(format: "%02d", Int(elapsed) % 60)) · 最长 30 分钟").font(.caption).monospacedDigit()
                                TraceProgressRail(value: elapsed, total: ProjectionSurveyReport.durationLimit, label: "观察时限，不代表采集完整度")
                            }
                        }
                    }
                    if (model.report?.droppedEvents ?? 0) > 0 { Text("保留上限已到，早期明细已裁剪，遗漏数写入报告。 ").font(.caption).foregroundStyle(.orange) }
                    if model.saveFailed {
                        Button("重试保存") { model.retry() }.buttonStyle(.borderedProminent).disabled(model.saving || model.deleting)
                    } else if !model.recording {
                        Button { model.start() } label: { Label(model.finalURL == nil ? "开始观察" : "开始新一轮", systemImage: "record.circle").frame(maxWidth: .infinity, minHeight: 38) }
                            .buttonStyle(.borderedProminent).disabled(!model.readyForNew)
                            .accessibilityIdentifier("survey.projection.start")
                        if !model.saving { DisclosureGroup("专业选项") { Toggle("连续标记（不自动结束）", isOn: $continuousMarks) } }
                    }
                    if model.saving { ProgressView("正在保存本机记录").font(.caption) }
                    if let url = model.finalURL { ShareLink(item: url) { Label("分享本轮记录", systemImage: "square.and.arrow.up") }.disabled(model.deleting) }
                }.studioCard()
                if model.recording {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("仪表有画面吗？").font(.title2.bold())
                        Button { dashboard = "visible"; model.mark(state: dashboard, title: "仪表已经出画", finishAfter: !continuousMarks) } label: {
                            Label(continuousMarks ? "已出画" : "已出画 · 保存", systemImage: "checkmark.circle").frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.borderedProminent).disabled(!model.foreground || model.saving || model.saveFailed)
                        Button { dashboard = "notVisible"; model.mark(state: dashboard, title: "仍未出画", finishAfter: !continuousMarks) } label: {
                            Label(continuousMarks ? "未出画" : "未出画 · 保存", systemImage: "exclamationmark.circle").frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.bordered).tint(.orange).disabled(!model.foreground || model.saving || model.saveFailed)
                        Text("手机线索自动记录。实际出画由你确认，不代表协议成功。")
                            .font(.caption).foregroundStyle(.secondary)
                        if continuousMarks { DisclosureGroup("其他仪表状态") {
                            Picker("仪表状态", selection: $dashboard) { ForEach(states, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.menu)
                            Button("记录状态") { model.mark(state: dashboard, title: states.first { $0.0 == dashboard }?.1 ?? "暂不确定") }
                                .buttonStyle(.bordered).disabled(!model.foreground || model.saving || model.saveFailed)
                        }
                        }
                        Button { if continuousMarks { model.finish() } else { model.mark(state: "unknown", title: "未核实仪表画面", finishAfter: true) } } label: {
                            Label(continuousMarks ? "结束并保存本轮" : "不确定 · 保存", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.bordered).disabled(model.saving || model.saveFailed)
                            .accessibilityIdentifier("survey.projection.stop")
                        if !continuousMarks {
                            DisclosureGroup("其他操作") { Button("仅结束并保存已有记录") { model.finish() }.buttonStyle(.bordered).disabled(model.saving) }
                        }
                        Text("未知可直接保存，不推断仪表结果。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.studioCard()
                }
                DisclosureGroup("手机提供的线索") {
                    VStack(alignment: .leading, spacing: 12) {
                    Label(model.network, systemImage: "wifi")
                    Label(model.screen, systemImage: "rectangle.on.rectangle")
                    Group {
                        Text(model.audio).font(.caption).textSelection(.enabled)
                        Text("系统录屏或镜像状态与仪表是否出画分别记录。本板块不读取其他 App 的网络包。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    }
                }.font(.subheadline).studioCard()
                if !model.recording && !model.saving && !model.saveFailed { TraceTaskHelp(task: .projection).studioCard() }
                if !model.recording && !model.saving && !model.saveFailed {
                NavigationLink { DashboardLANProbeView() } label: { Label("检查已知网络端点", systemImage: "network") }
                    .disabled(model.recording || model.saving || model.saveFailed || model.deleting)
                DisclosureGroup("已保存投屏记录", isExpanded: $historyExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("最多保留 128 份。可先分享备份，再逐份删除不再需要的记录。")
                            .font(.footnote).foregroundStyle(.secondary)
                        if model.historyLoading { ProgressView("正在读取本机记录…") }
                        if model.history.isEmpty && !model.historyLoading { Text("暂时没有可管理的投屏记录。").font(.subheadline).foregroundStyle(.secondary) }
                        ForEach(model.history) { record in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(Date(timeIntervalSince1970: record.createdEpoch).formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline.weight(.semibold))
                                Text("\(record.retainedEvents) 条明细" + (record.status == "finished" ? "" : " · 未完整结束"))
                                    .font(.caption).foregroundStyle(.secondary)
                                HStack(spacing: 20) {
                                    ShareLink(item: record.url) { Label("分享", systemImage: "square.and.arrow.up") }
                                    Spacer()
                                    Button(role: .destructive) { pendingDelete = record; confirmDelete = true } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }.disabled(!model.canManageHistory)
                                Divider()
                            }
                        }
                        if model.deleting { ProgressView("正在删除选定记录…") }
                        if !model.historyMessage.isEmpty { Text(model.historyMessage).font(.footnote).foregroundStyle(.secondary) }
                        if model.historyOmitted > 0 {
                            Text("另有 \(model.historyOmitted) 份文件未列入本页：可能格式不符、无法读取或超过显示上限，原文件仍保留。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("刷新记录") { model.refreshHistory() }.disabled(model.historyLoading || model.deleting)
                    }.padding(.top, 8)
                }.studioCard().accessibilityIdentifier("survey.projection.history")
                }
                Text("本轮最长 30 分钟。所有记录保存在本机，可到数据中心与按键、广播、GATT 和系统日志一起导出。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }
        .background(TraceAppearance.canvas)
        .navigationTitle("投屏与网络").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.recording || model.saving || model.saveFailed || model.deleting)
        .interactiveDismissDisabled(model.recording || model.saving || model.saveFailed || model.deleting || confirmLeaveWithoutSaving || confirmDelete)
        .toolbar {
            if model.recording || model.saving || model.saveFailed {
                ToolbarItem(placement: .cancellationAction) {
                    Button("保存并返回") { returnAfterSave = true; model.finish(reason: "userFinished") }.disabled(model.saving || model.deleting)
                }
            }
            if model.saveFailed && !model.saving {
                ToolbarItem(placement: .primaryAction) {
                    Button("暂时返回") { confirmLeaveWithoutSaving = true }.disabled(model.deleting)
                }
            }
        }
        .alert("保留已有文件并返回？", isPresented: $confirmLeaveWithoutSaving) {
            Button("继续重试", role: .cancel) { }
            Button("保留已有文件并返回", role: .destructive) { model.leaveKeepingLastSnapshot(); dismiss() }
        } message: { Text("最后一次写入失败。已经保存的文件会保留，但尚未写入的变化会丢失；数据中心会根据文件本身标注是否完整。") }
        .confirmationDialog("删除这一份投屏记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除选定记录", role: .destructive) {
                if let record = pendingDelete { model.deleteHistory(record) }; pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { Text("只删除选定的本机 JSON 文件。请先分享备份；其他记录保持不变。") }
        .onAppear { model.appear(active: scenePhase == .active) }
        .onDisappear { model.leave() }
        .onChange(of: scenePhase) { _, value in model.sceneChanged(value) }
        .onChange(of: model.finalURL) { old, value in
            if value != nil && value != old && !model.saveFailed { TraceUXFeedback.saved() }
            if returnAfterSave && value != nil && !model.saveFailed { dismiss() }
        }
        .onChange(of: model.saveFailed) { _, failed in if failed { TraceUXFeedback.issue() } }
    }
}
