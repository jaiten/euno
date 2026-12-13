import Foundation

/// Fuzzy name matching for "Did you mean …?" suggestions and the correction picker.
enum NameMatcher {
    /// 0…1 similarity combining edit distance, a phonetic key and prefix agreement.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = normalize(a), y = normalize(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        if x == y { return 1 }
        let distance = levenshtein(x, y)
        var score = 1 - Double(distance) / Double(max(x.count, y.count))
        if soundex(x) == soundex(y) { score = max(score, 0.8) }
        if x.hasPrefix(y) || y.hasPrefix(x) { score = max(score, 0.75) }
        return score
    }

    /// Existing people ranked by similarity to `name` (best first), above `threshold`.
    static func candidates(for name: String, among people: [Person], threshold: Double = 0.5, limit: Int = 5) -> [Person] {
        let key = normalize(name)
        let scored: [(person: Person, score: Double)] = people.compactMap { person in
            guard normalize(person.name) != key else { return nil }
            let score = similarity(name, person.name)
            return score >= threshold ? (person, score) : nil
        }
        let ranked = scored.sorted { a, b in a.score == b.score ? a.person.mentions > b.person.mentions : a.score > b.score }
        return ranked.prefix(limit).map { $0.person }
    }

    /// A likely intended person for a rarely mentioned name that is close to a more established one.
    static func suggestion(for person: Person, among people: [Person]) -> Person? {
        guard person.mentions <= 2 else { return nil }
        return people.filter { $0.id != person.id && $0.mentions > person.mentions && similarity(person.name, $0.name) >= 0.75 }
            .max { $0.mentions < $1.mentions }
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces)
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }

    static func soundex(_ s: String) -> String {
        let letters = Array(s.lowercased().filter { $0.isLetter && $0.isASCII })
        guard let first = letters.first else { return "" }
        func code(_ c: Character) -> Character? {
            switch c {
            case "b", "f", "p", "v": "1"
            case "c", "g", "j", "k", "q", "s", "x", "z": "2"
            case "d", "t": "3"
            case "l": "4"
            case "m", "n": "5"
            case "r": "6"
            default: nil
            }
        }
        var result = String(first).uppercased()
        var last = code(first)
        for c in letters.dropFirst() {
            let digit = code(c)
            if let digit, digit != last { result.append(digit) }
            if c != "h" && c != "w" { last = digit }
            if result.count == 4 { break }
        }
        return result.padding(toLength: 4, withPad: "0", startingAt: 0)
    }
}

/// Whole-word, case-insensitive replacement used by corrections.
enum TextCorrection {
    /// Replaces every whole-word occurrence of `wrong` (a word or phrase). For words, a capitalised or all-caps
    /// match keeps that case; names always use `right` exactly as typed.
    static func replace(in text: String, wrong: String, right: String, preserveCase: Bool) -> (text: String, count: Int) {
        let trimmed = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = pattern(for: trimmed) else { return (text, 0) }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (text, 0) }
        var result = text
        for match in matches.reversed() {
            let found = ns.substring(with: match.range)
            var replacement = right
            if preserveCase, found.count > 1, found == found.uppercased(), found != found.lowercased() {
                replacement = right.uppercased()
            } else if preserveCase, let f = found.first, f.isUppercase, let r = right.first, r.isLowercase {
                replacement = r.uppercased() + right.dropFirst()
            }
            result = (result as NSString).replacingCharacters(in: match.range, with: replacement)
        }
        return (result, matches.count)
    }

    static func count(in text: String, of wrong: String) -> Int {
        guard let regex = pattern(for: wrong.trimmingCharacters(in: .whitespacesAndNewlines)) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func pattern(for phrase: String) -> NSRegularExpression? {
        guard !phrase.isEmpty else { return nil }
        // Words separated by any run of whitespace; no letter or digit directly before or after.
        let body = phrase.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s+")
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])\(body)(?![\\p{L}\\p{N}])", options: [.caseInsensitive])
    }
}

/// On-device screen for language about suicide or self-harm. A simple phrase match: it will miss things
/// and can over-trigger, so the response is always a gentle support card, never a judgement.
enum SafetyScreen {
    static let phrases = [
        "kill myself", "killing myself", "end my life", "ending my life", "take my own life", "suicide", "suicidal",
        "hurt myself", "hurting myself", "harm myself", "self-harm", "self harm", "cut myself", "cutting myself",
        "don't want to be alive", "dont want to be alive", "do not want to be alive", "don't want to live", "want to die",
        "wish i was dead", "wish i were dead", "better off dead", "better off without me", "no reason to live",
        "can't go on", "cant go on", "overdose",
    ]

    static func matches(in text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: "’", with: "'")
        return phrases.filter { lowered.contains($0) }
    }

    static let crisisLines = [
        "Call or text 988 (Suicide Crisis Helpline in Canada, Suicide & Crisis Lifeline in the US), any time.",
        "If you might act on these thoughts or are in danger, call 911 or your local emergency number now.",
    ]
}

/// The person's own plan, written when they are feeling okay, shown when they may not be.
struct SafetyPlan: Codable, Equatable {
    var warningSigns = ""
    var copingSteps = ""
    var peopleToContact = ""
    var professionals = ""
    var safePlaces = ""
    var crisisLine = "988 (call or text, Canada & US)"

    var isEmpty: Bool { [warningSigns, copingSteps, peopleToContact, professionals, safePlaces].allSatisfy { $0.isEmpty } }
}
