import SwiftUI

/// Two or more people side by side: who they are, Afterword's short read on each, and what you've said about them.
/// Each row lines up across the columns, so the same thing is always next to its counterpart.
struct ComparePeople: View {
    let ids: [String]
    /// Called once they're merged, or you say they're different people.
    let decided: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dynamicTypeSize) private var size
    @State private var overviewsOpen = false
    @State private var mentionsOpen = false
    @State private var naming = false

    var body: some View {
        let everyone = library.people
        let people = ids.compactMap { id in everyone.first { $0.id == id } }
        let byID = Dictionary(library.notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mentions = people.map { person in person.notes.compactMap { byID[$0] } }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                let together = shared(people)
                if together > 0 {
                    Text("\(people.count == 2 ? "Both" : "Some of them") come up in \(together == 1 ? "one of the same notes" : "\(together) of the same notes"), so they may be different people.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, Theme.Space.margin)
                }
                if size.isAccessibilitySize {
                    ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                        VStack(spacing: 10) { who(person); overview(person); said(person, mentions[index]) }
                    }
                    .padding(.horizontal, 16)
                } else if people.count == 2 {
                    rows(people, mentions, width: nil).padding(.horizontal, 16)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) { rows(people, mentions, width: 164).padding(.horizontal, 16) }
                }
            }
            .padding(.top, 8).padding(.bottom, 28)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.ink)
        .safeAreaInset(edge: .bottom, spacing: 0) { if people.count > 1 { actions(people) } }
    }

    private func rows(_ people: [Person], _ mentions: [[VoiceNote]], width: CGFloat?) -> some View {
        VStack(spacing: 10) {
            row { ForEach(people) { who($0).frame(width: width) } }
            row { ForEach(people) { overview($0).frame(width: width) } }
            row { ForEach(Array(people.enumerated()), id: \.element.id) { index, person in said(person, mentions[index]).frame(width: width) } }
        }
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10, content: content).fixedSize(horizontal: false, vertical: true)
    }

    private func who(_ person: Person) -> some View {
        VStack(spacing: 4) {
            PersonAvatar(name: person.name, size: 54, shares: person.shares).padding(.bottom, 4)
            Text(person.name).font(Theme.Fonts.rowTitle).lineLimit(2)
            if let relation = person.relation { Text(relation).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            Text("\(person.notes.count) \(person.notes.count == 1 ? "note" : "notes")\n\(ComparePeople.span(person))").font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .modifier(CompareCard(alignment: .top))
        .accessibilityElement(children: .combine)
    }

    /// Written when you open this, if it hasn't been already or their notes have changed.
    private func overview(_ person: Person) -> some View {
        let summary = library.personSummaries[person.id]
        let loading = library.summarizingPeople.contains(person.id)
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Overview", ai: true)
            if let summary {
                Text(summary.text).font(.footnote).lineSpacing(2).lineLimit(overviewsOpen ? nil : 9).opacity(loading ? 0.5 : 1)
                if summary.text.count > 190 { more(overviewsOpen ? "Less" : "More") { overviewsOpen.toggle() } }
            } else if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 90)
            } else {
                Text("No overview yet").font(.footnote).foregroundStyle(.secondary)
                if library.deepReflectionAvailable { more("Try again") { Task { await library.summarize(person) } } }
            }
        }
        .modifier(CompareCard(alignment: .topLeading))
        .task(id: PersonSummary.fingerprint(for: person)) { await library.summarize(person) }
    }

    /// The words where they come up, newest first. Each opens its note.
    private func said(_ person: Person, _ notes: [VoiceNote]) -> some View {
        let words = person.mentionWords
        return VStack(alignment: .leading, spacing: 14) {
            SectionLabel("Mentioned")
            ForEach(mentionsOpen ? notes : Array(notes.prefix(3))) { note in
                NavigationLink(value: note.id) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year())).font(.caption).foregroundStyle(.secondary)
                        mention(note, words)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
            if notes.count > 3 { more(mentionsOpen ? "Less" : "All \(notes.count)") { mentionsOpen.toggle() } }
        }
        .modifier(CompareCard(alignment: .topLeading))
    }

    /// Your own words if they name them, otherwise what the note was about.
    @ViewBuilder private func mention(_ note: VoiceNote, _ words: [String]) -> some View {
        if let quote = PersonMentions.snippets(in: note.transcript, words: words, limit: 1).first {
            Text(PersonNoteRow.highlighted(quote, words: words, style: .footnote))
                .font(.system(.footnote, design: .serif).italic()).foregroundStyle(Theme.ink2).lineLimit(6)
        } else {
            Text(PersonMentions.whatWasSaid(in: note.insight, words: words).first ?? note.insight?.summary ?? note.title)
                .font(.footnote).foregroundStyle(Theme.ink2).lineLimit(6)
        }
    }

    private func more(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title) { withAnimation(.snappy) { action() } }
            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent).buttonStyle(.plain)
            .frame(minHeight: 28).contentShape(Rectangle())
    }

    private func actions(_ people: [Person]) -> some View {
        HStack(spacing: 10) {
            Button {
                for (i, a) in people.enumerated() { for b in people.dropFirst(i + 1) { library.keepApart(a.id, b.id) } }
                decided()
            } label: { wide("Keep both", filled: false) }
            Button { naming = true } label: { wide("Merge", filled: true) }
                .confirmationDialog("Which name should they have?", isPresented: $naming, titleVisibility: .visible) {
                    ForEach(people) { person in
                        Button(person.name) {
                            Haptics.done()
                            library.mergePeople(people.map(\.id).filter { $0 != person.id }, into: person.id)
                            decided()
                        }
                    }
                } message: { Text("You can separate them again on their page.") }
        }
        .buttonStyle(PressStyle())
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .background(BarBackdrop())
    }

    private func wide(_ title: String, filled: Bool) -> some View {
        Text(title == "Keep both" && ids.count > 2 ? "Keep all" : title).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(filled ? Theme.onFill : Theme.ink)
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 50)
            .background(filled ? Theme.accentFill : Theme.well, in: Capsule()).contentShape(Capsule())
    }

    /// How many notes name more than one of them.
    private func shared(_ people: [Person]) -> Int {
        var counts: [UUID: Int] = [:]
        for person in people { for note in person.notes { counts[note, default: 0] += 1 } }
        return counts.values.filter { $0 > 1 }.count
    }

    /// "Mar 2025 – Dec 2026", or one month.
    static func span(_ person: Person) -> String {
        let style = Date.FormatStyle().month(.abbreviated).year()
        let first = person.first.formatted(style), last = person.last.formatted(style)
        return first == last ? last : "\(first) – \(last)"
    }
}

private struct CompareCard: ViewModifier {
    let alignment: Alignment
    func body(content: Content) -> some View {
        content.padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Goes through every pair that might be one person, one after another.
struct DoublesReview: View {
    let pairs: [[String]]
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0

    var body: some View {
        NavigationStack {
            Group {
                if let ids = current(from: index)?.ids {
                    ComparePeople(ids: ids) { next() }
                        .id(ids).transition(.opacity)
                } else { Color.clear }
            }
            .background(Theme.canvas)
            .navigationTitle("Same person?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if current(from: index + 1) != nil {
                    ToolbarItem(placement: .primaryAction) { Button("Skip") { withAnimation { index += 1 } } }
                }
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
        }
    }

    /// The first pair at or after `start` that's still a question: an earlier merge may have settled it.
    private func current(from start: Int) -> (index: Int, ids: [String])? {
        guard start < pairs.count else { return nil }
        let known = Set(library.people.map(\.id))
        for i in start..<pairs.count {
            if let ids = PeopleEdits.open(pairs[i], edits: library.peopleEdits, known: known) { return (i, ids) }
        }
        return nil
    }

    private func next() {
        if let found = current(from: index) { withAnimation { index = found.index } } else { dismiss() }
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
            Button { path.append([person.id] + chosen) } label: {
                Text("Compare").font(.body.weight(.semibold)).foregroundStyle(Theme.onFill)
                    .frame(maxWidth: .infinity, minHeight: 48).background(Theme.accentFill, in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .background(BarBackdrop())
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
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
