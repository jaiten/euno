import Foundation

/// Transcribes one segment of 16 kHz mono audio.
protocol SegmentTranscriber: AnyObject {
    /// Shown in the report, e.g. "whisper-small.en (sherpa-onnx)".
    var name: String { get }
    func transcribe(_ samples: [Float], sampleRate: Int) async throws -> String
}

/// Acoustic results for one recording, ready to be paired with segment transcripts.
struct AcousticAnalysis {
    struct Segment {
        var plan: SpeechSegmentPlan
        var loudness: VoiceAnalysisReport.Loudness
        var pitch: VoiceAnalysisReport.Pitch?
    }
    var sampleRate: Int
    var duration: Double
    var settings: SpeechActivitySettings
    var regions: [TimeSpan]
    var segments: [Segment]

    /// Recognizer input for a segment: its speech plus padding.
    func audio(for segment: Segment, in samples: [Float]) -> [Float] {
        let start = max(0, Int(segment.plan.audio.start * Double(sampleRate)))
        let end = min(samples.count, Int(segment.plan.audio.end * Double(sampleRate)))
        return start < end ? Array(samples[start..<end]) : []
    }
}

enum VoiceAnalyzer {
    /// Trims silence, splits at pauses, and measures loudness and pitch per segment.
    static func analyze(_ samples: [Float], sampleRate: Int, settings: SpeechActivitySettings = .init()) -> AcousticAnalysis {
        let duration = Double(samples.count) / Double(sampleRate)
        let regions = SpeechActivity.detect(samples, sampleRate: sampleRate, settings: settings)
        let plans = SpeechActivity.segment(regions, totalDuration: duration, settings: settings)
        guard !plans.isEmpty else {
            return AcousticAnalysis(sampleRate: sampleRate, duration: duration, settings: settings, regions: [], segments: [])
        }
        let track = Prosody.pitchTrack(samples, sampleRate: sampleRate)
        let segments = plans.map { plan -> AcousticAnalysis.Segment in
            let range = sampleRange(plan.speech, sampleRate: sampleRate, count: samples.count)
            let level = Prosody.level(samples[range])
            // K-weighted per segment rather than for the whole file, to keep peak memory low on long notes.
            let weighted = Prosody.kWeighted(Array(samples[range]), sampleRate: sampleRate)
            let loudness = VoiceAnalysisReport.Loudness(lufs: Prosody.gatedLoudness(weighted[...], sampleRate: sampleRate),
                                                        rmsDbfs: level.rmsDbfs, peakDbfs: level.peakDbfs)
            let pitch = Prosody.pitchStats(Prosody.pitches(track, regions: plan.regions))
            return .init(plan: plan, loudness: loudness, pitch: pitch)
        }
        return AcousticAnalysis(sampleRate: sampleRate, duration: duration, settings: settings, regions: regions, segments: segments)
    }

    /// Runs the whole pipeline with one transcriber. `progress` receives (finished, total) segments.
    static func run(_ samples: [Float], sampleRate: Int, filename: String, transcriber: SegmentTranscriber,
                    settings: SpeechActivitySettings = .init(), now: Date = Date(),
                    progress: ((Int, Int) -> Void)? = nil) async throws -> VoiceAnalysisReport {
        let analysis = analyze(samples, sampleRate: sampleRate, settings: settings)
        var texts: [String] = []
        for segment in analysis.segments {
            try Task.checkCancellation()
            progress?(texts.count, analysis.segments.count)
            texts.append(try await transcriber.transcribe(analysis.audio(for: segment, in: samples), sampleRate: sampleRate))
        }
        return report(analysis, texts: texts, filename: filename, transcriber: transcriber.name, generatedAt: now)
    }

    /// Combines acoustic segments with their transcripts into the final report.
    static func report(_ analysis: AcousticAnalysis, texts: [String], filename: String, transcriber: String,
                       generatedAt: Date = Date()) -> VoiceAnalysisReport {
        precondition(texts.count == analysis.segments.count, "One transcript per segment")
        var segments: [VoiceAnalysisReport.Segment] = []
        for (index, (acoustic, raw)) in zip(analysis.segments, texts).enumerated() {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let speech = acoustic.plan.speech
            let words = wordCount(text)
            let pauses = acoustic.plan.internalPauses
            let previous = index > 0 ? analysis.segments[index - 1].plan.speech.end : nil
            segments.append(.init(
                index: index, start: round3(speech.start), end: round3(speech.end), duration: round3(speech.duration),
                text: text, words: words,
                wordsPerMinute: rate(words, speech.duration), articulationWordsPerMinute: rate(words, acoustic.plan.speakingTime),
                speakingTime: round3(acoustic.plan.speakingTime),
                speakingShare: speech.duration > 0 ? acoustic.plan.speakingTime / speech.duration : 0,
                pauseBefore: previous.map { round3(speech.start - $0) },
                pauses: pauseStats(pauses), loudness: acoustic.loudness, pitch: acoustic.pitch))
        }
        let first = analysis.regions.first?.start, last = analysis.regions.last?.end
        return VoiceAnalysisReport(
            source: .init(filename: filename, durationSeconds: round3(analysis.duration), analysisSampleRate: analysis.sampleRate),
            transcriber: transcriber, generatedAt: generatedAt, settings: analysis.settings,
            trim: .init(speechStart: first.map(round3), speechEnd: last.map(round3),
                        leadingSilence: round3(first ?? analysis.duration), trailingSilence: round3(last.map { analysis.duration - $0 } ?? 0)),
            segments: segments,
            summary: summarize(segments, acoustic: analysis))
    }

    static func summarize(_ segments: [VoiceAnalysisReport.Segment], acoustic: AcousticAnalysis) -> PaceSummary {
        let totalWords = segments.reduce(0) { $0 + $1.words }
        let span = segments.isEmpty ? 0 : segments.last!.end - segments.first!.start
        let speaking = segments.reduce(0) { $0 + $1.speakingTime }
        let between = segments.compactMap(\.pauseBefore)
        let within = acoustic.segments.flatMap(\.plan.internalPauses)

        // Pace trend: duration-weighted least squares of segment pace against segment midpoint (minutes).
        let points = segments.compactMap { s in s.wordsPerMinute.map { (x: (s.start + s.end) / 120, y: $0, w: s.duration) } }
        var slope: Double?
        let weight = points.reduce(0) { $0 + $1.w }
        if points.count >= 3, weight > 0 {
            let mx = points.reduce(0) { $0 + $1.w * $1.x } / weight
            let my = points.reduce(0) { $0 + $1.w * $1.y } / weight
            let sxx = points.reduce(0) { $0 + $1.w * ($1.x - mx) * ($1.x - mx) }
            let sxy = points.reduce(0) { $0 + $1.w * ($1.x - mx) * ($1.y - my) }
            if sxx > 1e-9 { slope = sxy / sxx }
        }
        let overall = rate(totalWords, span)
        var trend = PaceSummary.Trend.insufficientData
        if let slope, let overall, overall > 0, span >= 30 {
            // Call it a trend when the fitted change across the recording is at least 10% of the overall pace.
            let change = slope * span / 60
            trend = change >= 0.1 * overall ? .speedingUp : change <= -0.1 * overall ? .slowingDown : .steady
        }

        let binSeconds = span <= 180 ? 15.0 : span <= 1200 ? 30.0 : 60.0
        let timeline = bins(segments, acoustic: acoustic, binSeconds: binSeconds)
        func thirdRate(_ range: ClosedRange<Double>) -> Double? {
            guard let origin = segments.first?.start, span > 0 else { return nil }
            var words = 0.0
            for s in segments where s.duration > 0 {
                let overlap = TimeSpan(start: s.start, end: s.end)
                    .overlap(TimeSpan(start: origin + range.lowerBound * span, end: origin + range.upperBound * span))
                words += Double(s.words) * overlap / s.duration
            }
            return words / (span / 3) * 60
        }
        let rated = segments.filter { $0.wordsPerMinute != nil && $0.duration >= 2 }
        let durations = acoustic.segments.map(\.plan.speech.duration)
        let loudness: Double? = {
            // Duration-weighted energy average of segment loudness.
            let pairs = zip(segments.map(\.loudness.lufs), durations).compactMap { l, d in l.map { ($0, d) } }
            let total = pairs.reduce(0) { $0 + $1.1 }
            guard total > 0 else { return nil }
            return 10 * log10(pairs.reduce(0) { $0 + pow(10, $1.0 / 10) * $1.1 } / total)
        }()
        let pitches = segments.compactMap { $0.pitch?.medianHz }.sorted()

        return PaceSummary(
            segmentCount: segments.count, totalWords: totalWords, speechSpan: round3(span), speakingTime: round3(speaking),
            speakingShare: span > 0 ? speaking / span : 0,
            wordsPerMinute: overall, articulationWordsPerMinute: rate(totalWords, speaking),
            pausesBetweenSegments: pauseStats(between), pausesWithinSegments: pauseStats(within),
            loudnessLufs: loudness, medianPitchHz: pitches.isEmpty ? nil : SpeechActivity.percentile(pitches, 0.5),
            paceTrendWordsPerMinutePerMinute: slope, paceTrend: trend,
            firstThirdWordsPerMinute: segments.isEmpty ? nil : thirdRate(0...(1.0 / 3)),
            lastThirdWordsPerMinute: segments.isEmpty ? nil : thirdRate((2.0 / 3)...1),
            fastestSegment: rated.max { $0.wordsPerMinute! < $1.wordsPerMinute! }?.index,
            slowestSegment: rated.min { $0.wordsPerMinute! < $1.wordsPerMinute! }?.index,
            binSeconds: binSeconds, timeline: timeline)
    }

    private static func bins(_ segments: [VoiceAnalysisReport.Segment], acoustic: AcousticAnalysis, binSeconds: Double) -> [PaceSummary.Bin] {
        guard let origin = segments.first?.start, let end = segments.last?.end, end > origin else { return [] }
        var result: [PaceSummary.Bin] = []
        var start = origin
        while start < end - 1e-9 {
            // A final stub shorter than half a bin joins the bin before it rather than reporting a noisy pace.
            let stretch = end - (start + binSeconds) < binSeconds / 2
            let bin = TimeSpan(start: start, end: stretch ? end : start + binSeconds)
            var words = 0.0
            for (segment, plan) in zip(segments, acoustic.segments.map(\.plan)) where plan.speakingTime > 0 {
                let inBin = plan.regions.reduce(0) { $0 + $1.overlap(bin) }
                words += Double(segment.words) * inBin / plan.speakingTime
            }
            let speech = acoustic.regions.reduce(0) { $0 + $1.overlap(bin) }
            result.append(.init(start: round3(bin.start), end: round3(bin.end), words: (words * 10).rounded() / 10,
                                wordsPerMinute: words / bin.duration * 60, speakingShare: speech / bin.duration))
            if stretch { break }
            start += binSeconds
        }
        return result
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }.count
    }

    private static func rate(_ words: Int, _ seconds: Double) -> Double? { seconds > 0 ? Double(words) / seconds * 60 : nil }

    private static func pauseStats(_ pauses: [Double]) -> VoiceAnalysisReport.PauseStats {
        let total = pauses.reduce(0, +)
        return .init(count: pauses.count, total: round3(total),
                     mean: pauses.isEmpty ? nil : round3(total / Double(pauses.count)), longest: pauses.max().map(round3))
    }

    private static func sampleRange(_ span: TimeSpan, sampleRate: Int, count: Int) -> Range<Int> {
        let start = min(count, max(0, Int(span.start * Double(sampleRate))))
        return start..<min(count, max(start, Int(span.end * Double(sampleRate))))
    }

    private static func round3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
}
