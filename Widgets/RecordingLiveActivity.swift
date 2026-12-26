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
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    StatusLine(context: context)
                    Clock(context: context).font(.system(size: 30, weight: .light).monospacedDigit())
                }
                Bars(levels: context.state.levels, active: context.isRecording).frame(height: 38)
                if !context.isStale { StopButton() }
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color.black.opacity(0.75))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        StatusLine(context: context)
                        Clock(context: context).font(.system(size: 28, weight: .light).monospacedDigit())
                    }
                    .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.isStale { StopButton().padding(.trailing, 4).padding(.top, 4) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Bars(levels: context.state.levels, active: context.isRecording)
                        .frame(height: 30).padding(.horizontal, 6).padding(.top, 4)
                }
            } compactLeading: {
                Bars(levels: Array(context.state.levels.suffix(5)), active: context.isRecording)
                    .frame(width: 22, height: 16).padding(.leading, 2)
            } compactTrailing: {
                Clock(context: context, short: true)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.recording)
            } minimal: {
                Image(systemName: context.isRecording ? "waveform" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.recording)
            }
            .keylineTint(Color.recording)
        }
    }
}

private extension Color {
    /// Afterword's oxblood, lifted so it reads on black.
    static let recording = Color(red: 1, green: 0.36, blue: 0.36)
}

private extension ActivityViewContext<RecordingAttributes> {
    var isRecording: Bool { state.pausedAt == nil && !isStale }
}

private struct StatusLine: View {
    let context: ActivityViewContext<RecordingAttributes>
    var body: some View {
        HStack(spacing: 5) {
            if context.isRecording { Circle().fill(Color.recording).frame(width: 7, height: 7) }
            Text(context.isStale ? "Recording stopped" : context.state.pausedAt == nil ? "Recording" : "Paused")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(context.isRecording ? Color.recording : .secondary)
        .lineLimit(1)
    }
}

/// Runs by itself while recording; stands still while paused.
private struct Clock: View {
    let context: ActivityViewContext<RecordingAttributes>
    var short = false
    var body: some View {
        if context.isStale {
            Text(short ? "–" : "Open Afterword").font(short ? nil : .headline)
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

private struct StopButton: View {
    var body: some View {
        Button(intent: StopRecordingIntent()) {
            ZStack {
                Circle().strokeBorder(.white.opacity(0.35), lineWidth: 2)
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.recording).frame(width: 17, height: 17)
            }
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop and save")
    }
}

private struct Bars: View {
    let levels: [Float]
    let active: Bool
    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    Capsule().fill(active ? Color.recording : .white.opacity(0.35))
                        .frame(width: min(4, geo.size.width / CGFloat(max(1, levels.count)) * 0.62), height: max(3, CGFloat(level) * geo.size.height))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}
