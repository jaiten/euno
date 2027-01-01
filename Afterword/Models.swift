import Foundation

enum NoteStatus: String, Codable { case queued, processing, ready, failed }
enum Mood: String, CaseIterable, Codable, Identifiable {
    case unassigned, happy, excited, calm, sad, anxious, frustrated, mixed
    var id: String { rawValue }
}
struct TranscriptSegment: Codable, Identifiable {
    var id = UUID()
    var start: Double
    var text: String

    /// Groups timed words into phrases that end with the sentence, or after about ten words, so any moment can be found closely.
    static func phrases(_ words: [(text: String, start: Double?)], most: Int = 10) -> [TranscriptSegment] {
        var result: [TranscriptSegment] = []
        var current = "", began: Double?, count = 0, last = 0.0
        func close() {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result.append(TranscriptSegment(start: began ?? last, text: text)) }
            current = ""; began = nil; count = 0
        }
        for word in words {
            // Only between words: "don" and "'t" can come apart.
            if count >= most, word.text.first?.isWhitespace == true || current.last?.isWhitespace == true { close() }
            if current.isEmpty { began = word.start ?? last }
            if let start = word.start { last = start }
            current += word.text
            count += word.text.split(whereSeparator: \.isWhitespace).count
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if let end = trimmed.last, ".?!".contains(end), trimmed.count > 1 { close() }
        }
        close()
        return result
    }
}
struct VoiceFeatures: Codable {
    var rmsDB: Double
    var pauseFraction: Double
    var wordsPerMinute: Double
    /// Median speaking pitch in Hz, and how much it moved (10th–90th percentile, semitones).
    var pitchHz: Double? = nil
    var pitchRange: Double? = nil
    /// Pitch has been looked for, even if there was too little voiced speech to measure it.
    var pitchChecked: Bool? = nil
    /// Which version of `VoiceAnalysis` measured the rest; older notes are measured again once.
    var analysisVersion: Int? = nil
    /// Words per minute while actually talking (silence left out).
    var articulationRate: Double? = nil
    /// Pauses of 0.3 s or more between words: how often, how long on average, and the longest.
    var pausesPerMinute: Double? = nil
    var meanPause: Double? = nil
    var longestPause: Double? = nil
    /// Loudness of speech alone (dBFS), and how much it rose and fell (standard deviation, dB).
    var speechDB: Double? = nil
    var loudnessVariation: Double? = nil
    /// Harmonics-to-noise estimate in dB: lower is breathier or rougher.
    var clarityDB: Double? = nil
    /// Change from the first third of the speech to the last: pitch in semitones, loudness in dB.
    var pitchShift: Double? = nil
    var loudnessShift: Double? = nil
    var description: String {
        let pace = wordsPerMinute < 110 ? "Slower speech" : wordsPerMinute > 170 ? "Faster speech" : "Moderate pace"
        return "\(pace) · \(Int(pauseFraction * 100))% quiet audio"
    }
}
struct VoiceNote: Codable, Identifiable {
    var id = UUID()
    var title: String
    var filename: String
    var digest: String
    var importedAt = Date()
    var recordedAt: Date
    var duration: Double
    var status: NoteStatus = .queued
    var segments: [TranscriptSegment] = []
    var topics: [String] = []
    var sentiment: Double?
    var mood: Mood = .unassigned
    var reflection = ""
    var features: VoiceFeatures?
    var error: String?
    /// Afterword's reflection and mood suggestion. Never overrides `mood`, which is the person's own label.
    var insight: NoteInsight?
    /// The question this note answers (from a reflection or the week overview), and the note it follows up, if any.
    var prompt: String? = nil
    var replyTo: UUID? = nil
    /// Whether Afterword has shrunk its copy of the audio to voice quality, after analysis.
    var compacted: Bool? = nil
    /// The name the recording came in with ("New Recording 12"), kept after the AI gives it a real title.
    var originalName: String? = nil
    /// Digests of other files that hold this same recording, so they're recognised straight away next time.
    var otherDigests: [String]? = nil
    /// How many times the AI couldn't read this note for a reason that won't fix itself. After a few, it's left alone.
    var aiFailures: Int? = nil
    static let aiFailureLimit = 3
    /// Its older, loosely timed transcript has been matched to the recording again (or couldn't be).
    var timed: Bool? = nil
    /// You chose to keep only the words: the recording itself has been deleted.
    var audioRemoved: Bool? = nil
    var hasAudio: Bool { audioRemoved != true }
    /// When it was moved to Recently deleted.
    var deletedAt: Date? = nil
    var transcript: String { segments.map(\.text).joined(separator: " ") }
    /// Whether the note has any words, without building the whole transcript (cheap enough for every redraw).
    var hasWords: Bool { segments.contains { !$0.text.isEmpty } }
    /// Roughly how long the transcript is, without building it.
    var transcriptLength: Int { segments.reduce(0) { $0 + $1.text.count + 1 } }
    /// A note title from an imported file name. Drops the `UUID-` prefix older share-extension
    /// builds added, so a Voice Memos recording keeps its own name.
    /// Whether the title is still the automatic one ("Recording Dec 16 at 1.10 AM", "New Recording 3"),
    /// which the AI may replace with a real heading. Titles the person typed are never replaced.
    var hasDefaultTitle: Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.range(of: #"^(New Recording( \d+)?|Recording .*\d.*)$"#, options: .regularExpression) != nil
    }

    /// A second or so: too short to hold anything worth transcribing.
    var isTooShortToHear: Bool { duration < 1.5 }
    /// Analysed, but there were no words in it.
    var isQuiet: Bool { status == .ready && segments.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    static func title(forImported url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        let prefix = name.prefix(37)
        if prefix.count == 37, prefix.last == "-", UUID(uuidString: String(prefix.dropLast())) != nil {
            let rest = name.dropFirst(37)
            if !rest.isEmpty { return String(rest) }
        }
        return name
    }
    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            [title, originalName ?? "", transcript, topics.joined(separator: " "), mood.rawValue, reflection, insight?.feelings.joined(separator: " ") ?? ""]
                .joined(separator: " ").localizedCaseInsensitiveContains(String(term))
        }
    }
}

