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
    /// The kinds of feeling in the notes that mention them, for the ring around their initial.
    var shares: [AreaShare] = []

    static func gather(from notes: [VoiceNote], edits: PeopleEdits = .init()) -> [Person] {
        struct Tally { var names: [String: Int] = [:]; var relations: [String: Int] = [:]; var notes: [Int] = []; var feelings: [String: Int] = [:] }
        var tallies: [String: Tally] = [:]
        // The same names come up again and again, so each is judged once.
        var vague: [String: Bool] = [:]
        func isNobody(_ key: String) -> Bool {
            if let known = vague[key] { return known }
            let answer = PersonMention.isVague(key) && !edits.touches(key)
            vague[key] = answer
            return answer
        }
        for (place, note) in notes.enumerated() {
            for mention in note.insight?.people ?? [] {
                let key = edits.key(for: mention.name)
                guard !key.isEmpty, !edits.hidden.contains(key), edits.notInNote[note.id]?.contains(key) != true,
                      !isNobody(key) else { continue }
                // "I want a girlfriend" isn't about your girlfriend.
                let written = mention.name.lowercased()
                guard PersonMention.isMeant(written, in: note) || (written == key && edits.touches(key)) else { continue }
                // Changed in place: taking a tally out and putting it back copies everything in it. A note's mentions come together.
                guard tallies[key]?.notes.last != place else { continue }
                tallies[key, default: Tally()].notes.append(place)
                tallies[key]?.names[mention.name, default: 0] += 1
                if let relation = mention.relation { tallies[key]?.relations[relation, default: 0] += 1 }
                for feeling in note.insight?.feelings ?? [] { tallies[key]?.feelings[feeling.lowercased(), default: 0] += 1 }
            }
        }
        return tallies.map { key, tally in
            let sorted = tally.notes.map { notes[$0] }.sorted { $0.recordedAt > $1.recordedAt }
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
                          otherNames: edits.otherNames(of: key, called: name), pinned: edits.pinned.contains(key), about: edits.about[key],
                          shares: FeelingArea.shares(of: sorted))
        }
        .sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            if $0.notes.count != $1.notes.count { return $0.notes.count > $1.notes.count }
            // Two people from one note tie on everything else; without this they'd swap places at random.
            return $0.last != $1.last ? $0.last > $1.last : $0.id < $1.id
        }
    }

    /// Moods most common first, with their share of the notes that had one.
    var moodShares: [(mood: Mood, share: Double)] {
        let total = Double(moods.values.reduce(0, +))
        guard total > 0 else { return [] }
        return moods.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
            .map { ($0.key, Double($0.value) / total) }
    }

    func matches(_ search: String) -> Bool {
        search.isEmpty || ([name, relation ?? ""] + otherNames).contains { $0.localizedCaseInsensitiveContains(search) }
    }

    /// Memories that name them.
    func memories(in all: [Memory]) -> [Memory] {
        let pattern = PersonMentions.pattern([name, id] + otherNames)
        return all.filter { $0.text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    }
    /// What they're called out loud: every name, and first names alone. "Dev Patel" is usually just "Dev" out loud, even after you've renamed them here.
    var spoken: SpokenNames {
        let notNames: Set<String> = ["the", "dr", "mr", "mrs", "miss", "prof", "professor", "doctor", "coach", "uncle", "aunt", "auntie", "grandma", "grandpa", "old", "little", "big", "best", "new"]
        let full = [name, id] + otherNames
        let firsts = full.compactMap { full -> String? in
            let parts = full.split(separator: " ")
            guard parts.count > 1, let first = parts.first.map(String.init), first.count > 2, first.allSatisfy(\.isLetter),
                  !notNames.contains(first.lowercased()) else { return nil }
            return first
        }
        let roles = full.flatMap { LikelyDoubles.otherWords(for: $0.lowercased()) }
        let said = relation.map { [$0] + LikelyDoubles.otherWords(for: $0) } ?? []
        return SpokenNames(names: PersonMentions.words(name: name, otherNames: [id] + otherNames + firsts + roles, relation: nil),
                           roles: said.filter { !$0.isEmpty }.flatMap { ["my \($0)", "our \($0)"] })
    }
}

struct PeopleView: View {
    @Environment(LibraryStore.self) private var library
    @State private var search = ""
    @State private var removing: Person?
    @State private var merging: Person?
    @State private var group: RelationGroup?
    /// Pairs that might be one person. Comparing everyone with everyone takes a moment, so it happens off to the side.
    @State private var pairs: [[String]] = []
    @State private var reviewing: Review?
    private struct Review: Identifiable { let id = UUID(); let pairs: [[String]]; let start: Int }
    private struct Basis: Equatable { let ids: [String]; let relations: [String?]; let edits: PeopleEdits }

    var body: some View {
        let everyone = library.people
        let groups = Dictionary(grouping: everyone, by: RelationGroup.of)
        // Merging or relabelling can empty the kind you're looking at.
        let group = group.flatMap { groups[$0] == nil ? nil : $0 }
        let people = (group.map { groups[$0] ?? [] } ?? everyone).filter { $0.matches(search) }
        let known = Set(everyone.map(\.id))
        let open = pairs.compactMap { PeopleEdits.open($0, edits: library.peopleEdits, known: known) }
        return CardList {
            if library.findingPeople {
                HStack(spacing: 10) { ProgressView(); Text("Looking for people in older notes…").foregroundStyle(.secondary) }
            }
            if everyone.isEmpty, !library.findingPeople {
                ContentUnavailableView("No people yet", systemImage: "person.2",
                                       description: Text("The people you talk about show up here."))
                    .listRowBackground(Color.clear)
            } else {
                if search.isEmpty, group == nil, !open.isEmpty { Section {
                    Suggestions(pairs: open, people: Dictionary(everyone.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })) {
                        reviewing = Review(pairs: open, start: $0)
                    }
                } }
                Section {
                    ForEach(people) { person in
                        NavigationLink(value: person.id) { PersonRow(person: person) }
                            .swipeActions(edge: .leading) {
                                Button { library.togglePin(person.id) } label: {
                                    Label(person.pinned ? "Unpin" : "Pin", systemImage: person.pinned ? "pin.slash" : "pin")
                                }.tint(Theme.accent)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { removing = person } label: { Label("Remove", systemImage: "person.badge.minus").foregroundStyle(.white) }
                            }
                            .contextMenu {
                                Button { merging = person } label: { Label("Merge with…", systemImage: "arrow.triangle.merge") }
                                Menu {
                                    ForEach(["friend", "partner", "family", "coworker", "classmate"], id: \.self) { relation in
                                        Button(relation.capitalized) { library.setRelation(person.id, to: relation) }
                                    }
                                } label: { Label("Set relationship", systemImage: "person.2") }
                                Button(role: .destructive) { removing = person } label: { Label("Remove", systemImage: "person.badge.minus") }
                            }
                    }
                }
                if people.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search).listRowBackground(Color.clear) }
                if group == nil, search.isEmpty, !library.peopleEdits.hidden.isEmpty {
                    Section {
                        Button("Show \(library.peopleEdits.hidden.count) removed") { library.unhideAll() }.foregroundStyle(Theme.accent)
                    }
                }
            }
        }
        .listSectionSpacing(14)
        .searchable(text: $search, prompt: "Search people")
        .edgeFades(top: false)
        .safeAreaInset(edge: .top, spacing: 0) {
            if groups.count > 1 { filter(groups, chosen: group).padding(.vertical, 8).background(Theme.canvas.ignoresSafeArea()) }
        }
        .navigationTitle("People")
        .navigationBarTitleDisplayMode(.inline)
        .task { await library.findPeopleIfNeeded() }
        .task(id: Basis(ids: everyone.map(\.id), relations: everyone.map(\.relation), edits: library.peopleEdits)) {
            let edits = library.peopleEdits
            let found = await Task.detached(priority: .userInitiated) {
                LikelyDoubles.find(in: everyone, edits: edits).map { [$0.0.id, $0.1.id] }
            }.value
            if !Task.isCancelled, found != pairs { withAnimation { pairs = found } }
        }
        .sheet(item: $reviewing) { DoublesReview(pairs: $0.pairs, start: $0.start) }
        .sheet(item: $merging) { PersonMerge(person: $0) }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { person in
            Button("Remove from People", role: .destructive) { library.hidePerson(person.id) }
        } message: { _ in Text("Your notes aren't changed, and you can bring them back.") }
    }

    /// All, then each kind of relationship someone here has.
    private func filter(_ groups: [RelationGroup: [Person]], chosen: RelationGroup?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", on: chosen == nil) { group = nil }
                ForEach(RelationGroup.allCases.filter { groups[$0] != nil }) { kind in
                    chip("\(kind.rawValue) \(groups[kind]?.count ?? 0)", on: chosen == kind) { group = chosen == kind ? nil : kind }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(title) { Haptics.select(); withAnimation(.snappy(duration: 0.25)) { action() } }
            .buttonStyle(PillButtonStyle(filled: on))
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Pairs that might be one person, one at a time: swipe to skip one or go back.
/// It keeps its place to itself, so the list around it isn't rebuilt as the cards move.
private struct Suggestions: View {
    let pairs: [[String]]
    let people: [String: Person]
    let compare: (Int) -> Void
    @Environment(LibraryStore.self) private var library
    @State private var index = 0
    @State private var asked: Int?

    var body: some View {
        // A merge takes its pair away, and the next one moves up into its place.
        let now = min(index, pairs.count - 1)
        Turnable(on: pairs.count > 1, index: now, pages: 0...max(0, pairs.count - 1), asked: $asked) { index = $0 } page: { card($0) }
            .clipped()
            .listRowInsets(EdgeInsets())
            .accessibilityAction(named: "Next") { asked = 1 }
            .accessibilityAction(named: "Previous") { asked = -1 }
    }

    /// Two names that look like one person: merge them, look closer, or say they're not.
    @ViewBuilder private func card(_ index: Int) -> some View {
        if pairs.indices.contains(index), let a = people[pairs[index][0]], let b = people[pairs[index][1]] {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    HStack(spacing: -8) {
                        PersonAvatar(name: a.name, size: 38, shares: a.shares)
                        PersonAvatar(name: b.name, size: 38, shares: b.shares)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        // One line each, so every suggestion is the same height.
                        Text("\(a.name) and \(b.name)").font(Theme.Fonts.rowTitle).lineLimit(1).minimumScaleFactor(0.75)
                        Text("Same person?").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if pairs.count > 1 {
                        Text("\(index + 1) of \(pairs.count)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    }
                }
                HStack(spacing: 8) {
                    Button("Compare") { compare(index) }.buttonStyle(PillButtonStyle(filled: true))
                    Button("Merge") { Haptics.done(); withAnimation { library.mergePeople([b.id], into: a.id) } }.buttonStyle(PillButtonStyle())
                    Button("Keep both") { withAnimation { library.keepApart(a.id, b.id) } }.buttonStyle(PillButtonStyle())
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A small capsule button for choices inside a card.
struct PillButtonStyle: ButtonStyle {
    var filled = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold)).lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(filled ? Theme.onFill : Theme.ink)
            .padding(.horizontal, 16).frame(minHeight: 38)
            .background(filled ? Theme.accentFill : Theme.well, in: Capsule())
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// A person's initial, ringed with how the notes about them felt.
struct PersonAvatar: View {
    let name: String
    var size: CGFloat = 40
    var shares: [AreaShare] = []
    var body: some View {
        let width = max(2.5, size * 0.06)
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(Theme.chipText)
            .frame(width: size, height: size)
            .background(Theme.canvas, in: Circle())
            .overlay {
                if shares.isEmpty { Circle().strokeBorder(Theme.line, lineWidth: width) }
                else {
                    ForEach(shares) { part in
                        let start = shares.prefix { $0.area != part.area }.reduce(0) { $0 + $1.share }
                        let gap = shares.count > 1 ? 0.012 : 0
                        Circle().inset(by: width / 2)
                            .trim(from: start + gap, to: max(start + gap, start + part.share - gap))
                            .stroke(part.area.color, lineWidth: width)
                            .rotationEffect(.degrees(-90))
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

struct PersonRow: View {
    let person: Person
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        HStack(spacing: 14) {
            PersonAvatar(name: person.name, size: 42, shares: person.shares)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(person.name).font(Theme.Fonts.rowTitle)
                    if let relation = person.relation { Text(relation).font(.subheadline).foregroundStyle(.secondary).oneLine() }
                    if person.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Theme.ink3).accessibilityLabel("Pinned") }
                }
                if !person.feelings.isEmpty {
                    FeelingWords.text(person.feelings.prefix(2).map { FeelingShare(feeling: $0, share: 0.5) }).font(.footnote.weight(.semibold)).oneLine()
                }
                if size.isAccessibilitySize { last }
            }
            if !size.isAccessibilitySize { Spacer(minLength: 8); last }
        }
        .padding(.vertical, 3)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 56 }
        .accessibilityElement(children: .combine)
    }
    private var last: some View {
        Text(PersonRow.when(person.last)).font(.footnote).foregroundStyle(.secondary).oneLine()
    }
    /// "today", "yesterday", "Sunday", "last week", "3 weeks ago".
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return "today" }
        if (2...6).contains(days) { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.relative(presentation: .named))
    }
}

/// Someone's page: who they are, how things have been lately, and where they come up. Anything written here can be
/// tapped and changed where it stands; there's no separate edit page.
struct PersonView: View {
    let id: String
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var merging = false
    @State private var confirmRemove = false
    @State private var separating: String?
    @State private var joining: String?
    /// A name that's someone else's, before you've been asked about it.
    @State private var collision: String?
    /// Held, not watched: only the rows redraw while one plays.
    @State private var player = AudioPlayer()
    @State private var summaryOpen = false

    var body: some View {
        // After a merge this person's key may now lead to someone else: follow it.
        let key = library.peopleEdits.key(for: id)
        if let person = library.people.first(where: { $0.id == key }) {
            page(person)
        } else {
            ContentUnavailableView("Not found", systemImage: "person")
        }
    }

    private func page(_ person: Person) -> some View {
        let wanted = Set(person.notes)
        let notes = library.notes.filter { wanted.contains($0.id) }.sorted { $0.recordedAt > $1.recordedAt }
        let mix = feelingMix(notes)
        return CardList(top: 0) {
            header(person, mix: mix)
            summarySection(person)
            Section {
                EditableLine(text: person.about ?? "", placeholder: "Add your own words about \(person.name)", canClear: true) { library.setAbout(person.id, $0) }
            }
            let known = person.memories(in: library.memories)
            if !known.isEmpty {
                Section {
                    ForEach(known) { memory in
                        EditableLine(text: memory.text, placeholder: "Memory") { library.editMemory(memory.id, text: $0) }
                            .swipeActions { Button(role: .destructive) { library.forgetMemory(memory.id) } label: { Label("Forget", systemImage: "trash").foregroundStyle(.white) } }
                    }
                } header: { SectionLabel("Remembered") }
            }
            let marks = PersonView.marks(notes), who = person.spoken
            Section {
                ForEach(notes) { note in
                    NavigationLink(value: note.id) {
                        PersonNoteRow(note: note, name: person.name, who: who, url: library.audioURL(note), mark: marks[note.id], player: player)
                    }
                        .swipeActions {
                            Button(role: .destructive) { library.removePerson(person.id, fromNote: note.id) } label: {
                                Label("Not them", systemImage: "person.badge.minus")
                            }
                        }
                }
            } header: { SectionLabel("Notes") }
        }
        .listSectionSpacing(14)
        .edgeFades()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(person.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { Text("") }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { merging = true } label: { Label("Merge with…", systemImage: "arrow.triangle.merge") }
                    Button { library.togglePin(person.id) } label: {
                        Label(person.pinned ? "Unpin" : "Pin to top", systemImage: person.pinned ? "pin.slash" : "pin")
                    }
                    if library.personSummaries[person.id] != nil {
                        Button { Task { await library.summarize(person, force: true) } } label: { Label("Rewrite summary", systemImage: "arrow.clockwise") }
                    }
                    Divider()
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove from People", systemImage: "person.badge.minus") }
                } label: { Image(systemName: "ellipsis").accessibilityLabel("More") }
            }
        }
        .task(id: PersonSummary.fingerprint(for: person)) { await library.summarize(person) }
        .sheet(isPresented: $merging) { PersonMerge(person: person) }
        .confirmationDialog("Remove \(person.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove from People", role: .destructive) { library.hidePerson(person.id); dismiss() }
        } message: { Text("Your notes aren't changed, and you can bring them back.") }
        .confirmationDialog("Make \(separating?.localizedCapitalized ?? "") their own person?", isPresented: Binding(get: { separating != nil }, set: { if !$0 { separating = nil } }),
                            titleVisibility: .visible, presenting: separating) { alias in
            Button("Separate") { library.splitName(alias) }
        }
        .confirmationDialog("There's already a \(joining ?? ""). Are they the same person?", isPresented: Binding(get: { joining != nil }, set: { if !$0 { joining = nil; collision = nil } }),
                            titleVisibility: .visible, presenting: joining) { name in
            Button("Merge") { library.renamePerson(person.id, to: name) }
        }
        .onChange(of: collision) { _, name in
            guard let name else { return }
            // Swiping back ends the typing too. That isn't a question, so give the page a moment to leave.
            Task { try? await Task.sleep(for: .milliseconds(600)); if collision == name { joining = name } }
        }
        .onDisappear {
            player.stop()
            if let name = collision, joining == nil { collision = nil; library.renamePerson(person.id, to: name) }
        }
    }

    private func header(_ person: Person, mix: [FeelingShare]) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 16) {
                    PersonAvatar(name: person.name, size: 64, shares: person.shares)
                    VStack(alignment: .leading, spacing: 1) {
                        PersonNameField(person: person, collision: $collision)
                        EditableLine(text: person.relation ?? "", placeholder: "Add who they are", font: .subheadline, oneLine: true, canClear: true) {
                            library.setRelation(person.id, to: $0)
                        }
                        Text("\(person.notes.count) \(person.notes.count == 1 ? "note" : "notes") since \(person.first.formatted(.dateTime.month(.abbreviated).day()))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !person.otherNames.isEmpty {
                    WrapLayout(spacing: 6) {
                        Text("Also").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6)
                        ForEach(person.otherNames, id: \.self) { alias in
                            // The name their notes use can't be taken away from them.
                            let own = alias == person.id
                            Button { remove(alias) } label: {
                                HStack(spacing: 5) {
                                    Text(alias.localizedCapitalized)
                                    if !own { Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(Theme.ink3) }
                                }
                                .font(.footnote.weight(.medium)).foregroundStyle(Theme.chipText)
                                .padding(.horizontal, 11).padding(.vertical, 6).background(Theme.well, in: Capsule()).fixedSize()
                            }
                            .buttonStyle(.plain).disabled(own)
                            .accessibilityHint(own ? "" : "Makes this name its own person again")
                        }
                    }
                }
                if !mix.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        FeelingWords(mix: FeelingArea.leading(mix)).font(.subheadline.weight(.semibold))
                        AreaStrip(shares: person.shares)
                    }
                }
            }
            .padding(.top, 14).padding(.bottom, 12).padding(.horizontal, 2)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    /// An old name no note uses just goes; one that notes do use would become someone again, so that asks.
    private func remove(_ alias: String) {
        let used = library.notes.contains { $0.insight?.people?.contains { $0.name.lowercased() == alias } == true }
        if used { separating = alias } else { withAnimation { library.splitName(alias) } }
    }

    /// Afterword AI's short read on them, in a box that holds its size while it's being written.
    @ViewBuilder private func summarySection(_ person: Person) -> some View {
        let summary = library.personSummaries[person.id]
        let loading = library.summarizingPeople.contains(person.id)
        if summary != nil || loading || library.deepReflectionAvailable {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { SectionLabel("Lately", ai: true); Spacer(); if loading { ProgressView().controlSize(.mini) } }
                    ZStack(alignment: .topLeading) {
                        Text("\n\n\n").font(.system(.headline, design: .serif, weight: .regular)).lineSpacing(3).hidden()
                        if let summary {
                            Text(summary.text).font(.system(.headline, design: .serif, weight: .regular)).lineSpacing(3)
                                .lineLimit(summaryOpen ? nil : 4).fixedSize(horizontal: false, vertical: true)
                                .opacity(loading ? 0.5 : 1)
                        } else if !loading {
                            Text("Comes once Afterword AI has read these notes.").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if let summary, summary.text.count > 130 {
                        Button(summaryOpen ? "Show less" : "Read all") { withAnimation(.snappy) { summaryOpen.toggle() } }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    /// The feelings of every note that mentions them, added up.
    private func feelingMix(_ notes: [VoiceNote]) -> [FeelingShare] {
        var totals: [String: Double] = [:]
        for note in notes { for part in note.insight?.mix ?? [] { totals[part.feeling.lowercased(), default: 0] += part.share } }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return totals.map { FeelingShare(feeling: $0.key, share: $0.value / sum) }
            .sorted { $0.share != $1.share ? $0.share > $1.share : $0.feeling < $1.feeling }
    }

    /// The best and the hardest of the notes about someone, once there are enough to compare.
    static func marks(_ notes: [VoiceNote]) -> [UUID: String] {
        func pleasant(_ note: VoiceNote) -> Double? {
            let shares = FeelingArea.shares(of: note.insight?.mix ?? [])
            guard !shares.isEmpty else { return nil }
            return shares.filter { $0.area == .highPleasant || $0.area == .lowPleasant }.reduce(0) { $0 + $1.share }
        }
        let scored = notes.compactMap { note in pleasant(note).map { (note.id, $0) } }
        guard scored.count >= 4, let best = scored.max(by: { $0.1 < $1.1 }), let hardest = scored.min(by: { $0.1 < $1.1 }),
              best.1 > 0.6, hardest.1 < 0.4 else { return [:] }
        return [best.0: "Best", hardest.0: "Hardest"]
    }
}

/// Text that turns into a field where it stands. Saves when you finish; clearing it puts the old words back unless it may be empty.
struct EditableLine: View {
    let text: String
    let placeholder: String
    var font: Font = .body
    var capitalize = false
    var oneLine = false
    /// Whether it may be left empty; otherwise the old words come back.
    var canClear = false
    let save: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $draft, axis: oneLine ? .horizontal : .vertical)
            .font(font).focused($focused).submitLabel(.done)
            .textInputAutocapitalization(capitalize ? .words : oneLine ? .never : .sentences)
            .onSubmit { focused = false }
            .onChange(of: draft) { _, value in
                // Return finishes, rather than starting a new line.
                if value.contains("\n") { draft = value.replacingOccurrences(of: "\n", with: ""); focused = false }
            }
            .onChange(of: focused) { _, now in if !now { finish() } }
            .onChange(of: text) { _, new in if !focused { draft = new } }
            .onAppear { draft = text }
            .onDisappear(perform: finish)
    }

    private func finish() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != text else { return }
        if value.isEmpty, !canClear { draft = text; return }
        save(value)
    }
}

/// A note on a person's page: when, what it was, the words where they come up, and what Afterword took from it about them.
struct PersonNoteRow: View {
    let note: VoiceNote
    let name: String
    let who: SpokenNames
    let url: URL
    /// "Best" or "Hardest", when it's one of those.
    var mark: String? = nil
    @ObservedObject var player: AudioPlayer

    var body: some View {
        let moment = SpokenMoment.of(who, in: note)
        let said = PersonMentions.whatWasSaid(in: note.insight, words: who.all)
        HStack(alignment: .top, spacing: 14) {
        FeelingBar(mix: note.insight?.mix ?? [], fallback: note.mood == .unassigned ? Theme.line : note.mood.color).padding(.vertical, 3)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                NoteTitle(note: note).oneLine()
                Spacer(minLength: 8)
                Text(note.recordedAt.formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(.secondary)
            }
            if let mark {
                Text(mark).font(.caption.weight(.semibold)).foregroundStyle(mark == "Best" ? Theme.Palette.sageText : Theme.Palette.brickText)
            }
            if let moment {
                Text(PersonNoteRow.highlighted(moment.quote, words: [moment.heard])).font(.system(.subheadline, design: .serif, weight: .regular).italic()).foregroundStyle(Theme.ink2).uncutItalics()
            }
            ForEach(said, id: \.self) { line in
                Text(line).font(.subheadline)
            }
            if moment == nil && said.isEmpty, let summary = note.insight?.summary, !summary.isEmpty {
                Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            if let moment, note.hasAudio { hear(moment) }
        }
        .padding(.trailing, 6)
        }
        .padding(.vertical, 4)
    }

    /// Plays you saying their name, with the words around it.
    private func hear(_ moment: SpokenMoment) -> some View {
        let clip = "\(name) \(note.id)"
        let playing = player.isPlaying && player.clip == clip
        return VStack(alignment: .leading, spacing: 4) {
            Button { Haptics.tap(); if playing { player.pause() } else { player.play(moment, id: clip, of: url) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: playing ? "stop.fill" : "play.fill").font(.caption2).contentTransition(.symbolEffect(.replace)).frame(width: 12)
                    Text(name).lineLimit(1)
                }
                .font(.footnote.weight(.semibold)).foregroundStyle(playing ? Theme.onFill : Theme.ink)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(playing ? Theme.accentFill : Theme.well, in: Capsule())
                .contentShape(Capsule().inset(by: -6))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(playing ? "Stop" : "Hear \(name) in this note")
            if player.clip == clip, player.error != nil { Text("Couldn't play this recording").font(.caption).foregroundStyle(Theme.warning) }
        }
        .padding(.top, 2)
    }

    static func highlighted(_ text: String, words: [String], style: Font.TextStyle = .subheadline) -> AttributedString {
        var result = AttributedString("“" + text + "”")
        let plain = String(result.characters)
        guard let regex = try? NSRegularExpression(pattern: PersonMentions.pattern(words), options: .caseInsensitive) else { return result }
        for match in regex.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let range = Range(match.range, in: plain),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].foregroundColor = Theme.ink
            result[lower..<upper].font = .system(style, design: .serif, weight: .semibold).italic()
        }
        return result
    }
}
