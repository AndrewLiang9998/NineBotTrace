import SwiftUI
import UIKit

struct BluetoothSurveyView: View {
    @StateObject private var model = BluetoothSurveyController()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var duration = 60
    @State private var pendingDismiss = false
    @State private var showSaveFailure = false
    @State private var pendingDelete: RadioSurveySavedRecord?
    @State private var showDelete = false

    var body: some View {
        List {
            Section {
                Label("记录一台设备的蓝牙广播", systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline)
                Text("先查找设备，确认目标后再记录。采集时保持本页打开，停车后操作。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(model.status)
                    .font(.subheadline).foregroundStyle(model.saveFailed ? .red : .primary)
                    .accessibilityIdentifier("survey.bluetooth.status")
                if model.permissionDenied {
                    Button("打开本 App 设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }.accessibilityIdentifier("survey.bluetooth.settings")
                }
            }

            if model.selected == nil || model.canStart {
                Section("1  查找并选择设备") {
                    Button {
                        model.startDiscovery()
                    } label: {
                        Label(model.selected == nil ? "查找附近设备" : "重新选择设备", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canStart)
                    .accessibilityIdentifier("survey.bluetooth.start")
                    if model.phase == .discovering || (model.phase == .waiting && model.selected == nil) {
                        HStack {
                            ProgressView().padding(.trailing, 6)
                            Text("查找中 · 剩余 \(model.remainingSeconds) 秒").font(.subheadline)
                        }
                    }
                    if model.devices.isEmpty && model.selected == nil {
                        Text(model.phase == .discovering ? "还没有发现设备。请靠近目标车辆，并确认车辆已通电。" : "列表只用于选择，选定前不会保存设备广播内容。首次授权后如查找停止，请再点一次查找。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(model.devices) { device in
                        Button { model.select(device) } label: {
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
                        Picker("记录时长", selection: $duration) {
                            Text("30 秒").tag(30)
                            Text("60 秒").tag(60)
                            Text("120 秒").tag(120)
                        }.pickerStyle(.segmented)
                        Button { model.startCapture(duration: duration) } label: {
                            Label(model.phase == .finished ? "再记录一轮" : "开始记录此设备", systemImage: "record.circle")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("survey.bluetooth.record")
                    }
                    if model.phase == .recording || model.phase == .waiting {
                        HStack {
                            ProgressView().padding(.trailing, 6)
                            Text("记录中 · 剩余 \(model.remainingSeconds) 秒").monospacedDigit()
                        }
                    }
                    if model.phase == .preparing { ProgressView("正在准备本机记录…") }
                    if model.phase != .ready && model.phase != .preparing {
                        LabeledContent("已保留样本", value: "\(model.retainedSamples) 条")
                        LabeledContent("原始字段字节", value: ByteCountFormatter.string(fromByteCount: Int64(model.capturedBytes), countStyle: .file))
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
                    ShareLink(item: url) { Label("分享本轮广播记录", systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("survey.bluetooth.share")
                }
            }

            Section {
                DisclosureGroup("记录范围") {
                    Text("仅保存你选定设备交给 iOS 的厂商数据、服务数据、服务 UUID、RSSI、发射功率、可连接标记和回调时间。原始字节带有实际长度；没有提供的字段保持缺失。")
                    Text("本功能只扫描广播，不建立连接、不向车辆写入指令。iOS 交付的广播字段不等于完整空中数据包，也不能保证收到每一包。")
                    Text("切换到其他 App、锁屏、蓝牙关闭、直连实验恢复或到达时限时会停止，并保存已有样本。")
                }.font(.footnote).foregroundStyle(.secondary)
            }

            if !model.isRunning && !model.isSaving {
                Section("本机广播记录") {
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
        .listStyle(.insetGrouped)
        .navigationTitle("原始蓝牙广播")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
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
        .onChange(of: scenePhase) { _, phase in if phase != .active { model.sceneBecameInactive() } }
        .onChange(of: model.hasUnsavedReport) { _, unsaved in
            if pendingDismiss && !unsaved { pendingDismiss = false; dismiss() }
        }
        .onChange(of: model.saveFailed) { _, failed in
            if pendingDismiss && failed && !model.isSaving { pendingDismiss = false; showSaveFailure = true }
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
