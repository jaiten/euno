import Foundation

/// Your corrections to the people Afterword AI found. Kept apart from the notes, so a note that's
/// re-read later (or a new one) still follows them: "Mum" stays merged into Linda, a wrong "sister" stays gone.
struct PeopleEdits: Codable, Equatable {
    /// A name as the AI writes it (lowercased) → the person it belongs to (their key). Merges and renames.
    var aliases: [String: String] = [:]
    /// Person key → the name you chose.
    var names: [String: String] = [:]
    /// Person key → the relationship you chose. An empty string means "none": the AI's guess is removed.
    var relations: [String: String] = [:]
    /// People you said aren't people (or aren't worth keeping): never shown.
    var hidden: Set<String> = []
    /// Note → person keys you said that note isn't about.
    var notInNote: [UUID: Set<String>] = [:]
    /// Your own words about someone, shown on their page and given to the AI as background.
    var about: [String: String] = [:]
    /// People you pinned to the top.
    var pinned: Set<String> = []
    /// Pairs you said are two different people, so they're not suggested again. Optional: older saves don't have it.
    var keptApart: Set<String>? = nil

    static func pair(_ a: String, _ b: String) -> String { [a, b].sorted().joined(separator: "|") }

    /// Which person a written name belongs to, following merges (a chain like mum → mom → linda).
    func key(for name: String) -> String {
        var key = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var seen: Set<String> = []
        while let next = aliases[key], next != key, !seen.contains(next) { seen.insert(key); key = next }
        return key
    }

    /// Every other written name that leads to `key`.
    func otherNames(of key: String) -> [String] {
        aliases.keys.filter { $0 != key && self.key(for: $0) == key }.sorted()
    }

    /// Folds `other` into `into`: its name becomes another way of saying `into`, and what you set for it carries over where `into` has nothing.
    mutating func merge(_ other: String, into target: String) {
        guard other != target else { return }
        for (alias, to) in aliases where to == other { aliases[alias] = target }
        aliases[other] = target
        if names[target] == nil, let name = names[other] { names[target] = name }
        if relations[target] == nil, let relation = relations[other] { relations[target] = relation }
        if let text = about[other] {
            about[target] = [about[target], text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if pinned.contains(other) { pinned.insert(target) }
        names[other] = nil; relations[other] = nil; about[other] = nil; pinned.remove(other); hidden.remove(other)
        for (note, keys) in notInNote where keys.contains(other) {
            notInNote[note] = Set(keys.map { $0 == other ? target : $0 })
        }
    }

    /// Takes one name back out of a merge, so it's its own person again.
    mutating func split(_ alias: String) { aliases[alias] = nil }

    /// Adds corrections from a backup. Where both say something, what's here now wins.
    mutating func restore(_ saved: PeopleEdits) {
        aliases.merge(saved.aliases.filter { key(for: $0.value) != $0.key }) { mine, _ in mine }
        names.merge(saved.names) { mine, _ in mine }
        relations.merge(saved.relations) { mine, _ in mine }
        about.merge(saved.about) { mine, _ in mine }
        notInNote.merge(saved.notInNote) { $0.union($1) }
        hidden.formUnion(saved.hidden); pinned.formUnion(saved.pinned)
        if let apart = saved.keptApart { keptApart = (keptApart ?? []).union(apart) }
    }

    /// A short line per person you corrected, for the AI's background: "Linda (mom), also called Mom, Mum. You said: ...".
    func promptLines(for people: [Person]) -> [String] {
        people.compactMap { person in
            let others = otherNames(of: person.id)
            let edited = names[person.id] != nil || relations[person.id] != nil || !others.isEmpty || about[person.id] != nil
            guard edited else { return nil }
            var line = person.name
            if let relation = person.relation { line += " (\(relation))" }
            if !others.isEmpty { line += ", also called " + others.map { $0.capitalized }.joined(separator: ", ") }
            if let text = about[person.id], !text.isEmpty { line += ". You said: \(text)" }
            return "Person: " + line
        }
    }
}

extension LibraryStore {
    /// Saves your people corrections and redraws everyone who shows them.
    func updatePeople(_ change: (inout PeopleEdits) -> Void) {
        var edits = peopleEdits
        change(&edits)
        peopleEdits = edits
        savePeopleEdits()
    }

    func renamePerson(_ key: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        updatePeople { edits in
            // Renaming to someone who already exists is a merge.
            let existing = edits.key(for: name)
            if existing != key, people.contains(where: { $0.id == existing }) {
                edits.merge(key, into: existing)
            } else {
                edits.names[key] = name
            }
        }
    }
    func setRelation(_ key: String, to relation: String) {
        updatePeople { $0.relations[key] = relation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }
    func mergePeople(_ others: [String], into key: String) { updatePeople { edits in for other in others { edits.merge(other, into: key) } } }
    func keepApart(_ a: String, _ b: String) { updatePeople { $0.keptApart = ($0.keptApart ?? []).union([PeopleEdits.pair(a, b)]) } }
    func splitName(_ alias: String) { updatePeople { $0.split(alias) } }
    func hidePerson(_ key: String) { updatePeople { $0.hidden.insert(key); $0.pinned.remove(key) } }
    func unhideAll() { updatePeople { $0.hidden.removeAll() } }
    func removePerson(_ key: String, fromNote note: UUID) { updatePeople { $0.notInNote[note, default: []].insert(key) } }
    func setAbout(_ key: String, _ text: String) {
        updatePeople { $0.about[key] = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text }
    }
    func togglePin(_ key: String) { updatePeople { if $0.pinned.contains(key) { $0.pinned.remove(key) } else { $0.pinned.insert(key) } } }
}

/// Spots names that are probably one person, so you can merge them with a tap.
enum LikelyDoubles {
    private static let sameRole: [Set<String>] = [
        ["mom", "mum", "mother", "mama", "mommy", "mummy", "ma"], ["dad", "father", "papa", "daddy", "pa"],
        ["grandma", "grandmother", "nana", "gran", "granny"], ["grandpa", "grandfather", "grandad", "granddad"],
        ["boss", "manager"], ["partner", "girlfriend", "wife"], ["partner", "boyfriend", "husband"],
    ]

    static func find(in people: [Person], edits: PeopleEdits = .init()) -> [(Person, Person)] {
        var found: [(Person, Person)] = []
        for (i, a) in people.enumerated() {
            for b in people.dropFirst(i + 1) where edits.keptApart?.contains(PeopleEdits.pair(a.id, b.id)) != true && alike(a, b) { found.append((a, b)) }
        }
        return found
    }

    static func alike(_ a: Person, _ b: Person) -> Bool {
        let x = a.name.lowercased(), y = b.name.lowercased()
        // "Mom" and "Mum", or "Linda (mom)" and "Mom".
        if sameRole.contains(where: { $0.contains(x) && $0.contains(y) }) { return true }
        for (role, other) in [(x, b), (y, a)] {
            if let relation = other.relation?.lowercased(), let roles = sameRole.first(where: { $0.contains(role) }), roles.contains(relation) { return true }
        }
        // The rest go by spelling, and two different relationships, or a note that names both, mean two people.
        if let r = a.relation?.lowercased(), let s = b.relation?.lowercased(), r != s { return false }
        guard Set(a.notes).isDisjoint(with: b.notes) else { return false }
        // "Dev" and "Dev Patel".
        let p = x.split(separator: " "), q = y.split(separator: " ")
        if p.count != q.count, min(p.count, q.count) == 1, p.first == q.first, (p.first?.count ?? 0) > 2 { return true }
        // "Sara" and "Sarah".
        return min(x.count, y.count) >= 4 && x.first == y.first && oneLetterApart(Array(x), Array(y))
    }

    static func oneLetterApart(_ a: [Character], _ b: [Character]) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard long.count - short.count <= 1, short != long else { return false }
        let start = zip(short, long).prefix { $0 == $1 }.count
        return long.count == short.count ? short.dropFirst(start + 1).elementsEqual(long.dropFirst(start + 1))
            : short.dropFirst(start).elementsEqual(long.dropFirst(start + 1))
    }
}

/// Where a note talks about someone: the sentences that name them, and what the AI took from it.
enum PersonMentions {
    /// The words that point at a person in a transcript: their names, and "my sister" style phrases for their relationship.
    static func words(name: String, otherNames: [String], relation: String?) -> [String] {
        var words = [name] + otherNames
        if let relation, !relation.isEmpty { words += ["my \(relation)", "our \(relation)"] }
        var seen: Set<String> = []
        return words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func pattern(_ words: [String]) -> String {
        "\\b(" + words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|") + ")\\b"
    }

    /// Up to `limit` sentences from the transcript that mention any of `words`, in order, each trimmed to a readable length.
    static func snippets(in transcript: String, words: [String], limit: Int = 2) -> [String] {
        guard !words.isEmpty else { return [] }
        let regex = pattern(words)
        var found: [String] = []
        transcript.enumerateSubstrings(in: transcript.startIndex..., options: [.bySentences, .localized]) { sentence, _, _, stop in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty,
                  sentence.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil else { return }
            found.append(trim(sentence, around: regex))
            if found.count >= limit { stop = true }
        }
        return found
    }

    /// Long run-on sentences (voice notes have many) are cut to about 30 words around the name.
    static func trim(_ sentence: String, around regex: String, words limit: Int = 30) -> String {
        let all = sentence.split(separator: " ", omittingEmptySubsequences: true)
        guard all.count > limit else { return sentence }
        let hit = all.firstIndex { String($0).range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil } ?? 0
        let start = max(0, min(hit - limit / 3, all.count - limit))
        let end = min(all.count, start + limit)
        return (start > 0 ? "…" : "") + all[start..<end].joined(separator: " ") + (end < all.count ? "…" : "")
    }

    /// What the note's breakdown says that involves them: subjects, key points or intentions that name them.
    static func whatWasSaid(in insight: NoteInsight?, words: [String]) -> [String] {
        guard let insight, !words.isEmpty else { return [] }
        let regex = pattern(words)
        func mentions(_ text: String) -> Bool { text.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil }
        // The specific that names them says more than the gist of the whole subject.
        var lines = (insight.threads ?? []).compactMap { thread in
            thread.points?.first(where: mentions) ?? (mentions(thread.topic) || mentions(thread.detail) ? thread.detail : nil)
        }
        for line in (insight.keyPoints ?? []) + (insight.intentions ?? []) where mentions(line) {
            // Key points are often "Topic: the gist", which would say the same thing twice.
            if !lines.contains(where: { line.localizedCaseInsensitiveContains($0) || $0.localizedCaseInsensitiveContains(line) }) { lines.append(line) }
        }
        return Array(lines.prefix(2))
    }
}
