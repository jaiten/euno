import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Afterword AI's short read on someone: who they are to you and how things have been with them, from the notes they come up in.
struct PersonSummary: Codable, Equatable {
    var text: String
    /// Which notes (and corrections) it was written from; when that changes, it's rewritten.
    var fingerprint: String
    var generatedAt = Date()

    static func fingerprint(for person: Person) -> String {
        // "v2": summaries before this could stop mid-sentence, so they're written again.
        (["v2", person.name, person.relation ?? "", person.about ?? ""] + person.notes.map(\.uuidString).sorted()).joined(separator: "|")
    }

    /// The opening sentence, which says who they are to you; the next one too if it's very short.
    static func opening(of text: String) -> String {
        var end = text.startIndex
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { _, _, range, stop in
            end = range.upperBound
            if text.distance(from: text.startIndex, to: end) >= 40 { stop = true }
        }
        return end == text.startIndex ? text : text[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let system = """
        You are Afterword, a thoughtful mirror inside a private voice journal. From the notes below, write a short \
        portrait of one person in the user's life: who they seem to be to the user, what the user tends to talk about \
        when they come up, how the user has tended to feel around them, and how things have been most recently, \
        including any change over time. Open with one plain sentence of at most 18 words saying who they are to the user. \
        2 to 4 sentences, at most 80 words, speaking to the user as "you". \
        Use only what is in the notes and the user's own words; never invent events. No advice, no praise, \
        no questions. Plain text only, no lists or headings.
        """

    /// The notes as the AI reads them, newest first: date, feelings, the gist, and the lines that mention them.
    static func prompt(for person: Person, notes: [VoiceNote]) -> String {
        let words = person.mentionWords
        var user = "Today is \(Date().formatted(.dateTime.month(.wide).day().year())).\n"
        user += "Person: \(person.name)" + (person.relation.map { " (\($0))" } ?? "")
        if !person.otherNames.isEmpty { user += ", also called \(person.otherNames.joined(separator: ", "))" }
        user += "\n"
        if let about = person.about { user += "What I wrote about them: \(about)\n" }
        user += "\nNotes they come up in, newest first:\n"
        for note in notes.prefix(40) {
            let day = note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year())
            let feelings = (note.insight?.mix ?? []).prefix(3).map(\.feeling).joined(separator: ", ")
            var line = "- \(day)" + (feelings.isEmpty ? "" : " [\(feelings)]") + ": " + (note.insight?.summary ?? String(note.transcript.prefix(200)))
            let lines = PersonMentions.snippets(in: note.transcript, words: words) + PersonMentions.whatWasSaid(in: note.insight, words: words)
            if !lines.isEmpty { line += " About them: " + lines.joined(separator: " / ") }
            user += line + "\n"
        }
        return user
    }

    static func write(for person: Person, notes: [VoiceNote], cloud: CloudAI.Configuration?? = .none, session: URLSession = .shared) async -> String? {
        guard !notes.isEmpty else { return nil }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        let user = prompt(for: person, notes: notes)
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true || cloud == nil,
           let reply = try? await LanguageModelSession(instructions: system).respond(to: String(user.prefix(9_000))).content {
            return SmartSearch.tidy(reply)
        }
        #endif
        guard let cloud,
              let reply = try? await CloudAI(configuration: cloud, session: session).chat(system: system, user: user, json: false, maxTokens: 500, effort: "minimal")
        else { return nil }
        let text = SmartSearch.tidy(reply)
        return text.isEmpty ? nil : text
    }
}

extension LibraryStore {
    /// Writes (or rewrites, when their notes or your corrections changed) the summary for one person.
    func summarize(_ person: Person, force: Bool = false) async {
        let fingerprint = PersonSummary.fingerprint(for: person)
        guard !summarizingPeople.contains(person.id), deepReflectionAvailable else { return }
        if !force, personSummaries[person.id]?.fingerprint == fingerprint { return }
        let notes = person.notes.compactMap { id in self.notes.first { $0.id == id } }.filter(\.hasWords)
        guard !notes.isEmpty else { return }
        summarizingPeople.insert(person.id)
        defer { summarizingPeople.remove(person.id) }
        let cloud = companionCloud, session = companionSession
        // Its own task, so leaving the page doesn't throw the answer away.
        guard let text = await Task(operation: { await PersonSummary.write(for: person, notes: notes, cloud: cloud, session: session) }).value
        else { return }
        personSummaries[person.id] = PersonSummary(text: text, fingerprint: fingerprint)
        savePersonSummaries()
    }
}
