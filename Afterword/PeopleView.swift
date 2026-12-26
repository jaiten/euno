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
    /// Other names that were merged into this person.
    var otherNames: [String] = []
    var pinned = false
    /// Your own words about them.
    var about: String?

    static func gather(from notes: [VoiceNote], edits: PeopleEdits = .init()) -> [Person] {
        struct Tally { var names: [String: Int] = [:]; var relations: [String: Int] = [:]; var notes: [VoiceNote] = []; var feelings: [String: Int] = [:] }
        var tallies: [String: Tally] = [:]
        for note in notes {
            for mention in note.insight?.people ?? [] {
                let key = edits.key(for: mention.name)
                guard !key.isEmpty, !edits.hidden.contains(key), edits.notInNote[note.id]?.contains(key) != true else { continue }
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
            // Your corrections win over what the AI wrote; an empty relationship means you removed it.
            let relation = edits.relations[key].map { $0.isEmpty ? nil : $0 } ?? top(tally.relations).first
            let name = edits.names[key] ?? top(tally.names).first(where: { $0.lowercased() == key }) ?? top(tally.names).first ?? key
            return Person(id: key, name: name, relation: relation,
                          notes: sorted.map(\.id), first: sorted.last?.recordedAt ?? Date(), last: sorted.first?.recordedAt ?? Date(),
                          moods: moods, feelings: Array(top(tally.feelings).prefix(5)),
                          otherNames: edits.otherNames(of: key), pinned: edits.pinned.contains(key), about: edits.about[key])
        }
        .sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.notes.count != $1.notes.count ? $0.notes.count > $1.notes.count : $0.last > $1.last
        }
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
        let pattern = PersonMentions.pattern([name, id] + otherNames)
        return all.filter { $0.text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    }
    /// The words that point at them in a transcript.
    var mentionWords: [String] { PersonMentions.words(name: name, otherNames: [id] + otherNames, relation: relation) }
}

struct PeopleView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var removing: Person?

    var body: some View {
        NavigationStack {
            let everyone = library.people
            let people = search.isEmpty ? everyone : everyone.filter { person in
                ([person.name, person.relation ?? ""] + person.otherNames).contains { $0.localizedCaseInsensitiveContains(search) }
            }
            CardList {
                if library.findingPeople {
                    HStack(spacing: 10) { ProgressView(); Text("Looking for people in older notes…").foregroundStyle(.secondary) }
                }
                if everyone.isEmpty, !library.findingPeople {
                    ContentUnavailableView("No people yet", systemImage: "person.2",
                                           description: Text("As Afterword reflects on your notes, the people you talk about show up here."))
                } else {
                    Section {
                        ForEach(people) { person in
                            NavigationLink(value: person.id) { PersonRow(person: person) }
                                .swipeActions(edge: .leading) {
                                    Button { library.togglePin(person.id) } label: {
                                        Label(person.pinned ? "Unpin" : "Pin", systemImage: person.pinned ? "pin.slash" : "pin")
                                    }.tint(Theme.accent)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) { removing = person } label: { Label("Remove", systemImage: "person.badge.minus") }
                                }
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Afterword AI noticed these people in your notes. Tap someone to fix their name or relationship, or merge names that are the same person.")
                            if !library.peopleEdits.hidden.isEmpty {
                                Button("Show \(library.peopleEdits.hidden.count) removed") { library.unhideAll() }.font(.footnote.weight(.semibold))
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $search, prompt: "Search people")
            .edgeFades(top: false)
            .navigationTitle("People")
            .navigationDestination(for: String.self) { id in PersonView(id: id) }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .task { await library.findPeopleIfNeeded() }
            .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { person in
                Button("Remove from People", role: .destructive) { library.hidePerson(person.id) }
            } message: { _ in
                Text("For when Afterword AI got it wrong, like a place or a name that isn't someone. Your notes aren't changed, and you can bring them back.")
            }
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
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var merging = false
    @State private var confirmRemove = false

    var body: some View {
        // After a merge this person's key may now lead to someone else: follow it.
        let key = library.peopleEdits.key(for: id)
        if let person = library.people.first(where: { $0.id == key }) {
            let mix = feelingMix(for: person)
            CardList {
                Section {
                    VStack(spacing: 8) {
                        PersonAvatar(name: person.name, size: 72)
                        Text(person.name).font(Theme.Fonts.title)
                        if let relation = person.relation { Text(relation.localizedCapitalized).foregroundStyle(.secondary) }
                        if !person.otherNames.isEmpty {
                            Text("Also called " + person.otherNames.map(\.localizedCapitalized).joined(separator: ", "))
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        Text("In \(person.notes.count) \(person.notes.count == 1 ? "note" : "notes") since \(person.first.formatted(.dateTime.month(.abbreviated).day().year()))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .listRowBackground(Color.clear)
                }
                summarySection(person)
                if let about = person.about {
                    Section {
                        Text(about).foregroundStyle(Theme.ink2)
                    } header: { SectionLabel("Your words") }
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
                        ForEach(known) { memory in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(memory.text)
                                if let source = memory.sourceNote, let note = library.notes.first(where: { $0.id == source }) {
                                    Text("From \(note.title), \(note.recordedAt.formatted(.dateTime.month(.abbreviated).day()))")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else if memory.addedByYou {
                                    Text("Added by you").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions { Button(role: .destructive) { library.forgetMemory(memory.id) } label: { Label("Forget", systemImage: "trash") } }
                        }
                    } header: { SectionLabel("What Afterword knows") } footer: {
                        Text("Swipe left on anything that's wrong to forget it.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(person.notes, id: \.self) { noteID in
                        if let note = library.notes.first(where: { $0.id == noteID }) {
                            NavigationLink(value: note.id) { PersonNoteRow(note: note, words: person.mentionWords) }
                                .swipeActions {
                                    Button(role: .destructive) { library.removePerson(person.id, fromNote: note.id) } label: {
                                        Label("Not them", systemImage: "person.badge.minus")
                                    }
                                }
                        }
                    }
                } header: { SectionLabel("Where they come up") } footer: {
                    Text("Swipe left on a note that isn't about \(person.name).").foregroundStyle(.secondary)
                }
            }
            .edgeFades()
            .navigationTitle(person.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Text("") }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { editing = true } label: { Label("Edit name and details", systemImage: "pencil") }
                        Button { merging = true } label: { Label("Merge with…", systemImage: "arrow.triangle.merge") }
                        Button { library.togglePin(person.id) } label: {
                            Label(person.pinned ? "Unpin" : "Pin to top", systemImage: person.pinned ? "pin.slash" : "pin")
                        }
                        Divider()
                        Button(role: .destructive) { confirmRemove = true } label: { Label("Remove from People", systemImage: "person.badge.minus") }
                    } label: { Image(systemName: "ellipsis").accessibilityLabel("More") }
                }
            }
            .task(id: PersonSummary.fingerprint(for: person)) { await library.summarize(person) }
            .sheet(isPresented: $editing) { PersonEditor(person: person) }
            .sheet(isPresented: $merging) { PersonMerge(person: person) }
            .confirmationDialog("Remove \(person.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove from People", role: .destructive) { library.hidePerson(person.id); dismiss() }
            } message: {
                Text("For when Afterword AI got it wrong. Your notes aren't changed, and you can bring them back from the People list.")
            }
        } else {
            ContentUnavailableView("Not found", systemImage: "person")
        }
    }

    /// Afterword AI's short read on them, with a way to ask for a fresh one.
    @ViewBuilder private func summarySection(_ person: Person) -> some View {
        let summary = library.personSummaries[person.id]
        let loading = library.summarizingPeople.contains(person.id)
        if summary != nil || loading {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if let summary {
                        Text(summary.text).font(.system(.headline, design: .serif, weight: .regular)).foregroundStyle(Theme.ink)
                            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            .opacity(loading ? 0.5 : 1)
                    }
                    HStack(spacing: 8) {
                        if loading {
                            ProgressView().controlSize(.mini)
                            Text(summary == nil ? "Afterword AI is reading your notes about \(person.name)…" : "Updating…")
                        } else if let summary {
                            Text("From \(person.notes.count) \(person.notes.count == 1 ? "note" : "notes") · \(summary.generatedAt.formatted(.relative(presentation: .named)))")
                            Spacer()
                            Button("Refresh") { Task { await library.summarize(person, force: true) } }.font(.footnote.weight(.semibold))
                        }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } header: {
                HStack(spacing: 6) { Image(systemName: "sparkle").foregroundStyle(Theme.accent); SectionLabel("Afterword AI") }
            }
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

/// A note on a person's page: when, what it was, the words where they come up, and what Afterword took from it about them.
struct PersonNoteRow: View {
    let note: VoiceNote
    let words: [String]

    var body: some View {
        let snippets = PersonMentions.snippets(in: note.transcript, words: words)
        let said = PersonMentions.whatWasSaid(in: note.insight, words: words)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                NoteTitle(note: note).lineLimit(1)
                Spacer(minLength: 8)
                Text(note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year())).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(snippets, id: \.self) { snippet in
                Text(highlighted(snippet)).font(.system(.subheadline, design: .serif, weight: .regular).italic()).foregroundStyle(Theme.ink2)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Capsule().fill(Theme.line).frame(width: 2) }
            }
            ForEach(said, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "sparkle").font(.caption2).foregroundStyle(Theme.accent).accessibilityHidden(true)
                    Text(line).font(.subheadline)
                }
            }
            if snippets.isEmpty && said.isEmpty, let summary = note.insight?.summary, !summary.isEmpty {
                Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    private func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString("“" + text + "”")
        let plain = String(result.characters)
        guard let regex = try? NSRegularExpression(pattern: PersonMentions.pattern(words), options: .caseInsensitive) else { return result }
        for match in regex.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let range = Range(match.range, in: plain),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].foregroundColor = Theme.ink
            result[lower..<upper].font = .system(.subheadline, design: .serif, weight: .semibold).italic()
        }
        return result
    }
}

/// Fix what Afterword AI got wrong: the name, the relationship, other names, and your own words about them.
struct PersonEditor: View {
    let person: Person
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var relation = ""
    @State private var about = ""
    @State private var separating: Set<String> = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name).textInputAutocapitalization(.words)
                } header: { Text("Name") } footer: {
                    Text("If this is the name of someone already in People, the two become one person.")
                }
                Section {
                    HStack {
                        TextField("Sister, manager, friend…", text: $relation).textInputAutocapitalization(.never)
                        if !relation.isEmpty {
                            Button { relation = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                                .buttonStyle(.plain).accessibilityLabel("Clear relationship")
                        }
                    }
                } header: { Text("Relationship") } footer: { Text("Leave empty if Afterword AI guessed wrong and there's none to show.") }
                if !person.otherNames.isEmpty {
                    Section {
                        ForEach(person.otherNames, id: \.self) { alias in
                            HStack {
                                Text(alias.localizedCapitalized).strikethrough(separating.contains(alias))
                                Spacer()
                                Button(separating.contains(alias) ? "Keep" : "Separate") { separating.formSymmetricDifference([alias]) }.font(.subheadline)
                            }
                        }
                    } header: { Text("Also called") } footer: { Text("Separate a name to make it its own person again.") }
                }
                Section {
                    TextField("Anything Afterword should know about them", text: $about, axis: .vertical).lineLimit(2...6)
                } header: { Text("Your words") } footer: { Text("Afterword AI reads this as background when it reflects on your notes.") }
            }
            .navigationTitle("Edit \(person.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        separating.forEach(library.splitName)
                        library.setRelation(person.id, to: relation)
                        library.setAbout(person.id, about)
                        if name.trimmingCharacters(in: .whitespaces) != person.name { library.renamePerson(person.id, to: name) }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { name = person.name; relation = person.relation ?? ""; about = person.about ?? "" }
        }
    }
}

/// Pick the other names that are really this person ("Mum", "Mom", "Linda").
struct PersonMerge: View {
    let person: Person
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var search = ""

    var body: some View {
        NavigationStack {
            let others = library.people.filter { $0.id != person.id }
                .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || ($0.relation ?? "").localizedCaseInsensitiveContains(search) }
            List {
                Section {
                    ForEach(others) { other in
                        Button {
                            if chosen.contains(other.id) { chosen.remove(other.id) } else { chosen.insert(other.id) }
                        } label: {
                            HStack {
                                PersonRow(person: other)
                                Spacer()
                                Image(systemName: chosen.contains(other.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3).foregroundStyle(chosen.contains(other.id) ? Theme.accent : Theme.ink3)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("Their notes join \(person.name)'s, and their names are kept as other names you can separate later.")
                }
            }
            .searchable(text: $search, prompt: "Search people")
            .navigationTitle("Merge into \(person.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge\(chosen.isEmpty ? "" : " \(chosen.count)")") { library.mergePeople(Array(chosen), into: person.id); dismiss() }
                        .fontWeight(.semibold).disabled(chosen.isEmpty)
                }
            }
        }
    }
}
