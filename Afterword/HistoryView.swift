import Charts
import SwiftUI

extension Mood {
    var label: String { self == .unassigned ? "No mood" : rawValue.capitalized }
    var color: Color {
        switch self {
        case .unassigned: Theme.ink3
        case .happy, .excited: Theme.Palette.gold
        case .calm: Theme.Palette.sage
        case .sad: Theme.Palette.dusk
        case .anxious, .frustrated: Theme.Palette.brick
        case .mixed: Theme.Palette.taupe
        }
    }
    static var labeled: [Mood] { allCases.filter { $0 != .unassigned } }
}

/// Pure grouping logic for the History screen, kept separate so it can be tested.
enum History {
    struct WeekMood: Identifiable { let week: Date; let mood: Mood; let count: Int; var id: String { "\(week.timeIntervalSince1970)-\(mood.rawValue)" } }

    /// How many notes carry each mood label, per week, for the `weeks` weeks ending with `now`'s week.
    static func weeklyMoods(_ notes: [VoiceNote], weeks: Int = 12, now: Date = Date(), calendar: Calendar = .weeks) -> [WeekMood] {
        weeklyMoods(notes.map { ($0.recordedAt, $0.mood) }, weeks: weeks, now: now, calendar: calendar)
    }

    /// Same, for any dated moods (notes and check-ins together).
    static func weeklyMoods(_ entries: [(date: Date, mood: Mood)], weeks: Int = 12, now: Date = Date(), calendar: Calendar = .weeks) -> [WeekMood] {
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
    static func timeline(_ notes: [VoiceNote], limit: Int = 60, calendar: Calendar = .weeks) -> [Day] {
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

/// A week or a month to look back on.
struct Period: Hashable, Identifiable {
    enum Scope: String, CaseIterable, Identifiable { case week, month; var id: String { rawValue } }
    let scope: Scope
    let start: Date
    let end: Date
    var id: String { "\(scope.rawValue)-\(Int(start.timeIntervalSince1970))" }
    func contains(_ date: Date) -> Bool { date >= start && date < end }
    var isCurrent: Bool { contains(Date()) }

    /// "Dec 8 – 14" or "November 2026".
    var title: String {
        switch scope {
        case .month: return start.formatted(.dateTime.month(.wide).year())
        case .week:
            let last = end.addingTimeInterval(-1)
            let sameMonth = Calendar.current.isDate(start, equalTo: last, toGranularity: .month)
            return start.formatted(.dateTime.month(.abbreviated).day()) + " – "
                + (sameMonth ? last.formatted(.dateTime.day()) : last.formatted(.dateTime.month(.abbreviated).day()))
        }
    }
    /// Short label under a bar in the strip.
    var shortTitle: String {
        scope == .month ? start.formatted(.dateTime.month(.abbreviated)) : start.formatted(.dateTime.month(.abbreviated).day())
    }
    /// How the AI is told which time it's looking at.
    var promptName: String {
        if isCurrent { return scope == .week ? "this week" : "this month so far" }
        return scope == .week ? "the week of \(title)" : title
    }

    /// Every period from the one holding `earliest` up to the one holding `now`, oldest first.
    static func all(_ scope: Scope, from earliest: Date, now: Date = Date(), calendar: Calendar = .weeks, limit: Int = 104) -> [Period] {
        let component: Calendar.Component = scope == .week ? .weekOfYear : .month
        guard var interval = calendar.dateInterval(of: component, for: now) else { return [] }
        var result: [Period] = []
        while result.count < limit {
            result.append(Period(scope: scope, start: interval.start, end: interval.end))
            guard interval.start > earliest,
                  let previous = calendar.dateInterval(of: component, for: interval.start.addingTimeInterval(-1)) else { break }
            interval = previous
        }
        return result.reversed()
    }
}

/// Looking back, simply: a card for each week (or month) with something in it, newest first. Each shows
/// how it felt and Afterword AI's one-line read; tap for the whole story and everything recorded.
struct HistoryView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var scope: Period.Scope = .week
    @State private var recordingPrompt: String?
    var onQuestion: (String) -> Void = { _ in }

    private var periods: [Period] {
        let earliest = (library.notes.map(\.recordedAt) + library.checkIns.map(\.date)).min() ?? Date()
        return Period.all(scope, from: earliest).filter { period in
            library.notes.contains { period.contains($0.recordedAt) } || library.checkIns.contains { period.contains($0.date) }
        }.reversed()
    }

    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    Picker("Look back by", selection: $scope) {
                        Text("Weeks").tag(Period.Scope.week)
                        Text("Months").tag(Period.Scope.month)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                if periods.isEmpty {
                    ContentUnavailableView("Nothing to look back on yet", systemImage: "calendar",
                                           description: Text("Record a thought or check in, and each week gets its own story here."))
                        .listRowBackground(Color.clear)
                }
                ForEach(periods) { period in
                    Section {
                        NavigationLink(value: period) { PeriodCard(period: period) }
                    }
                }
                CheckInsSection()
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .edgeFades()
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Period.self) { period in
                PeriodDetailView(period: period, onQuestion: { question in dismiss(); onQuestion(question) }, embedded: true)
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
    }
}

/// One week or month in the History list: dates, how much was recorded, the feeling bar and the one-line read.
struct PeriodCard: View {
    let period: Period
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let found = library.entries(in: period)
        let mix = library.feelingMix(in: period)
        let overview = library.periodOverviews[period.id]
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(period.title).font(.system(size: 20, weight: .semibold, design: .serif))
                    if period.isCurrent { Eyebrow(period.scope == .week ? "This week" : "This month") }
                }
                Text(PeriodDetailView.counts(found)).font(.caption).foregroundStyle(.secondary)
            }
            if !mix.isEmpty {
                FeelingStrip(mix: mix)
                FeelingWords(mix: Array(mix.prefix(3)), showPercent: true).font(.footnote.weight(.medium))
            }
            if let overview {
                Text(overview.feeling).font(.system(size: 16, design: .serif)).foregroundStyle(Theme.ink2)
                    .lineLimit(3)
            } else if library.periodsLoading.contains(period.id) {
                HStack(spacing: 8) { ProgressView().controlSize(.mini); Text("Looking back…").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 6)
        .task(id: "\(period.id)|\(library.periodsLoading.isEmpty)|\(library.processing)") { if !library.processing { await library.refreshOverview(for: period) } }
    }
}

extension Calendar {
    /// The calendar Afterword's weeks follow: the region's own first day, unless you picked one in Settings.
    static var weeks: Calendar {
        var calendar = Calendar.current
        if let day = WeekStart.chosen { calendar.firstWeekday = day }
        return calendar
    }
}

/// Which day weeks start on. 0 means "as your region does".
enum WeekStart {
    static let key = "weekStart"
    static var chosen: Int? {
        let day = UserDefaults.standard.integer(forKey: key)
        return (1...7).contains(day) ? day : nil
    }
    /// 1 is Sunday, 2 Monday, ... 7 Saturday (Calendar's numbering).
    static func dayName(_ weekday: Int) -> String { Calendar.current.weekdaySymbols[(weekday - 1) % 7] }
    static var regionDay: Int { Calendar.current.firstWeekday }
    /// "Monday to Sunday".
    static var range: String {
        let first = Calendar.weeks.firstWeekday
        return "\(dayName(first)) to \(dayName((first + 5) % 7 + 1))"
    }
}
