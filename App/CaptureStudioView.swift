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
        return root
    }
}

enum StudioRoute: String, CaseIterable, Identifiable {
    case fullCapture, buttons, returnLab, bluetooth, projection, logs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fullCapture: return "综合采集"
        case .buttons: return "按键与媒体"
        case .returnLab: return "返回键实验"
        case .bluetooth: return "蓝牙数据"
        case .projection: return "投屏与网络"
        case .logs: return "系统日志"
        }
    }
    var subtitle: String {
        switch self {
        case .fullCapture: return "按步骤记录完整一轮"
        case .buttons: return "逐键操作 · 媒体对照"
        case .returnLab: return "返回短按、长按与网页观察"
        case .bluetooth: return "原始广播 · GATT 通知"
        case .projection: return "仪表画面 · 手机状态"
        case .logs: return "保留原件 · 离线检查"
        }
    }
    var symbol: String {
        switch self {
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
        case .fullCapture: return TraceAppearance.accent
        case .buttons: return .indigo
        case .returnLab: return .purple
        case .bluetooth: return .teal
        case .projection: return .blue
        case .logs: return .orange
        }
    }
    @ViewBuilder var destination: some View {
        switch self {
        case .fullCapture: OneButtonWizardView(launchMode: .full, studioMode: true)
        case .buttons: OneButtonWizardView(launchMode: .buttons, studioMode: true)
        case .returnLab: StudioReturnEntryView()
        case .bluetooth: StudioBluetoothEntryView()
        case .projection: ProjectionSurveyView()
        case .logs: StudioLogImportView()
        }
    }
}

struct CaptureStudioView: View {
    @State private var tab = 0
    @State private var capturePath: [StudioRoute] = []
    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $capturePath) {
                StudioHomeView(path: $capturePath)
                    .navigationDestination(for: StudioRoute.self) { route in route.destination.toolbar(.hidden, for: .tabBar) }
            }
                .tabItem { Label("采集", systemImage: "waveform") }.tag(0)
                .accessibilityIdentifier("studio.tab.capture")
            NavigationStack { StudioDataCenterView() }
                .tabItem { Label("记录", systemImage: "tray.full") }.tag(1)
                .accessibilityIdentifier("studio.tab.records")
        }.tint(TraceAppearance.accent)
    }
}

private struct StudioHomeView: View {
    @Binding var path: [StudioRoute]
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var gatt = GATTObservationController.shared
    @State private var tools = false
    private var gattBusy: Bool { switch gatt.phase { case .idle, .disconnected: return false; default: return true } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(spacing: 24) {
                    VStack(spacing: 6) {
                        Text("车把采集").font(.system(.largeTitle, design: .rounded).weight(.bold)).accessibilityAddTraits(.isHeader)
                        Text("停车 · 操作车把 · 保存证据").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ReturnLabLaunchButton(enabled: !gattBusy, circular: true)
                        .frame(width: typeSize.isAccessibilitySize ? 208 : 188,
                               height: typeSize.isAccessibilitySize ? 208 : 188)
                        .padding(10)
                        .background(Circle().strokeBorder(TraceAppearance.accent.opacity(0.18), lineWidth: 2))
                    Label(gattBusy ? "蓝牙实验正在运行" : "准备采集", systemImage: gattBusy ? "pause.circle" : "checkmark.circle")
                        .font(.subheadline.weight(.medium)).foregroundStyle(gattBusy ? Color.orange : Color.secondary)
                    if gattBusy {
                        NavigationLink(value: StudioRoute.bluetooth) {
                            Label("查看蓝牙实验", systemImage: "antenna.radiowaves.left.and.right")
                                .frame(minHeight: 44)
                        }.accessibilityIdentifier("studio.activeBluetooth")
                    }
                }.frame(maxWidth: .infinity).padding(.vertical, 24)
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield").accessibilityHidden(true)
                    Text("仅本机保存")
                }.font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(TraceAppearance.canvas)
        .navigationTitle("NineBotTrace").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if path.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button { tools = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("高级工具").accessibilityIdentifier("home.tools")
                }
            }
        }
        .sheet(isPresented: $tools) { UnifiedAdvancedTools() }
    }
}

private struct StudioReturnEntryView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                StudioPathIllustration(kind: .input)
                Text("用对照找到返回线索").font(.title2.bold())
                Text("打开即采集，无需定时步骤。先标记并按已知键，再标记并按返回键；随时查看公开输入回调。")
                    .font(.subheadline).foregroundStyle(.secondary)
                StudioStepStrip(titles: ["开始采集", "操作车把", "保存结果"], current: 0)
                ReturnLabLaunchButton().frame(minHeight: 62)
                VStack(alignment: .leading, spacing: 12) {
                    Label("自由操作，不必等待倒计时", systemImage: "hand.tap")
                    Label("实时回调与可选媒体对照", systemImage: "rectangle.stack")
                    Label("收到的事件与操作确认分别保存", systemImage: "checklist")
                }.font(.subheadline).studioCard()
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
                StudioPathIllustration(kind: .radio)
                Text("选择蓝牙数据来源").font(.title2.bold())
                Text("找设备或广播变化，选广播；观察车辆主动通知，选 GATT。两者分轮运行。")
                    .font(.subheadline).foregroundStyle(.secondary)
                NavigationLink { BluetoothSurveyView() } label: {
                    StudioDestinationCard(title: "原始蓝牙广播", detail: "发现附近设备，选中自己的目标，记录广告字节与信号变化。", symbol: "dot.radiowaves.left.and.right", tint: .teal)
                }.buttonStyle(.plain).accessibilityIdentifier("studio.bluetooth.survey")
                NavigationLink { GATTHandlebarLabView() } label: {
                    StudioDestinationCard(title: "GATT 原始通知", detail: "连接选定设备，选择可通知特征，保存系统交付的原始值。", symbol: "point.3.connected.trianglepath.dotted", tint: .blue)
                }.buttonStyle(.plain).accessibilityIdentifier("home.gattLab")
                Text("先结束当前蓝牙实验，再切换通道。系统蓝牙日志仍可从「系统日志」板块导入。")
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
            Image(systemName: symbol).font(.title2).foregroundStyle(tint).frame(width: 42).accessibilityHidden(true)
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
    @Published private(set) var working = false
    @Published private(set) var message = ""
    @Published private(set) var errorMessage: String?
    @Published private(set) var archiveURL: URL?
    @Published var selection: Set<String> = []
    private var scanTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    @Published private(set) var preparedProblem = false
    @Published private(set) var checkingArchive = false
    private var archiveCheckTask: Task<Void, Never>?
    private var scanID = UUID()
    var canExport: Bool { !working && !loading && !checkingArchive && !selection.isEmpty && archiveURL == nil && !preparedProblem }
    func showError(_ error: Error) { errorMessage = error.localizedDescription }
    func refresh(clearError: Bool = true) {
        guard !working else { return }
        scanTask?.cancel(); loading = true
        if clearError { errorMessage = nil }
        let root = StudioStorage.applicationSupport, token = UUID(); scanID = token
        scanTask = Task { [weak self] in
            let job = Task.detached(priority: .utility) { try EvidenceCatalog.scan(applicationSupport: root) }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                guard !Task.isCancelled, let self, self.scanID == token else { return }
                self.records = result.records; self.inventory = result
                self.selection.formIntersection(Set(result.records.filter(StudioEvidenceLabels.selectable).map(\.id)))
                self.loading = false
            } catch {
                guard !Task.isCancelled, let self, self.scanID == token else { return }
                self.loading = false; self.errorMessage = error.localizedDescription
            }
        }
    }
    func selectAll() { selection = Set(records.filter(StudioEvidenceLabels.selectable).map(\.id)) }
    func importFiles(_ urls: [URL]) {
        guard !working, !checkingArchive, !urls.isEmpty else { return }
        guard urls.count <= 16 else { errorMessage = "一次最多导入 16 份原件，请分批选择。"; return }
        scanTask?.cancel(); scanID = UUID(); loading = false; working = true; errorMessage = nil
        message = "正在保留原始文件"; let root = StudioStorage.applicationSupport
        operation = Task { [weak self] in
            var succeeded = 0, failures: [String] = [], cancelled = false
            for url in urls {
                if Task.isCancelled { cancelled = true; break }
                let accessed = url.startAccessingSecurityScopedResource()
                let job = Task.detached(priority: .utility) { () throws -> EvidenceCatalog.Record in
                    var readError: NSError?, outcome: Result<EvidenceCatalog.Record, Error>?
                    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &readError) { coordinated in
                        outcome = Result { try EvidenceCatalog.retainExternal(from: coordinated, applicationSupport: root) }
                    }
                    if let readError { throw readError }
                    guard let outcome else { throw CocoaError(.fileReadUnknown) }
                    return try outcome.get()
                }
                do {
                    _ = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                    succeeded += 1
                } catch is CancellationError { cancelled = true }
                catch { failures.append(error.localizedDescription) }
                if accessed { url.stopAccessingSecurityScopedResource() }
                self?.message = "已保留 \(succeeded) / \(urls.count) 份原件"
                if cancelled { break }
            }
            guard let self else { return }
            self.working = false
            self.message = cancelled ? "已取消；已保留 \(succeeded) 份。" : "已保留 \(succeeded) 份。可与采集记录一起导出。"
            if !cancelled && failures.isEmpty && succeeded > 0 { TraceUXFeedback.saved() }
            self.refresh(clearError: false)
            if !failures.isEmpty { self.errorMessage = "\(failures.count) 份未能导入：" + failures.prefix(2).joined(separator: "；") }
        }
    }
    func restorePrepared() {
        guard !working, !checkingArchive else { return }
        do {
            let url = try StudioExportArchive.destination(root: StudioStorage.applicationSupport)
            guard FileManager.default.fileExists(atPath: url.path) else {
                archiveURL = nil; preparedProblem = false; return
            }
            // Do not make a damaged ZIP shareable merely because its header and trailer exist.
            archiveURL = nil; preparedProblem = false; checkingArchive = true
            archiveCheckTask = Task { [weak self] in
                let job = Task.detached(priority: .utility) { try TraceStoredZIP.verifyContents(url, requireManifest: true) }
                var failure: String?
                do {
                    try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                } catch { failure = error.localizedDescription }
                guard let self, !Task.isCancelled else { return }
                self.checkingArchive = false; self.archiveCheckTask = nil
                self.archiveURL = failure == nil ? url : nil; self.preparedProblem = failure != nil
                if let failure { self.errorMessage = "证据包暂不可用：" + failure + "。可解锁手机后重新校验；原件仍保留。" }
                else if self.message.hasPrefix("已取消") || self.message.hasPrefix("未完成导出") || self.errorMessage != nil {
                    self.errorMessage = nil
                    self.message = "已恢复通过校验的证据包。可继续存储或分享。"
                }
            }
        } catch { errorMessage = error.localizedDescription; preparedProblem = true; archiveURL = nil }
    }
    func clearPrepared() {
        guard !working, !checkingArchive else { return }
        do {
            let url = try StudioExportArchive.destination(root: StudioStorage.applicationSupport)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            archiveURL = nil; preparedProblem = false; errorMessage = nil
            message = "已清除导出副本。原始记录仍保留。"
        } catch { errorMessage = error.localizedDescription }
    }
    func noteDelivery(_ result: String) { message = result; TraceUXFeedback.step() }
    func exportSelection() {
        guard canExport else { return }
        let chosen = records.filter { selection.contains($0.id) }
        guard chosen.count == selection.count else { errorMessage = "选择已变化，请刷新后重试。"; return }
        let selectedBytes = chosen.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        guard selectedBytes < Int64(UInt32.max) - 1024 * 1024 else {
            errorMessage = "所选原件接近 ZIP 上限，请分批选择后再导出。"; return
        }
        working = true; errorMessage = nil; message = "正在复制、校验并生成 ZIP"
        let root = StudioStorage.applicationSupport
        operation = Task { [weak self] in
            let job = Task.detached(priority: .utility) { try StudioExportArchive.prepare(records: chosen, root: root) }
            do {
                let url = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                guard let self else { return } // committed archive remains on disk
                self.working = false
                self.archiveURL = url; self.preparedProblem = false
                self.message = "证据包已准备好。选择存储到文件或分享。"
                TraceUXFeedback.saved()
            } catch is CancellationError {
                guard let self else { return }
                self.working = false; self.restorePrepared()
                self.message = self.archiveURL == nil ? "已取消，原始记录保持不变。" : "证据包已完成，可继续存储。"
            } catch {
                guard let self else { return }
                self.working = false; self.restorePrepared()
                self.errorMessage = error.localizedDescription; self.message = "未完成导出，原始记录仍保留。"
            }
        }
    }
    func cancel() { operation?.cancel(); message = "正在取消；原始记录保持不变。" }
    func leave() { scanTask?.cancel(); operation?.cancel() }
    deinit { scanTask?.cancel(); operation?.cancel(); archiveCheckTask?.cancel() }
}

private struct StudioDataCenterView: View {
    @StateObject private var model = StudioEvidenceModel()
    @State private var filter = "all"
    @State private var query = ""
    @State private var importer = false
    private enum Destination {
        case detail(EvidenceCatalog.Record)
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
    @Environment(\.scenePhase) private var scenePhase
    private var filtered: [EvidenceCatalog.Record] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.records.filter { record in
            let categoryMatch = filter == "all" || (filter == "capture" ? record.source != "EvidenceImports-v1" : record.source == "EvidenceImports-v1")
            return categoryMatch && (term.isEmpty || record.name.localizedCaseInsensitiveContains(term) || StudioEvidenceLabels.title(record).localizedCaseInsensitiveContains(term))
        }
    }
    private var hiddenSelectionCount: Int { model.selection.subtracting(Set(filtered.map(\.id))).count }
    private var selectedSize: String {
        let bytes = model.records.filter { model.selection.contains($0.id) }.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    private var readySize: String {
        guard let url = model.archiveURL, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return "大小未知" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
    private var locked: Bool { model.working || model.checkingArchive || importer || modalGate.isLocked }
    private var selectionLocked: Bool { locked || model.archiveURL != nil || model.preparedProblem }
    private func present(_ destination: Destination) {
        guard !locked else { return }
        let request = Presentation(destination: destination)
        let delivery: Bool
        switch destination {
        case .detail: delivery = false
        case .save, .share: delivery = true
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
    }
    @ViewBuilder private var overviewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                Text("证据记录").font(.system(.largeTitle, design: .rounded).weight(.bold)).accessibilityAddTraits(.isHeader)
                HStack(spacing: 16) {
                    StudioMetric(value: String(model.records.count), title: "本机文件")
                    Spacer(minLength: 4)
                    StudioMetric(value: String(model.selection.count), title: "已选 · \(selectedSize)")
                }
                Button { importer = true } label: {
                    Label("导入文件", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.bordered).disabled(locked || model.loading).accessibilityIdentifier("studio.records.import")
            }.padding(.vertical, 8)
        }
    }
    @ViewBuilder private var exportSection: some View {
        if model.archiveURL != nil {
            Section("导出中心") {
                VStack(alignment: .leading, spacing: 12) {
                    Label("证据包已准备好", systemImage: "checkmark.seal.fill").font(.headline).foregroundStyle(.green)
                    Text("ZIP · \(readySize) · 含原件与校验清单").font(.subheadline).foregroundStyle(.secondary)
                    Button { if let url = model.archiveURL { present(.share(url)) } } label: {
                        Label("分享证据包", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.bordered).disabled(locked).accessibilityIdentifier("studio.records.shareReady")
                    Text("底部按钮存储到文件。取消分享不会删除此包；新建导出前先清除副本。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("清除副本 / 准备新导出", role: .destructive) { confirmClear = true }
                        .disabled(locked).accessibilityIdentifier("studio.records.clearExport")
                }.padding(.vertical, 6)
            }
        } else if model.preparedProblem {
            Section("导出中心") {
                Label("证据包暂不可用", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("先解锁手机并重试校验。若确认副本损坏，可清除后重建；原件仍保留。").font(.subheadline).foregroundStyle(.secondary)
                Button("重新校验证据包") { model.restorePrepared() }.disabled(locked)
                Button("清除导出副本", role: .destructive) { confirmClear = true }.disabled(locked)
            }
        }
    }
    @ViewBuilder private var progressSections: some View {
        if model.checkingArchive {
            Section { ProgressView("正在复核上次 ZIP 的完整性") }
        } else if model.working {
            Section {
                ProgressView(model.message.isEmpty ? "正在处理" : model.message)
                Button("取消处理") { model.cancel() }
            }
        } else if model.loading {
            Section { ProgressView("正在读取本机记录") }
        }
        if let error = model.errorMessage {
            Section {
                TraceUXGuide(title: "未能完成", detail: error, symbol: "exclamationmark.circle.fill", tint: .orange)
                Button("刷新记录并重试") { model.refresh() }.disabled(locked)
            }
        }
        if !model.message.isEmpty && !model.working {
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
    @ViewBuilder private var recordsSection: some View {
        Section {
            Picker("记录类型", selection: $filter) { Text("全部").tag("all"); Text("采集").tag("capture"); Text("导入").tag("imports") }.pickerStyle(.segmented)
            if !model.loading && model.records.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray").font(.system(size: 36)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("还没有采集记录").font(.headline)
                    Text("开始采集或导入文件后，记录会出现在这里。") .font(.subheadline).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 28).accessibilityIdentifier("studio.records.empty")
            }
            ForEach(filtered) { record in
                HStack(alignment: .center, spacing: 12) {
                    Button {
                        if model.selection.contains(record.id) { model.selection.remove(record.id) } else { model.selection.insert(record.id) }
                        TraceUXFeedback.step()
                    } label: {
                        Image(systemName: model.selection.contains(record.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).frame(width: 44, height: 44)
                    }.buttonStyle(.plain).disabled(selectionLocked || model.loading || !StudioEvidenceLabels.selectable(record))
                        .accessibilityLabel((model.selection.contains(record.id) ? "取消选择 " : "选择 ") + record.name)
                    Button { present(.detail(record)) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(StudioEvidenceLabels.title(record)).font(.headline).foregroundStyle(.primary)
                            Text(record.name).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Text(StudioEvidenceLabels.date(record) + " · " + StudioEvidenceLabels.summary(record)).font(.caption).foregroundStyle(.secondary)
                            if !StudioEvidenceLabels.selectable(record) { Text("暂不可导出：请刷新或检查文件；单文件超限请在电脑处理").font(.caption).foregroundStyle(.orange) }
                            if record.incomplete { Label("记录可能不完整", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).disabled(locked)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                }.padding(.vertical, 5)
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
                    Button("选中当前结果") { model.selection.formUnion(filtered.filter(StudioEvidenceLabels.selectable).map(\.id)) }
                    Button("选中全部可导出记录") { model.selectAll() }
                    Button("清空选择") { model.selection = [] }
                } label: { Label("选择", systemImage: "checklist").frame(minHeight: 44) }
                .disabled(selectionLocked || model.loading).accessibilityIdentifier("studio.records.selectAll")
            }
        } footer: {
            Text(hiddenSelectionCount > 0 ? "另有 \(hiddenSelectionCount) 份已选文件不在当前筛选结果中。" : "选择同一轮数据。文件变化时先结束采集并刷新。")
        }
    }
    var body: some View {
        List {
            overviewSection
            exportSection
            progressSections
            recordsSection
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(TraceAppearance.canvas)
        .navigationTitle("记录").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "查找文件或采集类型")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(model.archiveURL != nil ? "证据包已就绪" : "已选 \(model.selection.count) 份").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(model.archiveURL != nil ? readySize : selectedSize).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if model.archiveURL != nil {
                    Button { if let url = model.archiveURL { present(.save(url)) } } label: {
                        Label("存储到文件", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.borderedProminent).disabled(locked).accessibilityIdentifier("studio.records.primarySave")
                } else {
                    Button { model.exportSelection() } label: {
                        Label(model.checkingArchive ? "正在校验上次证据包…" : model.preparedProblem ? "先校验或清除副本" : model.working ? "正在处理…" : model.selection.isEmpty ? "先勾选记录" : "生成 ZIP 证据包", systemImage: "archivebox")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.borderedProminent).disabled(!model.canExport || locked).accessibilityIdentifier("studio.records.export")
                }
            }.padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
        }
        .toolbar { ToolbarItem(placement: .primaryAction) { Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("刷新记录").disabled(locked) } }
        .task { model.restorePrepared(); model.refresh(clearError: false) }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("NineBotTrace.ReturnLab.saved"))) { _ in if !model.working { model.refresh(clearError: false) } }
        .onChange(of: scenePhase) { _, value in
            if value == .active && !model.working && !importer && !modalGate.isLocked { model.restorePrepared(); model.refresh(clearError: false) }
        }
        .onChange(of: model.errorMessage) { _, value in if value != nil { TraceUXFeedback.issue() } }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.data, .archive, .json], allowsMultipleSelection: true) { result in
            switch result { case .success(let urls): model.importFiles(urls); case .failure(let error): if (error as NSError).code != NSUserCancelledError { model.showError(error) } }
        }
        .sheet(item: $presentation, onDismiss: presentationDismissed) { request in
            switch request.destination {
            case .detail(let record): StudioRecordDetail(record: record)
            case .share(let url):
                StudioArchiveShareSheet(url: url) { result in deliveryFinished(request.id, result: result) }
            case .save(let url):
                StudioFileExportSheet(url: url) { result in deliveryFinished(request.id, result: result) }
            }
        }
        .confirmationDialog("只清除上次生成的 ZIP 副本？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除导出副本", role: .destructive) { model.clearPrepared() }
            Button("取消", role: .cancel) { }
        } message: { Text("所有采集记录和导入原件都会保留。之后可以重新勾选并生成。") }
    }
}

private enum StudioEvidenceLabels {
    static func selectable(_ record: EvidenceCatalog.Record) -> Bool {
        record.bytes >= 0 && record.bytes <= EvidenceCatalog.Limits().maxFileBytes && record.snapshotToken != nil && !["changed", "unreadable"].contains(record.parseStatus)
    }
    static func title(_ record: EvidenceCatalog.Record) -> String {
        switch record.category {
        case "wizard": return "综合采集"
        case "returnLab": return "车把采集"
        case "gatt": return "GATT 原始通知"
        case "legacyGATT": return "旧版 GATT 原件"
        case "radioSurvey": return "蓝牙原始广播"
        case "projectionSurvey": return "投屏与网络"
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
    var body: some View {
        NavigationStack {
            List {
                Section("记录信息") {
                    LabeledContent("板块", value: StudioEvidenceLabels.title(record))
                    LabeledContent("时间", value: StudioEvidenceLabels.date(record))
                    Text(StudioEvidenceLabels.summary(record))
                    Text(record.name).font(.caption).textSelection(.enabled)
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
                StudioPathIllustration(kind: .files)
                Text("把系统层证据补进来").font(.title2.bold())
                Text("选择已经获取的 PacketLogger、sysdiagnose、网络抓包或查询文件。保留原件后，可在数据中心与本轮采集一起导出。")
                    .font(.subheadline).foregroundStyle(.secondary)
                StudioStepStrip(titles: ["获取系统日志", "选择文件", "统一导出"], current: 1)
                Button { importer = true } label: { Label("选择并保留原件", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent).disabled(model.working).accessibilityIdentifier("studio.logs.import")
                if model.working { ProgressView(model.message); Button("取消导入") { model.cancel() } }
                if !model.message.isEmpty { Text(model.message).font(.subheadline) }
                if let error = model.errorMessage { Label(error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.orange) }
                VStack(alignment: .leading, spacing: 12) {
                    Label("系统蓝牙：PKLG / sysdiagnose", systemImage: "antenna.radiowaves.left.and.right")
                    Label("网络原件：PCAP / PCAPNG", systemImage: "network")
                    Label("诊断与查询：JSON / JSONL / NBTSDK", systemImage: "doc.text")
                    Text("网络抓包在本版保留原件，交给电脑工具分析；不会显示为本 App 实时抓取。")
                        .font(.caption).foregroundStyle(.secondary)
                }.font(.subheadline).studioCard()
                NavigationLink { PKLGQuickFilterView() } label: { Label("快速检查系统蓝牙日志", systemImage: "doc.text.magnifyingglass") }
                    .disabled(model.working)
                Link("Apple 系统日志获取说明", destination: URL(string: "https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
                Link("Mac 采集 iPhone 网络包", destination: URL(string: "https://developer.apple.com/documentation/network/recording-a-packet-trace")!)
                Text("最多一次选择 16 份，每份原件不超过 2 GiB。支持范围内的压缩包保留整体原件，导入失败不会改动来源文件。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("系统日志").navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(model.working)
            .onDisappear { if !importer { model.leave() } }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.data, .archive, .json], allowsMultipleSelection: true) { result in
                switch result { case .success(let urls): model.importFiles(urls); case .failure(let error): if (error as NSError).code != NSUserCancelledError { model.showError(error) } }
            }
    }
}

struct StudioGuideView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("一次采集，三步完成").font(.largeTitle.bold())
                guideStep("1", "开始", "停车通电，打开采集。", icon: "parkingsign.circle")
                guideStep("2", "操作车把", "收到公开输入时会高亮并短震。无回调不等于车辆未发送。", icon: "hand.tap")
                guideStep("3", "保存分享", "停止后分享；也可到记录中导入同轮系统日志。", icon: "archivebox")
                DisclosureGroup("怎样判断结果") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("收到事件：公开接口或原始日志中实际存在的记录。")
                        Text("手动标记：你确认进行了操作或看到了仪表画面。")
                        Text("软件自检：用来检查观察页面和数据通路，不代表实体按键。")
                        Text("未收到／未覆盖：没有事件和没有观察条件是两件事，需结合正对照与覆盖区间。")
                        Text("非 Root 范围：公开接口实时观察本 App 可见的数据，系统级蓝牙与其他 App 网络流量通过导入日志补充。")
                    }.font(.subheadline).foregroundStyle(.secondary).padding(.top, 12)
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

private struct StudioFileExportSheet: UIViewControllerRepresentable {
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


private struct StudioArchiveShareSheet: UIViewControllerRepresentable {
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
    var body: some View { VStack(alignment: .leading, spacing: 5) { Text(value).font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit(); Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary) } }
}

struct StudioStepStrip: View {
    let titles: [String]
    let current: Int
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                HStack(alignment: .top, spacing: 6) {
                    Text(String(index + 1)).font(.caption.bold()).frame(width: 22, height: 22)
                        .background(index == current ? TraceAppearance.accent : Color.secondary.opacity(0.12), in: Circle())
                        .foregroundStyle(index == current ? Color.white : Color.secondary)
                    Text(title).font(.caption.weight(index == current ? .semibold : .regular)).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: typeSize.isAccessibilitySize ? nil : .infinity, alignment: .leading)
            }
        }.accessibilityElement(children: .combine)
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
                    Path { p in p.move(to: CGPoint(x: 3, y: h * 0.30)); p.addLine(to: CGPoint(x: w * 0.25, y: h * 0.30)); p.addQuadCurve(to: CGPoint(x: w * 0.75, y: h * 0.30), control: CGPoint(x: w * 0.5, y: h * 0.12)); p.addLine(to: CGPoint(x: w - 3, y: h * 0.30)); p.move(to: CGPoint(x: w * 0.5, y: h * 0.25)); p.addLine(to: CGPoint(x: w * 0.5, y: h * 0.85)) }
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
        let expected = try predictedSize(entries)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw Failure.exists }
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".partial-" + UUID().uuidString)
        guard fm.createFile(atPath: partial.path, contents: nil) else { throw Failure.invalidArchive }
        var committed = false
        defer { if !committed { try? fm.removeItem(at: partial) } }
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
private enum StudioExportArchive {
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
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
        return dir.appendingPathComponent("NineBotTrace-Evidence.zip")
    }
    static func prepare(records: [EvidenceCatalog.Record], root: URL) throws -> URL {
        let destination = try destination(root: root)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw TraceStoredZIP.Failure.exists }
        let bundle = try EvidenceCatalog.export(records: records, applicationSupport: root)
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
        try TraceStoredZIP.write(entries, to: destination, requireManifest: true)
        // From here on, even cancellation must leave the committed file available.
        return destination
    }
}

// Shared, independently testable modal lifecycle. One request at a time;
// an old delegate result cannot unlock or alter a newer request.
struct StudioModalGate {
    private(set) var id: UUID?
    private var awaitsDelivery = false
    var isLocked: Bool { id != nil }
    mutating func begin(_ request: UUID, delivery: Bool) -> Bool {
        guard id == nil else { return false }
        id = request; awaitsDelivery = delivery
        return true
    }
    mutating func receive(_ request: UUID) -> Bool {
        guard id == request, awaitsDelivery else { return false }
        awaitsDelivery = false
        return true
    }
    // Returns true only if a delivery was dismissed without a delegate result.
    mutating func dismiss() -> Bool {
        let cancelled = id != nil && awaitsDelivery
        id = nil; awaitsDelivery = false
        return cancelled
    }
}

