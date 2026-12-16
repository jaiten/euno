import SwiftUI

/// Someone the notes talk about, gathered from every note that mentions them.
struct Person: Identifiable, Equatable {
    /// The lowercased name, which is how mentions are matched.
    let id: String
    var name: String
    var relation: String?
    /// Newest first.
    var notes: [UUID]
    var first: Date
    var last: Date
    /// How the notes that mention them felt: the person's own mood where they set one, otherwise the suggested one.
    var moods: [Mood: Int]
    /// Feelings from those notes' reflections, most frequent first.
    var feelings: [String]

    static func gather(from notes: [VoiceNote]) -> [Person] {
        struct Tally { var names: [String: Int] = [:]; var relations: [String: Int] = [:]; var notes: [VoiceNote] = []; var feelings: [String: Int] = [:] }
        var tallies: [String: Tally] = [:]
        for note in notes {
            for mention in note.insight?.people ?? [] {
                let key = mention.name.lowercased()
                var tally = tallies[key] ?? Tally()
                guard !tally.notes.contains(where: { $0.id == note.id }) else { continue }
                tally.names[mention.name, default: 0] += 1
                if let relation = mention.relation { tally.relations[relation, default: 0] += 1 }
                tally.notes.append(note)
                for feeling in note.insight?.feelings ?? [] { tally.feelings[feeling.lowercased(), default: 0] += 1 }
                tallies[key] = tally
            }
        }
        return tallies.map { key, tally in
            let sorted = tally.notes.sorted { $0.recordedAt > $1.recordedAt }
            var moods: [Mood: Int] = [:]
            for note in sorted {
                let mood = note.mood != .unassigned ? note.mood : note.insight?.suggestedMood
                if let mood, mood != .unassigned { moods[mood, default: 0] += 1 }
            }
            func top(_ counts: [String: Int]) -> [String] { counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key) }
            return Person(id: key, name: top(tally.names).first ?? key, relation: top(tally.relations).first,
                          notes: sorted.map(\.id), first: sorted.last?.recordedAt ?? Date(), last: sorted.first?.recordedAt ?? Date(),
                          moods: moods, feelings: Array(top(tally.feelings).prefix(5)))
        }
        .sorted { $0.notes.count != $1.notes.count ? $0.notes.count > $1.notes.count : $0.last > $1.last }
    }

    /// Moods most common first, with their share of the notes that had one.
    var moodShares: [(mood: Mood, share: Double)] {
        let total = Double(moods.values.reduce(0, +))
        guard total > 0 else { return [] }
        return moods.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
            .map { ($0.key, Double($0.value) / total) }
    }

    /// Memories that name them.
    func memories(in all: [Memory]) -> [Memory] {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: name) + "\\b"
        return all.filter { $0.text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

struct PeopleView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            let people = library.people
            CardList {
                if library.findingPeople {
                    HStack(spacing: 10) { ProgressView(); Text("Looking for people in older notes…").foregroundStyle(.secondary) }
                }
                if people.isEmpty, !library.findingPeople {
                    ContentUnavailableView("No people yet", systemImage: "person.2",
                                           description: Text("As Afterword reflects on your notes, the people you talk about show up here."))
                } else {
                    Section {
                        ForEach(people) { person in
                            NavigationLink(value: person.id) { PersonRow(person: person) }
                        }
                    } footer: {
                        Text("Afterword AI noticed these people in your notes.").foregroundStyle(.secondary)
                    }
                }
            }
            .edgeFades(top: false)
            .navigationTitle("People")
            .navigationDestination(for: String.self) { id in PersonView(id: id) }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .task { await library.findPeopleIfNeeded() }
        }
    }
}

/// A person's initial on a warm neutral circle. People aren't feelings, so they never get a mood colour.
struct PersonAvatar: View {
    let name: String
    var size: CGFloat = 40
    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .semibold, design: .serif))
            .foregroundStyle(Theme.chipText)
            .frame(width: size, height: size)
            .background(Theme.well, in: Circle())
            .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

struct PersonRow: View {
    let person: Person
    var body: some View {
        HStack(spacing: 14) {
            PersonAvatar(name: person.name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(person.name).font(Theme.Fonts.rowTitle)
                    if let relation = person.relation { Text(relation).font(.subheadline).foregroundStyle(.secondary) }
                }
                let count = Text("\(person.notes.count) \(person.notes.count == 1 ? "note" : "notes") · \(person.last.formatted(.relative(presentation: .named)))").foregroundColor(Theme.ink3)
                if person.feelings.isEmpty {
                    count.font(.footnote)
                } else {
                    (FeelingWords.text(person.feelings.prefix(2).map { FeelingShare(feeling: $0, share: 0.5) }) + Text("  ·  ").foregroundColor(Theme.ink3) + count)
                        .font(.footnote.weight(.medium)).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct PersonView: View {
    let id: String
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        if let person = library.people.first(where: { $0.id == id }) {
            let mix = feelingMix(for: person)
            CardList {
                Section {
                    VStack(spacing: 8) {
                        PersonAvatar(name: person.name, size: 72)
                        Text(person.name).font(Theme.Fonts.title)
                        if let relation = person.relation { Text(relation.localizedCapitalized).foregroundStyle(.secondary) }
                        Text("In \(person.notes.count) \(person.notes.count == 1 ? "note" : "notes") since \(person.first.formatted(.dateTime.month(.abbreviated).day()))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .listRowBackground(Color.clear)
                }
                if !mix.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            FeelingStrip(mix: mix)
                            FeelingWords(mix: Array(mix.prefix(4)), showPercent: true).font(.subheadline.weight(.medium))
                        }
                        .padding(.vertical, 6)
                    } header: { SectionLabel("How you feel in these notes") }
                }
                let known = person.memories(in: library.memories)
                if !known.isEmpty {
                    Section {
                        ForEach(known) { Text($0.text) }
                    } header: { SectionLabel("What Afterword knows") }
                }
                Section {
                    ForEach(person.notes, id: \.self) { noteID in
                        if let note = library.notes.first(where: { $0.id == noteID }) {
                            NavigationLink(value: note.id) { NoteRow(note: note) }
                        }
                    }
                } header: { SectionLabel("Notes") }
            }
            .edgeFades()
            .toolbar { ToolbarItem(placement: .principal) { Text("") } }
            .navigationTitle(person.name)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Not found", systemImage: "person")
        }
    }

    /// The feelings of every note that mentions them, added up.
    private func feelingMix(for person: Person) -> [FeelingShare] {
        var totals: [String: Double] = [:]
        for id in person.notes {
            for part in library.notes.first(where: { $0.id == id })?.insight?.mix ?? [] { totals[part.feeling.lowercased(), default: 0] += part.share }
        }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return totals.map { FeelingShare(feeling: $0.key, share: $0.value / sum) }.sorted { $0.share > $1.share }
    }
}
