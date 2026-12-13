import Foundation

enum NoteStatus: String, Codable { case queued, processing, ready, failed }
enum Mood: String, CaseIterable, Codable, Identifiable {
    case unassigned, happy, excited, calm, sad, anxious, frustrated, mixed
    var id: String { rawValue }
}
struct TranscriptSegment: Codable, Identifiable {
    var id = UUID()
    var start: Double
    /// End of the segment's speech; nil for older word-level segments and pasted transcripts.
    var end: Double?
    var text: String
}
/// Headline numbers kept in the library index for lists and search; the full per-segment report is in `Reports/<id>.json`.
struct VoiceFeatures: Codable {
    var rmsDB: Double
    var pauseFraction: Double
    var wordsPerMinute: Double
    var description: String {
        let pace = wordsPerMinute < 110 ? "Slower speech" : wordsPerMinute > 170 ? "Faster speech" : "Moderate pace"
        return "\(pace) · \(Int(pauseFraction * 100))% pauses"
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
    var transcript: String { segments.map(\.text).joined(separator: " ") }
    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            [title, transcript, topics.joined(separator: " "), mood.rawValue, reflection]
                .joined(separator: " ").localizedCaseInsensitiveContains(String(term))
        }
    }
}

