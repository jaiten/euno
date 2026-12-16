import Charts
import SwiftUI

extension Mood {
    var label: String { self == .unassigned ? "No mood" : rawValue.capitalized }
    var color: Color {
        switch self {
        case .unassigned: .gray
        case .happy: Theme.Palette.gold
        case .excited: Theme.Palette.apricot
        case .calm: Theme.Palette.sage
        case .sad: Theme.Palette.dusk
        case .anxious: Theme.Palette.plum
        case .frustrated: Theme.Palette.brick
        case .mixed: Theme.Palette.taupe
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
    static func all(_ scope: Scope, from earliest: Date, now: Date = Date(), calendar: Calendar = .current, limit: Int = 104) -> [Period] {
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

struct HistoryView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var scope: Period.Scope = .week
    @State private var selected: Period?
    @State private var editing: CheckIn?

    private var periods: [Period] {
        let earliest = (library.notes.map(\.recordedAt) + library.checkIns.map(\.date)).min() ?? Date()
        return Period.all(scope, from: earliest)
    }
    private var current: Period? { selected.flatMap { s in periods.first { $0 == s } } ?? periods.last }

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
                    PeriodStrip(periods: periods, selected: current, mix: mix(in:)) { selected = $0 }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
                }
                if let period = current {
                    PeriodSummary(period: period, mix: mix(in: period))
                    daySections(period)
                }
                CheckInsSection()
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .listStyle(.insetGrouped)
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .sheet(item: $editing) { CheckInView(editing: $0) }
            .onChange(of: scope) { selected = nil }
        }
    }

    /// Moods in a period from notes (own label, else perceived) and check-ins, most common first.
    private func mix(in period: Period) -> [(mood: Mood, share: Double)] {
        var counts: [Mood: Int] = [:]
        for note in library.notes where period.contains(note.recordedAt) {
            if let mood = History.mood(of: note)?.mood { counts[mood, default: 0] += 1 }
        }
        for checkIn in library.checkIns where period.contains(checkIn.date) && checkIn.mood != .unassigned { counts[checkIn.mood, default: 0] += 1 }
        let total = Double(counts.values.reduce(0, +))
        guard total > 0 else { return [] }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
            .map { ($0.key, Double($0.value) / total) }
    }

    @ViewBuilder private func daySections(_ period: Period) -> some View {
        let found = library.entries(in: period)
        let calendar = Calendar.current
        let days = Set(found.notes.map { calendar.startOfDay(for: $0.recordedAt) } + found.checkIns.map { calendar.startOfDay(for: $0.date) })
        ForEach(days.sorted(by: >), id: \.self) { day in
            Section(day.formatted(.dateTime.weekday(.wide).month(.wide).day())) {
                ForEach(found.checkIns.filter { calendar.isDate($0.date, inSameDayAs: day) }.reversed()) { checkIn in
                    Button { editing = checkIn } label: { CheckInSummary(checkIn: checkIn) }.buttonStyle(.plain)
                }
                ForEach(found.notes.filter { calendar.isDate($0.recordedAt, inSameDayAs: day) }.reversed()) { note in
                    NavigationLink(value: note.id) { TimelineRow(note: note) }
                }
            }
        }
    }
}

/// Weeks or months as bars you can scroll back through: height is how much you recorded, colour is how it felt.
struct PeriodStrip: View {
    let periods: [Period]
    let selected: Period?
    let mix: (Period) -> [(mood: Mood, share: Double)]
    let choose: (Period) -> Void
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let counts = periods.map { p in library.notes.filter { p.contains($0.recordedAt) }.count + library.checkIns.filter { p.contains($0.date) }.count }
        let most = max(1, counts.max() ?? 1)
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(Array(periods.enumerated()), id: \.element.id) { index, period in
                        let on = period == selected
                        Button { withAnimation(.snappy) { choose(period) } } label: {
                            VStack(spacing: 6) {
                                bar(mix(period), height: 14 + 70 * CGFloat(counts[index]) / CGFloat(most))
                                Text(period.shortTitle).font(.caption2.weight(on ? .bold : .regular))
                                    .foregroundStyle(on ? .primary : .secondary).fixedSize()
                            }
                            .padding(.horizontal, 6).padding(.vertical, 8)
                            .background(on ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .id(period.id)
                        .accessibilityLabel("\(period.title), \(counts[index]) entries")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 4)
            }
            .onAppear { proxy.scrollTo(selected?.id ?? periods.last?.id, anchor: .trailing) }
            .onChange(of: periods.map(\.id)) { proxy.scrollTo(periods.last?.id, anchor: .trailing) }
        }
        .frame(height: 124)
    }

    private func bar(_ shares: [(mood: Mood, share: Double)], height: CGFloat) -> some View {
        VStack(spacing: 0) {
            if shares.isEmpty {
                Rectangle().fill(Color(.tertiarySystemFill))
            } else {
                ForEach(shares, id: \.mood) { item in
                    Rectangle().fill(item.mood.color.gradient).frame(height: max(3, height * item.share))
                }
            }
        }
        .frame(width: 26, height: height, alignment: .bottom)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The selected week or month: its dates, what was recorded, the mood mix, and an AI overview of what was going on.
struct PeriodSummary: View {
    let period: Period
    let mix: [(mood: Mood, share: Double)]
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let found = library.entries(in: period)
        let overview = library.periodOverviews[period.id]
        let loading = library.periodsLoading.contains(period.id)
        Section {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(period.isCurrent ? (period.scope == .week ? "THIS WEEK" : "THIS MONTH") : (period.scope == .week ? "WEEK OF" : "MONTH"))
                        .font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
                    Text(period.title).font(.system(.title, design: .serif, weight: .semibold))
                    Text(counts(found)).font(.subheadline).foregroundStyle(.secondary)
                }
                if !mix.isEmpty {
                    MoodShareBar(shares: mix)
                    HStack(spacing: 12) {
                        ForEach(mix.prefix(3), id: \.mood) { item in
                            HStack(spacing: 4) {
                                MoodBadge(mood: item.mood)
                                Text(item.share.formatted(.percent.precision(.fractionLength(0)))).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let overview {
                    Divider()
                    Text(overview.feeling).font(.system(.body, design: .serif))
                    if !overview.helped.isEmpty || !overview.weighing.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            if !overview.helped.isEmpty {
                                Label(overview.helped.joined(separator: ", "), systemImage: "leaf.fill").foregroundStyle(Theme.ember)
                            }
                            if !overview.weighing.isEmpty {
                                Label(overview.weighing.joined(separator: ", "), systemImage: "cloud.fill").foregroundStyle(Theme.Palette.dusk)
                            }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                } else if loading {
                    Divider()
                    HStack(spacing: 10) { ProgressView(); Text("Looking back…").foregroundStyle(.secondary) }
                } else if found.notes.isEmpty && found.checkIns.isEmpty {
                    Text(period.isCurrent ? "Nothing yet. Record a note or check in." : "Nothing recorded then.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        } footer: {
            if overview != nil {
                HStack {
                    Text("Written by \(overview?.model ?? "AI") from your notes and check-ins.")
                    Spacer()
                    Button("Rewrite") { Task { await library.refreshOverview(for: period, force: true) } }
                        .font(.footnote.weight(.semibold)).disabled(loading)
                }
            }
        }
        .task(id: period.id) { await library.refreshOverview(for: period) }
    }

    private func counts(_ found: (notes: [VoiceNote], checkIns: [CheckIn])) -> String {
        var parts: [String] = []
        if !found.notes.isEmpty { parts.append("\(found.notes.count) \(found.notes.count == 1 ? "voice note" : "voice notes")") }
        if !found.checkIns.isEmpty { parts.append("\(found.checkIns.count) \(found.checkIns.count == 1 ? "check-in" : "check-ins")") }
        return parts.isEmpty ? "No entries" : parts.joined(separator: " · ")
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
