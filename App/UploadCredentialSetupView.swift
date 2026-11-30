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
                    TraceTaskHelp(task: .uploadSetup)
                    Text("先把提供给你的 NineBotTrace-Upload-Setup.plist 保存到 iPhone 的「文件」。点下面的按钮选择它，不用输入长串字符。")
                    Button("选择上传配置文件"){importing=true}.accessibilityIdentifier("setup.import")
                    Text("设置好后，仅在你确认发送脱敏摘要时使用。配置保存在这台手机的钥匙串里，不会混进车辆日志。").font(.caption)
                }
                Section("如果以后上传失败") {
                    Text("先确认手机能上网。如果提示凭据过期，再用新配置重新设置一次。这个文件包含你的私人上传权限，请只在自己设备上保管。")
                }
            }
            .navigationTitle("设置上传")
            .toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}}}
            .fileImporter(isPresented:$importing,allowedContentTypes:[.data]){result in
                do {_ = try PersonalUploadCredential.importFile(try result.get());status="设置成功，以后上传不用再输入。"}
                catch {
                    let failure = error as NSError
                    if failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError { return }
                    status="没有设置成功。请保持手机解锁，选择提供给你的上传配置文件，再试一次。"
                }
            }
        }
    }
}

