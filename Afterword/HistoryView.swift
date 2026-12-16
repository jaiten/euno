import Charts
import SwiftUI

extension Mood {
    var label: String { self == .unassigned ? "No mood" : rawValue.capitalized }
    var color: Color {
        switch self {
        case .unassigned: .gray
        case .happy: .yellow
        case .excited: .orange
        case .calm: .teal
        case .sad: .blue
        case .anxious: .purple
        case .frustrated: .red
        case .mixed: .brown
        }
    }
    static var labeled: [Mood] { allCases.filter { $0 != .unassigned } }
}

/// Pure grouping logic for the History screen, kept separate so it can be tested.
enum History {
    struct WeekMood: Identifiable { let week: Date; let mood: Mood; let count: Int; var id: String { "\(week.timeIntervalSince1970)-\(mood.rawValue)" } }

    /// How many notes carry each mood label, per week, for the `weeks` weeks ending with `now`'s week.
    static func weeklyMoods(_ notes: [VoiceNote], weeks: Int = 12, now: Date = Date(), calendar: Calendar = .current) -> [WeekMood] {
        weeklyMoods(notes.map { ($0.recordedAt, $0.mood) }, weeks: weeks, now: now, calendar: calendar)
    }

    /// Same, for any dated moods (notes and check-ins together).
    static func weeklyMoods(_ entries: [(date: Date, mood: Mood)], weeks: Int = 12, now: Date = Date(), calendar: Calendar = .current) -> [WeekMood] {
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start,
              let firstWeek = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek) else { return [] }
        var counts: [Date: [Mood: Int]] = [:]
        for entry in entries where entry.mood != .unassigned {
            guard let week = calendar.dateInterval(of: .weekOfYear, for: entry.date)?.start,
                  week >= firstWeek, week <= thisWeek else { continue }
            counts[week, default: [:]][entry.mood, default: 0] += 1
        }
        return counts.keys.sorted().flatMap { week in
            Mood.labeled.compactMap { mood in counts[week]?[mood].map { WeekMood(week: week, mood: mood, count: $0) } }
        }
    }

    /// The mood to show for a note: the person's own label, otherwise the one the AI perceived.
    static func mood(of note: VoiceNote) -> (mood: Mood, perceived: Bool)? {
        if note.mood != .unassigned { return (note.mood, false) }
        return note.insight?.suggestedMood.map { ($0, true) }
    }

    struct Day: Identifiable { let date: Date; let notes: [VoiceNote]; var id: Date { date } }

    /// Notes grouped by the day they were recorded, newest day and newest note first.
    static func timeline(_ notes: [VoiceNote], limit: Int = 60, calendar: Calendar = .current) -> [Day] {
        let recent = notes.filter { $0.status != .failed }.sorted { $0.recordedAt > $1.recordedAt }.prefix(limit)
        let days = Dictionary(grouping: recent) { calendar.startOfDay(for: $0.recordedAt) }
        return days.keys.sorted(by: >).map { Day(date: $0, notes: days[$0]!.sorted { $0.recordedAt > $1.recordedAt }) }
    }

    /// The most frequent mood label among notes, ties broken by the order moods are listed in.
    static func mostCommonMood(_ notes: [VoiceNote]) -> Mood? {
        let labeled = notes.filter { $0.mood != .unassigned }
        return Mood.labeled.max { a, b in
            labeled.filter { $0.mood == a }.count < labeled.filter { $0.mood == b }.count
        }.flatMap { mood in labeled.contains { $0.mood == mood } ? mood : nil }
    }
}

struct HistoryView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var weekReflection: String?
    @State private var reflectingOnWeek = false
    private var lastSevenDays: [VoiceNote] {
        let start = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        return library.notes.filter { $0.recordedAt >= start && !$0.transcript.isEmpty }
    }
    private var lastSevenDaysCheckIns: [CheckIn] {
        let start = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        return library.checkIns.filter { $0.date >= start }
    }
    private var weekly: [History.WeekMood] {
        History.weeklyMoods(library.notes.map { ($0.recordedAt, History.mood(of: $0)?.mood ?? .unassigned) }
                            + library.checkIns.map { ($0.date, $0.mood) })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if weekly.isEmpty {
                        Text("Check in or add a mood to your notes to see how you've felt over the last 12 weeks.")
                            .foregroundStyle(.secondary)
                    } else {
                        moodChart
                    }
                } header: {
                    Text("Moods, last 12 weeks")
                } footer: {
                    if let common = History.mostCommonMood(library.notes) {
                        Text("Most often in notes: \(common.label). ")
                    }
                    Text("From your check-ins and notes: your own mood label where you chose one, otherwise the mood Afterword perceived.")
                }
                timelineSections
                CheckInsSection()
                Section {
                    weekCard
                } header: {
                    Text("This week")
                }
            }
            .navigationTitle("History")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .listStyle(.insetGrouped)
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
    }

    @ViewBuilder private var timelineSections: some View {
        let days = History.timeline(library.notes)
        if !days.isEmpty {
            Section {
                ForEach(days) { day in
                    Text(day.date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .listRowSeparator(.hidden, edges: .bottom)
                    ForEach(day.notes) { note in
                        NavigationLink(value: note.id) { TimelineRow(note: note) }
                    }
                }
            } header: {
                Text("Voice notes")
            } footer: {
                Text("When each note was recorded, with your mood or, marked with ?, the mood and feelings Afterword perceived.")
            }
        }
    }

    @ViewBuilder private var weekCard: some View {
        if reflectingOnWeek {
            HStack(spacing: 10) { ProgressView(); Text("Looking back over your week…").foregroundStyle(.secondary) }
        } else if let weekReflection {
            Text(weekReflection)
            Button("Reflect Again") { Task { await reflectOnWeek() } }
        } else if lastSevenDays.isEmpty && lastSevenDaysCheckIns.isEmpty {
            Text("Record a few notes or check in this week and Afterword can reflect on them with you.").foregroundStyle(.secondary)
        } else if !Companion.aiAvailable {
            Text(Companion.unavailableReason ?? "Weekly reflections need an AI model.").foregroundStyle(.secondary)
        } else {
            Text("A gentle look back at \(weekSummary) from the last 7 days.")
                .foregroundStyle(.secondary)
            Button { Task { await reflectOnWeek() } } label: { Label("Reflect on My Week", systemImage: "sparkles") }
        }
    }

    private var weekSummary: String {
        var parts: [String] = []
        if !lastSevenDays.isEmpty { parts.append("\(lastSevenDays.count) \(lastSevenDays.count == 1 ? "note" : "notes")") }
        if !lastSevenDaysCheckIns.isEmpty { parts.append("\(lastSevenDaysCheckIns.count) \(lastSevenDaysCheckIns.count == 1 ? "check-in" : "check-ins")") }
        return parts.joined(separator: " and ")
    }

    private func reflectOnWeek() async {
        reflectingOnWeek = true
        defer { reflectingOnWeek = false }
        weekReflection = await Companion.weekReflection(notes: lastSevenDays, memories: library.memories.map(\.text), checkIns: lastSevenDaysCheckIns)
            ?? "Afterword couldn't reflect on this week just now. Try again in a moment."
    }

    private var moodChart: some View {
        Chart(weekly) { item in
            BarMark(x: .value("Week", item.week, unit: .weekOfYear), y: .value("Notes", item.count))
                .foregroundStyle(by: .value("Mood", item.mood.label))
        }
        .chartForegroundStyleScale(domain: Mood.labeled.map(\.label), range: Mood.labeled.map(\.color))
        .chartXAxis { AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
        .chartYAxis { AxisMarks(position: .leading) }
        .frame(height: 180)
        .padding(.vertical, 8)
        .accessibilityLabel("Mood labels per week")
    }
}

/// One note in the History timeline: when it was recorded, its mood and the feelings the AI heard.
struct TimelineRow: View {
    let note: VoiceNote
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(note.recordedAt.formatted(date: .omitted, time: .shortened))
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(note.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                HStack(spacing: 8) {
                    if let shown = History.mood(of: note) { MoodBadge(mood: shown.mood, suggested: shown.perceived) }
                    if let feelings = note.insight?.feelings, !feelings.isEmpty {
                        Text(feelings.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if History.mood(of: note) == nil && note.insight == nil {
                    Text(note.status == .ready ? "Not reflected on yet" : "Waiting to be analysed")
                        .font(.footnote).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            AIStatusIcon(note: note)
        }
        .accessibilityElement(children: .combine)
    }
}
