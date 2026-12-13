import Foundation

enum EntryKind: String, Codable, CaseIterable, Identifiable {
    case journal, therapy, meeting
    var id: String { rawValue }
    var title: String {
        switch self { case .journal: "Journal"; case .therapy: "Therapy session"; case .meeting: "Meeting" }
    }
    /// Recordings of other people need their consent before processing.
    var needsConsent: Bool { self != .journal }
}

struct JournalEntry: Identifiable, Equatable {
    var id: UUID
    var kind: EntryKind = .journal
    var title: String
    var recordedAt: Date
    var day: String
    var duration: Double
    var transcript: String
    var summary: String?
    var pinned = false
    var consentConfirmedAt: Date?
    var safetyFlag = false
    var extractionStatus: ExtractionStatus = .pending
    var extractionModel: String?
}

enum ExtractionStatus: String, Codable { case pending, done, failed }

struct JournalSegment: Equatable {
    var index: Int
    var start: Double
    var end: Double
    var text: String
    var wordsPerMinute: Double?
    var articulationWordsPerMinute: Double?
    var speakingShare: Double?
    var pauseBefore: Double?
    var loudnessLufs: Double?
    var pitchMedianHz: Double?
}

struct Person: Identifiable, Equatable, Hashable {
    var id: Int64
    var name: String
    var relationship: String?
    var mentions: Int = 0
}

struct Topic: Identifiable, Equatable, Hashable {
    var id: Int64
    var name: String
    var mentions: Int = 0
}

struct MoodCheckIn: Identifiable, Equatable {
    var id: Int64
    var entryID: UUID?
    var at: Date
    var day: String
    /// 1 (very low) to 5 (very good). The primary mood signal.
    var score: Int
    var note: String?
}

struct Commitment: Identifiable, Equatable {
    enum Status: String, Codable, CaseIterable { case open, done, dropped }
    var id: Int64
    var entryID: UUID
    var day: String
    var text: String
    var dueOn: String?
    var status: Status
    var quote: String?
}

struct EntryEmotion: Equatable {
    var emotion: String
    var intensity: Int
    var quote: String?
}

struct EntryEvent: Equatable {
    var description: String
    var occurredOn: String?
    var quote: String?
}

/// Everything known about one entry, for the detail view and the assistant.
struct EntryDetail: Equatable {
    var entry: JournalEntry
    var segments: [JournalSegment]
    var people: [EntryPerson]
    var topics: [String]
    var events: [EntryEvent]
    var emotions: [EntryEmotion]
    var commitments: [Commitment]
    var checkIns: [MoodCheckIn]
}

struct EntryPerson: Equatable, Identifiable {
    var person: Person
    var mentions: Int
    /// An existing person whose name is close to this one ("Did you mean …?").
    var suggestion: Person?
    var id: Int64 { person.id }
}

/// Mood score labels, kept neutral and non-clinical.
enum MoodScale {
    static let labels = [1: "Very low", 2: "Low", 3: "Okay", 4: "Good", 5: "Very good"]
    static let symbols = [1: "cloud.rain", 2: "cloud", 3: "cloud.sun", 4: "sun.max", 5: "sun.max.fill"]
}

/// Day keys are local calendar dates ("2026-03-14"), so a note at 11 pm counts on that day.
enum DayKey {
    static func string(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    static func date(_ day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

struct DayRange: Equatable {
    /// Inclusive day keys; nil means unbounded.
    var from: String?
    var to: String?
    static let all = DayRange(from: nil, to: nil)
    func contains(_ day: String) -> Bool { (from.map { day >= $0 } ?? true) && (to.map { day <= $0 } ?? true) }
    var label: String {
        switch (from, to) {
        case (nil, nil): "All time"
        case let (f?, nil): "Since \(f)"
        case let (nil, t?): "Until \(t)"
        case let (f?, t?): f == t ? f : "\(f) to \(t)"
        }
    }
}
