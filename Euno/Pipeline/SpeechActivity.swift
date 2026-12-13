import Foundation

struct SpeechActivitySettings: Codable, Equatable {
    /// Analysis frame length and hop for the energy detector.
    var frameSeconds = 0.03
    var hopSeconds = 0.01
    /// Speech must rise this far above the estimated noise floor (clamped to the range below).
    var minimumSNRDecibels = 6.0
    var maximumSNRDecibels = 15.0
    /// Frames quieter than this are never speech, whatever the noise floor.
    var absoluteFloorDBFS = -60.0
    /// Gaps shorter than this inside speech are bridged (stop consonants, breaths).
    var bridgeGapSeconds = 0.12
    /// Bursts shorter than this are discarded as clicks.
    var minimumSpeechSeconds = 0.08
    /// A silence at least this long starts a new segment.
    var splitPauseSeconds = 0.7
    /// Whisper decodes 30 s windows; longer segments are split at their longest internal pause.
    var maximumSegmentSeconds = 28.0
    /// Silence kept around each segment's speech when it is sent to the recognizer.
    var paddingSeconds = 0.15

    enum CodingKeys: String, CodingKey {
        case frameSeconds, hopSeconds, minimumSNRDecibels = "minimumSnrDecibels", maximumSNRDecibels = "maximumSnrDecibels"
        case absoluteFloorDBFS = "absoluteFloorDbfs", bridgeGapSeconds, minimumSpeechSeconds, splitPauseSeconds
        case maximumSegmentSeconds, paddingSeconds
    }
}

/// A half-open span of time in seconds.
struct TimeSpan: Equatable {
    var start: Double
    var end: Double
    var duration: Double { end - start }
    func overlap(_ other: TimeSpan) -> Double { max(0, min(end, other.end) - max(start, other.start)) }
}

/// A segment found by pause splitting, before transcription.
struct SpeechSegmentPlan: Equatable {
    /// Detected speech regions inside the segment.
    var regions: [TimeSpan]
    /// Audio to send to the recognizer (speech plus padding, never overlapping a neighbor).
    var audio: TimeSpan
    var speech: TimeSpan { TimeSpan(start: regions.first!.start, end: regions.last!.end) }
    var speakingTime: Double { regions.reduce(0) { $0 + $1.duration } }
    var internalPauses: [Double] { zip(regions, regions.dropFirst()).map { $1.start - $0.end } }
}

enum SpeechActivity {
    /// Mean-square energy in dBFS for each analysis frame.
    static func frameLevels(_ samples: [Float], sampleRate: Int, settings: SpeechActivitySettings) -> [Double] {
        let frame = max(1, Int(settings.frameSeconds * Double(sampleRate)))
        let hop = max(1, Int(settings.hopSeconds * Double(sampleRate)))
        guard samples.count >= frame else {
            return samples.isEmpty ? [] : [meanSquareDB(samples[...])]
        }
        let count = (samples.count - frame) / hop + 1
        var levels = [Double](repeating: 0, count: count)
        samples.withUnsafeBufferPointer { buffer in
            for f in 0..<count {
                var sum: Float = 0
                let base = f * hop
                for i in base..<(base + frame) { sum += buffer[i] * buffer[i] }
                levels[f] = 10 * log10(Double(sum) / Double(frame) + 1e-12)
            }
        }
        return levels
    }

    private static func meanSquareDB(_ samples: ArraySlice<Float>) -> Double {
        let sum = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return 10 * log10(Double(sum) / Double(max(samples.count, 1)) + 1e-12)
    }

    /// Speech regions found with an adaptive energy threshold and hysteresis.
    static func detect(_ samples: [Float], sampleRate: Int, settings: SpeechActivitySettings = .init()) -> [TimeSpan] {
        let levels = frameLevels(samples, sampleRate: sampleRate, settings: settings)
        guard !levels.isEmpty else { return [] }
        // Digital silence (padding, muted input) says nothing about the room's noise floor.
        let sorted = levels.filter { $0 > -100 }.sorted()
        guard !sorted.isEmpty else { return [] }
        let floor = percentile(sorted, 0.1)
        let peak = percentile(sorted, 0.95)
        // A quiet recording that never rises above its own floor has no speech we can find.
        if peak - floor < settings.minimumSNRDecibels && peak < settings.absoluteFloorDBFS + 20 { return [] }
        let snr = min(settings.maximumSNRDecibels, max(settings.minimumSNRDecibels, (peak - floor) * 0.3))
        // When speech fills most of the recording the 10th percentile is speech, not noise:
        // keep the threshold below the loud frames so they still count.
        let on = max(settings.absoluteFloorDBFS, min(floor + snr, peak - settings.minimumSNRDecibels))
        let off = max(settings.absoluteFloorDBFS, on - 3)

        let hop = settings.hopSeconds
        let frame = min(settings.frameSeconds, Double(samples.count) / Double(sampleRate))
        let total = Double(samples.count) / Double(sampleRate)
        var regions: [TimeSpan] = []
        var startFrame: Int?
        for (i, level) in levels.enumerated() {
            if let s = startFrame {
                if level < off {
                    regions.append(TimeSpan(start: Double(s) * hop, end: min(total, Double(i - 1) * hop + frame)))
                    startFrame = nil
                }
            } else if level >= on {
                startFrame = i
            }
        }
        if let s = startFrame {
            regions.append(TimeSpan(start: Double(s) * hop, end: min(total, Double(levels.count - 1) * hop + frame)))
        }

        var bridged: [TimeSpan] = []
        for region in regions {
            if let last = bridged.last, region.start - last.end < settings.bridgeGapSeconds {
                bridged[bridged.count - 1].end = max(last.end, region.end)
            } else {
                bridged.append(region)
            }
        }
        return bridged.filter { $0.duration >= settings.minimumSpeechSeconds }
    }

    /// Groups speech regions into segments split at long pauses, capped at the maximum segment length.
    static func segment(_ regions: [TimeSpan], totalDuration: Double, settings: SpeechActivitySettings = .init()) -> [SpeechSegmentPlan] {
        var groups: [[TimeSpan]] = []
        for region in regions {
            if let last = groups.last?.last, region.start - last.end < settings.splitPauseSeconds {
                groups[groups.count - 1].append(region)
            } else {
                groups.append([region])
            }
        }
        let capped = groups.flatMap { cap($0, maximum: settings.maximumSegmentSeconds) }

        return capped.enumerated().map { index, group in
            let previousEnd = index > 0 ? capped[index - 1].last!.end : 0
            let nextStart = index + 1 < capped.count ? capped[index + 1].first!.start : totalDuration
            let first = group.first!.start, last = group.last!.end
            let before = index > 0 ? min(settings.paddingSeconds, (first - previousEnd) / 2) : settings.paddingSeconds
            let after = index + 1 < capped.count ? min(settings.paddingSeconds, (nextStart - last) / 2) : settings.paddingSeconds
            return SpeechSegmentPlan(regions: group,
                                     audio: TimeSpan(start: max(0, first - before), end: min(totalDuration, last + after)))
        }
    }

    /// Splits a group longer than `maximum` at its longest internal pause; cuts a single long region evenly.
    private static func cap(_ group: [TimeSpan], maximum: Double) -> [[TimeSpan]] {
        let span = group.last!.end - group.first!.start
        guard span > maximum else { return [group] }
        if group.count == 1 {
            let region = group[0]
            let pieces = Int((region.duration / maximum).rounded(.up))
            let length = region.duration / Double(pieces)
            return (0..<pieces).map { (i: Int) -> [TimeSpan] in
                let start = region.start + Double(i) * length
                let end = i == pieces - 1 ? region.end : start + length
                return [TimeSpan(start: start, end: end)]
            }
        }
        var split = 1, longest = -1.0
        for i in 1..<group.count {
            let gap = group[i].start - group[i - 1].end
            if gap > longest { longest = gap; split = i }
        }
        return cap(Array(group[..<split]), maximum: maximum) + cap(Array(group[split...]), maximum: maximum)
    }

    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return .nan }
        let position = p * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down)), upper = min(lower + 1, sorted.count - 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }
}
