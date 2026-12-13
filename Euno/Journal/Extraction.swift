import Foundation

/// A text model the journal can use for extraction and the assistant.
protocol LanguageModel: AnyObject {
    /// Shown in the UI and stored with results, e.g. "Apple on-device model".
    var name: String { get }
    /// True when nothing leaves the phone.
    var isOnDevice: Bool { get }
    /// Rough input budget; longer transcripts are split into chunks and the results merged.
    var maxInputWords: Int { get }
    /// Returns the model's text, which should be a single JSON object matching `schema`.
    func generateJSON(system: String, prompt: String, schema: [String: Any]) async throws -> String
}

/// Topics, people, events, emotions and commitments found in one transcript. No mood score:
/// the person's 1–5 check-in is the mood signal.
struct EntryExtraction: Equatable {
    struct PersonMention: Equatable { var name: String; var relationship: String?; var mentions: Int; var quote: String? }
    struct CommitmentDraft: Equatable { var text: String; var dueOn: String?; var quote: String? }

    var summary: String?
    var topics: [String] = []
    var people: [PersonMention] = []
    var events: [EntryEvent] = []
    var emotions: [EntryEmotion] = []
    var commitments: [CommitmentDraft] = []
}

enum EntryExtractor {
    static let system = """
    You catalog one private voice-journal transcript for its author. Return only facts the transcript states.
    Rules:
    - Every quote must be copied exactly from the transcript (a short phrase or sentence), never paraphrased.
    - people: real people the speaker mentions by name (not "my boss" without a name). Use the spelling from the
      known-people list when it is clearly the same person.
    - emotions: feelings the speaker expresses about themselves, with intensity 1 (slight) to 5 (very strong).
      Do not infer feelings that are not expressed, and do not give an overall mood score.
    - commitments: things the speaker says they will do. due is YYYY-MM-DD only when a date can be worked out
      from the entry date, otherwise null.
    - events: things that happened or are planned, with date YYYY-MM-DD when it can be worked out, otherwise null.
    - topics: up to 6 short lowercase noun phrases.
    - summary: one or two plain sentences in the second person ("You talked about…").
    Do not diagnose, judge or give advice.
    """

    static let schema: [String: Any] = {
        func object(_ properties: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": Array(properties.keys).sorted(), "additionalProperties": false]
        }
        let string: [String: Any] = ["type": "string"]
        let nullableString: [String: Any] = ["anyOf": [["type": "string"], ["type": "null"]]]
        func list(_ item: [String: Any]) -> [String: Any] { ["type": "array", "items": item] }
        return object([
            "summary": string,
            "topics": list(string),
            "people": list(object(["name": string, "relationship": nullableString, "quote": string])),
            "events": list(object(["description": string, "date": nullableString, "quote": string])),
            "emotions": list(object(["emotion": string, "intensity": ["type": "integer"], "quote": string])),
            "commitments": list(object(["text": string, "due": nullableString, "quote": string])),
        ])
    }()

    /// Extracts with `model`, or with the built-in rules when `model` is nil. Long transcripts are chunked.
    static func extract(transcript: String, day: String, knownPeople: [String], model: LanguageModel?,
                        topicHint: ((String) -> [String])? = nil) async throws -> EntryExtraction {
        guard let model else {
            return validate(BasicExtractor.extract(transcript, day: day, knownPeople: knownPeople, topics: topicHint),
                            transcript: transcript, knownPeople: knownPeople)
        }
        var merged = EntryExtraction()
        var summaries: [String] = []
        for chunk in chunks(transcript, maxWords: max(200, model.maxInputWords)) {
            let prompt = """
            Entry date: \(day)
            Known people: \(knownPeople.isEmpty ? "none yet" : knownPeople.prefix(60).joined(separator: ", "))

            Transcript:
            \"\"\"
            \(chunk)
            \"\"\"
            """
            let raw = try await model.generateJSON(system: system, prompt: prompt, schema: schema)
            let part = validate(try parse(raw), transcript: transcript, knownPeople: knownPeople)
            if let summary = part.summary { summaries.append(summary) }
            merged.topics += part.topics
            merged.people += part.people
            merged.events += part.events
            merged.emotions += part.emotions
            merged.commitments += part.commitments
        }
        merged.summary = summaries.isEmpty ? nil : summaries.joined(separator: " ")
        return validate(merged, transcript: transcript, knownPeople: knownPeople)
    }

    /// Splits on sentence boundaries into chunks of about `maxWords` words.
    static func chunks(_ text: String, maxWords: Int) -> [String] {
        var result: [String] = [], current: [String] = [], count = 0
        for sentence in BasicExtractor.sentences(text) {
            let words = sentence.split(whereSeparator: \.isWhitespace).count
            if count + words > maxWords, !current.isEmpty {
                result.append(current.joined(separator: " ")); current = []; count = 0
            }
            current.append(sentence); count += words
        }
        if !current.isEmpty { result.append(current.joined(separator: " ")) }
        return result.isEmpty ? [text] : result
    }

    /// Parses the model's JSON, tolerating code fences or text around the object.
    static func parse(_ raw: String) throws -> EntryExtraction {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end,
              let object = try JSONSerialization.jsonObject(with: Data(raw[start...end].utf8)) as? [String: Any] else {
            throw ExtractionError.unreadable
        }
        func items(_ key: String) -> [[String: Any]] { object[key] as? [[String: Any]] ?? [] }
        func text(_ item: [String: Any], _ key: String) -> String? {
            (item[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        return EntryExtraction(
            summary: (object["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            topics: (object["topics"] as? [Any] ?? []).compactMap { $0 as? String },
            people: items("people").compactMap { item in
                text(item, "name").map { .init(name: $0, relationship: text(item, "relationship"), mentions: 1, quote: text(item, "quote")) } },
            events: items("events").compactMap { item in
                text(item, "description").map { EntryEvent(description: $0, occurredOn: text(item, "date"), quote: text(item, "quote")) } },
            emotions: items("emotions").compactMap { item in
                text(item, "emotion").map { EntryEmotion(emotion: $0, intensity: (item["intensity"] as? NSNumber)?.intValue ?? 3,
                                                         quote: text(item, "quote")) } },
            commitments: items("commitments").compactMap { item in
                text(item, "text").map { .init(text: $0, dueOn: text(item, "due"), quote: text(item, "quote")) } })
    }

    /// Keeps only what the transcript supports: quotes must appear in it, people must be named in it,
    /// intensities are clamped, dates must be real days, duplicates are merged.
    static func validate(_ raw: EntryExtraction, transcript: String, knownPeople: [String]) -> EntryExtraction {
        func verified(_ quote: String?) -> String? {
            guard let quote, QuoteMatcher.contains(transcript, quote) else { return nil }
            return quote
        }
        func validDay(_ day: String?) -> String? {
            guard let day, day.count == 10, DayKey.date(day) != nil, DayKey.string(DayKey.date(day)!) == day else { return nil }
            return day
        }
        var result = EntryExtraction()
        if let summary = raw.summary { result.summary = String(summary.prefix(600)) }

        var seenTopics = Set<String>()
        result.topics = raw.topics.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
            .filter { !$0.isEmpty && $0.count <= 40 && seenTopics.insert($0).inserted }
        result.topics = Array(result.topics.prefix(8))

        var people: [String: EntryExtraction.PersonMention] = [:]
        for mention in raw.people {
            let name = mention.name.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            let count = TextCorrection.count(in: transcript, of: name)
            guard count > 0, name.count <= 60 else { continue } // a name that is not in the text is not kept
            let canonical = knownPeople.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
            let key = canonical.lowercased()
            if var existing = people[key] {
                existing.relationship = existing.relationship ?? mention.relationship
                people[key] = existing
            } else {
                people[key] = .init(name: canonical, relationship: mention.relationship?.lowercased(), mentions: count,
                                    quote: verified(mention.quote))
            }
        }
        result.people = people.values.sorted { $0.mentions == $1.mentions ? $0.name < $1.name : $0.mentions > $1.mentions }

        var seenEvents = Set<String>()
        result.events = raw.events.compactMap { event in
            guard let quote = verified(event.quote), seenEvents.insert(event.description.lowercased()).inserted else { return nil }
            return EntryEvent(description: String(event.description.prefix(200)), occurredOn: validDay(event.occurredOn), quote: quote)
        }
        var seenEmotions = Set<String>()
        result.emotions = raw.emotions.compactMap { emotion in
            let name = emotion.emotion.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, let quote = verified(emotion.quote), seenEmotions.insert(name + "|" + quote.lowercased()).inserted else { return nil }
            return EntryEmotion(emotion: name, intensity: min(5, max(1, emotion.intensity)), quote: quote)
        }
        var seenCommitments = Set<String>()
        result.commitments = raw.commitments.compactMap { commitment in
            guard let quote = verified(commitment.quote), seenCommitments.insert(commitment.text.lowercased()).inserted else { return nil }
            return .init(text: String(commitment.text.prefix(200)), dueOn: validDay(commitment.dueOn), quote: quote)
        }
        return result
    }

    enum ExtractionError: LocalizedError {
        case unreadable
        var errorDescription: String? { "The model's answer could not be read. Try again or use basic extraction." }
    }
}

/// Matches quotes against transcripts while ignoring case, curly quotes, punctuation and spacing differences.
enum QuoteMatcher {
    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "'" ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    static func contains(_ text: String, _ quote: String) -> Bool {
        let q = normalize(quote)
        return q.count >= 3 && normalize(text).contains(q)
    }
}

/// Rule-based extraction that needs no model and no network. Conservative by design.
enum BasicExtractor {
    static func sentences(_ text: String) -> [String] {
        var result: [String] = [], current = ""
        for character in text {
            current.append(character)
            if ".!?".contains(character) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { result.append(rest) }
        return result
    }

    static let emotionWords: [String: String] = [
        "happy": "happy", "joy": "joyful", "joyful": "joyful", "excited": "excited", "grateful": "grateful", "thankful": "grateful",
        "proud": "proud", "calm": "calm", "peaceful": "calm", "relieved": "relieved", "hopeful": "hopeful", "content": "content",
        "loved": "loved", "sad": "sad", "down": "down", "anxious": "anxious", "worried": "worried", "nervous": "nervous",
        "stressed": "stressed", "angry": "angry", "frustrated": "frustrated", "annoyed": "frustrated", "lonely": "lonely",
        "tired": "tired", "exhausted": "exhausted", "overwhelmed": "overwhelmed", "scared": "scared", "afraid": "scared",
        "guilty": "guilty", "ashamed": "ashamed", "confused": "confused", "disappointed": "disappointed",
    ]
    static let intensifiers = ["really", "so", "very", "super", "extremely", "incredibly", "deeply"]
    static let commitmentPattern = try! NSRegularExpression(
        pattern: "\\bI(?:'ll| will| am going to|'m going to| need to| have to| must| promise to| plan to| want to start)\\b",
        options: [.caseInsensitive])
    static let eventCues = ["today", "yesterday", "tonight", "this morning", "last night", "this weekend", "last week",
                            "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "tomorrow", "next week"]
    static let notNames: Set<String> = [
        "I", "I'm", "I'll", "I've", "I'd", "The", "A", "And", "But", "So", "Then", "Today", "Yesterday", "Tomorrow", "We", "He",
        "She", "They", "It", "My", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "January",
        "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December", "Mom",
        "Mum", "Dad", "God", "OK", "Okay", "Oh", "Um", "Uh", "Also", "Just", "Maybe", "When", "What", "Why", "How", "That", "This",
    ]
    static let stopwords: Set<String> = [
        "about", "after", "again", "also", "really", "because", "before", "being", "could", "didn't", "doing", "don't", "going",
        "just", "like", "little", "maybe", "much", "need", "only", "other", "really", "should", "something", "still", "that's",
        "their", "there", "these", "they", "thing", "things", "think", "this", "today", "very", "want", "were", "what", "when",
        "which", "while", "with", "would", "yeah", "your", "have", "been", "feel", "felt", "know", "kind", "sort", "pretty",
        "even", "into", "from", "then", "than", "them", "those", "some", "more", "most", "will", "said", "says", "make", "made",
        "good", "time", "today's", "tomorrow", "yesterday", "it's", "i'm", "i've", "i'll",
    ]

    static let gerundStopwords: Set<String> = ["feeling", "thinking", "nothing", "everything", "anything", "something", "morning",
                                               "evening", "talking", "getting", "looking", "wanting", "trying", "saying", "telling",
                                               "keeping", "starting", "finishing", "happening", "becoming", "bringing"]

    static func extract(_ transcript: String, day: String, knownPeople: [String], topics: ((String) -> [String])?) -> EntryExtraction {
        var result = EntryExtraction()
        let all = sentences(transcript)
        if let first = all.first { result.summary = "You talked about: " + String(first.prefix(200)) }

        for sentence in all {
            let lower = sentence.lowercased()
            let words = lower.split { !$0.isLetter && $0 != "'" }.map(String.init)
            for (index, word) in words.enumerated() {
                guard let emotion = emotionWords[word] else { continue }
                if index > 0, ["not", "never", "n't"].contains(where: { words[index - 1].hasSuffix($0) }) { continue }
                let intense = index > 0 && intensifiers.contains(words[index - 1])
                result.emotions.append(EntryEmotion(emotion: emotion, intensity: intense ? 4 : 3, quote: sentence))
            }
            let range = NSRange(location: 0, length: (sentence as NSString).length)
            if commitmentPattern.firstMatch(in: sentence, range: range) != nil {
                result.commitments.append(.init(text: sentence, dueOn: nil, quote: sentence))
            }
            if eventCues.contains(where: { lower.contains($0) }) {
                result.events.append(EntryEvent(description: String(sentence.prefix(160)), occurredOn: nil, quote: sentence))
            }
        }

        // People: known names and aliases first, then capitalised words that follow a social cue.
        var names = knownPeople.filter { TextCorrection.count(in: transcript, of: $0) > 0 }
        let cue = try! NSRegularExpression(pattern: "\\b(?:with|and|told|called|texted|met|saw|visited|asked|to|from|friend|sister|brother|partner|boss)\\s+([A-Z][a-z]{2,})\\b")
        let ns = transcript as NSString
        for match in cue.matches(in: transcript, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range(at: 1))
            if !notNames.contains(name), !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { names.append(name) }
        }
        result.people = names.map { .init(name: $0, relationship: nil, mentions: TextCorrection.count(in: transcript, of: $0), quote: nil) }

        if let topics {
            result.topics = topics(transcript)
        } else {
            var counts: [String: Int] = [:]
            for word in transcript.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
            where word.count >= 4 && !stopwords.contains(word) && emotionWords[word] == nil
                && !names.contains(where: { $0.lowercased() == word }) {
                counts[word, default: 0] += 1
            }
            // Repeated words, plus activities ("climbing", "painting") even when mentioned once.
            result.topics = counts.filter { $0.value >= 2 || ($0.key.hasSuffix("ing") && $0.key.count >= 7 && !gerundStopwords.contains($0.key)) }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(5).map(\.key)
        }
        return result
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
