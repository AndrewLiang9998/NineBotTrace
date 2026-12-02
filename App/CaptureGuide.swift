import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct CaptureGuide:View {
    @StateObject private var capture=CaptureController()
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var confirmLeaveUnsaved = false
    @State private var kind:CaptureKind = .authentication
    @State private var context=CaptureContext()
    @State private var ready=false
    @State private var importing=false
    @State private var rawTransferConsent=false
    private enum ActiveSheet: Identifiable {
        case rawTransfer([URL])
        case uploading(Report)
        case uploadSettings
        var id: String {
            switch self {
            case .rawTransfer: return "rawTransfer"
            case .uploading: return "uploading"
            case .uploadSettings: return "uploadSettings"
            }
        }
    }
    @State private var activeSheet: ActiveSheet?
    @State private var transferTask: Task<Void, Never>?
    @State private var transferSelection: CaptureSession?
    private var isRawTransferActive: Bool {
        if case .rawTransfer = activeSheet { return true }
        return false
    }
    private var transferBusy: Bool { transferTask != nil || isRawTransferActive }
    @State private var exportFeedback = "" 
    @State private var showMore=false
    @State private var showHistory=false
    @State private var stopConfirm=false
    var body:some View {
        List {
            Section {
                TraceUXGuide(title: capture.failed ? "需要恢复记录" : capture.running ? "跟随当前步骤" : capture.session == nil ? "选择目标并准备系统日志" : "补充本轮系统日志",
                             detail: capture.failed ? "重试保存或读取，旧文件保留。" : capture.running ? "操作后按屏幕提示记录实际结果。" : capture.session == nil ? "按 Apple 指引开启诊断；停车后开始。" : "按需补充系统日志；已保存的时间线可最后统一导出。")
                if UploadPolicy.maintainerUploadEnabled {
                Button("可选：设置脱敏摘要上传"){activeSheet = .uploadSettings}.disabled(capture.running || capture.copying || transferBusy)
                    .accessibilityIdentifier("capture.settings")
                }
                if !capture.running && capture.session == nil { Link("Apple 蓝牙日志设置说明",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!) }
                Text(capture.status).accessibilityIdentifier("capture.status")
                if capture.unreadableHistoryCount > 0 {
                    Text("有 \(capture.unreadableHistoryCount) 轮历史暂不可读，文件已保留；可继续使用有效记录。")
                        .font(.caption).foregroundStyle(.orange)
                }
                if !exportFeedback.isEmpty { Text(exportFeedback).font(.caption).accessibilityIdentifier("capture.exportStatus") }
                if capture.failed{Button("重试保存 / 读取"){capture.retry()}}
                Text("本页记录操作时间；真正的蓝牙日志由 Apple 系统记录。原件默认保留本机；脱敏摘要可直接分享，原始文件可在明确确认后通过系统文件选择器转存。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if capture.running,let session=capture.session {running(session)}
            else {
                if let session=capture.session {finished(session)}
                preparation
                if !capture.history.isEmpty {
                    Section {
                        DisclosureGroup("本机历史（\(capture.history.count) 轮）", isExpanded: $showHistory) {
                        ForEach(capture.history){item in
                            Button {capture.select(item)} label:{
                                VStack(alignment:.leading){Text(item.kind.title);Text(Date(timeIntervalSince1970:item.startedUnix),style:.date);Text("原件 \(item.rawFiles.count) 份 · \(item.id.uuidString.prefix(8))").font(.caption)}
                            }.disabled(capture.copying || capture.failed || transferBusy)
                        }
                        }
                    }
                }
            }
            if !capture.running && !capture.copying {
                Section {
                    TraceTaskHelp(task: .legacyCapture)
                    DisclosureGroup("系统日志获取与保存说明") { help }
                }
            }
        }
        .scrollContentBackground(.hidden).background(TraceAppearance.canvas)
        .navigationTitle("认证 / 启动 / 保活")
        .navigationBarBackButtonHidden(capture.running || capture.copying || capture.failed || transferBusy)
        .interactiveDismissDisabled(capture.running || capture.copying || capture.failed || transferBusy || rawTransferConsent)
        .toolbar {
            if capture.failed && !capture.copying && !transferBusy {
                ToolbarItem(placement: .cancellationAction) {
                    Button("暂时返回") { confirmLeaveUnsaved = true }
                        .accessibilityIdentifier("capture.leaveUnsaved")
                }
            }
        }
        .alert("当前变化尚未保存", isPresented: $confirmLeaveUnsaved) {
            Button("重试保存 / 读取") { capture.retry() }
            Button("留在本页", role: .cancel) { }
            Button("保留已有文件并返回", role: .destructive) { dismiss() }
        } message: {
            Text("已保存的记录和原件会保留；尚在内存、未成功写入的变化可能丢失。请先检查空间或解锁手机后重试。")
        }
        .onChange(of: capture.failed) { _, failed in if failed { TraceUXFeedback.issue() } }
        .onChange(of: capture.running) { old, new in if old && !new && !capture.failed { TraceUXFeedback.saved() } }
        .onDisappear { transferTask?.cancel(); transferSelection = nil }
        .onChange(of:phase){_,value in if value == .active{capture.activate()}}
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataDidBecomeAvailableNotification)){_ in if capture.failed{capture.retry()}}
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]){result in
            switch result {case .success(let url):capture.attach(url);case .failure: exportFeedback = "未选择日志或读取失败；已有本机记录不受影响。"}
        }
        .confirmationDialog("原始日志可能包含敏感信息。确认仅转存到本人有权管理的私有位置？",isPresented:$rawTransferConsent,titleVisibility:.visible) {
            Button("选择私有存储位置") {
                guard transferTask == nil, let expected = transferSelection else { return }
                transferSelection = nil
                transferTask = Task { @MainActor in
                    defer { transferTask = nil }
                    // Let the confirmation dialog dismiss before preparing the next sheet.
                    do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                    guard !Task.isCancelled, let files = await capture.prepareExport(expected: expected), !Task.isCancelled, UIApplication.shared.applicationState == .active, capture.session == expected else { return }
                    activeSheet = .rawTransfer(files)
                }
            }
            Button("取消",role:.cancel){ transferSelection = nil }
        } message: {
            Text("建议优先分享脱敏摘要。不要公开上传含账号、认证信息或其他设备通信的原始日志。仅转存已登记并通过本机核验的文件，未完成副本不会被包含。")
        }
        .sheet(item:$activeSheet){ sheet in
            switch sheet {
            case .rawTransfer(let files):
                CaptureFolderExport(files:files,onResult:{ exportFeedback = $0; activeSheet = nil })
            case .uploading(let report):
                UploadView(report:report,onSuccess:{capture.uploaded(report)})
            case .uploadSettings:
                UploadCredentialSetupView()
            }
        }
        .confirmationDialog("提前结束并保留已有操作时间？",isPresented:$stopConfirm,titleVisibility:.visible){
            Button("结束并保留记录",role:.destructive){capture.mark(.interrupted)}
            Button("继续采集",role:.cancel){}
        }
    }
    private var preparation:some View {
        Section("新建一轮采集") {
            Picker("采集目标",selection:$kind){ForEach(CaptureKind.allCases){Text($0.title).tag($0)}}.accessibilityIdentifier("capture.kind")
            Text(kind.preparation)
            DisclosureGroup("车型与版本（本机采集记录）") {
                TextField("车型",text:$context.vehicle)
                TextField("彩屏固件",text:$context.displayFirmware)
                TextField("中控固件",text:$context.centralFirmware)
                TextField("手机型号",text:$context.phone)
                TextField("iOS 版本",text:$context.system)
                TextField("九号出行版本",text:$context.officialAppVersion)
            }
            Button(ready ? "已确认停车、官方日志已开启":"确认停车，并已按 Apple 说明开启蓝牙日志"){ready.toggle()}
                .accessibilityIdentifier("capture.ready").accessibilityValue(ready ? "confirmed":"unconfirmed")
            Button("开始这一轮"){
                if context.system.isEmpty{context.system=UIDevice.current.systemVersion}
                capture.start(kind,context:context);ready=false
            }.buttonStyle(.borderedProminent).disabled(!ready || capture.failed || capture.copying || transferBusy)
                .accessibilityIdentifier("capture.begin")
        }.disabled(capture.copying || transferBusy)
    }
    @ViewBuilder private func running(_ session:CaptureSession)->some View {
        Section(session.kind.title) {
            Text("已过 \(Int(capture.seconds)) 秒 / 最长 \(Int(session.kind.limit)) 秒").monospacedDigit()
            ProgressView(value:min(capture.seconds,session.kind.limit),total:session.kind.limit)
            Text(instruction(session)).font(.headline).accessibilityIdentifier("capture.instruction")
            ForEach(capture.actions,id:\.rawValue){action in
                Button(action.title){capture.mark(action); if !capture.failed { TraceUXFeedback.step() }}.buttonStyle(.borderedProminent)
                    .disabled(capture.failed).accessibilityIdentifier("capture."+action.rawValue)
            }
            Text("切换到九号出行属于正常操作；回来后计时会补齐。不需要让 NineBotTrace 留在前台。按钮记录的是你操作或观察的时间，不是协议确认。")
                .font(.caption)
            Button("提前结束并保留记录",role:.destructive){stopConfirm=true}.accessibilityIdentifier("capture.stop")
        }
    }
    private func instruction(_ s:CaptureSession)->String {
        guard let last = s.marks.last else { return "此轮没有有效操作标记，请结束并保留记录。" }
        switch last.action {
        case .baseline:return capture.seconds<10 ? "先静止10秒，不进行新的操作。":"基线完成，按下方按钮继续。"
        case .connectRequested:return "现在按平时方式让自己的车辆可连接，打开九号出行完成连接，再回来记录结果。若它早已连上，本轮可能没有完整认证。"
        case .startRequested:return "切到九号出行，正常开启导航投屏，回来记录仪表是否出画。"
        case .holdStarted:
            let remaining=max(0,300-Int(capture.seconds-Double(last.elapsedMs)/1000))
            return remaining>0 ? "回到九号出行，静置观察。再过约 \(remaining) 秒返回；期间保持官方 App 运行，别划掉。发生黑屏或断开可随时回来记录。":"已达到5分钟，请按实际情况记录画面是否一直正常。"
        case .stopRequested:return "切到九号出行正常结束导航投屏，再返回记录结果。不要通过锁车、断电或强制关闭 App 来代替。"
        case .alreadyConnected:return "已保留‘开始前已连接’记录。此轮不算完整认证采集；完成后在正常未连接状态另做一轮。"
        default:return "结果已记录。可继续记录正常结束投屏，或完成本轮时间记录。"
        }
    }
    @ViewBuilder private func finished(_ s:CaptureSession)->some View {
        Section((capture.failed ? "本轮记录待保存 · " : "本轮已保存 · ")+s.kind.title) {
            Text(s.marks.last?.action.title ?? "没有有效操作标记").accessibilityIdentifier("capture.result")
            if !s.clockValid{Text("手机时间变化或重启使时间关联失效；原始文件仍可保留，但需重新采集用于精确对照。").foregroundStyle(.orange)}
            Text("接下来：按 Apple 说明保存系统日志 → 选择本机文件 → 保存。下面有找文件步骤。")
            Button(capture.copying ? "正在保存，请稍等…":"第1步：选择这次系统日志"){importing=true}
                .disabled(capture.copying || capture.failed || transferBusy).accessibilityIdentifier("capture.import")
            Text("本轮登记原件 \(s.rawFiles.count) 份（转存后需重新核验）").accessibilityIdentifier("capture.rawCount")
            Text("原件默认留在本机；高级原始日志转存由你自行确认目的地。")
                .font(.caption).accessibilityIdentifier("capture.localOnly")
            Button(showMore ? "收起其他方式":"其他方式（平时不用）"){showMore.toggle()}
                .accessibilityIdentifier("capture.more").accessibilityValue(showMore ? "expanded":"collapsed")
            if showMore {
            Button(s.rawFiles.isEmpty ? "导出本次时间线" : "原始日志与时间线转存（私有位置）"){transferSelection = s; rawTransferConsent=true}
                .disabled(capture.copying || capture.failed || transferBusy)
                .accessibilityIdentifier("capture.rawUpload")
            Text("通过系统文件选择器选择自己的本地或已连接的私有存储；不会由 App 自动上传 GitHub。") .font(.caption)
            if s.rawFiles.isEmpty{Text("目前只有操作时间线；没有原始通信。可保留时间线，最后与本轮系统日志统一导出。").font(.caption)}
            Text("登记文件转存是可选的本机备份；摘要上传只发送摘要。原始文件可能含其他设备通信与敏感信息。")
                .font(.caption)
            if let report = s.uploadReport(), let data = try? report.json() {
                ShareLink(item: String(decoding: data, as: UTF8.self)) { Label("分享脱敏摘要", systemImage: "doc.text") }
                    .accessibilityIdentifier("capture.publicSummary")
            }
            if UploadPolicy.maintainerUploadEnabled {
            Button("用手机网络上传采集摘要"){if let report=capture.session?.uploadReport(){activeSheet = .uploading(report)}}
                .disabled(capture.copying || capture.failed || transferBusy).accessibilityIdentifier("capture.upload")
            if let report=s.uploadReport(),s.uploadReceipt?.matches(report)==true {Text("这份摘要已上传成功").foregroundStyle(.green)}
            }
            Text("脱敏摘要可使用蜂窝数据或普通 Wi-Fi。原件需另外确认并选择存储位置。")
                .font(.caption)
            }
            DisclosureGroup("查看操作时间与原件摘要") {
                ForEach(Array(s.marks.enumerated()),id:\.offset){_,mark in Text("\(mark.elapsedMs/1000)s · \(mark.action.title)")}
                ForEach(s.rawFiles,id:\.filename){raw in Text("\(raw.filename)\n\(raw.bytes) bytes\nSHA-256 \(raw.sha256)").font(.caption).textSelection(.enabled)}
            }
        }
    }
    private var help:some View {
        VStack(alignment: .leading, spacing: 10) {
            Link("Apple 官方蓝牙日志 Profile / Instructions",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
            Text("第一次：打开上面的 Apple 页面，找到「Bluetooth for iOS/iPadOS」。下载 Profile（日志配置文件），到 iPhone「设置」按提示安装。是否需要重启、如何开始记录，以旁边 Instructions 为准。")
            Text("每轮做完：按 Apple 当前 Bluetooth Instructions 中与你的设备和系统匹配的方式生成 sysdiagnose。不要尝试未经确认的按键组合，以免触发紧急呼叫或关机。")
            Text("等约10分钟，再打开「设置」→「隐私与安全性」→「分析与改进」→「分析数据」，找刚才时间、名字以 sysdiagnose 开头的文件。没有就再等几分钟；不要选其他日期的旧文件。")
            Text("打开那个文件 → 点分享 →「存储到文件」→ 选「我的 iPhone」。回到这里，点「第1步：选择这次系统日志」，选刚才保存的文件。保存完成后可查看本机记录或选择脱敏摘要。")
            Text("每个采集目标单独记录并保留，最后到记录页统一导出；建议认证、启动各重复2次，保活连续5分钟。认证轮不解绑、不删配对；保活轮不划掉九号出行。操作全程停车。")
            Text("保存的是完整原件副本，不会因解析器暂不支持而丢弃字节。系统可能省略通信或仍含应用层密文；采集成功不等于已经解出认证或保活指令。")
            Text("原件保存在 App 本机空间并排除系统备份；卸载 App 会丢失。导出副本需自行保管。超大文件可直接留 Mac，只导出本轮时间线。")
        }.font(.caption)
    }
}
struct CaptureFolderExport:UIViewControllerRepresentable {
    let files: [URL]
    let onResult: (String) -> Void
    init(files: [URL], onResult: @escaping (String) -> Void) { self.files = files; self.onResult = onResult }
    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onResult: (String) -> Void
        let expectedNames: [String]
        private var finished = false
        init(expectedNames: [String], _ onResult: @escaping (String) -> Void) { self.expectedNames = expectedNames; self.onResult = onResult }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !finished else { return }; finished = true
            onResult(WizardExportReturn.matches(expectedNames: expectedNames, returned: urls) ? "系统已返回全部预期文件；目标文件的完整性及同步状态仍需核对。" : "返回的文件数量、名称或目录与预期不一致；请核对目标位置，原件仍保存在本机。")
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !finished else { return }; finished = true
            onResult("已取消转存，原件仍保存在本机。")
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(expectedNames: files.map(\.lastPathComponent), onResult) }
    func makeUIViewController(context:Context)->UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting:files,asCopy:true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context){}
}
