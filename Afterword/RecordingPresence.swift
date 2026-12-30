import ActivityKit
import Foundation

/// Keeps the lock screen and Dynamic Island in step with the recorder, so leaving the app
/// never leaves you wondering whether it's still listening.
@MainActor
final class RecordingPresence {
    private var activity: Activity<RecordingAttributes>?
    private var lastUpdate = Date.distantPast

    /// If the app is ever killed mid-recording, the activity says so after this long instead of counting on.
    private static let staleAfter: TimeInterval = 90

    func begin() {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = RecordingAttributes.ContentState.recording(elapsed: 0, paused: false, levels: Self.quiet)
        // A failure here (too many activities, turned off) only means no lock screen indicator.
        activity = try? Activity.request(attributes: RecordingAttributes(), content: content(state))
        lastUpdate = Date()
    }

    /// Paused, resumed or interrupted: shown straight away.
    /// The task finishes once it's showing, which a lock screen button waits for: iOS is slow to redraw otherwise.
    @discardableResult
    func update(elapsed: TimeInterval, paused: Bool, levels: [Float]) -> Task<Void, Never>? {
        guard let activity else { return nil }
        lastUpdate = Date()
        let content = content(.recording(elapsed: elapsed, paused: paused, levels: Self.bars(levels)))
        return Task { await activity.update(content) }
    }

    /// The moving bars: every couple of seconds when the app is out of sight, rarely when it's on screen.
    func tick(elapsed: TimeInterval, levels: [Float], visible: Bool, now: Date = Date()) {
        guard now.timeIntervalSince(lastUpdate) >= (visible ? 30 : 2) else { return }
        update(elapsed: elapsed, paused: false, levels: levels)
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// At launch nothing is being recorded, so anything still showing is left over from a killed app.
    static func clearLeftovers() {
        for activity in Activity<RecordingAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func content(_ state: RecordingAttributes.ContentState) -> ActivityContent<RecordingAttributes.ContentState> {
        ActivityContent(state: state, staleDate: state.pausedAt == nil ? Date().addingTimeInterval(Self.staleAfter) : nil, relevanceScore: 100)
    }

    private static let quiet = [Float](repeating: 0, count: RecordingAttributes.barCount)
    /// The recorder's recent levels squeezed into the activity's bars, keeping each stretch's loudest moment.
    nonisolated static func bars(_ levels: [Float], count: Int = RecordingAttributes.barCount) -> [Float] {
        guard levels.count >= count else { return [Float](repeating: 0, count: count - levels.count) + levels }
        return (0..<count).map { i in
            let from = i * levels.count / count, to = (i + 1) * levels.count / count
            return ((levels[from..<max(to, from + 1)].max() ?? 0) * 100).rounded() / 100
        }
    }
}
