import Foundation
import SwiftUI
import UIKit
import Darwin

@MainActor final class CaptureController:ObservableObject {
    @Published private(set) var session:CaptureSession?
    @Published private(set) var history:[CaptureSession]=[]
    @Published private(set) var seconds=0.0
    @Published private(set) var status="按步骤记录官方 App 的连接、投屏与保活。"
    @Published private(set) var failed=false
    @Published private(set) var copying=false
    @Published private(set) var unreadableHistoryCount=0
    private let store: LocalCaptureStore = {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let testMode = CommandLine.arguments.contains("--ui-testing")
        let testID = CommandLine.arguments.first(where: { $0.hasPrefix("--wizard-test-id=") }).flatMap { UUID(uuidString: String($0.dropFirst("--wizard-test-id=".count))) }
        let name = testMode ? "NineBotTrace-LocalCaptures-UITest" + (testID.map { "-" + $0.uuidString } ?? "") : "NineBotTrace-LocalCaptures"
        return LocalCaptureStore(root: root.appendingPathComponent(name, isDirectory: true))
    }()
    private var timer:Timer?
    // Continuous time includes device sleep; foreground return must not confuse
    // screen lock with a wall-clock change.
    private var uptime:Double {
        var info=mach_timebase_info_data_t();mach_timebase_info(&info)
        return Double(mach_continuous_time())*Double(info.numer)/Double(info.denom)/1_000_000_000
    }
    var running:Bool {session.map{!$0.ended} ?? false}
    var actions:[CaptureAction] {session?.allowed(at:seconds) ?? []}
    init(){reload()}
    deinit{timer?.invalidate()}
    func reload() {
        guard !copying else{return}
        do {
            guard UIApplication.shared.isProtectedDataAvailable else { throw CocoaError(.fileReadNoPermission) }
            let inventory=try store.sessionInventory()
            history=inventory.sessions;unreadableHistoryCount=inventory.unreadableCount;failed=false
            if session==nil,let unfinished=history.first(where:{!$0.ended}) {session=unfinished;activate()}
        } catch {failed=true;status="历史记录读取失败，原文件仍保留。解锁手机后点击重试，不会覆盖旧记录。"}
    }
    func start(_ kind:CaptureKind,context:CaptureContext) {
        guard !running,!copying,!failed else{return}
        session=CaptureSession(kind:kind,context:context,wall:Date().timeIntervalSince1970,uptime:uptime)
        seconds=0;persist();activate()
    }
    func select(_ item:CaptureSession) {
        guard !running,!copying,!failed else{return}
        do {session=try store.load(item.id);activate()}
        catch{failed=true;status="无法读取本次记录，请重试；原件保持不变。"}
    }
    func activate() {
        tick()
        timer?.invalidate();timer=nil
        if running {timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true){[weak self] _ in Task{@MainActor in self?.tick()}}}
    }
    func tick() {
        guard var value=session,!value.ended else{return}
        let wall=Date().timeIntervalSince1970,up=uptime
        seconds=min(value.kind.limit,max(0,value.elapsed(wall:wall,uptime:up) ?? seconds))
        if value.reconcile(wall:wall,uptime:up) {
            session=value;timer?.invalidate();timer=nil;persist()
        }
    }
    func mark(_ action:CaptureAction) {
        guard var value=session,!copying,(!failed || action == .interrupted) else{return}
        _=value.record(action,wall:Date().timeIntervalSince1970,uptime:uptime)
        session=value;persist();tick()
        if value.ended{timer?.invalidate();timer=nil}
    }
    func retry(){if session != nil {persist()}else{reload()}}
    func uploaded(_ report:Report) {
        guard session?.id==report.sessionID,session?.revision==report.revision else{return}
        session?.uploadReceipt=UploadReceipt(report);persist()
        if !failed{status="脱敏采集摘要已上传 NineBotTrace；原始日志仍保存在本机。"}
    }
    private func persist() {
        guard let session else{return}
        do {
            try store.save(session)
            let inventory=try store.sessionInventory()
            history=inventory.sessions;unreadableHistoryCount=inventory.unreadableCount;failed=false
            status=session.ended ? "操作时间线已保存本机；下一步保留原始系统日志。":"时间标记已保存。系统蓝牙日志由 iOS 记录。"
        } catch{failed=true;status="本机保存失败。当前记录仍在内存，请解锁手机或检查空间后重试保存。"}
    }
    func prepareExport(expected: CaptureSession) async -> [URL]? {
        guard !Task.isCancelled, let session, session == expected, session.ended, !failed, !copying else {
            status = "记录已变化或仍在处理；请重新选择导出。"; return nil
        }
        copying = true
        status = "正在核验本机记录与登记文件…"
        defer { copying = false }
        let store = self.store
        let worker = Task.detached(priority: .utility) { try store.verifiedSessionFiles(session) }
        do {
            let files = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, self.session == session else { status = "导出已取消或记录已变化。"; return nil }
            status = "本机登记文件核验通过；目标副本仍需核验。"
            return files
        } catch {
            status = "本机记录或登记文件缺失、变化或核验取消；未发起转存，原件仍保留。"
            return nil
        }
    }
    func attach(_ url:URL) {
        guard let session,session.ended,!failed,!copying else{return}
        guard session.rawFiles.count < CaptureSession.maximumReceipts else { status="本轮已达本机历史记录上限；请保留原件并新建一轮。"; return }
        copying=true;status="正在复制原始文件并计算 SHA-256，请保持本页打开。"
        let store=self.store,id=session.id
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let scoped=url.startAccessingSecurityScopedResource()
            defer{if scoped{url.stopAccessingSecurityScopedResource()}}
            var outcome:Result<RawCaptureReceipt,Error> = .failure(LocalCaptureStore.Failure.invalidSource)
            var coordinationError:NSError?
            NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&coordinationError) { readable in
                outcome=Result{try store.retain(readable,for:id)}
            }
            if let coordinationError {outcome = .failure(coordinationError)}
            let result=outcome
            Task{@MainActor [weak self] in
                guard let self else{return};self.copying=false
                guard self.session?.id==id else{return}
                switch result {
                case .success(let receipt):
                    self.session?.rawFiles.append(receipt);self.session?.revision=UUID();self.persist()
                    if !self.failed{self.status="原件已完整复制到本机并记录 SHA-256。可将登记文件转存至独立目录。"}
                case .failure:
                    self.status="原件复制未完成。支持单文件 .pklg、.tar、.tar.gz、.zip（压缩归档校验上限 512 MiB，单份 .pklg 解析上限 32 MiB，原始单文件复制上限 2 GiB）。请检查本机空间、文件是否已下载；保留来源原件后重试。已产生的 .partial 文件不是完整日志，不会标为成功。"
                }
            }
        }
    }
}
