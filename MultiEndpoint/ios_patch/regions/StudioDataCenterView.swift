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

