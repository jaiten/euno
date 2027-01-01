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

/// Looking back, a month at a time: every day in the colour it mostly felt like, the month's recap right under it,
/// then its days. Swipe the calendar for another month; tap a day to see only that one.
struct HistoryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var nav: Navigator
    @ObservedObject private var health = HealthSync.shared
    /// Any moment in the month shown.
    @State private var month = Date()
    /// The one day picked, or nil for the whole month.
    @State private var picked: Date?
    @State private var picking = false
    @State private var editing: CheckIn?
    @State private var path = NavigationPath()
    @State private var scroll = OnScreen()
    /// An arrow was tapped: the calendar turns the way a swipe does.
    @State private var asked: Int?
    @ScaledMetric(relativeTo: .body) private var cell: CGFloat = 36

    private var calendar: Calendar { .weeks }
    private var span: DateInterval { calendar.dateInterval(of: .month, for: month) ?? DateInterval(start: month, duration: 0) }
    private var period: Period { Period(scope: .month, start: span.start, end: span.end) }
    private var isThisMonth: Bool { span.contains(Date()) }
    private var name: String { month.formatted(.dateTime.month(.wide)) }

    var body: some View {
        NavigationStack(path: $path) {
            let days = index(span.start)
            CardList(top: 0) {
                Section {
                    calendarView(days)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 10, leading: 2, bottom: 4, trailing: 2))
                        .background(ScrollViewFinder(onScreen: scroll))
                }
                if !days.isEmpty {
                    Section { NavigationLink(value: period) { MonthRecap(period: period, name: isThisMonth ? "\(name) so far" : name) } }
                }
                list(days)
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(14)
            .edgeFades(bottom: false)
            .tabBar(.history)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Period.self) { period in
                PeriodDetailView(period: period, onQuestion: { nav.record($0) }, embedded: true)
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .sheet(isPresented: $picking) {
                MonthPicker(month: month) { show($0) }.presentationDetents([.height(400), .large])
            }
            .sheet(item: $editing) { CheckInView(editing: $0) }
            .onChange(of: nav.closeAll) { picking = false; editing = nil }
            .onChange(of: nav.again) {
                guard nav.tab == .history else { return }
                if !path.isEmpty { path = NavigationPath() }
                else if scroll.metrics.offset > scroll.metrics.minOffset + 40 { scroll.scrollToTop() }
                else { show(Date()) }
            }
            .task(id: "\(period.id)|\(library.periodsLoading.isEmpty)|\(library.loaded)") { await library.refreshOverview(for: period) }
        }
    }

    private func show(_ date: Date) {
        withAnimation(.snappy) { month = min(date, Date()); picked = nil }
    }

    // MARK: Calendar

    private func calendarView(_ days: [Date: DayEntries]) -> some View {
        VStack(spacing: 14) {
            HStack(spacing: 6) {
                Button { picking = true } label: {
                    HStack(spacing: 8) {
                        let thisYear = calendar.isDate(month, equalTo: Date(), toGranularity: .year)
                        // Shortened where the whole name won't fit, rather than cut off.
                        ViewThatFits(in: .horizontal) {
                            Text(thisYear ? name : month.formatted(.dateTime.month(.wide).year())).lineLimit(1)
                            Text(month.formatted(thisYear ? .dateTime.month(.abbreviated) : .dateTime.month(.abbreviated).year())).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .font(Theme.Fonts.display)
                        Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Theme.ink3)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Choose a month and year")
                Spacer()
                // On this line, so it never pushes the calendar down when it appears.
                if !isThisMonth {
                    Button("Today") { Haptics.select(); show(Date()) }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        .frame(minHeight: 44).padding(.trailing, 4).fixedSize()
                }
                arrow("chevron.left", "Previous month", on: true) { asked = -1 }
                arrow("chevron.right", "Next month", on: !isThisMonth) { asked = 1 }
            }
            .foregroundStyle(Theme.ink)
            .buttonStyle(.plain)
            // Months counted from this one, back as far as anyone's notes go.
            Turnable(on: nav.tab == .history && path.isEmpty, index: back(span.start), pages: -2_400...0, asked: $asked) { page in
                month = start(page); picked = nil
            } page: { page in
                let first = start(page)
                grid(first, first == span.start ? days : index(first))
            }
        }
    }
    private var thisMonth: Date { calendar.dateInterval(of: .month, for: Date())?.start ?? Date() }
    private func start(_ page: Int) -> Date { calendar.date(byAdding: .month, value: page, to: thisMonth) ?? thisMonth }
    private func back(_ start: Date) -> Int { min(0, calendar.dateComponents([.month], from: thisMonth, to: start).month ?? 0) }

    private func index(_ start: Date) -> [Date: DayEntries] {
        guard let span = calendar.dateInterval(of: .month, for: start) else { return [:] }
        return DayEntries.index(notes: library.notes, checkIns: library.checkIns, in: span, calendar: calendar).filter { $0.key < span.end }
    }

    private func grid(_ start: Date, _ days: [Date: DayEntries]) -> some View {
        let cells = CalendarGrid.days(inMonthOf: start, calendar: calendar)
        return Grid(horizontalSpacing: 0, verticalSpacing: 6) {
            GridRow {
                ForEach(Array(CalendarGrid.weekdayLetters(calendar: calendar).enumerated()), id: \.offset) { _, letter in
                    Text(letter).font(.caption2.weight(.semibold)).foregroundStyle(Theme.ink3).frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
            ForEach(Array(stride(from: 0, to: cells.count, by: 7)), id: \.self) { row in
                GridRow {
                    ForEach(row..<min(row + 7, cells.count), id: \.self) { i in
                        if let day = cells[i] { dayCell(day, days[day]) } else { Color.clear.frame(maxWidth: .infinity).frame(height: 1) }
                    }
                }
            }
        }
        // Seven across has to fit, so days stop growing where they'd touch.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .contentShape(Rectangle())
    }

    private func arrow(_ symbol: String, _ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 42, height: 44).contentShape(Rectangle())
        }
        .disabled(!on).opacity(on ? 1 : 0.25)
        .accessibilityLabel(label)
    }

    private func dayCell(_ day: Date, _ entries: DayEntries?) -> some View {
        let isPicked = picked == day, today = calendar.isDateInToday(day)
        let area = entries?.area
        let text: Color = area.map { $0 == .highPleasant ? Color(UIColor(hex: 0x2A1F1C)) : .white }
            ?? (entries == nil ? (day > Date() ? Theme.ink3.opacity(0.45) : Theme.ink2) : Theme.ink)
        return Button { Haptics.select(); withAnimation(.snappy(duration: 0.2)) { picked = isPicked ? nil : day } } label: {
            Text(day.formatted(.dateTime.day()))
                .font(.subheadline.weight(area != nil || isPicked || today ? .semibold : .regular))
                .foregroundStyle(text)
                .frame(width: min(cell, 42), height: min(cell, 42))
                .background { Circle().fill(area?.color ?? (entries == nil ? .clear : Theme.well)) }
                .padding(3)
                .overlay {
                    if isPicked { Circle().strokeBorder(Theme.ink, lineWidth: 2) }
                    else if today { Circle().strokeBorder(Theme.ink3.opacity(0.6), lineWidth: 1) }
                }
                .opacity(picked == nil || isPicked ? 1 : 0.55)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(entries == nil)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()) + describe(entries))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func describe(_ entries: DayEntries?) -> String {
        guard let entries, !entries.isEmpty else { return "" }
        var parts: [String] = []
        if let area = entries.area { parts.append("mostly \(area.plainName.lowercased())") }
        if !entries.notes.isEmpty { parts.append("\(entries.notes.count) \(entries.notes.count == 1 ? "note" : "notes")") }
        if !entries.checkIns.isEmpty { parts.append("checked in") }
        return ", " + parts.joined(separator: ", ")
    }

    // MARK: Days

    @ViewBuilder private func list(_ days: [Date: DayEntries]) -> some View {
        let shown = days.keys.filter { picked == nil || $0 == picked }.sorted(by: >)
        if shown.isEmpty, library.loaded {
            Section {
                Text(isThisMonth ? "Nothing recorded yet this month." : "Nothing recorded in \(name).").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        ForEach(shown, id: \.self) { day in
            Section { if let entries = days[day] { rows(for: entries) } } header: {
                VStack(alignment: .leading, spacing: 2) {
                    SectionLabel(dayTitle(day))
                    if let line = health.days[day]?.short { Text(line).font(.footnote).foregroundStyle(Theme.ink2).textCase(nil) }
                }
            }
        }
        if picked != nil {
            Section {
                Button { withAnimation(.snappy) { picked = nil } } label: {
                    Text("Show all of \(name)").foregroundStyle(Theme.accent).frame(maxWidth: .infinity)
                }
            }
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

    private func dayTitle(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}

/// Afterword AI's look back over the month, in a sentence, with the way into all of it.
private struct MonthRecap: View {
    let period: Period
    let name: String
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let mix = library.feelingMix(in: period)
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(name, ai: true)
            ZStack(alignment: .topLeading) {
                // Four lines are kept free, so the days below don't jump when the recap arrives.
                Text("\n\n\n").font(Font.system(.title3, design: .serif)).hidden()
                Text(text).font(Font.system(.title3, design: .serif)).lineLimit(typeSize.isAccessibilitySize ? nil : 5).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(library.periodOverviews[period.id] == nil ? Theme.ink2 : Theme.ink)
            }
            if !mix.isEmpty { AreaStrip(shares: FeelingArea.shares(of: mix), height: 6) }
        }
        .padding(.vertical, 8)
    }

    private var text: String {
        if let overview = library.periodOverviews[period.id] { return WeekOverview.fit(overview.feeling) }
        if library.periodsLoading.contains(period.id) { return "Looking back over the month\u{2026}" }
        let found = library.entries(in: period)
        if found.checkIns.isEmpty, !found.notes.contains(where: { $0.hasWords || $0.status == .queued || $0.status == .processing }) {
            return "No words to look back on from this month."
        }
        return "Afterword AI will look back once this month\u{2019}s notes are read."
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
                    Text(String(year)).font(.title2.weight(.semibold)).monospacedDigit()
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
