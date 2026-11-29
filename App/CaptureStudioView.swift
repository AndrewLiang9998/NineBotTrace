import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine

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

private enum StudioRoute: String, CaseIterable, Identifiable {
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
                .tabItem { Label("采集台", systemImage: "square.grid.2x2") }.tag(0)
                .accessibilityIdentifier("studio.tab.capture")
            NavigationStack { StudioDataCenterView() }
                .tabItem { Label("数据中心", systemImage: "tray.full") }.tag(1)
                .accessibilityIdentifier("studio.tab.records")
            NavigationStack { StudioGuideView() }
                .tabItem { Label("操作指南", systemImage: "book.closed") }.tag(2)
                .accessibilityIdentifier("studio.tab.guide")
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
                VStack(alignment: .leading, spacing: 8) {
                    Text("数据采集台").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("车把测试直接开始；其他数据类型仍可单独采集。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("车把按键 · 实时信号").font(.title2.bold())
                    Text("先按已知键验证通道，再按返回键。没有回调会明确显示。").font(.subheadline).foregroundStyle(.secondary)
                    ReturnLabLaunchButton(enabled: !gattBusy).frame(minHeight: 62)
                    Text("系统原始 HID 数据需要事后导入同轮蓝牙日志。").font(.caption).foregroundStyle(.secondary)
                }.studioCard()
                StudioPathIllustration(kind: .overview)
                if gattBusy {
                    NavigationLink(value: StudioRoute.bluetooth) {
                        Label("蓝牙直连仍在运行 · 查看并保存", systemImage: "dot.radiowaves.left.and.right")
                            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(14).background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                }
                LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    ForEach(StudioRoute.allCases) { route in
                        NavigationLink(value: route) {
                            VStack(alignment: .leading, spacing: 12) {
                                Image(systemName: route.symbol).font(.system(size: 26, weight: .medium))
                                    .foregroundStyle(route.color).frame(width: 48, height: 48)
                                    .background(route.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                                    .accessibilityHidden(true)
                                Text(route.title).font(.headline).foregroundStyle(.primary)
                                Text(route.subtitle).font(.subheadline).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, minHeight: typeSize.isAccessibilitySize ? 0 : 136, alignment: .topLeading)
                            .padding(16)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
                            .contentShape(RoundedRectangle(cornerRadius: 22))
                        }.buttonStyle(.plain).accessibilityIdentifier("studio." + route.rawValue)
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.tap").accessibilityHidden(true)
                    Text("测试车把先用上方一键采集；其他研究使用对应板块，历史记录在数据中心可查。")
                }.font(.footnote).foregroundStyle(.secondary)
                Label("本机保存 · 由你选择分享", systemImage: "lock.shield").font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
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
                Text("广播与连接后的通知是两条不同通道，可分轮采集，再一起导出。")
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
    private var preparedDirectory: URL?
    private var scanID = UUID()
    var canExport: Bool { !working && !loading && !selection.isEmpty }
    func showError(_ error: Error) { errorMessage = error.localizedDescription }
    func refresh() {
        guard !working else { return }
        scanTask?.cancel(); loading = true; errorMessage = nil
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
        guard !working, !urls.isEmpty else { return }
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
            self.message = cancelled ? "已取消导入；成功保留的 \(succeeded) 份原件仍在本机。" : "已保留 \(succeeded) 份原件。文件格式能解析时显示摘要，否则保留原件供电脑分析。"
            self.refresh()
            if !failures.isEmpty { self.errorMessage = "\(failures.count) 份未能导入：" + failures.prefix(2).joined(separator: "；") }
        }
    }
    func exportSelection() {
        guard canExport else { return }
        cleanupExport(); working = true; errorMessage = nil; message = "正在复制原件并校验"
        let chosen = records.filter { selection.contains($0.id) }, root = StudioStorage.applicationSupport
        operation = Task { [weak self] in
            let job = Task.detached(priority: .utility) { () throws -> (URL, URL) in
                let bundle = try EvidenceCatalog.export(records: chosen, applicationSupport: root)
                let output = FileManager.default.temporaryDirectory.appendingPathComponent("NineBotTrace-Evidence-" + UUID().uuidString + ".zip")
                do {
                    try Task.checkCancellation()
                    let manifestBytes = Int64((try bundle.manifestURL.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
                    let originalBytes = bundle.manifest.entries.reduce(manifestBytes) { $0 + $1.bytes }
                    let attributes = try FileManager.default.attributesOfFileSystem(forPath: bundle.directory.path)
                    if let free = attributes[.systemFreeSize] as? NSNumber {
                        // forUploading creates a ZIP and we retain a second immutable copy.
                        let required = originalBytes * 2 + Int64(bundle.manifest.entries.count) * 4096 + 64 * 1024 * 1024
                        guard free.int64Value >= required else { throw EvidenceCatalog.Failure.insufficientSpace }
                    }
                    var coordinationError: NSError?, copyError: Error?, copied = false
                    NSFileCoordinator().coordinate(readingItemAt: bundle.directory, options: .forUploading, error: &coordinationError) { coordinated in
                        do {
                            try Task.checkCancellation()
                            try FileManager.default.copyItem(at: coordinated, to: output)
                            copied = true
                        } catch { copyError = error }
                    }
                    if let coordinationError { throw coordinationError }
                    if let copyError { throw copyError }
                    guard copied else { throw CocoaError(.fileWriteUnknown) }
                    let values = try output.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { throw CocoaError(.fileWriteUnknown) }
                    try Task.checkCancellation()
                    return (output, bundle.directory)
                } catch {
                    try? FileManager.default.removeItem(at: output)
                    try? FileManager.default.removeItem(at: bundle.directory)
                    throw error
                }
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                guard let self else {
                    Self.removePrepared([result.0, result.1]); return
                }
                if Task.isCancelled {
                    Self.removePrepared([result.0, result.1])
                    self.working = false; self.message = "已取消导出，原始记录保持不变。"; return
                }
                self.archiveURL = result.0; self.preparedDirectory = result.1
                self.message = "证据包已准备好，包含原件、来源索引和 SHA-256 校验。请点分享保存到文件或发送。"
                self.working = false
            } catch is CancellationError {
                self?.working = false; self?.message = "已取消导出，原始记录保持不变。"
            } catch {
                guard let self else { return }
                self.working = false; self.errorMessage = error.localizedDescription; self.message = "导出未完成，原始记录保持不变。"
            }
        }
    }
    func cancel() { operation?.cancel(); message = "正在取消；已成功保留的原件仍在本机。" }
    func cleanupExport() {
        let owned = [archiveURL, preparedDirectory].compactMap { $0 }
        archiveURL = nil; preparedDirectory = nil
        Self.removePrepared(owned)
    }
    private static func removePrepared(_ urls: [URL]) {
        // A bundle may contain gigabytes of independent copies. Unlink only
        // those owned temporary files, without blocking UI navigation.
        DispatchQueue.global(qos: .utility).async {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }
    func leave() { scanTask?.cancel(); operation?.cancel() }
    deinit { scanTask?.cancel(); operation?.cancel() }
}

private struct StudioDataCenterView: View {
    @StateObject private var model = StudioEvidenceModel()
    @State private var filter = "all"
    @State private var importer = false
    @State private var details: EvidenceCatalog.Record?
    @State private var sharing = false
    @Environment(\.scenePhase) private var scenePhase
    private var filtered: [EvidenceCatalog.Record] {
        model.records.filter { filter == "all" || (filter == "capture" ? $0.source != "EvidenceImports-v1" : $0.source == "EvidenceImports-v1") }
    }
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("把证据放在一起").font(.title2.bold())
                    Text("各板块的原始格式保持不变。选择本轮所需记录，统一导出一个证据包。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        StudioMetric(value: String(model.records.count), title: "本机文件")
                        Spacer()
                        StudioMetric(value: String(model.selection.count), title: "已选文件")
                    }
                }.padding(.vertical, 6)
                Button { importer = true } label: { Label("导入系统日志或原件", systemImage: "square.and.arrow.down") }
                    .disabled(model.working || model.loading).accessibilityIdentifier("studio.records.import")
            }
            if model.loading { Section { ProgressView("正在盘点本机记录") } }
            if let inventory = model.inventory, inventory.omittedRecords > 0 || inventory.unreadableFiles > 0 || !inventory.warnings.isEmpty {
                Section {
                    Label("部分文件未能完整盘点", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    Text("无法读取 \(inventory.unreadableFiles) 份；达到盘点限额时遗漏数为下界。原文件没有被删除。")
                        .font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup("盘点详情") { ForEach(Array(inventory.warnings.prefix(12).enumerated()), id: \.offset) { Text($0.element).font(.caption).textSelection(.enabled) } }
                }
            }
            if let error = model.errorMessage { Section { Label(error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.orange) } }
            if !model.message.isEmpty { Section { Text(model.message).font(.subheadline).accessibilityIdentifier("studio.records.status") } }
            Section {
                Picker("记录类型", selection: $filter) { Text("全部").tag("all"); Text("采集记录").tag("capture"); Text("导入原件").tag("imports") }.pickerStyle(.segmented)
                if !model.loading && model.records.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "tray").font(.system(size: 38)).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text("还没有采集记录").font(.headline)
                        Text("去采集台开始一轮，或导入已有的系统日志。").font(.subheadline).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 28).accessibilityIdentifier("studio.records.empty")
                }
                ForEach(filtered) { record in
                    HStack(alignment: .top, spacing: 12) {
                        Button {
                            if model.selection.contains(record.id) { model.selection.remove(record.id) } else { model.selection.insert(record.id) }
                        } label: {
                            Image(systemName: model.selection.contains(record.id) ? "checkmark.circle.fill" : "circle")
                                .font(.title2).frame(width: 44, height: 44)
                        }.buttonStyle(.plain).disabled(model.working || !StudioEvidenceLabels.selectable(record))
                            .accessibilityLabel((model.selection.contains(record.id) ? "取消选择 " : "选择 ") + record.name)
                        Button { details = record } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(StudioEvidenceLabels.title(record)).font(.headline).foregroundStyle(.primary)
                                    if record.incomplete { Image(systemName: "exclamationmark.circle").foregroundStyle(.orange) }
                                }
                                if record.source == "EvidenceImports-v1" {
                                    Text(record.name).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Text(StudioEvidenceLabels.date(record)).font(.subheadline).foregroundStyle(.secondary)
                                Text(StudioEvidenceLabels.summary(record)).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain).disabled(model.working)
                    }.padding(.vertical, 5)
                }
                if !model.records.isEmpty && filtered.isEmpty { Text("这个分类暂时没有记录。").foregroundStyle(.secondary) }
            } header: {
                HStack { Text("本机记录"); Spacer(); Button(model.selection.isEmpty ? "全选" : "清空选择") { if model.selection.isEmpty { model.selectAll() } else { model.selection = [] } }.disabled(model.working) }
            }
            if model.working { Section { ProgressView(model.message); Button("取消处理") { model.cancel() } } }
            if let url = model.archiveURL {
                Section {
                    Button { sharing = true } label: { Label("分享已准备的证据包", systemImage: "square.and.arrow.up").frame(minHeight: 44) }
                    Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Button { model.exportSelection() } label: { Label("导出所选记录", systemImage: "archivebox").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent).disabled(!model.canExport).accessibilityIdentifier("studio.records.export")
                Text("先结束相关采集再导出。盘点与复制期间文件发生变化时会要求刷新，避免混合两个不同状态的文件。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.listStyle(.insetGrouped).navigationTitle("数据中心")
            .toolbar { ToolbarItem(placement: .primaryAction) { Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("刷新记录").disabled(model.working) } }
            .task { model.refresh() }
            .onChange(of: scenePhase) { _, value in if value == .active && !model.working { model.refresh() } }
            .onDisappear { if !sharing && !importer { model.leave(); model.cleanupExport() } }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.data, .archive, .json], allowsMultipleSelection: true) { result in
                switch result { case .success(let urls): model.importFiles(urls); case .failure(let error): if (error as NSError).code != NSUserCancelledError { model.showError(error) } }
            }
            .sheet(item: $details) { record in StudioRecordDetail(record: record) }
            .sheet(isPresented: $sharing, onDismiss: model.cleanupExport) {
                if let url = model.archiveURL { StudioShareSheet(url: url) { sharing = false } }
            }
    }
}

private enum StudioEvidenceLabels {
    static func selectable(_ record: EvidenceCatalog.Record) -> Bool {
        record.bytes >= 0 && record.snapshotToken != nil && !["changed", "unreadable"].contains(record.parseStatus)
    }
    static func title(_ record: EvidenceCatalog.Record) -> String {
        switch record.category {
        case "wizard": return "综合采集"
        case "returnLab": return "返回键实验"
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

private struct StudioGuideView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("一次采集，三步完成").font(.largeTitle.bold())
                StudioPathIllustration(kind: .overview)
                guideStep("1", "停车准备", "保持车辆通电和手机正常连接，选择本轮要观察的数据。首次使用先做综合采集。", icon: "parkingsign.circle")
                guideStep("2", "按画面操作", "等待准备提示，再按车把或操作投屏。没有完成的组可重测，离开前台的时段会单独标记。", icon: "hand.tap")
                guideStep("3", "检查并导出", "到数据中心看各来源的时间、大小和完整状态；补上系统日志后，选择文件导出一个证据包。", icon: "archivebox")
                VStack(alignment: .leading, spacing: 14) {
                    Text("选哪个板块？").font(.headline)
                    ForEach(StudioRoute.allCases) { route in
                        NavigationLink { route.destination.toolbar(.hidden, for: .tabBar) } label: {
                            HStack(spacing: 12) { Image(systemName: route.symbol).frame(width: 26); Text(route.title); Spacer(); Image(systemName: "chevron.right").font(.caption) }
                        }.frame(minHeight: 44)
                    }
                }.studioCard()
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

private struct StudioShareSheet: UIViewControllerRepresentable {
    let url: URL
    let finished: () -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in DispatchQueue.main.async { finished() } }
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct StudioMetric: View {
    let value: String
    let title: String
    var body: some View { VStack(alignment: .leading, spacing: 3) { Text(value).font(.title2.bold()).monospacedDigit(); Text(title).font(.caption).foregroundStyle(.secondary) } }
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
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}
extension View { func studioCard() -> some View { modifier(StudioCardModifier()) } }
