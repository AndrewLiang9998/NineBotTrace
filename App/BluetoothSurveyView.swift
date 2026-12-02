import SwiftUI
import UIKit

struct BluetoothSurveyView: View {
    @StateObject private var model = BluetoothSurveyController()
    @ObservedObject private var gatt = GATTObservationController.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var duration = 60
    @State private var pendingDismiss = false
    @State private var showSaveFailure = false
    @State private var pendingDelete: RadioSurveySavedRecord?
    @State private var showDelete = false
    @State private var showHistory = false

    var body: some View {
        List {
            Section {
                TraceUXGuide(title: model.isSaving ? "保存中" : model.saveFailed ? "需要重试保存" : model.permissionDenied ? "蓝牙权限不可用" : model.phase == .waiting ? "等待蓝牙就绪" : model.phase == .discovering ? "1 · 选择自己的车辆" : model.selected == nil ? "1 · 查找车辆" : model.phase == .preparing ? "准备记录文件" : model.phase == .recording ? "3 · 正在观察" : model.savedURL != nil ? "4 · 记录已保存" : "2 · 开始记录",
                             detail: model.isSaving ? "正在写入本机文件，请勿离开。" : model.saveFailed ? "样本仍在本页，先重试。" : model.permissionDenied ? "点下方设置恢复蓝牙权限，再返回重新查找。" : model.phase == .waiting ? "还没有进入实际观察；等待蓝牙就绪或停止。" : model.phase == .discovering ? "在下方点选已确认是自己车辆的设备。" : model.selected == nil ? "停车通电，点查找附近设备。" : model.phase == .preparing ? "正在准备本机文件，可取消准备。" : model.phase == .recording ? "保持本页；可操作车把对照，结束时保存已有样本。" : model.savedURL != nil ? "本机已保存，可返回任务清单或重新记录。" : "选择车辆后自动记录；默认 60 秒。",
                             symbol: model.saveFailed ? "exclamationmark.circle" : model.savedURL != nil && model.canStart ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right",
                             tint: model.saveFailed ? .orange : model.savedURL != nil && model.canStart ? .green : TraceAppearance.accent)
                if gatt.blocksOtherCapture {
                    TraceUXGuide(title: "蓝牙直连正在使用", detail: "先结束直连并等待保存，再查找或记录广播。", symbol: "pause.circle", tint: .orange)
                }
                Text(model.status)
                    .font(.subheadline).foregroundStyle(model.saveFailed ? Color.red : Color.primary)
                    .accessibilityIdentifier("survey.bluetooth.status")
                if model.permissionDenied {
                    Button("打开本 App 设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }.accessibilityIdentifier("survey.bluetooth.settings")
                }
            }

            if model.selected == nil {
                Section("1  查找并选择设备") {
                    Button {
                        model.startDiscovery()
                    } label: {
                        Label(model.selected == nil ? "查找附近设备" : "重新选择设备", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canStart || gatt.blocksOtherCapture)
                    .accessibilityIdentifier("survey.bluetooth.start")
                    if model.phase == .discovering || (model.phase == .waiting && model.selected == nil) {
                        HStack {
                            TraceMotionOrb(symbol: "dot.radiowaves.left.and.right", side: 48, active: true).padding(.trailing, 6)
                            Text("查找中 · 剩余 \(model.remainingSeconds) 秒").font(.subheadline)
                        }
                    }
                    if model.devices.isEmpty && model.selected == nil {
                        Text(model.phase == .discovering ? "还没有发现设备。请靠近目标车辆，并确认车辆已通电。" : "列表只用于选择，选定前不会保存设备广播内容。首次授权后如查找停止，请再点一次查找。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    DisclosureGroup("记录时长 · \(duration) 秒") {
                        Picker("记录时长", selection: $duration) { Text("30 秒").tag(30); Text("60 秒").tag(60); Text("120 秒").tag(120) }.pickerStyle(.segmented)
                    }
                    ForEach(model.devices) { device in
                        Button {
                            model.select(device)
                            if TraceAutoFlowPolicy.recordBroadcast(selectedMatches: model.selected?.id == device.id, foreground: scenePhase == .active, ready: model.canStart, blocked: gatt.blocksOtherCapture) { model.startCapture(duration: duration) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .foregroundStyle(TraceAppearance.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(device.name).foregroundStyle(.primary).lineLimit(2)
                                    Text("\(device.id.uuidString.prefix(8)) · RSSI \(device.rssi) dBm")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        }.disabled(!model.canSelect)
                    }
                    if model.listLimitReached {
                        Text("已显示最多 48 台设备。未列出的设备没有保存；可靠近目标后重新查找。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }

            if let target = model.selected {
                Section("2  记录所选设备") {
                    Label(target.name, systemImage: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(TraceAppearance.accent)
                    Text("所选编号 \(target.id.uuidString.prefix(8))")
                        .font(.caption).foregroundStyle(.secondary)
                    if model.canStart {
                        DisclosureGroup("记录时长 · \(duration) 秒") {
                            Picker("记录时长", selection: $duration) { Text("30 秒").tag(30); Text("60 秒").tag(60); Text("120 秒").tag(120) }.pickerStyle(.segmented)
                        }
                        Button { model.startCapture(duration: duration) } label: {
                            Label(model.phase == .finished ? "再记录一轮" : "开始记录此设备", systemImage: "record.circle")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(gatt.blocksOtherCapture)
                        .accessibilityIdentifier("survey.bluetooth.record")
                        Button("重新选择设备") { model.startDiscovery() }
                            .disabled(gatt.blocksOtherCapture).accessibilityIdentifier("survey.bluetooth.reselect")
                    }
                    if model.phase == .recording {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("观察时限 · 剩余 \(model.remainingSeconds) 秒").monospacedDigit()
                            TraceProgressRail(value: Double(max(0, min(duration, duration - model.remainingSeconds))), total: Double(duration), label: "观察时间进度，不代表数据覆盖率", animated: !reduceMotion)
                        }
                    } else if model.phase == .waiting {
                        ProgressView("等待蓝牙就绪…")
                    }
                    if model.phase == .preparing { ProgressView("正在准备本机记录…") }
                    if model.phase != .ready && model.phase != .preparing {
                        TraceActivityFeedback(count: model.retainedSamples, label: "条广播样本", active: model.phase == .recording)
                        if model.retainedSamples == 0 && model.phase == .recording { Text("正在等待广播；可检查距离与车辆电源。").font(.caption).foregroundStyle(.orange) }
                        DisclosureGroup("采集详情") {
                            LabeledContent("原始字段字节", value: ByteCountFormatter.string(fromByteCount: Int64(model.capturedBytes), countStyle: .file))
                        }
                    }
                    if model.hasLoss {
                        Label("部分数据有截断、遗漏或时间缺口，计数已写入记录。", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let reason = model.stopReasonMessage, model.phase == .finished {
                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }

            if model.isRunning {
                Section {
                    Button {
                        model.stop()
                    } label: {
                        Label(model.selected == nil ? "停止查找" : model.phase == .preparing ? "取消准备" : "停止并保存", systemImage: "stop.circle")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }.buttonStyle(.bordered)
                        .accessibilityIdentifier("survey.bluetooth.stop")
                }
            }
            if model.isSaving {
                Section { ProgressView("正在保存，请稍候…").accessibilityIdentifier("survey.bluetooth.saving") }
            }
            if model.saveFailed && !model.isSaving {
                Section {
                    Button { model.retrySave() } label: {
                        Label("重试保存", systemImage: "arrow.clockwise")
                    }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("survey.bluetooth.retrySave")
                    Text("未保存的样本仍在本页，请先重试保存后再离开。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let url = model.savedURL, model.canStart {
                Section {
                    TraceUXGuide(title: "本机记录已保存", detail: "直接返回任务清单；最后统一导出。", symbol: "checkmark.circle.fill", tint: .green)
                    ShareLink(item: url) { Label("单独分享（可选）", systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("survey.bluetooth.share")
                }
            }

            if model.canStart { Section {
                TraceTaskHelp(task: .radio)
                DisclosureGroup("记录范围") {
                    Text("仅保存你选定设备交给 iOS 的厂商数据、服务数据、服务 UUID、RSSI、发射功率、可连接标记和回调时间。原始字节带有实际长度；没有提供的字段保持缺失。")
                    Text("本功能只扫描广播，不建立连接、不向车辆写入指令。iOS 交付的广播字段不等于完整空中数据包，也不能保证收到每一包。")
                    Text("切换到其他 App、锁屏、蓝牙关闭、直连实验恢复或到达时限时会停止，并保存已有样本。")
                }.font(.footnote).foregroundStyle(.secondary)
            } }

            if model.canStart {
                Section {
                    DisclosureGroup("本机广播记录（\(model.records.count) 份）", isExpanded: $showHistory) {
                    if model.records.isEmpty { Text("完成记录后可在这里再次分享。").foregroundStyle(.secondary) }
                    ForEach(model.records) { record in
                        ShareLink(item: record.url) {
                            HStack(spacing: 12) {
                                Image(systemName: "doc.text").foregroundStyle(TraceAppearance.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(record.targetName ?? "所选设备").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                    Text(Date(timeIntervalSince1970: record.createdEpoch).formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text("\(record.sampleCount) 条" + (!record.closed ? " · 未正常结束" : "") + (record.hasLoss ? " · 含数据缺口" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "square.and.arrow.up").foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        }
                        .disabled(!model.canStart)
                        .swipeActions {
                            Button("删除", role: .destructive) { pendingDelete = record; showDelete = true }
                                .disabled(!model.canStart)
                        }
                    }
                    if model.unreadableRecords > 0 {
                        Text("有 \(model.unreadableRecords) 份文件暂无法读取，原文件仍保留在手机中。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    }
                }
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(TraceAppearance.canvas)
        .navigationTitle("原始蓝牙广播")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveDismissDisabled(model.isRunning || model.isSaving || model.hasUnsavedReport || showSaveFailure || pendingDismiss || showDelete)
        .tint(TraceAppearance.accent)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button { leavePressed() } label: { Label("返回", systemImage: "chevron.left") }
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("survey.bluetooth.back")
            }
        }
        .onAppear { model.appear() }
        .onDisappear { model.leave() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.sceneBecameInactive() } else { model.refreshPermission() }
        }
        .onChange(of: model.retainedSamples) { old, new in if new > old && model.phase == .recording { TraceUXFeedback.data() } }
        .onChange(of: model.savedURL) { old, new in if new != nil && new != old { TraceUXFeedback.saved() } }
        .onChange(of: model.hasUnsavedReport) { _, unsaved in
            if pendingDismiss && !unsaved { pendingDismiss = false; dismiss() }
        }
        .onChange(of: model.saveFailed) { _, failed in
            if failed { TraceUXFeedback.issue() }; if pendingDismiss && failed && !model.isSaving { pendingDismiss = false; showSaveFailure = true }
        }
        .onChange(of: model.phase) { _, phase in
            // A failed retry keeps saveFailed == true, so observe completion too.
            if pendingDismiss && phase == .finished && model.saveFailed { pendingDismiss = false; showSaveFailure = true }
        }
        .confirmationDialog("删除这份广播记录？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { if let record = pendingDelete { model.delete(record) }; pendingDelete = nil }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
        .alert("当前样本尚未保存", isPresented: $showSaveFailure) {
            Button("重试保存") { pendingDismiss = true; model.retrySave() }
            Button("留在本页", role: .cancel) {}
            Button("放弃未保存样本并返回", role: .destructive) { model.discardUnsavedReport(); dismiss() }
        } message: {
            Text("写入失败，已有文件仍保留。当前尚未写入的样本仍在内存中；离开前可以重试保存。")
        }
    }
    private func leavePressed() {
        if model.saveFailed { showSaveFailure = true; return }
        model.stop(reason: "pageLeft", message: "返回上页前，正在保存已有样本。")
        if model.hasUnsavedReport { pendingDismiss = true }
        else { dismiss() }
    }
}
