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
    struct Day: Identifiable { let date: Date; let notes: [VoiceNote]; var id: Date { date } }
    struct WeekMood: Identifiable { let week: Date; let mood: Mood; let count: Int; var id: String { "\(week.timeIntervalSince1970)-\(mood.rawValue)" } }

    /// Notes grouped by the day they were recorded, newest day and newest note first.
    static func days(_ notes: [VoiceNote], calendar: Calendar = .current) -> [Day] {
        Dictionary(grouping: notes) { calendar.startOfDay(for: $0.recordedAt) }
            .map { Day(date: $0.key, notes: $0.value.sorted { $0.recordedAt > $1.recordedAt }) }
            .sorted { $0.date > $1.date }
    }

    /// How many notes carry each mood label, per week, for the `weeks` weeks ending with `now`'s week.
    static func weeklyMoods(_ notes: [VoiceNote], weeks: Int = 12, now: Date = Date(), calendar: Calendar = .current) -> [WeekMood] {
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start,
              let firstWeek = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek) else { return [] }
        var counts: [Date: [Mood: Int]] = [:]
        for note in notes where note.mood != .unassigned {
            guard let week = calendar.dateInterval(of: .weekOfYear, for: note.recordedAt)?.start,
                  week >= firstWeek, week <= thisWeek else { continue }
            counts[week, default: [:]][note.mood, default: 0] += 1
        }
        return counts.keys.sorted().flatMap { week in
            Mood.labeled.compactMap { mood in counts[week]?[mood].map { WeekMood(week: week, mood: mood, count: $0) } }
        }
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
    private var days: [History.Day] { History.days(library.notes) }
    private var weekly: [History.WeekMood] { History.weeklyMoods(library.notes) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if weekly.isEmpty {
                        Text("Add a mood to your notes to see how you've felt over the last 12 weeks.")
                            .foregroundStyle(.secondary)
                    } else {
                        moodChart
                    }
                } header: {
                    Text("Your moods · last 12 weeks")
                } footer: {
                    if let common = History.mostCommonMood(library.notes) {
                        Text("Most often: \(common.label). Moods are the labels you chose.")
                    }
                }
                Section {
                    weekCard
                } header: {
                    Label("Your week with Euno", systemImage: "sparkles")
                }
                if days.isEmpty {
                    ContentUnavailableView("No recordings yet", systemImage: "clock",
                        description: Text("Your notes appear here by the day you recorded them."))
                }
                ForEach(days) { day in
                    Section {
                        ForEach(day.notes) { note in
                            NavigationLink(value: note.id) { HistoryRow(note: note) }
                        }
                    } header: {
                        DayHeader(day: day)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CalmBackground())
            .navigationTitle("History")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    @ViewBuilder private var weekCard: some View {
        if reflectingOnWeek {
            HStack(spacing: 10) { ProgressView(); Text("Looking back over your week…").foregroundStyle(.secondary) }
        } else if let weekReflection {
            Text(weekReflection)
            Button("Reflect again") { Task { await reflectOnWeek() } }.font(.subheadline)
        } else if lastSevenDays.isEmpty {
            Text("Record or import a few notes this week and Euno can reflect on them with you.").foregroundStyle(.secondary)
        } else if !Companion.aiAvailable {
            Text(Companion.unavailableReason ?? "Weekly reflections need Apple Intelligence.").foregroundStyle(.secondary)
        } else {
            Text("A gentle look back at \(lastSevenDays.count) \(lastSevenDays.count == 1 ? "note" : "notes") from the last 7 days.")
                .foregroundStyle(.secondary)
            Button { Task { await reflectOnWeek() } } label: { Label("Reflect on my week", systemImage: "sparkles") }
                .buttonStyle(.borderedProminent)
        }
    }

    private func reflectOnWeek() async {
        reflectingOnWeek = true
        defer { reflectingOnWeek = false }
        weekReflection = await Companion.weekReflection(notes: lastSevenDays)
            ?? "Euno couldn't reflect on this week just now. Try again in a moment."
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

private struct DayHeader: View {
    let day: History.Day
    var body: some View {
        HStack {
            Text(day.date, format: .dateTime.weekday(.wide).month(.wide).day().year())
            Spacer()
            HStack(spacing: 3) {
                ForEach(day.notes.filter { $0.mood != .unassigned }) { note in
                    Circle().fill(note.mood.color).frame(width: 8, height: 8)
                }
            }.accessibilityHidden(true)
        }
    }
}

private struct HistoryRow: View {
    let note: VoiceNote
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(note.mood.color.opacity(note.mood == .unassigned ? 0.3 : 1))
                .frame(width: 4).padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(note.title).font(.headline).lineLimit(1)
                    Spacer()
                    Text(note.recordedAt, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
                }
                if !note.transcript.isEmpty {
                    Text(note.transcript).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 6) {
                    if note.mood == .unassigned, let suggestion = note.insight?.suggestedMood {
                        MoodChip(mood: suggestion, suggested: true)
                    } else {
                        MoodChip(mood: note.mood)
                    }
                    if !note.topics.isEmpty {
                        Text(note.topics.prefix(3).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
