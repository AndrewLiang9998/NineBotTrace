import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct UploadCredentialSetupView:View {
    @State private var importing=false
    @State private var status=PersonalUploadCredential.value.isEmpty ? "还没有设置上传":"已经设置好了，以后会自动使用"
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            List {
                Section("只需设置一次") {
                    Text(status).accessibilityIdentifier("setup.status")
                    Text("先把提供给你的 NineBotTrace-Upload-Setup.plist 保存到 iPhone 的「文件」。点下面的按钮选择它，不用输入长串字符。")
                    Button("选择上传配置文件"){importing=true}.accessibilityIdentifier("setup.import")
                    Text("设置好后，每轮采集直接点上传。配置保存在这台手机的钥匙串里，不会混进车辆日志。").font(.caption)
                }
                Section("如果以后上传失败") {
                    Text("先确认手机能上网。如果提示凭据过期，再用新配置重新设置一次。这个文件包含你的私人上传权限，请只在自己设备上保管。")
                }
            }
            .navigationTitle("设置上传")
            .toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}}}
            .fileImporter(isPresented:$importing,allowedContentTypes:[.data]){result in
                do {_ = try PersonalUploadCredential.importFile(try result.get());status="设置成功，以后上传不用再输入。"}
                catch {status="没有设置成功。请保持手机解锁，选择提供给你的上传配置文件，再试一次。"}
            }
        }
    }
}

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
        busy=true;status="正在整理这次日志，请稍等…";UIApplication.shared.isIdleTimerDisabled=true
        let job=Task.detached(priority:.userInitiated){try RawCaptureBuilder.prepare(session:session,folder:folder)}
        preparation=job
        work=Task {
            defer{busy=false;preparation=nil;UIApplication.shared.isIdleTimerDisabled=false}
            do {
                let result=try await job.value;try Task.checkCancellation()
                bundle=result
                let m=try result.manifest
                let size=ByteCountFormatter.string(fromByteCount:m.files.reduce(Int64(0)){$0+$1.bytes},countStyle:.file)
                status="整理好了：\(m.files.count) 份蓝牙日志，共 \(size)。手机里也保留了一份。"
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
                        self.status="正在上传，已完成 \(Int(self.fraction*100))%。中断后可以继续。"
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
            case .token:return "请先点「上传设置」，导入提供给你的配置文件。"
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
    @State private var settings=false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    var body:some View {
        NavigationStack {
            List {
                Section("上传这次采集") {
                    Text(model.status).accessibilityIdentifier("raw.status")
                    Text("发到你的私有 NineBotTrace 仓库，供分析认证、启动和保活。上传的是完整蓝牙日志和本轮操作记录，可能包含设备与认证信息；手机原件会保留。")
                    Text("请让手机能上网，并保持这个页面打开。支持手机流量；如果还连着车辆热点，请先断开热点。")
                }
                Section {
                    if model.bundle == nil {
                        Button("重新整理日志"){model.prepare(session,folder:folder)}
                            .disabled(model.busy).accessibilityIdentifier("raw.prepare")
                    }
                    if !PersonalUploadCredential.value.isEmpty {
                        Text("上传已设置好，无需输入。")
                    }
                    Button(PersonalUploadCredential.value.isEmpty ? "先设置上传（只需一次）":"上传设置"){settings=true}
                        .disabled(model.busy).accessibilityIdentifier("raw.settings")
                    Button("上传到我的私有仓库 / 继续上传"){
                        let value=token.trimmingCharacters(in:.whitespacesAndNewlines)
                        model.upload(token:value)
                    }.disabled(model.busy || model.bundle == nil || !UploadPolicy.validToken(token.trimmingCharacters(in:.whitespacesAndNewlines)))
                        .accessibilityIdentifier("raw.send")
                    if model.busy {
                        ProgressView(value:model.fraction)
                        Button("暂停并保留进度"){model.cancel()}.accessibilityIdentifier("raw.pause")
                    }
                    if let link=model.link,let url=URL(string:link) {
                        Link("查看已上传的完整数据",destination:url)
                        Button("复制结果链接，发给分析者"){UIPasteboard.general.string=link;model.status="结果链接已复制。把链接发给分析者即可，手机里的日志仍保留。"}
                    }
                }
                Section("上传完成后") {
                    Text("点「复制结果链接」并发给分析者，就可以直接分析，不用再通过 Mac 转文件。")
                    Text("中断了就回来点继续，不用重新采集。手机里的原件不会自动删除；卸载 App 前请先确认上传成功。")
                    DisclosureGroup("高级：文件校验信息") {
                        if let bundle=model.bundle,let m=try? bundle.manifest {
                            ForEach(m.files,id:\.name){f in Text("\(f.name) · \(f.bytes) 字节\nSHA-256 \(f.sha256)").font(.caption).textSelection(.enabled)}
                            Text("清单：\(bundle.digest)").font(.caption).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("上传原始蓝牙日志")
            .toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){token="";dismiss()}.disabled(model.busy)}}
            .interactiveDismissDisabled(model.busy)
            .onChange(of:phase){_,value in if value == .background{model.background()}}
            .onDisappear{model.cancel();token=""}
            .sheet(isPresented:$settings,onDismiss:{token=PersonalUploadCredential.value}){UploadCredentialSetupView()}
            .task{if model.bundle==nil{model.prepare(session,folder:folder)}}
        }
    }
}
