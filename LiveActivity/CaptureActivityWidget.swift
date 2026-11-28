import ActivityKit
import WidgetKit
import SwiftUI

@main
struct CaptureActivityWidgets: WidgetBundle {
    var body: some Widget { CaptureActivityWidget() }
}

struct CaptureActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CaptureActivityAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "waveform.path")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color(red: 0.025, green: 0.37, blue: 0.88))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("NineBotTrace").font(.headline)
                    Text(context.state.sessionOpen && !context.isStale ? "诊断会话进行中" : "返回 App 查看结果")
                        .font(.subheadline)
                    Text("不代表持续收到蓝牙数据").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if context.state.sessionOpen && !context.isStale, let interval = context.attributes.timerRange {
                    Text(timerInterval: interval, countsDown: false)
                        .font(.system(.headline, design: .monospaced)).monospacedDigit()
                        .accessibilityLabel("会话计时")
                }
            }
            .padding(16)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "waveform.path").foregroundStyle(.blue)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.sessionOpen && !context.isStale, let interval = context.attributes.timerRange {
                        Text(timerInterval: interval, countsDown: false).monospacedDigit()
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        Text(context.state.sessionOpen && !context.isStale ? "诊断会话进行中" : "返回 App 查看结果").font(.subheadline.weight(.medium))
                        Text("实际数据以诊断报告为准").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: "waveform.path").foregroundStyle(.blue).accessibilityLabel("NineBotTrace")
            } compactTrailing: {
                if context.state.sessionOpen && !context.isStale, let interval = context.attributes.timerRange {
                    Text(timerInterval: interval, countsDown: false)
                        .monospacedDigit().frame(maxWidth: 52)
                } else { Image(systemName: "pause.circle") }
            } minimal: {
                Image(systemName: "waveform.path").foregroundStyle(.blue).accessibilityLabel("诊断会话")
            }
        }
    }
}
