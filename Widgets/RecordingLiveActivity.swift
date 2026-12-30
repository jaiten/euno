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
            // One slim row, like Voice Memos: how long, the sound of it, and what you can do.
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Clock(context: context, width: 74).font(.system(.title2, weight: .semibold).monospacedDigit())
                    Text(context.status).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                .fixedSize()
                Bars(levels: context.state.levels, active: context.isRecording).frame(height: 28)
                Controls(context: context, size: 44)
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .padding(.leading, 18).padding(.trailing, 14).padding(.vertical, 12)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color.night)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading, priority: 1) {
                    HStack(spacing: 10) {
                        Bars(levels: Array(context.state.levels.suffix(6)), active: context.isRecording).frame(width: 30, height: 24)
                        Clock(context: context, width: 62).font(.system(.title3, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                    }
                    .frame(maxHeight: .infinity).padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Controls(context: context, size: 40).frame(maxHeight: .infinity)
                }
            } compactLeading: {
                Bars(levels: Array(context.state.levels.suffix(5)), active: context.isRecording)
                    .frame(width: 22, height: 16).padding(.leading, 2)
            } compactTrailing: {
                Clock(context: context, width: 42)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: context.isRecording ? "waveform" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            }
            .keylineTint(.white)
        }
    }
}

private extension Color {
    /// The app's dark, without a tint.
    static let night = Color(red: 0.043, green: 0.043, blue: 0.051)
}

private extension ActivityViewContext<RecordingAttributes> {
    var isRecording: Bool { state.pausedAt == nil && !isStale }
    var status: String { isStale ? "Stopped" : state.pausedAt == nil ? "Recording" : "Paused" }
}

/// Runs by itself while recording; stands still while paused.
private struct Clock: View {
    let context: ActivityViewContext<RecordingAttributes>
    /// A running timer asks for all the width it can get, so it's told how much.
    let width: CGFloat
    var body: some View {
        if context.isStale {
            Text("–")
        } else if let paused = context.state.pausedAt {
            let total = Int(paused)
            Text(total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                 : String(format: "%d:%02d", total / 60, total % 60))
        } else {
            Text(timerInterval: context.state.startedAt...context.state.startedAt.addingTimeInterval(8 * 3600), countsDown: false)
                .multilineTextAlignment(.leading)
                .frame(width: width, alignment: .leading)
                .minimumScaleFactor(0.6).lineLimit(1)
        }
    }
}

/// Pause (or carry on) and stop: just the symbols everyone knows.
private struct Controls: View {
    let context: ActivityViewContext<RecordingAttributes>
    let size: CGFloat
    var body: some View {
        if !context.isStale {
            HStack(spacing: 10) {
                // A toggle rather than a button: iOS flips it as you touch it, before the app has answered.
                Toggle(isOn: !context.isRecording, intent: PauseRecordingIntent()) { Text("Pause") }
                    .toggleStyle(PauseStyle(size: size))
                Button(intent: StopRecordingIntent()) { RoundSymbol(symbol: "stop.fill", ink: .night, fill: .white, size: size) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop and save")
            }
        }
    }
}

private struct PauseStyle: ToggleStyle {
    let size: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        RoundSymbol(symbol: configuration.isOn ? "mic.fill" : "pause.fill", ink: .white, fill: .white.opacity(0.18), size: size)
            .accessibilityLabel(configuration.isOn ? "Resume" : "Pause")
    }
}

private struct RoundSymbol: View {
    let symbol: String
    let ink: Color
    let fill: Color
    let size: CGFloat
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(ink)
            .frame(width: size, height: size).background(fill, in: Circle())
    }
}

private struct Bars: View {
    let levels: [Float]
    let active: Bool
    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    Capsule().fill(.white.opacity(active ? 0.9 : 0.3))
                        .frame(width: min(4, geo.size.width / CGFloat(max(1, levels.count)) * 0.62), height: max(3, CGFloat(level) * geo.size.height))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}
