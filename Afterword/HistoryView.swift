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
                    // One bar says nothing; the strip appears once there's something to compare.
                    if periods.count > 1 {
                        PeriodStrip(periods: periods, selected: current, mix: mix(in:)) { selected = $0 }
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
                    }
                }
                if let period = current {
                    PeriodSummary(period: period, mix: mix(in: period))
                    daySections(period)
                }
                CheckInsSection()
            }
            .edgeFades()
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .listStyle(.insetGrouped)
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .sheet(item: $editing) { CheckInView(editing: $0) }
            .onChange(of: scope) { selected = nil }
        }
    }

    /// Feelings in a period from notes' reflections and check-ins' words, added up, biggest first.
    private func mix(in period: Period) -> [FeelingShare] {
        var totals: [String: Double] = [:]
        for note in library.notes where period.contains(note.recordedAt) {
            for part in note.insight?.mix ?? [] { totals[part.feeling.lowercased(), default: 0] += part.share }
        }
        for checkIn in library.checkIns where period.contains(checkIn.date) {
            let words = checkIn.emotions ?? []
            for word in words { totals[word.lowercased(), default: 0] += 1 / Double(words.count) }
        }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return totals.map { FeelingShare(feeling: $0.key, share: $0.value / sum) }
            .sorted { $0.share != $1.share ? $0.share > $1.share : $0.feeling < $1.feeling }
    }

    @ViewBuilder private func daySections(_ period: Period) -> some View {
        let found = library.entries(in: period)
        let calendar = Calendar.current
        let days = Set(found.notes.map { calendar.startOfDay(for: $0.recordedAt) } + found.checkIns.map { calendar.startOfDay(for: $0.date) })
        ForEach(days.sorted(by: >), id: \.self) { day in
            Section {
                ForEach(found.checkIns.filter { calendar.isDate($0.date, inSameDayAs: day) }.reversed()) { checkIn in
                    Button { editing = checkIn } label: { CheckInSummary(checkIn: checkIn, showDate: false) }.buttonStyle(.plain)
                }
                ForEach(found.notes.filter { calendar.isDate($0.recordedAt, inSameDayAs: day) }.reversed()) { note in
                    NavigationLink(value: note.id) { NoteRow(note: note) }
                }
            } header: { SectionLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day())) }
        }
    }
}

/// Weeks or months as bars you can scroll back through: height is how much you recorded, colour is how it felt.
struct PeriodStrip: View {
    let periods: [Period]
    let selected: Period?
    let mix: (Period) -> [FeelingShare]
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

    private func bar(_ shares: [FeelingShare], height: CGFloat) -> some View {
        VStack(spacing: 0) {
            if shares.isEmpty {
                Rectangle().fill(Theme.line)
            } else {
                ForEach(shares, id: \.feeling) { item in
                    Rectangle().fill(FeelingColor.color(for: item.feeling)).frame(height: max(3, height * item.share))
                }
            }
        }
        .frame(width: 22, height: height, alignment: .bottom)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The selected week or month: its dates, what was recorded, the mood mix, and an AI overview of what was going on.
struct PeriodSummary: View {
    let period: Period
    let mix: [FeelingShare]
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let found = library.entries(in: period)
        let overview = library.periodOverviews[period.id]
        let loading = library.periodsLoading.contains(period.id)
        Section {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow(period.isCurrent ? (period.scope == .week ? "This week" : "This month") : (period.scope == .week ? "Week of" : "Month"))
                    Text(period.title).font(Theme.Fonts.title)
                    Text(counts(found)).font(.subheadline).foregroundStyle(.secondary)
                }
                if !mix.isEmpty {
                    FeelingStrip(mix: mix)
                    FeelingWords(mix: Array(mix.prefix(4)), showPercent: true).font(.subheadline.weight(.medium))
                }
                if let overview {
                    Divider().overlay(Theme.line)
                    SectionLabel("Afterword", ai: true)
                    Text(overview.feeling).font(.system(size: 19, design: .serif))
                    if !overview.helped.isEmpty { TopicGroup(title: "Helped", symbol: "plus", items: overview.helped) }
                    if !overview.weighing.isEmpty { TopicGroup(title: "Weighed on you", symbol: "minus", items: overview.weighing) }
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
                HStack(alignment: .firstTextBaseline) {
                    Text("Written by \(overview?.model ?? "AI") from your notes and check-ins.").foregroundStyle(.secondary)
                    Spacer()
                    Button { Task { await library.refreshOverview(for: period, force: true) } } label: {
                        Label("Rewrite", systemImage: "arrow.clockwise").font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
                    }
                    .disabled(loading)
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
