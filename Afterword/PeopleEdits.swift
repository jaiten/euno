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

    /// Whether you've corrected this person yourself, which always keeps them in People.
    func touches(_ key: String) -> Bool {
        names[key] != nil || relations[key] != nil || about[key] != nil || pinned.contains(key) || aliases.values.contains(key)
    }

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

    /// The same for showing: with the name their notes use, if you've given them another, and without the one they go by now.
    func otherNames(of key: String, called name: String) -> [String] {
        let now = name.lowercased()
        return ([key] + otherNames(of: key)).filter { $0 != now }.sorted()
    }

    /// Gives someone a new name. The old one still leads to them, and so will the new one when a note says it.
    mutating func rename(_ key: String, to name: String, from old: String?) {
        for written in [old, names[key], name].compactMap({ $0?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
            where written != key && !written.isEmpty && self.key(for: written) == written { aliases[written] = key }
        names[key] = name
    }

    /// Folds `other` into `into`: its name becomes another way of saying `into`, and what you set for it carries over where `into` has nothing.
    mutating func merge(_ other: String, into target: String) {
        guard other != target else { return }
        for (alias, to) in aliases where to == other { aliases[alias] = target }
        aliases[other] = target
        if let called = names[other]?.lowercased(), called != target, aliases[called] == nil { aliases[called] = target }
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
        // Whoever you said isn't `other` isn't `target` either.
        if let apart = keptApart {
            keptApart = Set(apart.compactMap { pair in
                let ends = pair.components(separatedBy: "|").map { $0 == other ? target : $0 }
                return ends.count == 2 && ends[0] == ends[1] ? nil : ends.sorted().joined(separator: "|")
            })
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
            let others = otherNames(of: person.id, called: person.name)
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
                // They go by the name you just chose, not one you'd given the other before.
                if edits.names[existing] == nil { edits.names[existing] = people.first { $0.id == existing }?.name ?? name }
                edits.merge(key, into: existing)
            } else {
                edits.rename(key, to: name, from: people.first { $0.id == key }?.name)
            }
        }
    }
    /// Who already has a name, other than `key` themselves.
    func person(called name: String, besides keys: [String]) -> Person? {
        let key = peopleEdits.key(for: name)
        return key.isEmpty || keys.contains(key) ? nil : people.first { $0.id == key }
    }
    func setRelation(_ key: String, to relation: String) {
        updatePeople { $0.relations[key] = relation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }
    /// Folds `others` into `key`, who keeps the name they have now.
    func mergePeople(_ others: [String], into key: String) {
        let name = people.first { $0.id == key }?.name
        updatePeople { edits in
            if edits.names[key] == nil, others.contains(where: { edits.names[$0] != nil }) { edits.names[key] = name }
            for other in others { edits.merge(other, into: key) }
        }
    }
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
