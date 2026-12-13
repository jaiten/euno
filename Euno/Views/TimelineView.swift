import SwiftUI

/// Date presets for search and the timeline.
enum DatePreset: String, CaseIterable, Identifiable {
    case all, week, days30, month, lastMonth, year, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All time"
        case .week: "This week"
        case .days30: "Last 30 days"
        case .month: "This month"
        case .lastMonth: "Last month"
        case .year: "This year"
        case .custom: "Custom…"
        }
    }
    func range(custom: ClosedRange<Date>) -> DayRange {
        let phrase: String
        switch self {
        case .all: return .all
        case .custom: return DayRange(from: DayKey.string(custom.lowerBound), to: DayKey.string(custom.upperBound))
        case .week: phrase = "this week"
        case .days30: phrase = "last 30 days"
        case .month: phrase = "this month"
        case .lastMonth: phrase = "last month"
        case .year: phrase = "this year"
        }
        return DateRangeParser.parse(phrase)?.range ?? .all
    }
}

/// Every entry by day, with search across transcripts, summaries and titles, and filters for dates, people,
/// topics and mood. Typing a date phrase ("in March", "last week") also sets the range.
struct TimelineView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var text = ""
    @State private var preset: DatePreset = .all
    @State private var customRange = Calendar.current.date(byAdding: .month, value: -1, to: Date())!...Date()
    @State private var showCustom = false
    @State private var people: [Person] = []
    @State private var topics: [Topic] = []
    @State private var personIDs: Set<Int64> = []
    @State private var topicNames: Set<String> = []
    @State private var mood: ClosedRange<Int>?
    @State private var pinnedOnly = false
    @State private var days: [TimelineDay] = []
    @State private var hits: [SearchHit] = []

    private var parsed: DateRangeParser.Result? { DateRangeParser.parse(text) }
    private var range: DayRange { parsed?.range ?? preset.range(custom: customRange) }
    private var searchText: String { parsed?.remainder ?? text }
    private var filtering: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty || !personIDs.isEmpty || !topicNames.isEmpty || mood != nil || pinnedOnly
    }

    var body: some View {
        NavigationStack {
            List {
                Section { filterBar.listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)) }
                if filtering {
                    Section(hits.isEmpty ? "No matches" : "\(hits.count) \(hits.count == 1 ? "match" : "matches") · \(range.displayLabel)") {
                        ForEach(hits) { hit in
                            NavigationLink(value: hit.entry.id) { HitRow(hit: hit) }
                        }
                    }
                } else if days.isEmpty {
                    ContentUnavailableView("Nothing here yet", systemImage: "calendar",
                                           description: Text("Processed notes and check-ins appear here by day."))
                } else {
                    ForEach(days) { day in
                        Section {
                            ForEach(day.entries) { entry in
                                NavigationLink(value: entry.id) { EntryRow(entry: entry) }
                            }
                            if day.entries.isEmpty {
                                Text("Check-in only").font(.subheadline).foregroundStyle(.secondary)
                            }
                        } header: {
                            HStack {
                                Text(DayKey.display(day.day))
                                Spacer()
                                if let mood = day.averageMood { MoodBadge(score: mood) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Timeline")
            .searchable(text: $text, prompt: "Search words, or try “work last month”")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .task(id: reloadKey) { reload() }
            .sheet(isPresented: $showCustom) { customSheet }
        }
    }

    private var reloadKey: String {
        [text, preset.rawValue, "\(customRange)", "\(personIDs.sorted())", "\(topicNames.sorted())", "\(String(describing: mood))",
         "\(pinnedOnly)", "\(library.journalRevision)"].joined(separator: "|")
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Dates", selection: $preset) { ForEach(DatePreset.allCases) { Text($0.title).tag($0) } }
                } label: {
                    Chip(text: parsed != nil ? range.displayLabel : preset == .custom ? range.displayLabel : preset.title, systemImage: "calendar",
                         tint: preset == .all && parsed == nil ? .secondary : .accentColor)
                }
                .onChange(of: preset) { _, value in if value == .custom { showCustom = true } }
                Menu {
                    Button("Any mood") { mood = nil }
                    Button("Good days (4–5)") { mood = 4...5 }
                    Button("Okay days (3)") { mood = 3...3 }
                    Button("Hard days (1–2)") { mood = 1...2 }
                } label: {
                    Chip(text: moodTitle, systemImage: "sun.max", tint: mood == nil ? .secondary : .accentColor)
                }
                if !people.isEmpty {
                    Menu {
                        ForEach(people) { person in
                            Toggle(person.name, isOn: Binding(get: { personIDs.contains(person.id) },
                                                              set: { if $0 { personIDs.insert(person.id) } else { personIDs.remove(person.id) } }))
                        }
                    } label: {
                        Chip(text: personIDs.isEmpty ? "People" : "\(personIDs.count) people", systemImage: "person.2",
                             tint: personIDs.isEmpty ? .secondary : .accentColor)
                    }
                }
                if !topics.isEmpty {
                    Menu {
                        ForEach(topics.prefix(40)) { topic in
                            Toggle(topic.name, isOn: Binding(get: { topicNames.contains(topic.name) },
                                                             set: { if $0 { topicNames.insert(topic.name) } else { topicNames.remove(topic.name) } }))
                        }
                    } label: {
                        Chip(text: topicNames.isEmpty ? "Topics" : "\(topicNames.count) topics", systemImage: "tag",
                             tint: topicNames.isEmpty ? .secondary : .accentColor)
                    }
                }
                Button { pinnedOnly.toggle() } label: {
                    Chip(text: "Pinned", systemImage: pinnedOnly ? "pin.fill" : "pin", tint: pinnedOnly ? .accentColor : .secondary)
                }
                .buttonStyle(.plain)
                if filtering || preset != .all {
                    Button("Clear") {
                        text = ""; preset = .all; personIDs = []; topicNames = []; mood = nil; pinnedOnly = false
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private var moodTitle: String {
        guard let mood else { return "Mood" }
        if mood == 4...5 { return "Good days" }
        if mood == 3...3 { return "Okay days" }
        return "Hard days"
    }

    private var customSheet: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: Binding(get: { customRange.lowerBound },
                                                      set: { customRange = $0...max($0, customRange.upperBound) }), displayedComponents: .date)
                DatePicker("To", selection: Binding(get: { customRange.upperBound },
                                                    set: { customRange = min(customRange.lowerBound, $0)...$0 }), displayedComponents: .date)
            }
            .navigationTitle("Date range")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { showCustom = false } }
        }
        .presentationDetents([.medium])
    }

    private func reload() {
        guard let journal = library.journal else { return }
        people = (try? journal.people()) ?? []
        topics = (try? journal.topics()) ?? []
        if filtering {
            hits = (try? journal.search(SearchQuery(text: searchText, range: range, personIDs: personIDs, topics: topicNames,
                                                    mood: mood, pinnedOnly: pinnedOnly))) ?? []
        } else {
            days = (try? journal.timeline(in: range)) ?? []
        }
    }
}

struct EntryRow: View {
    let entry: JournalEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if entry.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange).imageScale(.small) }
                if entry.kind != .journal { Image(systemName: entry.kind == .therapy ? "person.2.wave.2" : "person.3").imageScale(.small).foregroundStyle(.secondary) }
                Text(entry.title).font(.headline).lineLimit(1)
                Spacer()
                Text(entry.recordedAt, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
            Text(entry.summary ?? entry.transcript).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(.vertical, 2)
    }
}

struct HitRow: View {
    let hit: SearchHit
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(hit.entry.title).font(.headline).lineLimit(1)
                Spacer()
                if let mood = hit.mood { MoodBadge(score: mood) }
            }
            SnippetText(snippet: hit.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            HStack(spacing: 4) {
                Text(DayKey.display(hit.entry.day))
                if let start = hit.segmentStart { Text("· at \(timestamp(start))") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
