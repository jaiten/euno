import Foundation
import NaturalLanguage

enum TextAnalysis {
    static func sentiment(_ text: String) -> Double? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let tagger = NLTagger(tagSchemes: [.sentimentScore])
        tagger.string = text
        return tagger.tag(at: text.startIndex, unit: .paragraph, scheme: .sentimentScore).0.flatMap { Double($0.rawValue) }
    }
    static func topics(_ text: String) -> [String] {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = text
        var counts: [String: Int] = [:]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                            options: [.omitPunctuation, .omitWhitespace]) { tag, range in
            if tag == .noun || tag == .personalName || tag == .placeName {
                let word = (tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue ?? String(text[range])).lowercased()
                if isUseful(word) { counts[word, default: 0] += 1 }
            }
            return true
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(6).map(\.key)
    }

    /// Vague nouns that say nothing about what a note is about ("something", "bit", "air").
    static let vague: Set<String> = [
        "something", "anything", "everything", "nothing", "thing", "things", "stuff", "bit", "lot", "kind", "sort", "way",
        "time", "times", "day", "days", "today", "tomorrow", "yesterday", "tonight", "morning", "night", "week", "moment",
        "air", "part", "point", "fact", "case", "end", "side", "place", "one", "ones", "people", "person", "guy", "yeah",
        "okay", "minute", "minutes", "second", "hour", "hours", "year", "years", "number", "question", "idea", "reason",
        "sense", "feeling", "feelings", "mind", "head", "deal", "situation", "start", "rest", "level", "type", "lots",
    ]

    /// Whether a word is worth showing as a topic.
    static func isUseful(_ topic: String) -> Bool {
        let word = topic.lowercased().trimmingCharacters(in: .whitespaces)
        return word.count > 2 && !vague.contains(word)
    }
}

