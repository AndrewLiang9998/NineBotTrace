import SwiftUI
import UniformTypeIdentifiers

@main struct NineBotTraceApp: App {
    @StateObject private var trace=TraceController()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            TraceView(trace:trace)
                .onChange(of:phase) { _,newPhase in
                    if newPhase == .background { trace.background() }
                }
        }
    }
}
struct TraceView:View {
    @ObservedObject var trace:TraceController
    @State private var parked=false
    @State private var importer=false
    @State private var uploadSheet=false
    @State private var systemConfirm=false
    @State private var startConfirm=false
    @State private var eraseConfirm=false
    @State private var linkID:Int?
    @State private var linkConfirm=false
    @FocusState private var focus:Bool
    var body:some View {
        NavigationStack {
            List {
                Section {
                    Text(trace.status).font(.callout)
                    Toggle("我已停车，只测试显示/媒体按键",isOn:$parked).disabled(trace.recording)
                    Text("不建立GATT连接、不写入车辆、不切换Wi-Fi；系统广播扫描可能增加少量无线负载。若官方导航异常，请立即停止。").font(.caption).foregroundStyle(.secondary)
                }
                if !trace.recording {
                    Section("1 · 选择车辆") {
                        Button("授权 Wi-Fi 身份读取（可选）") { trace.authorizeWiFi() }.disabled(!parked || trace.discovering)
                        Button(trace.discovering ? "停止发现":"发现附近和部分已连接设备") {
                            if trace.discovering { trace.stopDiscovery() } else { trace.discover() }
                        }.disabled(!parked || trace.importing)
                        ForEach(trace.candidates) { item in
                            Button {
                                trace.selected=trace.selected==item.id ? nil:item.id
                            } label: {
                                HStack {
                                    VStack(alignment:.leading) {
                                        Text(item.name)
                                        Text((item.systemConnected ? "系统已连接 · ":"")+(item.rssi.map{"RSSI \($0) dBm"} ?? "无广播RSSI")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if trace.selected==item.id { Image(systemName:"checkmark.circle.fill") }
                                }
                            }.foregroundStyle(.primary)
                        }
                        Text("只在本机显示发现名单。请选择自己的车；同名不等于同一车辆。未选择时只记录网络与本App按键。").font(.caption).foregroundStyle(.secondary)
                        Toggle("可选：观察唯一已连接的标准控制器",isOn:$trace.observeStandardController)
                        Text("仅当车辆确为该控制器时开启。不会搜索或连接手柄，也不抢占音乐控制。").font(.caption).foregroundStyle(.secondary)
                        Button("开始180秒观测") {
                            if trace.report != nil { startConfirm=true } else { trace.start(); focus=true }
                        }.buttonStyle(.borderedProminent).disabled(!parked || trace.importing || trace.systemReferenceOpen)
                    }
                } else {
                    Section("2 · 记录") {
                        Text("\(trace.seconds) 秒 · \(trace.count) 事件 · \(trace.advCount) 广播 · \(trace.keyCount) 标准键")
                        Text("Wi-Fi："+trace.wifiStatus).font(.caption)
                        Text(trace.controllerStatus).font(.caption)
                        Text("点击标记，然后5秒内按对应原车显示键。标记不是检测结果。").font(.caption)
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:90))],spacing:8) {
                            ForEach(Marker.allCases,id:\.self) { marker in
                                Button(marker.title) { trace.mark(marker); focus=true }.buttonStyle(.bordered)
                            }
                        }
                        Text("按键监听区（仅本 App 焦点内的标准硬件键）")
                            .focusable().focused($focus)
                            .onKeyPress(.upArrow) { trace.key(.up); return .ignored }
                            .onKeyPress(.downArrow) { trace.key(.down); return .ignored }
                            .onKeyPress(.leftArrow) { trace.key(.left); return .ignored }
                            .onKeyPress(.rightArrow) { trace.key(.right); return .ignored }
                            .onKeyPress(.return) { trace.key(.enter); return .ignored }
                            .onKeyPress(.escape) { trace.key(.escape); return .ignored }
                            .onKeyPress(.space) { trace.key(.space); return .ignored }
                            .onTapGesture { focus=true }
                        Button("停止并保存",role:.destructive) { trace.stop() }
                    }
                }
                if !trace.recording {
                    Section("3 · 系统日志证据（可选）") {
                        Link("Apple 官方 Bluetooth 诊断配置",destination:URL(string:"https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios")!)
                        Button("建立3分钟官方App操作时间窗") { systemConfirm=true }.disabled(!parked || trace.importing || trace.systemReferenceOpen)
                        if trace.systemReferenceOpen {
                            Text("这只是本地时间标记，不在后台抓包。需要Apple诊断配置实际记录。").font(.caption)
                            LazyVGrid(columns:[GridItem(.adaptive(minimum:90))],spacing:8) {
                                ForEach(Marker.allCases,id:\.self) { marker in
                                    Button(marker.title) { trace.markSystem(marker) }.buttonStyle(.bordered)
                                }
                            }
                            Button("结束系统日志时间窗") { trace.finishSystemWindow() }
                        }
                        Text("先按Apple说明启用日志。时间窗只记本地时间基准，可切换官方App；不启动后台监听。之后从Files导入系统 .tar.gz 或 .pklg；工具在本机有界读取，不保存原始文件。").font(.caption)
                        Button(trace.importing ? "分析中…":"导入 .pklg / 系统 .tar.gz（元数据）") { importer=true }
                            .disabled(trace.report==nil || trace.importing || trace.systemReferenceOpen)
                        Text(trace.archiveStatus).font(.caption).foregroundStyle(.secondary)
                        ForEach(trace.links) { link in
                            DisclosureGroup("匿名链路 \(link.id)：\(link.events.count) 条ATT事件") {
                                let incoming=link.events.filter { $0.direction == .peerToPhone }.count
                                Text("入站 \(incoming) · 出站 \(link.events.count-incoming) · 截断 \(link.omitted)").font(.caption)
                                if let report=trace.report {
                                    ForEach(Array(report.windows(for:link.selection).enumerated()),id:\.offset) { _,w in
                                        Text("\(w.marker.title) +\(w.ms)ms：入 \(w.attInbound) 出 \(w.attOutbound)（\(w.durationMs)ms）").font(.caption)
                                    }
                                }
                                Button("选入这条匿名候选链路") { linkID=link.id; linkConfirm=true }
                            }
                        }
                        Text("仅支持完整固定ATT通道。不会导入密钥、地址、原始GATT数据；匿名链路须自行确认属于车辆。").font(.caption).foregroundStyle(.secondary)
                    }
                    if let report=trace.report, !trace.systemReferenceOpen {
                        Section("4 · 脱敏报告") {
                            Text("来源：\(report.source == .live ? "本App实时观测":"系统日志参考窗口")")
                            Text("实时事件 \(report.events.count) · 关联ATT \(report.hci?.events.count ?? 0) · 截断 \(report.hci?.omitted ?? 0)")
                            ForEach(Array(report.windows.enumerated()),id:\.offset) { _,w in
                                Text("\(w.marker.title)：\(w.durationMs)ms窗口 · 广播 \(w.advertisements) · 变化 \(w.changes) · 标准键 \(w.keys) · ATT入 \(w.attInbound) 出 \(w.attOutbound)").font(.caption)
                            }
                            if let url=trace.exportURL { ShareLink(item:url) { Label("导出脱敏JSON",systemImage:"square.and.arrow.up") } }
                            Button("预览并上传私有GitHub") { uploadSheet=true }.disabled(trace.importing)
                            Button("删除本机报告",role:.destructive) { eraseConfirm=true }.disabled(trace.importing)
                        }
                    }
                }
            }.navigationTitle("NineBotTrace")
                .fileImporter(isPresented:$importer,allowedContentTypes:[.data]) { result in
                    if case .success(let url)=result { trace.loadPacketLogger(url) }
                }
                .confirmationDialog("开始新观测？会替换上一份本机报告，建议先导出。",isPresented:$startConfirm,titleVisibility:.visible) {
                    Button("开始新观测") { trace.start(); focus=true }
                    Button("取消",role:.cancel){}
                }
                .confirmationDialog("开始新的时间窗？会替换本机上一份报告。",isPresented:$systemConfirm,titleVisibility:.visible) {
                    Button("建立时间窗") { trace.systemWindow() }
                    Button("取消",role:.cancel){}
                }
                .confirmationDialog("请确认该匿名链路属于自己的车辆；无法确定时不要选。",isPresented:$linkConfirm,titleVisibility:.visible) {
                    Button("确认选入脱敏报告") { if let id=linkID { trace.selectLink(id) } }
                    Button("取消",role:.cancel){}
                }
                .confirmationDialog("删除本机报告？不会删除已经提交到GitHub的报告。",isPresented:$eraseConfirm,titleVisibility:.visible) {
                    Button("删除",role:.destructive) { trace.erase() }
                    Button("取消",role:.cancel){}
                }
                .sheet(isPresented:$uploadSheet) { if let report=trace.report { UploadView(report:report) } }
        }
    }
}
struct UploadView:View {
    let report:Report
    @State private var token=""
    @State private var agreed=false
    @State private var busy=false
    @State private var message=""
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            Form {
                Section("唯一上传目标") {
                    Text(UploadPolicy.repo)
                    Text("仅发送下方脱敏报告。上传前再次验证仓库ID及私有状态。不会上传日志原件或设备名称。GitHub提交会保留历史。").font(.caption)
                    Link("创建仅此仓库 Contents 读写的细粒度令牌",destination:URL(string:"https://github.com/settings/personal-access-tokens/new")!)
                    SecureField("github_pat_…（不保存）",text:$token).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("我已检查下方内容并同意上传",isOn:$agreed)
                    Button(busy ? "提交中…":"确认上传") {
                        let credential=token
                        token=""; busy=true; agreed=false; message=""
                        Task {
                            do { try await GitHubUploader.upload(report,token:credential); message="已成功创建私有仓库报告" }
                            catch let GitHubUploader.Failure.status(code) { message="GitHub返回HTTP \(code)。未确认成功，请检查令牌、网络或同名文件。" }
                            catch { message="上传未确认成功：身份校验、令牌或网络异常；本机文件仍保留。" }
                            busy=false
                        }
                    }.disabled(!agreed || !UploadPolicy.validToken(token) || busy)
                    Text(message).font(.caption)
                }
                Section("实际JSON预览") {
                    ScrollView(.vertical) {
                        Text((try? String(decoding:report.json(),as:UTF8.self)) ?? "无法编码")
                            .font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(height:320)
                }
            }.navigationTitle("检查后上传")
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { token=""; dismiss() }.disabled(busy) } }
                .interactiveDismissDisabled(busy)
        }
    }
}
