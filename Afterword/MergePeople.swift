import SwiftUI

/// Two or more people next to each other, with what you've said about each, so you can tell whether they're one person.
/// Tap whose name to keep, then merge.
struct ComparePeople: View {
    let ids: [String]
    /// Called with true once they're merged, false when you say they're different people.
    let decided: (Bool) -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dynamicTypeSize) private var size
    @State private var keep: String?
    @State private var open: Set<String> = []

    var body: some View {
        let everyone = library.people
        let people = ids.compactMap { id in everyone.first { $0.id == id } }
        let kept = people.first { $0.id == keep } ?? people.first
        CardList {
            Section {
                cards(people, kept: kept)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            } footer: {
                let together = shared(people)
                if together > 0 {
                    Text("\(people.count == 2 ? "Both" : "Some of them") come up in \(together == 1 ? "one of the same notes" : "\(together) of the same notes"), so they may be different people.")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(people) { person in
                let notes = notes(of: person)
                let all = open.contains(person.id)
                Section {
                    ForEach(all ? notes : Array(notes.prefix(2))) { note in
                        NavigationLink(value: note.id) { PersonNoteRow(note: note, words: person.mentionWords) }
                    }
                    if notes.count > 2 {
                        Button(all ? "Show less" : "Show all \(notes.count) notes") {
                            withAnimation(.snappy) { if all { open.remove(person.id) } else { open.insert(person.id) } }
                        }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                } header: { SectionLabel("What you've said about \(person.name)") }
            }
        }
        .listSectionSpacing(14)
        .safeAreaInset(edge: .bottom, spacing: 0) { if people.count > 1, let kept { actions(people, kept: kept) } }
    }

    @ViewBuilder private func cards(_ people: [Person], kept: Person?) -> some View {
        if size.isAccessibilitySize {
            VStack(spacing: 10) { ForEach(people) { card($0, kept: $0.id == kept?.id) } }
        } else if people.count <= 2 {
            HStack(alignment: .top, spacing: 10) { ForEach(people) { card($0, kept: $0.id == kept?.id) } }.fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) { ForEach(people) { card($0, kept: $0.id == kept?.id).frame(width: 156) } }
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func card(_ person: Person, kept: Bool) -> some View {
        Button { Haptics.select(); withAnimation(.snappy(duration: 0.2)) { keep = person.id } } label: {
            VStack(spacing: 5) {
                PersonAvatar(name: person.name, size: 54, shares: person.shares).padding(.bottom, 3)
                Text(person.name).font(Theme.Fonts.rowTitle).multilineTextAlignment(.center).lineLimit(2)
                Text(person.relation ?? "No relationship").font(.subheadline).foregroundStyle(person.relation == nil ? Theme.ink3 : Theme.ink2).lineLimit(1)
                Text("\(person.notes.count) \(person.notes.count == 1 ? "note" : "notes")").font(.footnote).foregroundStyle(.secondary)
                Text(ComparePeople.span(person)).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if !person.feelings.isEmpty {
                    FeelingWords.text(person.feelings.prefix(2).map { FeelingShare(feeling: $0, share: 0.5) })
                        .font(.footnote.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2)
                }
                Spacer(minLength: 6)
                HStack(spacing: 6) { Image(systemName: kept ? "checkmark.circle.fill" : "circle"); Text("Keep name") }
                    .font(.footnote.weight(.semibold)).foregroundStyle(kept ? Theme.accent : Theme.ink3)
            }
            .padding(.horizontal, 10).padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 27, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 27, style: .continuous).strokeBorder(kept ? Theme.accent : .clear, lineWidth: 2) }
            .contentShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(kept ? .isSelected : [])
    }

    private func actions(_ people: [Person], kept: Person) -> some View {
        VStack(spacing: 8) {
            Button {
                Haptics.done()
                library.mergePeople(people.map(\.id).filter { $0 != kept.id }, into: kept.id)
                decided(true)
            } label: { wide("Merge as \(kept.name)", filled: true) }
            Button {
                for (i, a) in people.enumerated() { for b in people.dropFirst(i + 1) { library.keepApart(a.id, b.id) } }
                decided(false)
            } label: { wide("Different people", filled: false) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .background(BarBackdrop())
    }

    private func wide(_ title: String, filled: Bool) -> some View {
        Text(title).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(filled ? Theme.onFill : Theme.ink)
            .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 48)
            .background(filled ? Theme.accentFill : Theme.well, in: Capsule()).contentShape(Capsule())
    }

    private func notes(of person: Person) -> [VoiceNote] {
        let wanted = Set(person.notes)
        return library.notes.filter { wanted.contains($0.id) }.sorted { $0.recordedAt > $1.recordedAt }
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
                    ComparePeople(ids: ids) { _ in next() }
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
                ComparePeople(ids: ids) { _ in dismiss() }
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
