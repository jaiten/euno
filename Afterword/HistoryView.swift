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
    /// One colour per note (its strongest feeling), then one per check-in, for the dots under the date.
    var colors: [Color] {
        notes.compactMap { note -> Color? in
            if let top = note.insight?.mix.first { return FeelingColor.color(for: top.feeling) }
            let mood = note.mood != .unassigned ? note.mood : (note.insight?.suggestedMood ?? .unassigned)
            return mood == .unassigned ? Theme.ink3 : mood.color
        }
    }
    var checkInColor: Color? {
        guard let last = checkIns.last else { return nil }
        if let first = last.emotions?.first { return FeelingColor.color(for: first) }
        return last.area?.color ?? Theme.ink3
    }

    static func index(notes: [VoiceNote], checkIns: [CheckIn], in range: DateInterval, calendar: Calendar = .weeks) -> [Date: DayEntries] {
        var days: [Date: DayEntries] = [:]
        for note in notes where range.contains(note.recordedAt) && note.status != .failed {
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

/// Looking back as a calendar: a month at a glance (each day's notes as coloured dots, check-ins as a ring),
/// or a week in more detail. Tap the month name to jump anywhere; tap a day to see what you recorded.
struct HistoryView: View {
    enum Mode: String, CaseIterable { case month = "Month", week = "Week" }
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .month
    @State private var anchor = Date()
    @State private var selected: Date? = Calendar.weeks.startOfDay(for: Date())
    /// In Week: the one day being shown, or nil for all seven.
    @State private var weekDay: Date?
    @State private var picking = false
    @State private var editing: CheckIn?
    @State private var newCheckIn = false
    var onQuestion: (String) -> Void = { _ in }

    private var calendar: Calendar { .weeks }
    private var period: Period? {
        let component: Calendar.Component = mode == .month ? .month : .weekOfYear
        return calendar.dateInterval(of: component, for: anchor).map { Period(scope: mode == .month ? .month : .week, start: $0.start, end: $0.end) }
    }
    private var canGoForward: Bool { (period?.end ?? .distantFuture) <= Date() }

    var body: some View {
        NavigationStack {
            let period = period
            let days = period.map { DayEntries.index(notes: library.notes, checkIns: library.checkIns, in: DateInterval(start: $0.start, end: $0.end)) } ?? [:]
            CardList {
                Section {
                    VStack(spacing: 14) {
                        header(period)
                        Picker("View", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) } }
                            .pickerStyle(.segmented)
                            .onChange(of: mode) { followDay() }
                        if mode == .month { monthGrid(days) } else { weekStrip(days) }
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                        if value.translation.width < -50, canGoForward { move(1) } else if value.translation.width > 50 { move(-1) }
                    })
                }
                if mode == .month {
                    if let selected, let entries = days[selected] { daySection(selected, entries) }
                    else if let selected { emptyDay(selected) }
                } else {
                    let weekDays = CalendarGrid.days(inWeekOf: anchor, calendar: calendar).filter { days[$0] != nil && (weekDay == nil || weekDay == $0) }
                    if weekDays.isEmpty { if let weekDay { emptyDay(weekDay) } else { emptyWeek } }
                    ForEach(weekDays.reversed(), id: \.self) { day in daySection(day, days[day]!) }
                }
                Section {
                    NavigationLink { CheckInTrendsView() } label: {
                        Label { Text("Check-in trends") } icon: { Image(systemName: "chart.xyaxis.line").foregroundStyle(Theme.accent) }
                    }
                    Button { newCheckIn = true } label: {
                        Label { Text("Check in now").foregroundStyle(Theme.ink) } icon: { Image(systemName: "plus.circle").foregroundStyle(Theme.accent) }
                    }
                } header: { SectionLabel("Check-ins") }
                if let period, !days.isEmpty {
                    Section {
                        NavigationLink(value: period) { PeriodCard(period: period) }
                    } header: { SectionLabel(mode == .month ? "The month" : "The week") }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .edgeFades()
            .contentMargins(.top, 4, for: .scrollContent)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Period.self) { period in
                PeriodDetailView(period: period, onQuestion: { question in dismiss(); onQuestion(question) }, embedded: true)
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !isShowingToday { Button("Today") { withAnimation { anchor = Date(); weekDay = nil; selected = calendar.startOfDay(for: Date()) } } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) }
            }
            .sheet(isPresented: $picking) {
                MonthPicker(month: anchor) { chosen in
                    mode = .month
                    weekDay = nil
                    anchor = chosen
                    selected = lastDayWithEntries(inMonthOf: chosen) ?? calendar.startOfDay(for: chosen)
                }
                .presentationDetents([.height(400)])
            }
            .sheet(item: $editing) { CheckInView(editing: $0) }
            .sheet(isPresented: $newCheckIn) { CheckInView() }
        }
    }

    private var isShowingToday: Bool {
        calendar.isDate(anchor, equalTo: Date(), toGranularity: mode == .month ? .month : .weekOfYear)
    }

    // MARK: Header

    private func header(_ period: Period?) -> some View {
        HStack {
            Button { picking = true } label: {
                HStack(spacing: 6) {
                    Text(title).font(.system(.title2, design: .serif, weight: .semibold)).foregroundStyle(Theme.ink)
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Choose a month and year")
            Spacer()
            HStack(spacing: 22) {
                Button { move(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel(mode == .month ? "Previous month" : "Previous week")
                Button { move(1) } label: { Image(systemName: "chevron.right") }.disabled(!canGoForward).opacity(canGoForward ? 1 : 0.25)
                    .accessibilityLabel(mode == .month ? "Next month" : "Next week")
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .buttonStyle(.plain)
        }
    }

    private var title: String {
        if mode == .month { return anchor.formatted(.dateTime.month(.wide).year()) }
        return (period?.title ?? "") + (calendar.isDate(anchor, equalTo: Date(), toGranularity: .year) ? "" : ", " + anchor.formatted(.dateTime.year()))
    }

    private func move(_ step: Int) {
        let component: Calendar.Component = mode == .month ? .month : .weekOfYear
        guard let next = calendar.date(byAdding: component, value: step, to: anchor) else { return }
        withAnimation(.snappy) {
            anchor = next
            weekDay = nil
            if mode == .month { selected = lastDayWithEntries(inMonthOf: next) ?? calendar.startOfDay(for: min(next, Date())) }
            else { selected = nil }
        }
    }

    /// Switching between Month and Week stays on the day you were looking at.
    private func followDay() {
        let day = weekDay ?? selected ?? lastDayWithEntries(inWeekOf: anchor) ?? calendar.startOfDay(for: min(anchor, Date()))
        anchor = day; selected = day; weekDay = nil
    }

    private func lastDayWithEntries(inWeekOf date: Date) -> Date? {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: date) else { return nil }
        return DayEntries.index(notes: library.notes, checkIns: library.checkIns, in: week).keys.max()
    }

    private func lastDayWithEntries(inMonthOf date: Date) -> Date? {
        guard let month = calendar.dateInterval(of: .month, for: date) else { return nil }
        let dates = library.notes.filter { $0.status != .failed }.map(\.recordedAt) + library.checkIns.map(\.date)
        return dates.filter { month.contains($0) && $0 <= Date() }.max().map { calendar.startOfDay(for: $0) }
    }

    // MARK: Month

    private func monthGrid(_ days: [Date: DayEntries]) -> some View {
        let cells = CalendarGrid.days(inMonthOf: anchor, calendar: calendar)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        return VStack(spacing: 6) {
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(Array(CalendarGrid.weekdayLetters(calendar: calendar).enumerated()), id: \.offset) { _, letter in
                    Text(letter).font(.caption2.weight(.semibold)).foregroundStyle(Theme.ink3).frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day { dayCell(day, days[day]) } else { Color.clear.frame(height: 46) }
                }
            }
        }
    }

    private func dayCell(_ day: Date, _ entries: DayEntries?) -> some View {
        let isSelected = selected == day
        let isToday = calendar.isDateInToday(day)
        let future = day > Date()
        return Button {
            withAnimation(.snappy(duration: 0.2)) { selected = day }
        } label: {
            VStack(spacing: 4) {
                Text(day.formatted(.dateTime.day()))
                    .font(.system(size: 16, weight: isToday || isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : future ? Theme.ink3.opacity(0.5) : isToday ? Theme.accent : Theme.ink)
                    .frame(width: 32, height: 32)
                    .background { if isSelected { Circle().fill(isToday ? Theme.accent : Theme.ink) } }
                    .overlay {
                        if let ring = entries?.checkInColor, !isSelected { Circle().strokeBorder(ring, lineWidth: 2) }
                    }
                DayDots(colors: entries?.colors ?? []).frame(height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(future)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()) + dayDescription(entries))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func dayDescription(_ entries: DayEntries?) -> String {
        guard let entries, !entries.isEmpty else { return "" }
        var parts: [String] = []
        if !entries.notes.isEmpty { parts.append("\(entries.notes.count) \(entries.notes.count == 1 ? "note" : "notes")") }
        if !entries.checkIns.isEmpty { parts.append("checked in") }
        return ", " + parts.joined(separator: ", ")
    }

    // MARK: Week

    private func weekStrip(_ days: [Date: DayEntries]) -> some View {
        HStack(spacing: 0) {
            ForEach(CalendarGrid.days(inWeekOf: anchor, calendar: calendar), id: \.self) { day in
                let entries = days[day]
                let isToday = calendar.isDateInToday(day)
                let isSelected = weekDay == day
                Button { withAnimation(.snappy(duration: 0.2)) { weekDay = isSelected ? nil : day } } label: { VStack(spacing: 4) {
                    Text(day.formatted(.dateTime.weekday(.narrow))).font(.caption2.weight(.semibold)).foregroundStyle(Theme.ink3)
                    Text(day.formatted(.dateTime.day()))
                        .font(.system(size: 16, weight: isToday || isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : day > Date() ? Theme.ink3.opacity(0.5) : isToday ? Theme.accent : Theme.ink)
                        .frame(width: 32, height: 32)
                        .background { if isSelected { Circle().fill(isToday ? Theme.accent : Theme.ink) } }
                        .overlay { if let ring = entries?.checkInColor, !isSelected { Circle().strokeBorder(ring, lineWidth: 2) } }
                    DayDots(colors: entries?.colors ?? []).frame(height: 6)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .disabled(day > Date())
                .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()) + dayDescription(entries))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var emptyWeek: some View {
        Section { Text("Nothing recorded this week.").font(.subheadline).foregroundStyle(.secondary) }
    }

    // MARK: A day

    @ViewBuilder private func daySection(_ day: Date, _ entries: DayEntries) -> some View {
        Section {
            ForEach(entries.checkIns) { checkIn in
                Button { editing = checkIn } label: { CheckInSummary(checkIn: checkIn) }.buttonStyle(.plain)
            }
            ForEach(entries.notes.reversed(), id: \.id) { note in
                NavigationLink(value: note.id) { NoteRow(note: note) }
            }
        } header: { SectionLabel(dayTitle(day)) }
    }

    private func emptyDay(_ day: Date) -> some View {
        Section {
            Text(calendar.isDateInToday(day) ? "Nothing recorded yet today." : "Nothing recorded on this day.")
                .font(.subheadline).foregroundStyle(.secondary)
        } header: { SectionLabel(dayTitle(day)) }
    }

    private func dayTitle(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}

/// Up to four dots, one per note, in their feeling's colour; more notes show as a small count.
struct DayDots: View {
    let colors: [Color]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(colors.prefix(colors.count > 4 ? 3 : 4).enumerated()), id: \.offset) { _, color in
                Circle().fill(color).frame(width: 5, height: 5)
            }
            if colors.count > 4 {
                Text("+\(colors.count - 3)").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.ink3)
            }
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

/// The check-in chart and list, a tap away from History.
struct CheckInTrendsView: View {
    var body: some View {
        CardList { CheckInsSection() }
            .listStyle(.insetGrouped)
            .edgeFades()
            .navigationTitle("Check-in trends")
            .navigationBarTitleDisplayMode(.inline)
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
                    Text(period.title).font(.system(.title3, design: .serif, weight: .semibold))
                    if period.isCurrent { Eyebrow(period.scope == .week ? "This week" : "This month") }
                }
                Text(PeriodDetailView.counts(found)).font(.caption).foregroundStyle(.secondary)
            }
            if !mix.isEmpty {
                FeelingStrip(mix: mix)
                FeelingWords(mix: Array(mix.prefix(3)), showPercent: true).font(.footnote.weight(.medium))
            }
            if let overview {
                Text(overview.feeling).font(.system(.callout, design: .serif, weight: .regular)).foregroundStyle(Theme.ink2)
                    .lineLimit(3)
            } else if library.periodsLoading.contains(period.id) {
                HStack(spacing: 8) { ProgressView().controlSize(.mini); Text("Looking back…").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 6)
        .task(id: "\(period.id)|\(library.periodsLoading.isEmpty)") { await library.refreshOverview(for: period) }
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
