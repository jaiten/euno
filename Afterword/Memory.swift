import Foundation

/// One lasting thing Afterword has learned about the person ("Has a sister, Maya, who lives in Lisbon").
/// Stored on this iPhone, visible and editable in Settings, and forgotten when its note is deleted.
struct Memory: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var createdAt = Date()
    /// The note it was learned from; nil for memories the person added themselves.
    var sourceNote: UUID?
    var addedByYou = false
}

enum MemoryBook {
    /// More than this and Afterword asks the model to merge overlapping memories.
    static let consolidateAbove = 60
    /// Hard ceiling if consolidation isn't possible; the oldest learned memories go first.
    static let hardLimit = 80

    /// Adds new memories, skipping ones that repeat something already known.
    static func merge(_ new: [String], into existing: [Memory], source: UUID?, now: Date = Date()) -> [Memory] {
        var result = existing
        for raw in new {
            let text = clean(raw)
            guard text.count >= 4, text.count <= 200, !result.contains(where: { isDuplicate($0.text, text) }) else { continue }
            result.append(Memory(text: text, createdAt: now, sourceNote: source))
        }
        return trimmed(result)
    }

    /// Keeps the person's own memories and the newest learned ones within the hard limit.
    static func trimmed(_ memories: [Memory]) -> [Memory] {
        guard memories.count > hardLimit else { return memories }
        let learned = memories.filter { !$0.addedByYou }.sorted { $0.createdAt > $1.createdAt }
        let keep = Set(learned.prefix(max(0, hardLimit - memories.filter(\.addedByYou).count)).map(\.id))
        return memories.filter { $0.addedByYou || keep.contains($0.id) }
    }

    static func clean(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*\"")))
        if let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() }
        return text
    }

    /// Same fact in slightly different words: identical once normalised, or mostly the same words.
    static func isDuplicate(_ a: String, _ b: String) -> Bool {
        let wa = words(a), wb = words(b)
        guard !wa.isEmpty, !wb.isEmpty else { return a == b }
        if wa == wb { return true }
        let overlap = Double(wa.intersection(wb).count) / Double(wa.union(wb).count)
        return overlap >= 0.75
    }

    private static let filler: Set<String> = ["a", "an", "the", "is", "are", "was", "has", "have", "their", "they", "them", "who", "and", "of", "to", "in", "on"]
    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty && !filler.contains($0) })
    }
}

/// What the companion is told about the person for one reflection.
struct CompanionContext: Equatable {
    /// Lasting things learned before (or added by the person).
    var memories: [String] = []
    /// The few notes recorded just before this one, oldest first.
    var recent: [String] = []
    /// Older notes about the same topics.
    var related: [String] = []
    /// Check-ins from the week before this note, oldest first.
    var checkIns: [String] = []
    /// How this note sounded, compared with the person's usual (see `VoiceSignals`). Goes with the note, not the background.
    var voice: [String] = []
    /// What this note is answering: an earlier note and the question asked about it, or a question it was recorded for.
    var answering: String = ""
    var isEmpty: Bool { memories.isEmpty && recent.isEmpty && related.isEmpty && checkIns.isEmpty && answering.isEmpty }

    /// How a follow-up reads to the companion: what it said before, and that this is the answer.
    static func answering(_ note: VoiceNote, parent: VoiceNote?) -> String {
        if let parent, let insight = parent.insight {
            let ago = RelativeDateTimeFormatter().localizedString(for: parent.recordedAt, relativeTo: note.recordedAt)
            var text = "This note is my spoken answer to a question you asked me. It continues our conversation about an earlier note "
            text += "(\"\(parent.title)\", \(ago)):\n"
            text += "- What I said then: \(insight.isDeep ? insight.summary : String(parent.transcript.prefix(600)))\n"
            if !insight.observation.isEmpty { text += "- What you reflected back: \(insight.observation)\n" }
            text += "- What you asked: \(note.prompt ?? insight.question)\n"
            text += "Reply to my answer as the next turn of that conversation: respond to what I just said, briefly. "
            text += "Don't repeat your earlier reflection. Your question can go one step deeper, or gently close the thread."
            return text
        }
        if let prompt = note.prompt, !prompt.isEmpty {
            return "I recorded this note answering the question: \"\(prompt)\". Read it as my answer to that."
        }
        return ""
    }

    /// Builds the context for `note` from the rest of the library.
    static func make(for note: VoiceNote, in notes: [VoiceNote], memories: [Memory], checkIns: [CheckIn] = [],
                     recentCount: Int = 5, relatedCount: Int = 3, checkInCount: Int = 7) -> CompanionContext {
        let earlier = notes.filter { $0.id != note.id && $0.recordedAt <= note.recordedAt && !$0.transcript.isEmpty }
            .sorted { $0.recordedAt > $1.recordedAt }
        let recent = Array(earlier.prefix(recentCount))
        let recentIDs = Set(recent.map(\.id))
        let topics = Set(note.topics.map { $0.lowercased() })
        var scored: [(note: VoiceNote, shared: Int)] = []
        for other in earlier where !recentIDs.contains(other.id) {
            let shared = Set(other.topics.map { $0.lowercased() }).intersection(topics).count
            if shared > 0 { scored.append((other, shared)) }
        }
        scored.sort { a, b in a.shared != b.shared ? a.shared > b.shared : a.note.recordedAt > b.note.recordedAt }
        let related: [VoiceNote] = scored.prefix(relatedCount).map { $0.note }
        return CompanionContext(memories: memories.map(\.text),
                                recent: recent.reversed().map { line($0, relativeTo: note.recordedAt) },
                                related: related.map { line($0, relativeTo: note.recordedAt) },
                                checkIns: recentCheckIns(checkIns, before: note.recordedAt, limit: checkInCount))
    }

    /// Up to `limit` check-ins from the 7 days up to `date` (a little after, for a check-in made just after recording), oldest first.
    static func recentCheckIns(_ checkIns: [CheckIn], before date: Date, limit: Int) -> [String] {
        let start = date.addingTimeInterval(-7 * 86_400), end = date.addingTimeInterval(3_600)
        return checkIns.filter { $0.date >= start && $0.date <= end }.sorted { $0.date < $1.date }
            .suffix(limit).map { $0.line(relativeTo: date) }
    }

    static func line(_ note: VoiceNote, relativeTo date: Date) -> String {
        let ago = RelativeDateTimeFormatter().localizedString(for: note.recordedAt, relativeTo: date)
        let mood = note.mood != .unassigned ? ", feeling \(note.mood.rawValue)" : ""
        let gist = note.insight?.isDeep == true ? note.insight!.summary : String(note.transcript.prefix(280))
        return "\(ago)\(mood) – \(note.title): \(gist)"
    }

    /// The context as prompt text, or "" when there's nothing to add.
    var prompt: String {
        var text = ""
        if !answering.isEmpty { text += answering + "\n\n" }
        if !memories.isEmpty {
            text += "What you already know about me from earlier notes (use it naturally; never recite it back as a list):\n"
            text += memories.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if !recent.isEmpty {
            text += "My most recent notes before this one, oldest first:\n" + recent.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if !checkIns.isEmpty {
            text += "My quick daily check-ins around then (ratings out of 5), oldest first:\n" + checkIns.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if !related.isEmpty {
            text += "Older notes about similar things:\n" + related.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        return text
    }
}
