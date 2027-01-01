import SwiftUI

/// Two or more people side by side: who they are, Afterword's short read on each, and what you've said about them.
/// The columns run straight down the page with a line between them, so nearly all the width goes to the words.
struct ComparePeople: View {
    let ids: [String]
    /// Called once they're merged, or you say they're different people.
    let decided: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dynamicTypeSize) private var size
    @State private var overviewsOpen = false
    @State private var mentionsOpen = false
    @State private var naming = false
    /// Whose name is being typed: one of them, or all of them for a merge under a new name.
    @State private var renaming: Renaming?
    private struct Renaming: Identifiable { let id = UUID(); let people: [String]; let start: String }
    /// Held, not watched: only the quotes redraw while one plays.
    @State private var player = AudioPlayer()

    var body: some View {
        let everyone = library.people
        let people = ids.compactMap { id in everyone.first { $0.id == id } }
        let byID = Dictionary(library.notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mentions = people.map { person in person.notes.compactMap { byID[$0] } }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                let together = shared(people)
                if together > 0 {
                    Text("\(people.count == 2 ? "Both" : "Some of them") come up in \(together == 1 ? "one of the same notes" : "\(together) of the same notes"), so they may be different people.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 12)
                }
                if size.isAccessibilitySize {
                    ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                        VStack(alignment: .leading, spacing: 12) {
                            who(person)
                            SectionLabel("Overview", ai: true); overview(person)
                            SectionLabel("Mentioned"); said(person, mentions[index])
                        }
                        .padding(.horizontal, 16).padding(.bottom, 32)
                    }
                } else if people.count <= 2 {
                    rows(people, mentions, width: nil)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) { rows(people, mentions, width: 186) }
                }
            }
            .padding(.top, 6).padding(.bottom, 28)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.ink)
        .safeAreaInset(edge: .bottom, spacing: 0) { if people.count > 1 { actions(people) } }
        .sheet(item: $renaming) { NameSheet(editing: $0.people, start: $0.start, merged: decided) }
        .onChange(of: ids) { player.stop() }
        .onDisappear { player.stop() }
    }

    private func rows(_ people: [Person], _ mentions: [[VoiceNote]], width: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            row(people, width) { person, _ in who(person) }
            band("Overview", ai: true)
            row(people, width) { person, _ in overview(person) }
            band("Mentioned")
            row(people, width) { person, index in said(person, mentions[index]) }
        }
    }

    /// The same thing about each person, with a line between.
    private func row<Cell: View>(_ people: [Person], _ width: CGFloat?, @ViewBuilder _ cell: @escaping (Person, Int) -> Cell) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                cell(person, index)
                    .padding(.leading, index == 0 ? 16 : 12).padding(.trailing, index == people.count - 1 ? 16 : 12)
                    .frame(width: width).frame(maxWidth: width == nil ? .infinity : nil, maxHeight: .infinity, alignment: .topLeading)
                    .overlay(alignment: .leading) { if index > 0 { Theme.line.frame(width: 1) } }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// One label for the whole row, rather than the same one over each person.
    private func band(_ title: String, ai: Bool = false) -> some View {
        SectionLabel(title, ai: ai).padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 8)
    }

    /// Tap to change the name.
    private func who(_ person: Person) -> some View {
        Button { renaming = Renaming(people: [person.id], start: person.name) } label: {
            HStack(spacing: 10) {
                PersonAvatar(name: person.name, size: 40, shares: person.shares)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(person.name).font(Theme.Fonts.rowTitle).lineLimit(2).minimumScaleFactor(0.8)
                        Image(systemName: "pencil").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                    }
                    if let relation = person.relation { Text(relation).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                    Text("\(person.notes.count) \(person.notes.count == 1 ? "note" : "notes")").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityHint("Edits their name")
    }

    private func merge(_ editing: [String], into target: String) {
        library.mergePeople(editing.filter { $0 != target }, into: target)
        Haptics.done(); decided()
    }

    /// Who they are to you, in a sentence; tap for the rest. Written when you open this, if it hasn't been already.
    private func overview(_ person: Person) -> some View {
        let summary = library.personSummaries[person.id]
        let loading = library.summarizingPeople.contains(person.id)
        return Group {
            if let summary {
                let brief = PersonSummary.opening(of: summary.text)
                Button { withAnimation(.snappy) { overviewsOpen.toggle() } } label: {
                    (Text(overviewsOpen ? summary.text : brief)
                        + Text(!overviewsOpen && brief != summary.text ? "  More" : "").font(.footnote.weight(.semibold)).foregroundColor(Theme.accent))
                        .font(.body).lineSpacing(2).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).opacity(loading ? 0.5 : 1)
            } else if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 84)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No overview yet").font(.callout).foregroundStyle(.secondary)
                    if library.deepReflectionAvailable {
                        Button("Try again") { Task { await library.summarize(person) } }
                            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent).buttonStyle(.plain).frame(minHeight: 32)
                    }
                }
            }
        }
        .task(id: PersonSummary.fingerprint(for: person)) { await library.summarize(person) }
    }

    /// The few words around their name, newest first. Notes that only mean them, without saying the name, come last.
    private func said(_ person: Person, _ notes: [VoiceNote]) -> some View {
        let who = person.spoken
        let most = mentionsOpen ? notes.count : 4
        var shown: [VoiceNote] = [], unsaid: [VoiceNote] = []
        for note in notes where shown.count < most {
            if SpokenMoment.of(who, in: note) != nil { shown.append(note) } else { unsaid.append(note) }
        }
        shown += unsaid.prefix(most - shown.count)
        return VStack(alignment: .leading, spacing: 20) {
            ForEach(shown) { note in
                Mention(id: "\(person.id) \(note.id)", name: person.name, note: note, who: who, url: library.audioURL(note), player: player)
            }
            if notes.count > 4 {
                Button(mentionsOpen ? "Less" : "All \(notes.count)") { withAnimation(.snappy) { mentionsOpen.toggle() } }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent).buttonStyle(.plain)
                    .frame(minHeight: 32).contentShape(Rectangle())
            }
        }
    }

    private func actions(_ people: [Person]) -> some View {
        HStack(spacing: 10) {
            Button {
                for (i, a) in people.enumerated() { for b in people.dropFirst(i + 1) { library.keepApart(a.id, b.id) } }
                decided()
            } label: { wide(ids.count > 2 ? "Keep all" : "Keep both", filled: false) }
            Button { naming = true } label: { wide("Merge", filled: true) }
                .confirmationDialog("Which name should they have?", isPresented: $naming, titleVisibility: .visible) {
                    ForEach(people) { person in
                        Button(person.name) { merge(people.map(\.id), into: person.id) }
                    }
                    Button("Another name…") {
                        // Once this dialog has gone.
                        Task { try? await Task.sleep(for: .milliseconds(350)); renaming = Renaming(people: people.map(\.id), start: "") }
                    }
                } message: { Text("You can separate them again on their page.") }
        }
        .buttonStyle(PressStyle())
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .background(BarBackdrop())
    }

    /// How many notes name more than one of them.
    private func shared(_ people: [Person]) -> Int {
        var counts: [UUID: Int] = [:]
        for person in people { for note in person.notes { counts[note, default: 0] += 1 } }
        return counts.values.filter { $0 > 1 }.count
    }
}

/// One time you mentioned them. Tap your words to hear yourself say them; the link underneath opens the whole note.
private struct Mention: View {
    let id: String
    let name: String
    let note: VoiceNote
    let who: SpokenNames
    let url: URL
    @ObservedObject var player: AudioPlayer

    var body: some View {
        // What's played is what's shown, so their name always comes up.
        let moment = SpokenMoment.of(who, in: note)
        let playing = player.isPlaying && player.clip == id
        VStack(alignment: .leading, spacing: 0) {
            if let moment, note.hasAudio {
                Button {
                    if playing { player.pause() } else { player.play(moment, id: id, of: url) }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        said(moment, playing: playing)
                        if player.clip == id, player.error != nil {
                            Text("Couldn't play this recording").font(.caption).foregroundStyle(Theme.warning)
                        }
                        HStack(spacing: 6) {
                            Image(systemName: playing ? "stop.fill" : "play.fill").font(.caption).foregroundStyle(Theme.accent)
                                .contentTransition(.symbolEffect(.replace)).frame(minWidth: 14)
                            date
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityHint(playing ? "Stops" : "Plays this part of the recording")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if let moment { said(moment, playing: false) }
                    else {
                        Text(PersonMentions.whatWasSaid(in: note.insight, words: who.all).first ?? note.title)
                            .font(.callout).foregroundStyle(Theme.ink2).lineLimit(3)
                        Text("Name not said").font(.caption).foregroundStyle(.secondary)
                    }
                    date
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        // On the same line as the date, so each quote takes no more room than it needs.
        .overlay(alignment: .bottomTrailing) {
            NavigationLink(value: note.id) {
                HStack(spacing: 4) { Text("Open"); Image(systemName: "chevron.right").font(.caption2.weight(.semibold)) }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2)
                    // Easy to hit without taking up the room.
                    .contentShape(Rectangle().inset(by: -13))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Open note, \(note.title)")
        }
    }

    private var date: some View {
        Text(note.recordedAt.formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(.secondary)
    }

    private func said(_ moment: SpokenMoment, playing: Bool) -> some View {
        Text(PersonNoteRow.highlighted(moment.quote, words: [moment.heard], style: .callout))
            .font(.system(.callout, design: .serif).italic()).foregroundStyle(playing ? Theme.ink : Theme.ink2)
    }
}

/// Goes through every pair that might be one person, one after another. Swipe to skip one or go back to it.
struct DoublesReview: View {
    let pairs: [[String]]
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var forward = true
    @State private var path = NavigationPath()

    init(pairs: [[String]], start: Int = 0) { self.pairs = pairs; _index = State(initialValue: start) }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let ids = current(from: index)?.ids {
                    ComparePeople(ids: ids) { next() }
                        .id(ids).transition(.push(from: forward ? .trailing : .leading))
                } else { Color.clear }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .background {
                SidePan(on: path.isEmpty, starts: { $0 < 0 ? current(from: index + 1) != nil : previous != nil }, moved: { _ in }) { end in
                    guard let end, abs(end.heading) > 90 else { return }
                    move(end.heading < 0)
                }
            }
            .navigationTitle("Same person?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if pairs.count > 1 {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { move(false) } label: { Image(systemName: "chevron.left") }.disabled(previous == nil).accessibilityLabel("Go back one")
                        Button { move(true) } label: { Image(systemName: "chevron.right") }.disabled(current(from: index + 1) == nil).accessibilityLabel("Skip")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
        }
    }

    private func move(_ ahead: Bool) {
        guard let found = ahead ? current(from: (current(from: index)?.index ?? index) + 1)?.index : previous else { return }
        Haptics.select()
        forward = ahead
        // A moment for the direction to take, so the page going away leaves the right way too.
        DispatchQueue.main.async { withAnimation(.snappy(duration: 0.3)) { index = found } }
    }

    private func open(_ i: Int, _ known: Set<String>) -> [String]? { PeopleEdits.open(pairs[i], edits: library.peopleEdits, known: known) }

    /// The first pair at or after `start` that's still a question: an earlier merge may have settled it.
    private func current(from start: Int) -> (index: Int, ids: [String])? {
        guard start < pairs.count else { return nil }
        let known = Set(library.people.map(\.id))
        for i in start..<pairs.count { if let ids = open(i, known) { return (i, ids) } }
        return nil
    }
    private var previous: Int? {
        let known = Set(library.people.map(\.id))
        return (0..<min(index, pairs.count)).last { open($0, known) != nil }
    }

    private func next() {
        forward = true
        if let found = current(from: index)?.index ?? previous { withAnimation(.snappy(duration: 0.3)) { index = found } } else { dismiss() }
    }
}

extension PeopleEdits {
    /// A suggested pair as it stands now, or nil once it's been merged, kept apart or removed.
    static func open(_ pair: [String], edits: PeopleEdits, known: Set<String>) -> [String]? {
        let ids = pair.map(edits.key(for:))
        guard ids.count == 2, ids[0] != ids[1], ids.allSatisfy(known.contains),
              edits.keptApart?.contains(PeopleEdits.pair(ids[0], ids[1])) != true else { return nil }
        return ids
    }
}

/// Pick the other names that are really this person ("Mum", "Mom", "Linda"), then compare them before merging.
struct PersonMerge: View {
    let person: Person
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: [String] = []
    @State private var search = ""
    @State private var path = NavigationPath()

    var body: some View {
        let others = library.people.filter { $0.id != person.id }
        let look = LikelyDoubles.Look(person)
        let similar = search.isEmpty ? others.filter { other in
            let theirs = LikelyDoubles.Look(other)
            return LikelyDoubles.similarNames(look, theirs) || LikelyDoubles.alike(look, theirs)
        } : []
        let ids = Set(similar.map(\.id))
        let rest = others.filter { !ids.contains($0.id) && $0.matches(search) }
        NavigationStack(path: $path) {
            CardList {
                if !similar.isEmpty { Section { ForEach(similar) { row($0) } } header: { SectionLabel("Similar names") } }
                if !rest.isEmpty {
                    Section { ForEach(rest) { row($0) } } header: { if !similar.isEmpty { SectionLabel("Everyone else") } }
                } else if !search.isEmpty {
                    ContentUnavailableView.search(text: search).listRowBackground(Color.clear)
                }
            }
            .listSectionSpacing(14)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search people")
            .safeAreaInset(edge: .bottom, spacing: 0) { if !chosen.isEmpty { compareBar(others) } }
            .navigationTitle("Who else is \(person.name)?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .navigationDestination(for: [String].self) { ids in
                ComparePeople(ids: ids) { dismiss() }
                    .navigationTitle("Same person?").navigationBarTitleDisplayMode(.inline)
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
        }
    }

    private func row(_ other: Person) -> some View {
        let on = chosen.contains(other.id)
        return Button {
            Haptics.select()
            withAnimation(.snappy(duration: 0.2)) { if on { chosen.removeAll { $0 == other.id } } else { chosen.append(other.id) } }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Theme.accent : Theme.ink3)
                PersonRow(person: other)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func compareBar(_ others: [Person]) -> some View {
        let names = [person.name] + chosen.compactMap { id in others.first { $0.id == id }?.name }
        return VStack(spacing: 10) {
            Text(names.joined(separator: " + ")).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 10) {
                Button { path.append([person.id] + chosen) } label: { wide("Compare", filled: false) }
                // You've already picked them by name, so there's no need to compare first.
                Button { library.mergePeople(chosen, into: person.id); Haptics.done(); dismiss() } label: { wide("Merge", filled: true) }
            }
            .buttonStyle(PressStyle())
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .background(BarBackdrop())
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

private func wide(_ title: String, filled: Bool) -> some View {
    Text(title).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .foregroundStyle(filled ? Theme.onFill : Theme.ink)
        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 50)
        .background(filled ? Theme.accentFill : Theme.well, in: Capsule()).contentShape(Capsule())
}

/// Canvas behind pinned buttons, fading out above them so rows don't stop at a hard line.
private struct BarBackdrop: View {
    var body: some View {
        Theme.canvas.ignoresSafeArea()
            .overlay(alignment: .top) {
                LinearGradient(colors: [Theme.canvas.opacity(0), Theme.canvas], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24).offset(y: -24).allowsHitTesting(false)
            }
    }
}
