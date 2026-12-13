import Foundation

/// A dated passage from the person's journal that an answer can cite.
struct Excerpt: Identifiable, Equatable {
    var id: String
    var entryID: UUID
    var day: String
    var title: String
    var text: String
    var segmentStart: Double?
    var mood: Double?
    var kind: EntryKind = .journal
}

struct Citation: Identifiable, Equatable {
    var excerpt: Excerpt
    /// The person's own words, checked to appear in the excerpt.
    var quote: String
    var id: String { excerpt.id + quote }
}

struct AssistantAnswer: Equatable {
    var question: String
    var text: String
    var citations: [Citation]
    var range: DayRange
    /// Show the support card before anything else.
    var showSupport: Bool
    /// Name of the model that wrote the answer, or nil for the built-in summary.
    var model: String?
    /// Dates the answer mentions that are not in the excerpts it was given.
    var unverifiedDates: [String] = []
    /// Model citations that were dropped because the quote was not in the excerpt.
    var droppedCitations = 0
}

/// Answers questions about the person's own entries, reflecting patterns back with their words and dates.
/// It does not diagnose or give treatment advice, and it is not a therapist.
final class ReflectionAssistant {
    let store: JournalStore
    let model: LanguageModel?
    var maxExcerpts = 24

    init(store: JournalStore, model: LanguageModel?) {
        self.store = store
        self.model = model
    }

    static let system = """
    You help a person reflect on their own voice journal. You will get dated excerpts (each with an id), their
    1-5 mood check-ins, and summary numbers. Answer their question in a warm, plain, brief way (under 150 words).
    Rules:
    - Use only the excerpts and numbers given. If they do not answer the question, say so plainly.
    - Mention dates as YYYY-MM-DD, taken from the excerpts.
    - Quote the person's own words exactly when you point to a pattern, and cite the excerpt id for each quote.
    - Mood comes from check-ins. Voice measurements (pace, loudness, pitch) are only supporting context; never
      infer feelings from the voice alone.
    - Reflect, don't diagnose, label or prescribe. You are not a therapist. If they ask for clinical advice,
      gently suggest talking with a professional.
    """

    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "answer": ["type": "string"],
            "citations": ["type": "array", "items": [
                "type": "object",
                "properties": ["excerpt_id": ["type": "string"], "quote": ["type": "string"]],
                "required": ["excerpt_id", "quote"], "additionalProperties": false,
            ]],
        ],
        "required": ["answer", "citations"],
        "additionalProperties": false,
    ]

    static let supportText = """
    It sounds like things may be really hard right now. You don't have to work through this alone. \
    Your safety plan and crisis lines are above. If you might act on these thoughts, call 911 or your local emergency number now.
    """

    func ask(_ question: String) async -> AssistantAnswer {
        let parsed = DateRangeParser.parse(question, now: store.now(), calendar: store.calendar)
        let range = parsed?.range ?? .all
        if !SafetyScreen.matches(in: question).isEmpty {
            return AssistantAnswer(question: question, text: Self.supportText, citations: [], range: range, showSupport: true, model: nil)
        }
        do {
            var context = try gather(question: parsed?.remainder ?? question, range: range)
            if let model, !model.isOnDevice {
                // Therapy and meeting recordings never leave the phone.
                context.excerpts = context.excerpts.filter { $0.kind == .journal }
                for index in context.excerpts.indices { context.excerpts[index].id = "E\(index + 1)" }
            }
            if let model, !context.excerpts.isEmpty {
                do {
                    return try await answerWithModel(model, question: question, range: range, context: context)
                } catch {
                    var fallback = try offlineAnswer(question: question, range: range, context: context)
                    fallback.text += "\n\n(The \(model.name) could not answer, so this is the built-in summary.)"
                    return fallback
                }
            }
            return try offlineAnswer(question: question, range: range, context: context)
        } catch {
            return AssistantAnswer(question: question, text: "Something went wrong reading your journal: \(error.localizedDescription)",
                                   citations: [], range: range, showSupport: false, model: nil)
        }
    }

    // MARK: Retrieval

    struct Context {
        var excerpts: [Excerpt]
        var keywords: [String]
        var checkInCount: Int
        var averageMood: Double?
        var happiest: [HappyPeriod]
        var lowest: MoodPoint?
        var openCommitments: [Commitment]
        var entryCount: Int
    }

    static let questionWords: Set<String> = [
        "what", "when", "where", "who", "why", "how", "was", "were", "is", "are", "am", "did", "do", "does", "have", "has", "had",
        "i", "me", "my", "mine", "you", "the", "a", "an", "and", "or", "of", "to", "in", "on", "at", "for", "with", "about", "from",
        "most", "more", "much", "many", "any", "anything", "something", "time", "times", "tell", "show", "find", "say", "said",
        "talk", "talked", "mention", "mentioned", "feel", "felt", "feeling", "been", "it", "that", "this", "these", "those", "there",
        "can", "could", "would", "should", "will", "please", "ever", "usually", "often", "lately", "recently", "happiest", "happy",
        "best", "worst", "mood", "moods", "saddest", "low", "lowest", "good", "bad", "pattern", "patterns", "notice", "week", "weeks",
        "month", "months", "day", "days", "year", "journal", "entries", "entry", "notes", "note", "things", "thing", "made",
    ]

    func gather(question: String, range: DayRange) throws -> Context {
        let lower = question.lowercased()
        let keywords = lower.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
            .filter { $0.count > 2 && !Self.questionWords.contains($0) }
        let asksMood = ["happ", "best", "good", "mood", "joy", "great", "low", "sad", "worst", "hard", "feel", "why"]
            .contains { lower.contains($0) }
        let asksCommitments = ["commit", "promise", "said i would", "said i'd", "goal", "plan", "to do", "todo", "follow"]
            .contains { lower.contains($0) }

        var excerpts: [Excerpt] = []
        var seen = Set<String>()
        func add(_ entry: JournalEntry, text: String, start: Double?, mood: Double?) {
            let clean = text.replacingOccurrences(of: "«", with: "").replacingOccurrences(of: "»", with: "")
            guard !clean.isEmpty, excerpts.count < maxExcerpts, seen.insert(entry.id.uuidString + clean).inserted else { return }
            excerpts.append(Excerpt(id: "E\(excerpts.count + 1)", entryID: entry.id, day: entry.day, title: entry.title,
                                    text: String(clean.prefix(700)), segmentStart: start, mood: mood, kind: entry.kind))
        }
        func addSegment(of hit: SearchHit) throws {
            let segments = try store.segments(hit.entry.id)
            if let index = hit.segmentIndex, let segment = segments.first(where: { $0.index == index }) {
                add(hit.entry, text: segment.text, start: segment.start, mood: hit.mood)
            } else {
                add(hit.entry, text: hit.entry.summary ?? segments.first?.text ?? hit.entry.transcript, start: nil, mood: hit.mood)
            }
        }

        // Each keyword on its own (an entry rarely holds every word of a question), best matches first.
        var hits: [SearchHit] = []
        for keyword in keywords.prefix(6) {
            hits += try store.search(SearchQuery(text: keyword, range: range, limit: 8))
        }
        if keywords.count > 1 { hits = try store.search(SearchQuery(text: keywords.joined(separator: " "), range: range, limit: 8)) + hits }
        for hit in hits { try addSegment(of: hit) }

        let checkIns = try store.checkIns(in: range)
        let average = checkIns.isEmpty ? nil : Double(checkIns.map(\.score).reduce(0, +)) / Double(checkIns.count)
        let happiest = try store.happiestPeriods(in: range, by: .week, minimumCheckIns: 1, limit: 3)
        let lowest = try store.moodSeries(in: range, by: .week).filter { $0.average != nil }.min { $0.average! < $1.average! }

        if asksMood || hits.isEmpty {
            // The person's words from their best periods, and from their highest and lowest check-in days.
            for period in happiest {
                for quote in period.quotes {
                    if let entry = try store.entry(quote.entryID) { add(entry, text: quote.text, start: nil, mood: try store.mood(for: entry)) }
                }
            }
            let ranked = checkIns.sorted { $0.score == $1.score ? $0.at > $1.at : $0.score > $1.score }
            for checkIn in Array(ranked.prefix(3)) + Array(ranked.suffix(2)) {
                let entry = try checkIn.entryID.flatMap(store.entry) ?? store.entries(in: DayRange(from: checkIn.day, to: checkIn.day)).first
                guard let entry else { continue }
                if let note = checkIn.note { add(entry, text: note, start: nil, mood: Double(checkIn.score)) }
                add(entry, text: entry.summary ?? String(entry.transcript.prefix(400)), start: nil, mood: Double(checkIn.score))
            }
        }
        if excerpts.isEmpty {
            for entry in try store.entries(in: range).prefix(8) {
                add(entry, text: entry.summary ?? String(entry.transcript.prefix(400)), start: nil, mood: try store.mood(for: entry))
            }
        }
        let commitments = asksCommitments
            ? try store.commitments(status: .open).filter { range.contains($0.day) }
            : []
        for commitment in commitments.prefix(6) {
            if let entry = try store.entry(commitment.entryID) { add(entry, text: commitment.quote ?? commitment.text, start: nil, mood: nil) }
        }
        excerpts.sort { $0.day < $1.day }
        for index in excerpts.indices { excerpts[index].id = "E\(index + 1)" }
        return Context(excerpts: excerpts, keywords: keywords, checkInCount: checkIns.count, averageMood: average,
                       happiest: happiest, lowest: lowest, openCommitments: commitments,
                       entryCount: try store.entries(in: range).count)
    }

    // MARK: Answering

    func answerWithModel(_ model: LanguageModel, question: String, range: DayRange, context: Context) async throws -> AssistantAnswer {
        let raw = try await model.generateJSON(system: Self.system, prompt: Self.prompt(question: question, range: range, context: context),
                                               schema: Self.schema)
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end,
              let object = try JSONSerialization.jsonObject(with: Data(raw[start...end].utf8)) as? [String: Any],
              let answer = (object["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty else {
            throw EntryExtractor.ExtractionError.unreadable
        }
        var citations: [Citation] = []
        var dropped = 0
        for item in object["citations"] as? [[String: Any]] ?? [] {
            guard let id = item["excerpt_id"] as? String, let quote = (item["quote"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let excerpt = context.excerpts.first(where: { $0.id == id }), QuoteMatcher.contains(excerpt.text, quote) else {
                dropped += 1
                continue
            }
            if !citations.contains(where: { $0.excerpt.id == id && $0.quote == quote }) { citations.append(Citation(excerpt: excerpt, quote: quote)) }
        }
        let known = Set(context.excerpts.map(\.day) + context.happiest.flatMap { [$0.range.from, $0.range.to].compactMap { $0 } }
                        + [context.lowest?.range.from, context.lowest?.range.to, range.from, range.to].compactMap { $0 })
        let mentioned = Self.dates(in: answer)
        return AssistantAnswer(question: question, text: answer, citations: citations, range: range, showSupport: false,
                               model: model.name, unverifiedDates: mentioned.filter { !known.contains($0) }, droppedCitations: dropped)
    }

    static func prompt(question: String, range: DayRange, context: Context) -> String {
        var lines = ["Question: \(question)", "Date range: \(range.label)",
                     "Entries in range: \(context.entryCount). Mood check-ins: \(context.checkInCount)"
                        + (context.averageMood.map { String(format: ", average %.1f of 5", $0) } ?? "")]
        for period in context.happiest {
            var line = String(format: "Happier period %@: average %.1f (usual %.1f) from %d check-ins", period.range.label, period.average,
                              period.baseline, period.checkIns)
            if !period.topics.isEmpty { line += "; topics: " + period.topics.map(\.name).joined(separator: ", ") }
            if !period.people.isEmpty { line += "; people: " + period.people.map(\.name).joined(separator: ", ") }
            lines.append(line)
        }
        if let lowest = context.lowest, let average = lowest.average {
            lines.append(String(format: "Lowest period %@: average %.1f", lowest.range.label, average))
        }
        lines.append("\nExcerpts:")
        for excerpt in context.excerpts {
            let mood = excerpt.mood.map { String(format: " (mood %.1f)", $0) } ?? ""
            lines.append("[\(excerpt.id)] \(excerpt.day)\(mood) \"\(excerpt.title)\": \(excerpt.text)")
        }
        return lines.joined(separator: "\n")
    }

    /// The built-in answer used without a model: counts, best periods, and matching passages, all from the database.
    func offlineAnswer(question: String, range: DayRange, context: Context) throws -> AssistantAnswer {
        var parts: [String] = []
        let scope = range == .all ? "Across your journal" : "For \(range.label)"
        if context.entryCount == 0 {
            parts.append("\(scope) there are no entries yet.")
        } else {
            var line = "\(scope) you have \(context.entryCount) \(context.entryCount == 1 ? "entry" : "entries")"
            if let average = context.averageMood {
                line += String(format: " and %d mood check-in%@ averaging %.1f of 5.", context.checkInCount, context.checkInCount == 1 ? "" : "s", average)
            } else {
                line += " and no mood check-ins."
            }
            parts.append(line)
        }
        if let best = context.happiest.first {
            var line = String(format: "Your best stretch was %@ (%.1f, compared with %.1f usually)", best.range.label, best.average, best.baseline)
            let notable = best.topics.map(\.name) + best.people.map(\.name)
            if !notable.isEmpty { line += "; you often mentioned " + Self.list(Array(notable.prefix(4))) }
            parts.append(line + ".")
        }
        if !context.openCommitments.isEmpty {
            parts.append("Open commitments: " + context.openCommitments.prefix(5).map { "\"\($0.text)\" (\($0.day))" }.joined(separator: "; ") + ".")
        }
        let keywordHits = context.keywords.isEmpty ? [] : context.excerpts.filter { excerpt in
            context.keywords.contains { QuoteMatcher.normalize(excerpt.text).contains($0) }
        }
        if !context.keywords.isEmpty {
            parts.append(keywordHits.isEmpty
                         ? "I couldn't find \(Self.list(context.keywords.map { "\"\($0)\"" })) in this range."
                         : "Here's where you talked about \(Self.list(context.keywords.map { "\"\($0)\"" })):")
        }
        let cited = (keywordHits.isEmpty ? context.excerpts : keywordHits).suffix(6)
        let citations = cited.map { Citation(excerpt: $0, quote: Self.firstSentence($0.text)) }
        return AssistantAnswer(question: question, text: parts.joined(separator: " "), citations: Array(citations), range: range,
                               showSupport: false, model: nil)
    }

    static func firstSentence(_ text: String) -> String {
        let sentence = BasicExtractor.sentences(text).first ?? text
        return sentence.count > 220 ? String(sentence.prefix(217)) + "…" : sentence
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }

    static func dates(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "\\b\\d{4}-\\d{2}-\\d{2}\\b") else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
}
