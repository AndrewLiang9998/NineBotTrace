import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct CaptureGuide:View {
    @StateObject private var capture=CaptureController()
    @Environment(\.scenePhase) private var phase
    @State private var kind:CaptureKind = .authentication
    @State private var context=CaptureContext()
    @State private var ready=false
    @State private var importing=false
    @State private var exporting=false
    @State private var uploading=false
    @State private var rawUploading=false
    @State private var uploadSettings=false
    @State private var showMore=false
    @State private var stopConfirm=false
    var body:some View {
        List {
            Section {
                Text("MMAX2 三步采集").font(.title2.bold())
                Text("① 第一次先准备系统日志和上传配置\n② 选认证、启动或保活，跟着按钮操作\n③ 选择这次系统日志，点上传")
                Button("设置上传（只需一次）"){uploadSettings=true}.disabled(capture.running || capture.copying)
                    .accessibilityIdentifier("capture.settings")
                Link("第一次：打开 Apple 蓝牙日志设置说明",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
                Text(capture.status).accessibilityIdentifier("capture.status")
                if capture.failed{Button("重试保存 / 读取"){capture.retry()}}
                Text("本页记录操作时间；真正的蓝牙日志由 Apple 系统记录。导入后可直接用手机上传完整蓝牙日志到你的私有 GitHub，本机保留原件。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if capture.running,let session=capture.session {running(session)}
            else {
                if let session=capture.session {finished(session)}
                preparation
                if !capture.history.isEmpty {
                    Section("本机历史（不会自动覆盖）") {
                        ForEach(capture.history){item in
                            Button {capture.select(item)} label:{
                                VStack(alignment:.leading){Text(item.kind.title);Text(Date(timeIntervalSince1970:item.startedUnix),style:.date);Text("原件 \(item.rawFiles.count) 份 · \(item.id.uuidString.prefix(8))").font(.caption)}
                            }.disabled(capture.copying || capture.failed)
                        }
                    }
                }
            }
            help
        }
        .navigationTitle("认证 / 启动 / 保活")
        .navigationBarBackButtonHidden(capture.running || capture.copying || capture.failed)
        .onChange(of:phase){_,value in if value == .active{capture.activate()}}
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataDidBecomeAvailableNotification)){_ in if capture.failed{capture.retry()}}
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]){result in
            switch result {case .success(let url):capture.attach(url);case .failure:break}
        }
        .sheet(isPresented:$exporting){if let folder=capture.folder{CaptureFolderExport(folder:folder)}}
        .sheet(isPresented:$uploading){
            if let report=capture.session?.uploadReport(){UploadView(report:report,onSuccess:{capture.uploaded(report)})}
        }
        .sheet(isPresented:$rawUploading){
            if let session=capture.session,let folder=capture.folder{RawUploadView(session:session,folder:folder)}
        }
        .sheet(isPresented:$uploadSettings){UploadCredentialSetupView()}
        .confirmationDialog("提前结束并保留已有操作时间？",isPresented:$stopConfirm,titleVisibility:.visible){
            Button("结束并保留记录",role:.destructive){capture.mark(.interrupted)}
            Button("继续采集",role:.cancel){}
        }
    }
    private var preparation:some View {
        Section("新建一轮采集") {
            Picker("采集目标",selection:$kind){ForEach(CaptureKind.allCases){Text($0.title).tag($0)}}.accessibilityIdentifier("capture.kind")
            Text(kind.preparation)
            DisclosureGroup("车型与版本（完整数据上传时一同发送）") {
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
            }.buttonStyle(.borderedProminent).disabled(!ready || capture.failed || capture.copying)
                .accessibilityIdentifier("capture.begin")
        }.disabled(capture.copying)
    }
    @ViewBuilder private func running(_ session:CaptureSession)->some View {
        Section(session.kind.title) {
            Text("已过 \(Int(capture.seconds)) 秒 / 最长 \(Int(session.kind.limit)) 秒").monospacedDigit()
            ProgressView(value:min(capture.seconds,session.kind.limit),total:session.kind.limit)
            Text(instruction(session)).font(.headline).accessibilityIdentifier("capture.instruction")
            ForEach(capture.actions,id:\.rawValue){action in
                Button(action.title){capture.mark(action)}.buttonStyle(.borderedProminent)
                    .disabled(capture.failed).accessibilityIdentifier("capture."+action.rawValue)
            }
            Text("切换到九号出行属于正常操作；回来后计时会补齐。不需要让 NineBotTrace 留在前台。按钮记录的是你操作或观察的时间，不是协议确认。")
                .font(.caption)
            Button("提前结束并保留记录",role:.destructive){stopConfirm=true}.accessibilityIdentifier("capture.stop")
        }
    }
    private func instruction(_ s:CaptureSession)->String {
        switch s.marks.last!.action {
        case .baseline:return capture.seconds<10 ? "先静止10秒，不进行新的操作。":"基线完成，按下方按钮继续。"
        case .connectRequested:return "现在按平时方式让自己的车辆可连接，打开九号出行完成连接，再回来记录结果。若它早已连上，本轮可能没有完整认证。"
        case .startRequested:return "切到九号出行，正常开启导航投屏，回来记录仪表是否出画。"
        case .holdStarted:
            let remaining=max(0,300-Int(capture.seconds-Double(s.marks.last!.elapsedMs)/1000))
            return remaining>0 ? "回到九号出行，静置观察。再过约 \(remaining) 秒返回；期间保持官方 App 运行，别划掉。发生黑屏或断开可随时回来记录。":"已达到5分钟，请按实际情况记录画面是否一直正常。"
        case .stopRequested:return "切到九号出行正常结束导航投屏，再返回记录结果。不要通过锁车、断电或强制关闭 App 来代替。"
        case .alreadyConnected:return "已保留‘开始前已连接’记录。此轮不算完整认证采集；完成后在正常未连接状态另做一轮。"
        default:return "结果已记录。可继续记录正常结束投屏，或完成本轮时间记录。"
        }
    }
    @ViewBuilder private func finished(_ s:CaptureSession)->some View {
        Section("本轮已保存 · "+s.kind.title) {
            Text(s.marks.last!.action.title).accessibilityIdentifier("capture.result")
            if !s.clockValid{Text("手机时间变化或重启使时间关联失效；原始文件仍可保留，但需重新采集用于精确对照。").foregroundStyle(.orange)}
            Text("接下来：生成这次系统日志 → 保存到「文件」→ 选择它 → 上传。下面有详细找文件步骤。")
            Button(capture.copying ? "正在保存，请稍等…":"第1步：选择这次系统日志"){importing=true}
                .disabled(capture.copying || capture.failed).accessibilityIdentifier("capture.import")
            Text("已保留完整原件 \(s.rawFiles.count) 份").accessibilityIdentifier("capture.rawCount")
            Button("第2步：上传这次完整日志"){rawUploading=true}
                .disabled(capture.copying || capture.failed || s.rawFiles.isEmpty)
                .accessibilityIdentifier("capture.rawUpload")
            Button(showMore ? "收起其他方式":"其他方式（平时不用）"){showMore.toggle()}
                .accessibilityIdentifier("capture.more").accessibilityValue(showMore ? "expanded":"collapsed")
            if showMore {
            Button("导出本次文件夹供 Mac 分析"){exporting=true}
                .disabled(capture.copying || capture.failed).accessibilityIdentifier("capture.export")
            if s.rawFiles.isEmpty{Text("目前只有操作时间线；没有原始通信。可先导出时间线，在 Mac 上与原始日志放在一起。").font(.caption)}
            Text("手机上传会提取 sysdiagnose 里的完整 .pklg，无需先转 Mac。导出文件夹是可选的额外备份；摘要上传仍只发送摘要。")
                .font(.caption)
            Button("用手机网络上传采集摘要"){uploading=true}
                .disabled(capture.copying || capture.failed).accessibilityIdentifier("capture.upload")
            if let report=s.uploadReport(),s.uploadReceipt?.matches(report)==true {Text("这份摘要已上传成功").foregroundStyle(.green)}
            Text("完整日志和摘要都支持蜂窝数据、普通 Wi-Fi。采集结束后若车机热点不能上网，先断开该热点；在系统设置允许 NineBotTrace 使用蜂窝数据。需要分析协议时请选择上方完整日志上传。")
                .font(.caption)
            }
            DisclosureGroup("查看操作时间与原件摘要") {
                ForEach(Array(s.marks.enumerated()),id:\.offset){_,mark in Text("\(mark.elapsedMs/1000)s · \(mark.action.title)")}
                ForEach(s.rawFiles,id:\.filename){raw in Text("\(raw.filename)\n\(raw.bytes) bytes\nSHA-256 \(raw.sha256)").font(.caption).textSelection(.enabled)}
            }
        }
    }
    private var help:some View {
        Section("第一次设置与日志导出") {
            Link("Apple 官方蓝牙日志 Profile / Instructions",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
            Text("第一次：打开上面的 Apple 页面，找到「Bluetooth for iOS/iPadOS」。下载 Profile（日志配置文件），到 iPhone「设置」按提示安装。是否需要重启、如何开始记录，以旁边 Instructions 为准。")
            Text("每轮做完：同时短按音量加、音量减、侧边键，然后松开，触发系统日志。Apple 的说明为约0.25秒；不要持续长按，若出现关机或紧急呼叫界面就松开取消。成功时通常会短震一次。以当前 Bluetooth Instructions 为准。")
            Text("等约10分钟，再打开「设置」→「隐私与安全性」→「分析与改进」→「分析数据」，找刚才时间、名字以 sysdiagnose 开头的文件。没有就再等几分钟；不要选其他日期的旧文件。")
            Link("查看 Apple 的系统日志按键说明",destination:URL(string:"https://podcasters.apple.com/assets/iOS-sysdiagnose-logging-instructions.pdf")!)
            Text("打开那个文件 → 点分享 →「存储到文件」→ 选「我的 iPhone」。回到这里，点「第1步：选择这次系统日志」，选刚才保存的文件。保存完成后点「第2步：上传这次完整日志」。")
            Text("每轮单独导出，建议认证、启动各重复2次，保活连续5分钟。认证轮不解绑、不删配对；保活轮不划掉九号出行。操作全程停车。")
            Text("保存的是完整原件副本，不会因解析器暂不支持而丢弃字节。系统可能省略通信或仍含应用层密文；采集成功不等于已经解出认证或保活指令。")
            Text("原件保存在 App 本机空间并排除系统备份；卸载 App 会丢失。导出副本需自行保管。超大文件可直接留 Mac，只导出本轮时间线。")
        }.font(.caption)
    }
}
struct CaptureFolderExport:UIViewControllerRepresentable {
    let folder:URL
    func makeUIViewController(context:Context)->UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting:[folder],asCopy:true)
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context){}
}
