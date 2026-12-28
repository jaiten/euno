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
    /// "Dec 20 to 26" or "November 2026".
    var spokenTitle: String { title.replacingOccurrences(of: " – ", with: " to ") }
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

/// The days a month view shows, in weeks of seven: nil for the blanks before the 1st and after the last day.
enum CalendarGrid {
    static func days(inMonthOf date: Date, calendar: Calendar = .weeks) -> [Date?] {
        guard let month = calendar.dateInterval(of: .month, for: date),
              let count = calendar.range(of: .day, in: .month, for: date)?.count else { return [] }
        let weekday = calendar.component(.weekday, from: month.start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        var days: [Date?] = Array(repeating: nil, count: leading)
        for offset in 0..<count { days.append(calendar.date(byAdding: .day, value: offset, to: month.start)) }
        while days.count % 7 != 0 { days.append(nil) }
        return days
    }

    static func days(inWeekOf date: Date, calendar: Calendar = .weeks) -> [Date] {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: date) else { return [] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week.start) }
    }

    /// "M T W T F S S", starting on the week's first day.
    static func weekdayLetters(calendar: Calendar = .weeks) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return (0..<7).map { symbols[(calendar.firstWeekday - 1 + $0) % 7] }
    }
}

/// What happened on one day, for the calendar.
struct DayEntries {
    var notes: [VoiceNote] = []
    var checkIns: [CheckIn] = []
    var isEmpty: Bool { notes.isEmpty && checkIns.isEmpty }
    /// What the day mostly felt like, from its notes and check-ins together.
    var area: FeelingArea? {
        var totals: [FeelingArea: Double] = [:]
        for note in notes {
            let shares = FeelingArea.shares(of: note.insight?.mix ?? [])
            if shares.isEmpty, let area = FeelingArea.of(note) { totals[area, default: 0] += 1 }
            for part in shares { totals[part.area, default: 0] += part.share }
        }
        for checkIn in checkIns {
            let shares = FeelingArea.shares(of: (checkIn.emotions ?? []).map { FeelingShare(feeling: $0, share: 1) })
            if shares.isEmpty, let area = checkIn.area { totals[area, default: 0] += 1 }
            for part in shares { totals[part.area, default: 0] += part.share }
        }
        // Ties go to the first in the usual order, so a day never changes colour between redraws.
        return FeelingArea.allCases.filter { totals[$0] != nil }.max { totals[$0]! < totals[$1]! }
    }

    static func index(notes: [VoiceNote], checkIns: [CheckIn], in range: DateInterval, calendar: Calendar = .weeks) -> [Date: DayEntries] {
        var days: [Date: DayEntries] = [:]
        for note in notes where range.contains(note.recordedAt) {
            days[calendar.startOfDay(for: note.recordedAt), default: .init()].notes.append(note)
        }
        for checkIn in checkIns where range.contains(checkIn.date) {
            days[calendar.startOfDay(for: checkIn.date), default: .init()].checkIns.append(checkIn)
        }
        for key in days.keys {
            days[key]?.notes.sort { $0.recordedAt < $1.recordedAt }
            days[key]?.checkIns.sort { $0.date < $1.date }
        }
        return days
    }
}

/// Looking back as a calendar: every day in the colour it mostly felt like. It starts as the month and folds to the
/// week around the day you picked as you scroll; below it, that day, then the days before it.
struct HistoryView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    /// The day picked. The calendar shows the month or week around it.
    @State private var selected = Calendar.weeks.startOfDay(for: Date())
    @State private var folded = false
    @State private var picking = false
    @State private var editing: CheckIn?
    @State private var newCheckIn = false
    @State private var scroll = OnScreen()
    @ScaledMetric(relativeTo: .body) private var cell: CGFloat = 34
    var onQuestion: (String) -> Void = { _ in }

    private var calendar: Calendar { .weeks }
    private var today: Date { calendar.startOfDay(for: Date()) }
    private var span: DateInterval? { calendar.dateInterval(of: folded ? .weekOfYear : .month, for: selected) }
    private var canGoForward: Bool { (span?.end ?? .distantFuture) <= Date() }

    var body: some View {
        NavigationStack {
            let days = DayEntries.index(notes: library.notes, checkIns: library.checkIns,
                                        in: DateInterval(start: .distantPast, end: .distantFuture), calendar: calendar)
            VStack(spacing: 0) {
                calendarCard(days).padding(.horizontal, Theme.Space.margin).padding(.top, 4).padding(.bottom, 8)
                list(days)
            }
            .background(Theme.canvas)
            .afterwordStyle()
            .background { FoldWatcher(scroll: scroll, folded: $folded) }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Period.self) { period in
                PeriodDetailView(period: period, onQuestion: { question in dismiss(); onQuestion(question) }, embedded: true)
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
            .sheet(isPresented: $picking) {
                MonthPicker(month: selected) { chosen in
                    folded = false
                    selected = lastDay(in: calendar.dateInterval(of: .month, for: chosen), days) ?? calendar.startOfDay(for: chosen)
                }
                .presentationDetents([.height(400), .large])
            }
            .sheet(item: $editing) { CheckInView(editing: $0) }
            .sheet(isPresented: $newCheckIn) { CheckInView() }
        }
    }

    // MARK: Calendar

    private func calendarCard(_ days: [Date: DayEntries]) -> some View {
        VStack(spacing: 10) {
            HStack {
                Button { picking = true } label: {
                    HStack(spacing: 6) {
                        Text(title).font(.system(.title3, design: .serif, weight: .semibold)).foregroundStyle(Theme.ink)
                        Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                }
                .accessibilityHint("Choose a month and year")
                Spacer()
                if selected != today {
                    Button("Today") { withAnimation(.snappy) { selected = today } }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                }
            }
            .buttonStyle(.plain)
            VStack(spacing: 4) {
                HStack(spacing: 0) {
                    ForEach(Array(CalendarGrid.weekdayLetters(calendar: calendar).enumerated()), id: \.offset) { _, letter in
                        Text(letter).font(.caption2.weight(.semibold)).foregroundStyle(Theme.ink3).frame(maxWidth: .infinity)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, day in
                            if let day { dayCell(day, days[day]) } else { Color.clear.frame(maxWidth: .infinity).frame(height: 1) }
                        }
                    }
                }
            }
            // Seven across has to fit, so days stop growing where they'd touch.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            Button { withAnimation(.snappy) { folded.toggle() } } label: {
                Capsule().fill(Theme.ink3.opacity(0.45)).frame(width: 36, height: 5)
                    .frame(maxWidth: .infinity, minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(folded ? "Show the month" : "Show only this week")
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 2)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
            let across = value.translation.width, down = value.translation.height
            if abs(across) > abs(down) * 1.5 {
                if across < -40, canGoForward { move(1, days) } else if across > 40 { move(-1, days) }
            } else if abs(down) > abs(across) * 1.5 {
                withAnimation(.snappy) { folded = down < 0 }
            }
        })
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: folded ? "Previous week" : "Previous month") { move(-1, days) }
        .accessibilityAction(named: folded ? "Next week" : "Next month") { if canGoForward { move(1, days) } }
    }

    private var rows: [[Date?]] {
        if folded { return [CalendarGrid.days(inWeekOf: selected, calendar: calendar)] }
        let cells = CalendarGrid.days(inMonthOf: selected, calendar: calendar)
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min($0 + 7, cells.count)]) }
    }

    private var title: String {
        calendar.isDate(selected, equalTo: Date(), toGranularity: .year) ? selected.formatted(.dateTime.month(.wide))
            : selected.formatted(.dateTime.month(.wide).year())
    }

    private func dayCell(_ day: Date, _ entries: DayEntries?) -> some View {
        let isSelected = selected == day, future = day > Date()
        let area = entries?.area
        let text: Color = area.map { $0 == .highPleasant ? Color(UIColor(hex: 0x2A1F1C)) : .white }
            ?? (future ? Theme.ink3.opacity(0.5) : calendar.isDateInToday(day) ? Theme.accent : Theme.ink)
        return Button { withAnimation(.snappy(duration: 0.2)) { selected = day } } label: {
            Text(day.formatted(.dateTime.day()))
                .font(.subheadline.weight(area != nil || isSelected || calendar.isDateInToday(day) ? .semibold : .regular))
                .foregroundStyle(text)
                .frame(width: min(cell, 42), height: min(cell, 42))
                .background { Circle().fill(area?.color ?? (entries == nil ? .clear : Theme.well)) }
                .padding(3)
                .overlay { if isSelected { Circle().strokeBorder(Theme.ink, lineWidth: 2) } }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(future)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()) + describe(entries))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func describe(_ entries: DayEntries?) -> String {
        guard let entries, !entries.isEmpty else { return "" }
        var parts: [String] = []
        if let area = entries.area { parts.append("mostly \(area.plainName.lowercased())") }
        if !entries.notes.isEmpty { parts.append("\(entries.notes.count) \(entries.notes.count == 1 ? "note" : "notes")") }
        if !entries.checkIns.isEmpty { parts.append("checked in") }
        return ", " + parts.joined(separator: ", ")
    }

    private func move(_ step: Int, _ days: [Date: DayEntries]) {
        let unit: Calendar.Component = folded ? .weekOfYear : .month
        guard let next = calendar.date(byAdding: unit, value: step, to: selected) else { return }
        // The last day with something in it, so moving always lands on something to read.
        let landing = lastDay(in: calendar.dateInterval(of: unit, for: next), days) ?? calendar.startOfDay(for: min(next, Date()))
        withAnimation(.snappy) { selected = landing }
    }

    private func lastDay(in span: DateInterval?, _ days: [Date: DayEntries]) -> Date? {
        guard let span else { return nil }
        return days.keys.filter { $0 >= span.start && $0 < span.end && $0 <= Date() }.max()
    }

    // MARK: Days

    private func list(_ days: [Date: DayEntries]) -> some View {
        let earlier = days.keys.filter { $0 < selected }.sorted(by: >).prefix(40)
        return CardList {
            Section {
                if let entries = days[selected] { rows(for: entries) }
                else {
                    Text(calendar.isDateInToday(selected) ? "Nothing recorded yet today." : "Nothing recorded on this day.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } header: { SectionLabel(dayTitle(selected)).background(ScrollViewFinder(onScreen: scroll)) }
            Section {
                if let week = period(.week) {
                    NavigationLink(value: week) { row(week.isCurrent ? "This week in detail" : "\(week.spokenTitle) in detail", "text.alignleft") }
                }
                if let month = period(.month) {
                    NavigationLink(value: month) { row("\(selected.formatted(.dateTime.month(.wide))) in detail", "calendar") }
                }
                NavigationLink { CheckInTrendsView() } label: { row("Check-in trends", "chart.xyaxis.line") }
                Button { newCheckIn = true } label: { row("Check in now", "plus.circle").contentShape(Rectangle()) }.buttonStyle(.plain)
            }
            ForEach(Array(earlier), id: \.self) { day in
                Section { if let entries = days[day] { rows(for: entries) } } header: { SectionLabel(dayTitle(day)) }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .contentMargins(.top, 6, for: .scrollContent)
        .edgeFades(top: false)
        // A newly picked day starts at the top.
        .id(selected)
    }

    private func row(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 24)
            Text(title)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func rows(for entries: DayEntries) -> some View {
        ForEach(entries.checkIns) { checkIn in
            Button { editing = checkIn } label: { CheckInSummary(checkIn: checkIn, showDate: false) }.buttonStyle(.plain)
        }
        ForEach(entries.notes.reversed(), id: \.id) { note in
            NavigationLink(value: note.id) { NoteRow(note: note) }
        }
    }

    private func period(_ scope: Period.Scope) -> Period? {
        calendar.dateInterval(of: scope == .week ? .weekOfYear : .month, for: selected).map { Period(scope: scope, start: $0.start, end: $0.end) }
    }

    private func dayTitle(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}

/// Folds the month to a week once you scroll into the days, and opens it again when you pull down past the top.
/// Its own small view, so following the scroll never redraws the calendar.
private struct FoldWatcher: View {
    let scroll: OnScreen
    @Binding var folded: Bool
    var body: some View {
        Color.clear
            .onChange(of: scroll.moves) {
                let past = scroll.metrics.offset - scroll.metrics.minOffset
                if !folded, past > 30 { withAnimation(.snappy) { folded = true } }
                else if folded, past < -55 { withAnimation(.snappy) { folded = false } }
            }
    }
}

/// Jump to any month: years across the top, the twelve months below. Months you recorded in are marked.
struct MonthPicker: View {
    let month: Date
    let choose: (Date) -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var year = Calendar.current.component(.year, from: Date())

    var body: some View {
        let calendar = Calendar.current
        let thisYear = calendar.component(.year, from: Date())
        let thisMonth = calendar.component(.month, from: Date())
        let recorded = Set((library.notes.map(\.recordedAt) + library.checkIns.map(\.date)).map {
            calendar.component(.year, from: $0) * 100 + calendar.component(.month, from: $0)
        })
        let earliest = recorded.min().map { $0 / 100 } ?? thisYear
        NavigationStack {
            VStack(spacing: 20) {
                HStack {
                    Button { year -= 1 } label: { Image(systemName: "chevron.left") }.disabled(year <= earliest).opacity(year <= earliest ? 0.25 : 1)
                    Spacer()
                    Text(String(year)).font(.system(.title2, design: .serif, weight: .semibold)).monospacedDigit()
                    Spacer()
                    Button { year += 1 } label: { Image(systemName: "chevron.right") }.disabled(year >= thisYear).opacity(year >= thisYear ? 0.25 : 1)
                }
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(1...12, id: \.self) { m in
                        let has = recorded.contains(year * 100 + m)
                        let future = year > thisYear || (year == thisYear && m > thisMonth)
                        let current = calendar.component(.year, from: month) == year && calendar.component(.month, from: month) == m
                        Button {
                            if let date = calendar.date(from: DateComponents(year: year, month: m, day: 1)) { choose(date); dismiss() }
                        } label: {
                            VStack(spacing: 4) {
                                Text(calendar.shortMonthSymbols[m - 1]).font(.body.weight(current ? .semibold : .regular))
                                Circle().fill(has ? Theme.accent : .clear).frame(width: 5, height: 5)
                            }
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(current ? Color(uiColor: .systemBackground) : future ? Theme.ink3.opacity(0.5) : Theme.ink)
                            .background(current ? Theme.ink : Theme.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(future)
                        .accessibilityLabel(calendar.monthSymbols[m - 1] + " \(year)" + (has ? ", has notes" : ""))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle("Go to month")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { year = calendar.component(.year, from: month) }
        }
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
