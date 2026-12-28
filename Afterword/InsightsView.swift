import SwiftUI

/// What keeps coming up in some notes, each with the notes themselves.
struct TopicPattern: Identifiable, Hashable {
    var name: String
    var notes: [UUID]
    var id: String { name }

    /// Most mentioned first, then alphabetically.
    static func gather(from notes: [VoiceNote], limit: Int = 12) -> [TopicPattern] {
        var found: [String: [UUID]] = [:]
        for note in notes.sorted(by: { $0.recordedAt > $1.recordedAt }) {
            for topic in Set(note.topics.map { $0.lowercased() }) where TextAnalysis.isUseful(topic) { found[topic, default: []].append(note.id) }
        }
        let all: [TopicPattern] = found.map { (key: String, value: [UUID]) -> TopicPattern in TopicPattern(name: key, notes: value) }
        let sorted: [TopicPattern] = all.sorted { (a: TopicPattern, b: TopicPattern) -> Bool in
            if a.notes.count != b.notes.count { return a.notes.count > b.notes.count }
            return a.name < b.name
        }
        return Array(sorted.prefix(limit))
    }
}

/// Patterns over a stretch of time: the kinds of feeling, and what they come with. Every row opens its notes.
struct InsightsView: View {
    enum Span: String, CaseIterable, Identifiable {
        case month = "Month", quarter = "3 months", all = "All"
        var id: String { rawValue }
        var days: Int? { self == .month ? 30 : self == .quarter ? 91 : nil }
    }
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var span: Span = .month

    private var notes: [VoiceNote] {
        guard let days = span.days else { return library.notes }
        let start = Date().addingTimeInterval(-Double(days) * 86_400)
        return library.notes.filter { $0.recordedAt >= start }
    }

    var body: some View {
        NavigationStack {
            let notes = self.notes
            let shares = FeelingArea.shares(of: notes)
            let topics = TopicPattern.gather(from: notes)
            CardList {
                Section {
                    Picker("Time", selection: $span.animation(.snappy)) { ForEach(Span.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    if shares.isEmpty {
                        Text(library.notes.isEmpty ? "Patterns appear as you record." : "No reflections in this time yet.").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            AreaStrip(shares: shares, height: 14)
                            WrapLayout(spacing: 16) {
                                ForEach(shares) { part in
                                    HStack(spacing: 6) {
                                        Circle().fill(part.area.color).frame(width: 9, height: 9)
                                        Text(part.area.plainName).font(.footnote.weight(.semibold)).foregroundStyle(part.area.textColor)
                                    }
                                    .fixedSize()
                                }
                            }
                            .accessibilityHidden(true)
                        }
                        .padding(.vertical, 8)
                    }
                }
                if !topics.isEmpty {
                    Section {
                        ForEach(topics) { topic in
                            NavigationLink(value: topic) {
                                PatternRow(name: topic.name.localizedCapitalized, shares: felt(topic.notes), count: topic.notes.count)
                            }
                        }
                    } header: { SectionLabel("What comes up") }
                }
                if !library.people.isEmpty {
                    Section {
                        NavigationLink { PeopleFeelingsView(notes: Set(notes.map(\.id))) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.2").foregroundStyle(Theme.accent)
                                Text("Feelings around people")
                            }
                        }
                    }
                }
            }
            .listSectionSpacing(16)
            .edgeFades(top: false)
            .navigationTitle("Patterns")
            .navigationDestination(for: TopicPattern.self) { TopicNotesView(topic: $0) }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .navigationDestination(for: String.self) { PersonView(id: $0) }
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
    }

    private func felt(_ ids: [UUID]) -> [AreaShare] {
        let wanted = Set(ids)
        return FeelingArea.shares(of: library.notes.filter { wanted.contains($0.id) })
    }
}

/// A name, how it felt as a strip, and how many notes.
struct PatternRow: View {
    let name: String
    let shares: [AreaShare]
    let count: Int
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        // Side by side, or the strip on its own line when the text is very large.
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 12) {
            layout {
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(size.isAccessibilitySize ? 2 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                AreaStrip(shares: shares).frame(maxWidth: .infinity)
            }
            Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 22, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// The notes behind a topic.
struct TopicNotesView: View {
    let topic: TopicPattern
    @EnvironmentObject private var library: LibraryStore
    var body: some View {
        let wanted = Set(topic.notes)
        let notes = library.notes.filter { wanted.contains($0.id) }.sorted { $0.recordedAt > $1.recordedAt }
        CardList(top: 0) {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(topic.name.localizedCapitalized).font(Theme.Fonts.title)
                    AreaStrip(shares: FeelingArea.shares(of: notes))
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 14).padding(.bottom, 12).padding(.horizontal, 2)
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            Section { ForEach(notes) { note in NavigationLink(value: note.id) { NoteRow(note: note) } } }
                header: { SectionLabel("\(notes.count) \(notes.count == 1 ? "note" : "notes")") }
        }
        .edgeFades()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// How the notes about each person felt.
struct PeopleFeelingsView: View {
    let notes: Set<UUID>
    @EnvironmentObject private var library: LibraryStore
    var body: some View {
        let byID = Dictionary(library.notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        CardList {
            Section {
                ForEach(library.people) { person in
                    let mine = person.notes.filter(notes.contains).compactMap { byID[$0] }
                    if !mine.isEmpty {
                        NavigationLink(value: person.id) { PatternRow(name: person.name, shares: FeelingArea.shares(of: mine), count: mine.count) }
                    }
                }
            }
        }
        .edgeFades()
        .navigationTitle("Feelings around people")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension FeelingArea {
    /// The family a note mostly felt like: its strongest feeling, or the mood you gave it.
    static func of(_ note: VoiceNote) -> FeelingArea? {
        if let top = note.insight?.mix.first, let area = FeelingColor.area(of: top.feeling) { return area }
        switch note.mood != .unassigned ? note.mood : (note.insight?.suggestedMood ?? .unassigned) {
        case .happy, .excited: return .highPleasant
        case .calm: return .lowPleasant
        case .sad: return .lowUnpleasant
        case .anxious, .frustrated: return .highUnpleasant
        case .mixed, .unassigned: return nil
        }
    }
    /// A friendly name for the family: "Tense", "Bright", "Heavy", "Settled".
    var plainName: String {
        switch self {
        case .highUnpleasant: "Tense"
        case .highPleasant: "Bright"
        case .lowUnpleasant: "Heavy"
        case .lowPleasant: "Settled"
        }
    }
}
