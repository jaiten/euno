import Foundation

/// Timestamped transcript plus per-segment delivery measurements for one recording.
/// Encoded with snake_case keys (see `VoiceAnalysisReport.encoder`). Times are seconds on the
/// original recording's timeline, so they line up with playback even though silence was trimmed.
struct VoiceAnalysisReport: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion = VoiceAnalysisReport.currentSchemaVersion
    var source: Source
    var transcriber: String
    var generatedAt: Date
    var settings: SpeechActivitySettings
    var trim: Trim
    var segments: [Segment]
    var summary: PaceSummary

    struct Source: Codable, Equatable {
        var filename: String
        var durationSeconds: Double
        var analysisSampleRate: Int
    }

    struct Trim: Codable, Equatable {
        /// First and last detected speech on the original timeline. Nil when no speech was found.
        @NullEncodable var speechStart: Double?
        @NullEncodable var speechEnd: Double?
        var leadingSilence: Double
        var trailingSilence: Double
    }

    struct Segment: Codable, Equatable, Identifiable {
        var index: Int
        /// First and last detected speech in the segment (padding sent to the recognizer is excluded).
        var start: Double
        var end: Double
        var duration: Double
        var text: String
        var words: Int
        /// Words over the segment's span, pauses included.
        @NullEncodable var wordsPerMinute: Double?
        /// Words over speaking time only (articulation rate).
        @NullEncodable var articulationWordsPerMinute: Double?
        var speakingTime: Double
        /// Share of the segment's span that was speech.
        var speakingShare: Double
        /// Silence between the previous segment's last speech and this segment's first speech.
        @NullEncodable var pauseBefore: Double?
        var pauses: PauseStats
        var loudness: Loudness
        @NullEncodable var pitch: Pitch?

        var id: Int { index }
    }

    struct PauseStats: Codable, Equatable {
        var count: Int
        var total: Double
        @NullEncodable var mean: Double?
        @NullEncodable var longest: Double?
    }

    struct Loudness: Codable, Equatable {
        /// ITU-R BS.1770 gated loudness (LUFS). Nil when the segment is entirely below the absolute gate.
        @NullEncodable var lufs: Double?
        var rmsDbfs: Double
        var peakDbfs: Double
    }

    struct Pitch: Codable, Equatable {
        var medianHz: Double
        var p10Hz: Double
        var p90Hz: Double
        /// Spread between the 10th and 90th percentile, in semitones.
        var rangeSemitones: Double
        /// Share of speech frames with a confident pitch estimate.
        var voicedShare: Double
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }
}

/// Pace over time for the whole recording.
struct PaceSummary: Codable, Equatable {
    var segmentCount: Int
    var totalWords: Int
    /// From first to last detected speech.
    var speechSpan: Double
    var speakingTime: Double
    var speakingShare: Double
    @NullEncodable var wordsPerMinute: Double?
    @NullEncodable var articulationWordsPerMinute: Double?
    var pausesBetweenSegments: VoiceAnalysisReport.PauseStats
    var pausesWithinSegments: VoiceAnalysisReport.PauseStats
    @NullEncodable var loudnessLufs: Double?
    @NullEncodable var medianPitchHz: Double?
    /// Least-squares slope of segment pace against time, weighted by segment duration.
    @NullEncodable var paceTrendWordsPerMinutePerMinute: Double?
    var paceTrend: Trend
    @NullEncodable var firstThirdWordsPerMinute: Double?
    @NullEncodable var lastThirdWordsPerMinute: Double?
    @NullEncodable var fastestSegment: Int?
    @NullEncodable var slowestSegment: Int?
    var binSeconds: Double
    var timeline: [Bin]

    enum Trend: String, Codable { case speedingUp = "speeding_up", slowingDown = "slowing_down", steady, insufficientData = "insufficient_data" }

    struct Bin: Codable, Equatable, Identifiable {
        var start: Double
        var end: Double
        /// Segment words apportioned by how much of each segment's speech falls in the bin.
        var words: Double
        var wordsPerMinute: Double
        var speakingShare: Double
        var id: Double { start }
    }
}

/// Encodes nil as an explicit JSON null so every report has the same keys.
@propertyWrapper
struct NullEncodable<Value: Codable & Equatable>: Codable, Equatable {
    var wrappedValue: Value?
    init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        wrappedValue = container.decodeNil() ? nil : try container.decode(Value.self)
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let wrappedValue { try container.encode(wrappedValue) } else { try container.encodeNil() }
    }
}

extension KeyedDecodingContainer {
    /// A missing key decodes as nil, as it would for a plain optional.
    func decode<Value>(_ type: NullEncodable<Value>.Type, forKey key: Key) throws -> NullEncodable<Value> {
        try decodeIfPresent(type, forKey: key) ?? NullEncodable(wrappedValue: nil)
    }
}

extension VoiceFeatures {
    /// Library-index headline numbers from a full report.
    init(_ report: VoiceAnalysisReport) {
        let weighted = report.segments.reduce(0.0) { $0 + pow(10, $1.loudness.rmsDbfs / 10) * $1.duration }
        let duration = report.segments.reduce(0.0) { $0 + $1.duration }
        self.init(rmsDB: duration > 0 ? 10 * log10(max(weighted / duration, 1e-12)) : -120,
                  pauseFraction: report.segments.isEmpty ? 1 : 1 - report.summary.speakingShare,
                  wordsPerMinute: report.summary.wordsPerMinute ?? 0)
    }
}
