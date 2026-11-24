import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor final class RawUploadModel:ObservableObject {
    @Published var bundle:PreparedRawCapture?
    @Published var status="准备上传完整蓝牙日志"
    @Published var busy=false
    @Published var fraction=0.0
    @Published var link:String?
    private var work:Task<Void,Never>?
    private var preparation:Task<PreparedRawCapture,Error>?
    private let cooldownKey="rawUpload.retryAfter"
    func prepare(_ session:CaptureSession,folder:URL) {
        guard !busy else{return}
        busy=true;status="正在核验原件并在手机提取蓝牙日志…";UIApplication.shared.isIdleTimerDisabled=true
        let job=Task.detached(priority:.userInitiated){try RawCaptureBuilder.prepare(session:session,folder:folder)}
        preparation=job
        work=Task {
            defer{busy=false;preparation=nil;UIApplication.shared.isIdleTimerDisabled=false}
            do {
                let result=try await job.value;try Task.checkCancellation()
                bundle=result
                let m=try result.manifest
                status="已准备 \(m.files.count) 份完整蓝牙日志，\(m.files.reduce(Int64(0)){$0+$1.bytes}) 字节。原件仍保留本机。"
                let receipt=result.folder.appendingPathComponent("uploaded.json")
                if FileManager.default.fileExists(atPath:receipt.path) {
                    status += " 此准备包已有本地上传回执。"
                }
            } catch {status=message(error)}
        }
    }
    func upload(token:String) {
        guard !busy,let bundle else{return}
        let after=UserDefaults.standard.double(forKey:cooldownKey)
        guard Date().timeIntervalSince1970>=after else{status="GitHub 冷却中，请在 \(Date(timeIntervalSince1970:after).formatted()) 后继续。";return}
        busy=true;link=nil;UIApplication.shared.isIdleTimerDisabled=true
        work=Task {
            let config=GitHubUploader.configuration();config.timeoutIntervalForRequest=60;config.timeoutIntervalForResource=120
            let network=URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
            defer{network.invalidateAndCancel();busy=false;UIApplication.shared.isIdleTimerDisabled=false}
            do {
                let result=try await RawUploadTransaction.run(bundle,token:token,progress:{done,total in
                    await MainActor.run {
                        self.fraction=Double(done)/Double(total)
                        self.status="已核验 \(done)/\(total) 个上传项目。中断后点击继续即可。"
                    }
                },transport:{request in
                    let (data,response)=try await network.data(for:request)
                    guard let http=response as? HTTPURLResponse else{throw RawUploadFailure.response}
                    return (data,http)
                })
                try PersonalUploadCredential.save(token)
                // Only write success after manifest read-back. Keep receipt beside local chunks.
                let receipt=try JSONSerialization.data(withJSONObject:["url":result,"manifestSHA256":bundle.digest,
                    "uploadedUnix":Date().timeIntervalSince1970],options:[.sortedKeys])
                try receipt.write(to:bundle.folder.appendingPathComponent("uploaded.json"),options:.atomic)
                link=result;status="完整蓝牙日志和时间线已上传并核验；本机原件保留。"
            } catch {
                if case RawUploadFailure.rateLimited(let date)=error {
                    UserDefaults.standard.set(date.timeIntervalSince1970,forKey:cooldownKey)
                }
                status=message(error)
            }
        }
    }
    func cancel(){preparation?.cancel();work?.cancel()}
    func background(){if busy{cancel()}}
    private func message(_ error:Error)->String {
        if error is CancellationError || (error as? URLError)?.code == .cancelled{return "已暂停。原件和已上传分块保留；回到本页后继续。"}
        if let e=error as? LocalizedError,let description=e.errorDescription{return description}
        if error is URLError{return "网络中断或不可达。请断开无互联网的车机热点，确认允许蜂窝网络，然后继续上传。"}
        if let e=error as? UploadTransaction.Failure {
            switch e {
            case .token:return "请输入仅授权 NineBotTrace 仓库的 fine-grained token。"
            case .identity:return "目标不是预期的私有 NineBotTrace 仓库；未上传原始日志。"
            default:break
            }
        }
        return "处理未完成（\((error as NSError).domain) / \((error as NSError).code)）。原件保留，请重试。"
    }
}
struct RawUploadView:View {
    let session:CaptureSession
    let folder:URL
    @StateObject private var model=RawUploadModel()
    @State private var token=PersonalUploadCredential.value
    @State private var consent=false
    @State private var importingCredential=false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    var body:some View {
        NavigationStack {
            List {
                Section("完整蓝牙数据 → 私有 GitHub") {
                    Text(model.status).accessibilityIdentifier("raw.status")
                    Text("目标：AndrewLiang9998/NineBotTrace")
                    Text("上传完整 .pklg 原始字节、车型/版本、绝对时间及操作标记。蓝牙日志可能包含设备标识、认证材料和其他设备的蓝牙通信，请只在自己的私有仓库保管。完整 sysdiagnose 的其他文件不会上传。")
                    Text("这会使用手机流量。Base64 编码及请求封装有额外流量开销；请保持此页前台，切后台会暂停。")
                }
                Section {
                    if model.bundle == nil {
                        Button("在手机提取并核验蓝牙日志"){model.prepare(session,folder:folder)}
                            .disabled(model.busy).accessibilityIdentifier("raw.prepare")
                    }
                    if let bundle=model.bundle,let m=try? bundle.manifest {
                        ForEach(m.files,id:\.name){f in Text("\(f.name) · \(f.bytes) 字节\nSHA-256 \(f.sha256)").font(.caption).textSelection(.enabled)}
                        Text("目录指纹：\(bundle.digest)").font(.caption).textSelection(.enabled)
                    }
                    if !PersonalUploadCredential.value.isEmpty {
                        Text("本机钥匙串已有上传凭据，无需再次输入。")
                    }
                    Button("首次导入上传配置（只需一次）"){importingCredential=true}
                        .disabled(model.busy).accessibilityIdentifier("raw.importCredential")
                    DisclosureGroup("更换上传凭据（仅失效时需要）") {
                        SecureField("GitHub fine-grained token",text:$token)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(model.busy)
                            .accessibilityIdentifier("raw.token")
                    }
                    Text("导入配置后凭据保存在本机钥匙串，以后自动使用；不进入源码、安装包或采集日志。手动替换的值会在成功上传后保存。").font(.caption)
                    Button(consent ? "已确认上传本轮完整蓝牙数据":"确认将本轮完整蓝牙数据上传到上述私有仓库"){consent.toggle()}
                        .disabled(model.busy).accessibilityIdentifier("raw.consent")
                    Button("上传 / 继续上传"){
                        let value=token.trimmingCharacters(in:.whitespacesAndNewlines)
                        model.upload(token:value)
                    }.disabled(model.busy || model.bundle == nil || !consent || !UploadPolicy.validToken(token.trimmingCharacters(in:.whitespacesAndNewlines)))
                        .accessibilityIdentifier("raw.send")
                    if model.busy {
                        ProgressView(value:model.fraction)
                        Button("暂停并保留进度"){model.cancel()}.accessibilityIdentifier("raw.pause")
                    }
                    if let link=model.link,let url=URL(string:link) {
                        Link("查看已上传的完整数据",destination:url)
                        Text(link).font(.caption).textSelection(.enabled)
                    }
                }
                Section("上传完成后") {
                    Text("将成功页的目录链接发给分析者。仓库中的 manifest.json 与全部 .b64 分块可以逐字节还原 .pklg；分块不是摘要。无需先用 Mac 解包或转发。")
                    Text("没有 manifest.json 的远端目录表示尚未完成。重试会核对并跳过相同分块，不覆盖不同内容。本机副本不自动删除；卸载 App 前请确认远端上传完整或另行导出。")
                }
            }
            .navigationTitle("上传原始蓝牙日志")
            .toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){token="";dismiss()}.disabled(model.busy)}}
            .interactiveDismissDisabled(model.busy)
            .onChange(of:phase){_,value in if value == .background{model.background()}}
            .onDisappear{model.cancel();token=""}
            .fileImporter(isPresented:$importingCredential,allowedContentTypes:[.data]){result in
                do {
                    let url=try result.get();token=try PersonalUploadCredential.importFile(url)
                    model.status="上传凭据已保存到本机钥匙串，以后无需输入。上传时会核对私有仓库。"
                } catch {model.status="配置未导入，请确认选择的是 NineBotTrace 上传配置，并保持手机解锁。"}
            }
        }
    }
}
