import Foundation

/// The kinds of relationship People can be filtered by, worked out from the words used for someone ("best friend", "mother-in-law").
enum RelationGroup: String, CaseIterable, Identifiable {
    case family = "Family", partner = "Partner", friends = "Friends", work = "Work", school = "School", other = "Other", notSet = "Not set"
    var id: String { rawValue }

    private static let words: [(RelationGroup, Set<String>)] = [
        (.partner, ["partner", "girlfriend", "boyfriend", "wife", "husband", "spouse", "fiance", "fiancee", "fiancé", "fiancée", "ex", "crush", "date", "situationship"]),
        (.family, ["mom", "mum", "mother", "mama", "mommy", "mummy", "ma", "dad", "father", "papa", "daddy", "pa", "parent", "sister", "brother", "sibling",
                   "twin", "son", "daughter", "kid", "children", "child", "baby", "cousin", "aunt", "auntie", "aunty", "uncle", "niece", "nephew", "grandma",
                   "grandmother", "nana", "gran", "granny", "grandpa", "grandfather", "grandad", "granddad", "grandparent", "grandson", "granddaughter",
                   "grandchild", "grandchildren", "family", "relative", "stepmom", "stepmum", "stepmother", "stepdad", "stepfather", "stepsister",
                   "stepbrother", "stepson", "stepdaughter", "godmother", "godfather", "law", "nani", "nana", "dadi", "dada", "bua", "chacha", "masi"]),
        (.friends, ["friend", "bestie", "buddy", "pal", "mate", "roommate", "housemate", "flatmate"]),
        (.work, ["manager", "boss", "coworker", "colleague", "teammate", "client", "customer", "employee", "employer", "recruiter", "ceo", "cto", "founder",
                 "cofounder", "supervisor", "intern", "investor", "work", "lead", "director", "hr", "interviewer", "contractor"]),
        (.school, ["teacher", "professor", "prof", "classmate", "tutor", "student", "principal", "lecturer", "ta", "school", "supervisor"]),
    ]

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "co-", with: "co").split { !$0.isLetter }.map(String.init)
    }

    /// The kind a phrase names, or nil when none of its words say.
    static func kind(of phrase: String) -> RelationGroup? {
        let phrase = phrase.lowercased().replacingOccurrences(of: "’", with: "'")
        // "Friend's mom" isn't your family, but "partner's mom" is.
        if let owner = phrase.range(of: "'s ") {
            let head = kind(of: String(phrase[owner.upperBound...]))
            switch kind(of: String(phrase[..<owner.lowerBound])) {
            case .family, .partner: return head == .partner ? .family : head
            default: return .other
            }
        }
        for token in tokens(phrase) {
            let single = token.count > 3 && token.hasSuffix("s") ? String(token.dropLast()) : token
            if let match = words.first(where: { $0.1.contains(token) || $0.1.contains(single) }) { return match.0 }
        }
        return nil
    }

    static func of(_ person: Person) -> RelationGroup {
        if let relation = person.relation, !relation.isEmpty { return kind(of: relation) ?? .other }
        // Without a relationship, a name can still say it: "Mom", "Manager".
        return named(person.name) ?? .notSet
    }

    /// Surnames can be words too ("Grace Law"), so a longer name only counts when it ends in a clear one.
    private static func named(_ name: String) -> RelationGroup? {
        let tokens = tokens(name)
        guard let last = tokens.last else { return nil }
        if tokens.count > 1, last.count < 5, !["mom", "mum", "dad", "aunt", "boss"].contains(last) { return nil }
        return tokens.count == 1 || name.contains("'s ") || name.contains("’s ") ? kind(of: name) : kind(of: last)
    }
}

extension PersonMention {
    private static let pronouns: Set<String> = [
        "i", "me", "myself", "you", "yourself", "he", "him", "his", "himself", "she", "her", "hers", "herself", "they", "them", "their", "theirs", "themselves",
        "we", "us", "our", "it", "who", "someone", "somebody", "anyone", "anybody", "everyone", "everybody", "nobody", "noone", "one", "ones", "others",
        "another", "unknown", "unnamed", "none", "null", "user", "speaker", "narrator", "self", "author",
    ]
    private static let owners: Set<String> = ["his", "her", "their", "whose"]
    private static let counts: Set<String> = [
        "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "couple", "few", "several", "many", "some", "multiple", "various", "group", "bunch", "both",
    ]
    private static let describing: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "my", "our", "of", "other", "another", "random", "old", "older", "young", "younger", "little", "new", "certain",
        "one", "tall", "cute", "nice", "drunk", "unknown", "unnamed", "different", "all", "same", "mutual", "good", "close",
    ]
    /// Words that could be anybody. "Best friend", "Manager" or "Grandparents" point at someone; "friend" and "girl" don't.
    private static let anybody: Set<String> = [
        "girl", "girls", "guy", "guys", "boy", "boys", "man", "men", "woman", "women", "lady", "ladies", "dude", "dudes", "kid", "person", "persons", "people", "folks",
        "stranger", "strangers", "crowd", "group", "team", "friend", "friends", "coworker", "coworkers", "co-worker", "co-workers", "colleague", "colleagues", "classmate",
        "classmates", "acquaintance", "acquaintances", "adult", "adults", "couple", "human", "humans",
    ]
    private static let linking: Set<String> = ["at", "from", "in", "on", "with", "who", "that", "of", "near", "next", "else", "by", "to", "i", "he", "she"]

    /// True for "he", "two girls", "some guy at the gym": words for someone, but not for anyone in particular.
    static func isVague(_ name: String) -> Bool {
        let text = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.replacingOccurrences(of: "/", with: " and ").replacingOccurrences(of: "&", with: " and ").components(separatedBy: " and ")
        if parts.count > 1 { return parts.allSatisfy(isVague) }
        var words = text.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard let first = words.first else { return true }
        if words.count == 1 { return pronouns.contains(first) || anybody.contains(first) || counts.contains(first) || Int(first) != nil }
        if owners.contains(first) { return true }
        let counted = counts.contains(first) || Int(first) != nil || (describing.contains(first) && counts.contains(words[1]))
        while let word = words.first, describing.contains(word) || counts.contains(word) || Int(word) != nil { words.removeFirst() }
        guard let head = words.first else { return true }
        // "Two brothers" are somebody; "two girls" and "three best friends" aren't.
        if counted, RelationGroup.kind(of: words.joined(separator: " ")) != .family { return true }
        guard anybody.contains(head) || pronouns.contains(head) else { return false }
        return words.count == 1 || linking.contains(words[1]) || words.allSatisfy(anybody.contains)
    }
}

extension PersonMention {
    /// Roles people also talk about without having one: "I want a girlfriend", "when I have kids".
    private static let wished: [String: [String]] = [
        "girlfriend": ["gf"], "boyfriend": ["bf"], "partner": [], "wife": [], "husband": [], "spouse": [], "crush": [], "date": [], "ex": [], "situationship": [],
        "fiance": ["fianc\u{E9}"], "fianc\u{E9}": ["fiance"], "fiancee": ["fianc\u{E9}e"], "fianc\u{E9}e": ["fiancee"],
        "kid": ["kids", "children"], "kids": ["kid", "children"], "child": ["kids", "children"], "children": ["kids", "kid"], "baby": [], "son": [], "daughter": [],
    ]

    static func couldBeWished(_ name: String) -> Bool { name.split { !$0.isLetter }.last.map { wished[String($0)] != nil } ?? false }

    /// Looking through a transcript is the slow part, and its answer never changes until the words do.
    private static let answers = Answers()
    private final class Answers: @unchecked Sendable {
        private var known: [Int: Bool] = [:]
        private let lock = NSLock()
        func answer(_ key: Int, _ work: () -> Bool) -> Bool {
            lock.lock(); let have = known[key]; lock.unlock()
            if let have { return have }
            let found = work()
            lock.lock(); known[key] = found; lock.unlock()
            return found
        }
    }
    static func isMeant(_ name: String, in note: VoiceNote) -> Bool {
        guard couldBeWished(name) else { return isMeant(name, in: "") }
        var hasher = Hasher()
        hasher.combine(name)
        for segment in note.segments { hasher.combine(segment.text) }
        return answers.answer(hasher.finalize()) { isMeant(name, in: note.transcript) }
    }

    /// Whether a role is someone they have rather than someone they'd like: it has to be "my girlfriend" somewhere in the note.
    /// Names, and roles nobody wishes for, always count.
    static func isMeant(_ name: String, in transcript: String) -> Bool {
        let words = name.lowercased().split { !$0.isLetter }.map(String.init)
        guard let role = words.last, words.count <= 2, !name.contains("'s "), !name.contains("\u{2019}s "), let others = wished[role] else { return true }
        // "Ava Baby" could be a name; "ex girlfriend" and "future wife" are roles.
        if words.count == 2, !["ex", "future", "new", "old", "first", "last", "potential", "next"].contains(words[0]) { return true }
        if ["future", "potential", "next"].contains(words[0]) { return false }
        guard !transcript.isEmpty else { return true }
        let pattern = #"(?<!\bbe )(?<!\bbecome )(?<!\bbeing )(?<!\blike )(?<!\bas )(?<!\bfind )\b(?:my|our) (?:(?!future|next|dream|ideal|potential|hypothetical|imaginary|eventual|his|her|their|and|or|a|an|no|any|the|to|in|on|with|for)\p{L}+[ -]){0,2}(?:"#
            + ([role] + others).joined(separator: "|") + #")\b"#
        return transcript.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Spots names that are probably one person, so you can merge them with a tap.
enum LikelyDoubles {
    private static let sameRole: [Set<String>] = [
        ["mom", "mum", "mother", "mama", "mommy", "mummy", "ma"], ["dad", "father", "papa", "daddy", "pa"],
        ["grandma", "grandmother", "nana", "gran", "granny"], ["grandpa", "grandfather", "grandad", "granddad"],
        ["boss", "manager"], ["partner", "girlfriend", "wife"], ["partner", "boyfriend", "husband"],
    ]
    private static let sameName: [Set<String>] = [
        ["sean", "shaun", "shawn"], ["mike", "michael", "mikey", "mick"], ["alex", "alexander", "alexandra", "alexa"], ["sam", "samuel", "samantha", "sammy"],
        ["matt", "matthew", "matty"], ["dan", "daniel", "danny"], ["dave", "david"], ["chris", "christopher", "christina", "christine", "christian"],
        ["nick", "nicholas", "nicolas", "nico"], ["ben", "benjamin", "benji"], ["josh", "joshua"], ["joe", "joseph", "joey"], ["tom", "thomas", "tommy"],
        ["will", "william", "bill", "billy"], ["rob", "robert", "bob", "bobby", "robbie"], ["jim", "james", "jimmy", "jamie"], ["tony", "anthony", "antony"],
        ["andy", "andrew", "drew"], ["steve", "steven", "stephen"], ["zach", "zack", "zac", "zachary"], ["jake", "jacob"], ["jon", "john", "jonathan", "johnny"],
        ["ed", "eddie", "edward"], ["rich", "richard", "rick", "ricky"], ["kate", "katie", "katy", "katherine", "catherine", "kathryn"], ["liz", "elizabeth", "beth", "lizzie", "eliza"],
        ["jen", "jenny", "jennifer", "jenn"], ["jess", "jessica", "jessie"], ["becca", "rebecca", "becky"], ["maddie", "madison", "madeline", "maddy"], ["abby", "abigail", "abbie"],
        ["tori", "victoria", "vicky"], ["steph", "stephanie"], ["nat", "natalie", "natasha", "nathan"], ["pat", "patrick", "patricia"], ["max", "maxwell", "maxine"],
        ["greg", "gregory"], ["jeff", "geoff", "jeffrey", "geoffrey"], ["tim", "timothy"], ["ken", "kenneth", "kenny"], ["charlie", "charles", "charlotte"], ["gabe", "gabriel", "gabby", "gabriella"],
    ]
    private static let titles: Set<String> = ["dr", "mr", "mrs", "ms", "miss", "prof", "professor", "coach", "aunt", "auntie", "aunty", "uncle", "cousin"]

    /// What comparing needs to know about someone, worked out once each: everyone is compared with everyone.
    struct Look {
        let name: String, words: [String], sound: String, firstSound: String
        let relation: String?, family: Bool, owned: Bool
        let notes: Set<UUID>

        init(_ person: Person) {
            let plain = person.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en")).replacingOccurrences(of: "’", with: "'")
            var words = plain.split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
            while words.count > 1, LikelyDoubles.titles.contains(words[0]) { words.removeFirst() }
            self.words = words
            name = words.joined(separator: " ")
            sound = LikelyDoubles.sound(name); firstSound = LikelyDoubles.sound(words.first ?? "")
            relation = person.relation?.lowercased()
            family = relation.map { RelationGroup.kind(of: $0) == .family } ?? false
            // "Maya's mom" isn't another spelling of Maya.
            owned = plain.contains("'s ") || plain.contains("s' ")
            notes = Set(person.notes)
        }
    }

    static func find(in people: [Person], edits: PeopleEdits = .init()) -> [(Person, Person)] {
        let looks = people.map(Look.init)
        var found: [(Person, Person)] = []
        for i in people.indices {
            for j in people.indices.dropFirst(i + 1) where alike(looks[i], looks[j]) && edits.keptApart?.contains(PeopleEdits.pair(people[i].id, people[j].id)) != true {
                found.append((people[i], people[j]))
            }
        }
        return found
    }

    static func alike(_ a: Person, _ b: Person) -> Bool { alike(Look(a), Look(b)) }

    static func alike(_ a: Look, _ b: Look) -> Bool {
        // "Mom" and "Mum", or "Linda (mom)" and "Mom".
        if sameRole.contains(where: { $0.contains(a.name) && $0.contains(b.name) }) { return true }
        for (role, other) in [(a.name, b), (b.name, a)] {
            if let relation = other.relation, sameRole.contains(where: { $0.contains(role) && $0.contains(relation) }) { return true }
        }
        guard similarNames(a, b) else { return false }
        // Your sister isn't your manager. Friend, coworker and roommate can all be one person, though.
        if let r = a.relation, let s = b.relation, r != s, a.family || b.family,
           !sameRole.contains(where: { $0.contains(r) && $0.contains(s) }) { return false }
        // A note that names both means two people.
        return a.notes.isDisjoint(with: b.notes)
    }

    /// Whether two names could be spellings of one, whatever else is known about them.
    static func similarNames(_ a: Look, _ b: Look) -> Bool {
        guard let p = a.words.first, let q = b.words.first else { return false }
        if a.name == b.name { return true }
        guard !a.owned, !b.owned else { return false }
        // "Dev" and "Dev Patel", "Sara" and "Sarah Lee".
        if a.words.count != b.words.count {
            guard min(a.words.count, b.words.count) == 1 else { return false }
            return p == q ? p.count > 2 : sameSpelling(p, q, a.firstSound, b.firstSound)
        }
        return a.words.count == 1 ? sameSpelling(p, q, a.firstSound, b.firstSound)
            : a.words.dropFirst() == b.words.dropFirst() ? sameSpelling(p, q, a.firstSound, b.firstSound)
            : p == q && zip(a.words, b.words).dropFirst().allSatisfy { $0 == $1 || sameSpelling($0, $1, sound($0), sound($1)) }
    }

    /// Whether a word in a transcript is this name spelled another way: it has to sound the same, or be its usual short form.
    static func saidTheSame(_ name: String, _ word: String) -> Bool {
        if name == word || sameName.contains(where: { $0.contains(name) && $0.contains(word) }) { return true }
        guard min(name.count, word.count) >= 4 else { return false }
        return sound(name) == sound(word) && distance(Array(name), Array(word)) <= 2
    }

    /// Every word for the same family role: "mom" is also "mum" and "mother".
    static func otherWords(for role: String) -> [String] {
        sameRole.prefix(4).first { $0.contains(role) }.map { $0.filter { $0 != role && $0.count > 2 }.sorted() } ?? []
    }

    private static func sameSpelling(_ x: String, _ y: String, _ xs: String, _ ys: String) -> Bool {
        if x == y { return true }
        if sameName.contains(where: { $0.contains(x) && $0.contains(y) }) { return true }
        guard min(x.count, y.count) >= 4, xs.first == ys.first else { return false }
        let a = Array(x), b = Array(y)
        // "Sara" and "Sarah".
        if a.first == b.first, oneLetterApart(a, b) { return true }
        // "Kaitlyn" and "Caitlin": said the same, spelled a little differently.
        return xs == ys && distance(a, b) <= (max(a.count, b.count) >= 5 ? 2 : 1)
    }

    /// Roughly how a name is said: letters that sound alike become one, and every run of vowels becomes "a".
    static func sound(_ name: String) -> String {
        var text = name.lowercased().filter(\.isLetter)
        for (from, to) in [("ph", "f"), ("ck", "k"), ("sch", "s"), ("sh", "s"), ("th", "t"), ("ce", "se"), ("ci", "si"), ("cy", "sy"), ("ge", "je"),
                           ("ch", "C"), ("c", "k"), ("q", "k"), ("x", "ks"), ("z", "s"), ("v", "f")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        var result = ""
        for (index, letter) in text.enumerated() {
            let vowel = "aeiou".contains(letter) || (index > 0 && "yw".contains(letter))
            if letter == "h", index > 0 { continue }
            let next: Character = vowel ? "a" : letter
            if result.last != next { result.append(next) }
        }
        return result
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 0..<a.count {
            var corner = row[0]
            row[0] = i + 1
            for j in 0..<b.count {
                let next = min(row[j + 1] + 1, row[j] + 1, corner + (a[i] == b[j] ? 0 : 1))
                corner = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count]
    }

    static func oneLetterApart(_ a: [Character], _ b: [Character]) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard long.count - short.count <= 1, short != long else { return false }
        let start = zip(short, long).prefix { $0 == $1 }.count
        return long.count == short.count ? short.dropFirst(start + 1).elementsEqual(long.dropFirst(start + 1))
            : short.dropFirst(start).elementsEqual(long.dropFirst(start + 1))
    }
}
