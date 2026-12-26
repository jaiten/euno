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
    /// True for a circumstance that will change ("Is travelling in Japan"), as opposed to a lasting fact.
    var temporary: Bool? = nil
    /// When it was said: the source note's recording date. Older memories fall back to `createdAt`.
    var asOf: Date? = nil

    var isSituation: Bool { temporary == true }
    var date: Date { asOf ?? createdAt }
    /// A situation this old is probably over, so the companion isn't told it any more.
    static let situationLifetime: TimeInterval = 45 * 86_400
    func isStale(at now: Date = Date()) -> Bool { isSituation && now.timeIntervalSince(date) > Memory.situationLifetime }
}

enum MemoryBook {
    /// More lasting facts than this and Afterword asks the model to merge overlapping ones (into 40 at most)…
    static let consolidateAbove = 45
    /// …but only once this many have been learned since the last merge, so it can't repeat after every note.
    static let consolidateEvery = 10
    /// Hard ceiling if consolidation isn't possible; the oldest learned memories go first.
    static let hardLimit = 80

    /// Adds new memories, skipping ones that repeat something already known.
    static func merge(_ new: [String], into existing: [Memory], source: UUID?, temporary: Bool = false,
                      asOf: Date? = nil, now: Date = Date()) -> [Memory] {
        var result = existing
        for raw in new {
            let text = clean(raw)
            guard text.count >= 4, text.count <= 200 else { continue }
            if let index = result.firstIndex(where: { isDuplicate($0.text, text) }) {
                // Saying a situation again means it's still true: move its date forward.
                if temporary, result[index].isSituation, let asOf, asOf > result[index].date { result[index].asOf = asOf }
                continue
            }
            result.append(Memory(text: text, createdAt: now, sourceNote: source, temporary: temporary ? true : nil, asOf: asOf))
        }
        return trimmed(result)
    }

    /// Puts merged facts in place of the ones that were sent to be merged. Anything learned meanwhile stays, and a
    /// fact that came back unchanged keeps its date and the note it came from.
    static func replace(_ sent: [Memory], with merged: [String], in memories: [Memory]) -> [Memory] {
        let ids = Set(sent.map(\.id)), newest = sent.map(\.date).max()
        var left = sent, result = memories.filter { !ids.contains($0.id) }
        var facts: [Memory] = []
        for text in merged.map(clean) where !text.isEmpty {
            if let same = left.firstIndex(where: { isDuplicate($0.text, text) }) { facts.append(left.remove(at: same)) }
            else { facts.append(Memory(text: text, sourceNote: nil, asOf: newest)) }
        }
        result.insert(contentsOf: facts, at: 0)
        return trimmed(result)
    }

    /// Memories as the companion reads them at `date`: each with the month it was said, situations marked as
    /// such, situations that were probably over by then left out, and situations from after `date` ignored.
    static func promptLines(_ memories: [Memory], at date: Date = Date()) -> [String] {
        let month = Date.FormatStyle().month(.abbreviated).year()
        let lasting = memories.filter { !$0.isSituation }.sorted { $0.date < $1.date }
            .map { "\($0.text) (noted \($0.date.formatted(month)))" }
        let situations = memories.filter { $0.isSituation && !$0.isStale(at: date) && $0.date <= date.addingTimeInterval(86_400) }
            .sorted { $0.date < $1.date }
            .map { "\($0.text) (a situation as of \($0.date.formatted(month)); may have changed)" }
        return lasting + situations
    }

    /// Keeps the person's own memories and the newest learned ones within the hard limit.
    static func trimmed(_ memories: [Memory], now: Date = Date()) -> [Memory] {
        // Situations long over are dropped for good unless the person added them.
        let memories = memories.filter { $0.addedByYou || !$0.isSituation || now.timeIntervalSince($0.date) < 4 * Memory.situationLifetime }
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
            if let asked = note.prompt ?? (insight.question.isEmpty ? nil : insight.question) { text += "- What you asked: \(asked)\n" }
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
        let earlier = notes.filter { $0.id != note.id && $0.recordedAt <= note.recordedAt && $0.hasWords }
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
        return CompanionContext(memories: MemoryBook.promptLines(memories, at: note.recordedAt),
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
            text += "What you already know about me from earlier notes, each with when I said it. Use it naturally and never "
            text += "recite it back as a list. Things that were true at one time (where I am, what I'm going through) may have "
            text += "changed since: don't assume they still hold, and if this note says otherwise, go with the note.\n"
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
