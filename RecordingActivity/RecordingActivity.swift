import ActivityKit
import AppIntents

/// What the lock screen and Dynamic Island show while a voice note is being recorded.
/// Compiled into the app (which starts and updates it) and the widget extension (which draws it).
struct RecordingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// When the recording would have started had it never been paused, so iOS can run the timer itself.
        var startedAt: Date
        /// Set while paused: how much has been recorded. The timer stands still.
        var pausedAt: TimeInterval?
        /// The last few input levels, 0 to 1, oldest first.
        var levels: [Float]

        static func recording(elapsed: TimeInterval, paused: Bool, levels: [Float], now: Date = Date()) -> ContentState {
            ContentState(startedAt: now.addingTimeInterval(-elapsed), pausedAt: paused ? elapsed : nil, levels: levels)
        }
    }
    static let barCount = 20
}

/// Pause and Resume on the lock screen and in the Dynamic Island.
struct PauseRecordingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or resume recording"
    static let isDiscoverable = false

    /// Set by the recorder on screen; nil when nothing is being recorded.
    @MainActor static var toggle: (() async -> Void)?

    @MainActor func perform() async throws -> some IntentResult {
        await Self.toggle?()
        return .result()
    }
}

// Lets iOS switch the microphone back on from the lock screen, which it otherwise keeps for open apps.
@available(iOS 18, *) extension PauseRecordingIntent: AudioRecordingIntent {}

/// The Stop button on the lock screen and in the Dynamic Island: finishes the recording and saves it.
/// iOS runs it inside the app, which is alive because it's recording.
struct StopRecordingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop recording"
    static let isDiscoverable = false

    /// Set by the recorder on screen; nil when nothing is being recorded.
    @MainActor static var stop: (() async -> Void)?

    @MainActor func perform() async throws -> some IntentResult {
        if let stop = Self.stop { await stop() }
        // Nothing is recording any more, so whatever is still showing is out of date.
        for activity in Activity<RecordingAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
        return .result()
    }
}
