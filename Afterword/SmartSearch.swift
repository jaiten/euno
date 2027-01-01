import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Searching with a question ("how was I feeling about work in October"): works out the time and the topic,
/// gathers the notes that fit, adds up how they felt, and asks Afterword AI for a short recap of only those notes.
enum SmartSearch {
    struct Question: Equatable {
        var range: DateInterval?
        /// "October 2026", "last week": how the time was read, to show back.
        var rangeLabel: String?
        /// What it's about, with a few everyday related words ("work" also finds "boss", "meeting").
        var topics: [[String]]
    }

    struct Result {
        var question: Question
        /// Oldest first, the order things happened.
        var notes: [VoiceNote]
        /// How they felt across all of them, biggest first.
        var mix: [FeelingShare]
    }

    private static let questionWords: Set<String> = ["how", "what", "when", "why", "was", "were", "did", "do", "does", "am",
                                                       "have", "has", "who", "which", "show", "tell", "summarize", "summarise"]

    /// A question rather than a few words to find: a question mark, a question word first, or a longer phrase.
    static func isQuestion(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        guard words.count >= 3 else { return false }
        return text.hasSuffix("?") || questionWords.contains(words[0]) || words.count >= 6
    }

    private static let months: [(names: [String], number: Int)] = [
        (["january", "jan"], 1), (["february", "feb"], 2), (["march", "mar"], 3), (["april", "apr"], 4), (["may"], 5),
        (["june", "jun"], 6), (["july", "jul"], 7), (["august", "aug"], 8), (["september", "sept", "sep"], 9),
        (["october", "oct"], 10), (["november", "nov"], 11), (["december", "dec"], 12)]

    private static let filler: Set<String> = [
        "how", "what", "when", "why", "was", "were", "did", "do", "does", "am", "i", "i'm", "im", "me", "my", "myself", "you", "your",
        "feel", "feeling", "feelings", "felt", "feels", "mood", "moods", "about", "around", "in", "on", "at", "the", "a", "an", "of",
        "to", "with", "for", "during", "over", "and", "or", "it", "is", "be", "been", "have", "has", "had", "this", "that", "last",
        "past", "week", "weeks", "month", "months", "year", "years", "today", "yesterday", "recently", "lately", "these", "days",
        "show", "tell", "summarize", "summarise", "who", "which", "things", "thing", "going", "go", "went", "like", "generally",
        "overall", "really", "much", "any", "anything", "ago", "since", "from", "so", "far", "early", "late", "mid", "middle",
        "start", "end", "whole", "all", "time", "times", "talk", "talked", "talking", "say", "said", "think", "thought", "thinking"]

    /// Everyday words that belong with a topic, so a question finds notes that never use its exact word.
    private static let related: [String: [String]] = [
        "work": ["job", "boss", "manager", "coworker", "colleague", "office", "meeting", "shift", "project", "client", "presentation"],
        "job": ["work", "boss", "manager", "coworker", "office", "interview"],
        "family": ["mom", "dad", "mum", "mother", "father", "sister", "brother", "parents", "grandma", "grandpa"],
        "school": ["class", "exam", "study", "studying", "homework", "teacher", "lecture", "university", "college"],
        "money": ["pay", "paid", "rent", "bills", "budget", "spend", "spent", "salary", "savings"],
        "sleep": ["tired", "bed", "insomnia", "nap", "rest", "exhausted"],
        "health": ["sick", "doctor", "gym", "workout", "pain", "ill"],
        "friends": ["friend", "hang", "hung"],
        "relationship": ["partner", "girlfriend", "boyfriend", "wife", "husband", "dating", "date"],
    ]

    static func parse(_ query: String, now: Date = Date(), calendar: Calendar = .weeks) -> Question {
        let text = query.lowercased()
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        var range: DateInterval?, label: String?
        let year = words.compactMap(Int.init).first { (1990...2100).contains($0) }
        let thisYear = calendar.component(.year, from: now)

        func interval(_ unit: Calendar.Component, containing date: Date) -> DateInterval? { calendar.dateInterval(of: unit, for: date) }

        // "May" is also a verb, so it only counts as the month after "in" or before a year.
        let saysMay = text.contains("in may") || words.indices.contains { words[$0] == "may" && $0 + 1 < words.count && Int(words[$0 + 1]) != nil }
        // Every month named, with its year: the one right after it, or else the most recent (October asked in March is last October).
        let named: [DateInterval] = words.indices.compactMap { i in
            guard let month = months.first(where: { $0.names.contains(words[i]) }), month.number != 5 || saysMay else { return nil }
            let own = i + 1 < words.count ? Int(words[i + 1]).flatMap { (1990...2100).contains($0) ? $0 : nil } : nil
            var y = own ?? year ?? thisYear
            if own == nil, year == nil, month.number > calendar.component(.month, from: now) { y -= 1 }
            return calendar.date(from: DateComponents(year: y, month: month.number, day: 1)).flatMap { interval(.month, containing: $0) }
        }
        if let first = named.min(by: { $0.start < $1.start }), let last = named.max(by: { $0.start < $1.start }) {
            // "October to December" is all three.
            range = DateInterval(start: first.start, end: last.end)
            label = first.start.formatted(.dateTime.month(.wide).year())
            if last != first { label! += " to " + last.start.formatted(.dateTime.month(.wide).year()) }
        } else if text.contains("last week") || text.contains("past week") {
            if let ago = calendar.date(byAdding: .weekOfYear, value: -1, to: now) { range = interval(.weekOfYear, containing: ago); label = "last week" }
        } else if text.contains("this week") {
            range = interval(.weekOfYear, containing: now); label = "this week"
        } else if text.contains("last month") || text.contains("past month") {
            if let ago = calendar.date(byAdding: .month, value: -1, to: now) { range = interval(.month, containing: ago); label = "last month" }
        } else if text.contains("this month") {
            range = interval(.month, containing: now); label = "this month"
        } else if text.contains("yesterday") {
            if let ago = calendar.date(byAdding: .day, value: -1, to: now) { range = interval(.day, containing: ago); label = "yesterday" }
        } else if text.contains("today") {
            range = interval(.day, containing: now); label = "today"
        } else if text.contains("last year") {
            if let ago = calendar.date(byAdding: .year, value: -1, to: now) { range = interval(.year, containing: ago); label = "last year" }
        } else if text.contains("this year") {
            range = interval(.year, containing: now); label = "this year"
        } else if let year, let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) {
            range = interval(.year, containing: first); label = String(year)
        } else if text.contains("recently") || text.contains("lately") || text.contains("these days") {
            if let start = calendar.date(byAdding: .day, value: -30, to: now) { range = DateInterval(start: start, end: now); label = "the last 30 days" }
        }

        let monthWords = Set(months.flatMap(\.names))
        let topics = words.filter { word in
            !filler.contains(word) && !monthWords.contains(word) && Int(word) == nil && word.count > 1
        }.map { word in [word] + (related[word] ?? []) }
        return Question(range: range, rangeLabel: label, topics: topics)
    }

    /// The notes that answer the question: in its time, and about every topic it names.
    static func find(_ query: String, in notes: [VoiceNote], now: Date = Date()) -> Result {
        let question = parse(query, now: now)
        let found = notes.filter { note in
            if let range = question.range, !range.contains(note.recordedAt) { return false }
            guard !question.topics.isEmpty else { return note.insight != nil || note.hasWords }
            let haystack = searchable(note)
            return question.topics.allSatisfy { group in group.contains { haystack.contains($0) } }
        }.sorted { $0.recordedAt < $1.recordedAt }
        return Result(question: question, notes: found, mix: combinedMix(found))
    }

    /// The question as you'd write it: a capital at the start and a question mark at the end.
    static func asked(_ query: String) -> String {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last else { return text }
        var first = (text.prefix(1).uppercased() + text.dropFirst())
            .replacingOccurrences(of: #"\bi\b"#, with: "I", options: .regularExpression)
        for month in months.map({ $0.names[0] }) {
            // "May" and "march" are also verbs, so those only count after a word like "in".
            let verb = month == "may" || month == "march"
            first = first.replacingOccurrences(of: (verb ? "\\b(in|last|since) " : "\\b()") + month + "\\b",
                                               with: (verb ? "$1 " : "") + month.capitalized, options: .regularExpression)
        }
        let starter = text.lowercased().split(separator: " ").first.map(String.init) ?? ""
        return questionWords.contains(starter) && !["show", "tell", "summarize", "summarise"].contains(starter) && !".?!".contains(last) ? first + "?" : first
    }

    /// The line in a note that answers the question: your own words where the topic comes up, or what the AI took from it.
    static func evidence(in note: VoiceNote, for question: Question) -> NoteSearch.Hit? {
        guard !question.topics.isEmpty else { return nil }
        // The word you asked about first, then its everyday relatives.
        for terms in [question.topics.map { $0[0] }, question.topics.flatMap { $0 }] {
            if let hit = NoteSearch.hit(for: note, terms: terms), !hit.highlights.isEmpty { return hit }
        }
        return nil
    }

    /// The AI sometimes notes what *didn't* come up ("You didn't mention work"). That isn't about work.
    static func withoutAbsences(_ text: String) -> String {
        let absent = #"\b(did not|didn['’]t|do not|don['’]t|does not|doesn['’]t|never|no|not|without)\s+(\w+\s+){0,2}(mention\w*|come up|came up|talk\w* about|bring up|brought up|refer\w*|say anything about|said about)\b"#
        guard text.range(of: absent, options: [.regularExpression, .caseInsensitive]) != nil else { return text }
        var kept: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence, sentence.range(of: absent, options: [.regularExpression, .caseInsensitive]) == nil { kept.append(sentence) }
        }
        return kept.joined()
    }

    private static func searchable(_ note: VoiceNote) -> String {
        var parts = [note.title, note.transcript, note.topics.joined(separator: " "), note.reflection]
        if let insight = note.insight {
            let read = [insight.summary] + (insight.keyPoints ?? []) + (insight.threads ?? []).flatMap { [$0.topic] + ($0.points ?? []) }
            parts += read.map(withoutAbsences)
            parts += [insight.feelings.joined(separator: " "),
                      (insight.people ?? []).map { "\($0.name) \($0.relation ?? "")" }.joined(separator: " ")]
        }
        return parts.joined(separator: " ").lowercased()
    }

    /// Every note's feelings added up, each note counting once; the five biggest, as shares of everything felt.
    static func combinedMix(_ notes: [VoiceNote]) -> [FeelingShare] {
        var totals: [String: Double] = [:]
        for note in notes { for part in note.insight?.mix ?? [] { totals[part.feeling, default: 0] += part.share } }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        let top = totals.sorted { $0.value > $1.value }.prefix(5)
        return top.map { FeelingShare(feeling: $0.key, share: $0.value / sum) }
    }

    static let recapSystem = """
        You are Afterword, a thoughtful mirror inside a private voice journal. The person asked a question about \
        their own notes. Answer it in 2 to 4 plain sentences, at most 70 words, speaking to them as "you", using \
        only the notes given: how they felt, what kept coming up, and any change over the time, saying roughly when \
        in words that fit the time asked about ("on Tuesday", "early in October", "by the spring"). Write normal \
        sentences with capital letters. Don't advise, cheer or ask questions. Never invent anything. If there are only one or \
        two notes, say the picture is thin. Plain text only.
        """

    /// A short answer drawn only from the matching notes, or nil without an AI.
    static func recap(_ query: String, result: Result, cloud: CloudAI.Configuration?? = .none, session: URLSession = .shared) async -> String? {
        guard !result.notes.isEmpty else { return nil }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        let lines = result.notes.suffix(60).map { note -> String in
            let day = note.recordedAt.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
            let feelings = (note.insight?.mix ?? []).map { "\($0.feeling) \(Int(($0.share * 100).rounded()))%" }.joined(separator: ", ")
            let gist = note.insight?.isDeep == true ? note.insight!.summary : String(note.transcript.prefix(400))
            let points = (note.insight?.keyPoints ?? []).prefix(3).joined(separator: "; ")
            return "- \(day) [\(feelings.isEmpty ? "feelings unknown" : feelings)]: \(gist)" + (points.isEmpty ? "" : " Points: \(points)")
        }
        var user = "Today is \(Date().formatted(.dateTime.weekday(.wide).month(.wide).day().year())).\nMy question: \(query)\n"
        if let label = result.question.rangeLabel { user += "Time asked about: \(label)\n" }
        user += "\nMy matching notes, oldest first:\n" + lines.joined(separator: "\n")
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true || cloud == nil,
           let reply = try? await LanguageModelSession(instructions: recapSystem).respond(to: String(user.prefix(9_000))).content {
            return tidy(reply)
        }
        #endif
        guard let cloud,
              let reply = try? await CloudAI(configuration: cloud, session: session).chat(system: recapSystem, user: user, json: false, maxTokens: 1_500)
        else { return nil }
        return tidy(reply)
    }

    /// Capital letters at the start of each sentence, whatever the model sent.
    static func tidy(_ text: String) -> String {
        var result = "", capitalize = true
        for char in text.trimmingCharacters(in: .whitespacesAndNewlines) {
            if capitalize, char.isLetter { result += char.uppercased(); capitalize = false; continue }
            result.append(char)
            if ".!?".contains(char) { capitalize = true } else if !char.isWhitespace { capitalize = false }
        }
        return result
    }
}
