import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AfterwordWidgets: WidgetBundle {
    var body: some Widget { RecordingLiveActivity() }
}

/// "Still recording", on the lock screen and in the Dynamic Island. Tapping it goes back to the recorder.
struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            VStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    StatusLine(context: context)
                    Spacer()
                    Clock(context: context, short: true).font(.system(.title3, design: .serif, weight: .semibold).monospacedDigit())
                }
                Bars(levels: context.state.levels, active: context.isRecording).frame(height: 30)
                Controls(context: context)
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .padding(.horizontal, 18).padding(.vertical, 14)
            .foregroundStyle(Color.paper)
            .activityBackgroundTint(Color.night)
            .activitySystemActionForegroundColor(Color.paper)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusLine(context: context).padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Clock(context: context, short: true).font(.system(.title3, design: .serif, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.paper).padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        Bars(levels: context.state.levels, active: context.isRecording).frame(height: 26)
                        Controls(context: context)
                    }
                    .padding(.horizontal, 6).padding(.top, 4)
                }
            } compactLeading: {
                Bars(levels: Array(context.state.levels.suffix(5)), active: context.isRecording)
                    .frame(width: 22, height: 16).padding(.leading, 2)
            } compactTrailing: {
                Clock(context: context, short: true)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.coral)
            } minimal: {
                Image(systemName: context.isRecording ? "waveform" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.coral)
            }
            .keylineTint(Color.coral)
        }
    }
}

/// Afterword's own dark: a warm near-black, cream text, and oxblood lifted to a coral that reads on it.
private extension Color {
    static let night = Color(red: 0.11, green: 0.075, blue: 0.07)
    static let paper = Color(red: 0.97, green: 0.92, blue: 0.86)
    static let coral = Color(red: 0.93, green: 0.54, blue: 0.48)
    static let oxblood = Color(red: 0.70, green: 0.22, blue: 0.29)
}

private extension ActivityViewContext<RecordingAttributes> {
    var isRecording: Bool { state.pausedAt == nil && !isStale }
}

private struct StatusLine: View {
    let context: ActivityViewContext<RecordingAttributes>
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("Afterword").font(.system(.headline, design: .serif, weight: .semibold)).foregroundStyle(Color.paper)
            Text(context.isStale ? "stopped" : context.state.pausedAt == nil ? "listening" : "paused")
                .font(.system(.subheadline, design: .serif).italic()).foregroundStyle(context.isRecording ? Color.coral : Color.paper.opacity(0.6))
        }
        .lineLimit(1)
    }
}

/// Runs by itself while recording; stands still while paused.
private struct Clock: View {
    let context: ActivityViewContext<RecordingAttributes>
    var short = false
    var body: some View {
        if context.isStale {
            Text("–")
        } else if let paused = context.state.pausedAt {
            let total = Int(paused)
            Text(total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                 : String(format: "%d:%02d", total / 60, total % 60))
        } else {
            // A running timer asks for all the width it can get; cap it so the island stays small.
            Text(timerInterval: context.state.startedAt...context.state.startedAt.addingTimeInterval(8 * 3600), countsDown: false)
                .multilineTextAlignment(short ? .trailing : .leading)
                .frame(maxWidth: short ? 44 : 130, alignment: short ? .trailing : .leading)
                .minimumScaleFactor(0.7).lineLimit(1)
        }
    }
}

/// Pause (or Resume) and Finish, side by side.
private struct Controls: View {
    let context: ActivityViewContext<RecordingAttributes>
    var body: some View {
        if !context.isStale {
            HStack(spacing: 10) {
                Button(intent: PauseRecordingIntent()) {
                    pill(context.isRecording ? "Pause" : "Resume", context.isRecording ? "pause.fill" : "mic.fill", Color.paper.opacity(0.14))
                }
                Button(intent: StopRecordingIntent()) { pill("Finish", "checkmark", Color.oxblood) }
                    .accessibilityLabel("Finish and save")
            }
            .buttonStyle(.plain)
        }
    }
    private func pill(_ title: String, _ symbol: String, _ fill: Color) -> some View {
        HStack(spacing: 6) { Image(systemName: symbol).font(.caption.weight(.bold)); Text(title) }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.paper)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(fill, in: Capsule())
    }
}

private struct Bars: View {
    let levels: [Float]
    let active: Bool
    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    Capsule().fill(active ? Color.coral : Color.paper.opacity(0.3))
                        .frame(width: min(4, geo.size.width / CGFloat(max(1, levels.count)) * 0.62), height: max(3, CGFloat(level) * geo.size.height))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}
