import Charts
import SwiftUI

/// Mood by day, week or month from check-ins, the happiest stretches and what was going on in them.
struct MoodView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var granularity: MoodGranularity = .week
    /// How many windows back from today.
    @State private var page = 0
    @State private var points: [MoodPoint] = []
    @State private var happiest: [HappyPeriod] = []
    @State private var recent: [MoodCheckIn] = []
    @State private var onThisDay: [JournalEntry] = []
    @State private var checkingIn = false

    private var window: DayRange {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let (unit, span): (Calendar.Component, Int) = switch granularity {
        case .day: (.day, 30)
        case .week: (.weekOfYear, 12)
        case .month: (.month, 12)
        }
        let end = calendar.date(byAdding: unit, value: -span * page, to: today) ?? today
        let start = calendar.date(byAdding: unit, value: -(span - 1), to: end) ?? end
        let startOfPeriod = calendar.dateInterval(of: granularity.component, for: start)?.start ?? start
        return DayRange(from: DayKey.string(startOfPeriod), to: DayKey.string(end))
    }

    private var measured: [MoodPoint] { points.filter { $0.average != nil } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { checkingIn = true } label: {
                        Label("Check in", systemImage: "plus.circle.fill").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    Picker("Group by", selection: $granularity) {
                        ForEach(MoodGranularity.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Button { page += 1 } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Earlier")
                        Spacer()
                        Text(window.displayLabel).font(.subheadline.weight(.medium))
                        Spacer()
                        Button { page -= 1 } label: { Image(systemName: "chevron.right") }.disabled(page == 0).accessibilityLabel("Later")
                    }
                    .buttonStyle(.borderless)
                    chart
                    summary
                } footer: {
                    Text("From your 1–5 check-ins only. Empty stretches are days without a check-in, not low moods.")
                }

                if !happiest.isEmpty {
                    Section("Your best stretches") {
                        ForEach(happiest) { period in HappyPeriodRow(period: period) }
                    }
                }

                if !onThisDay.isEmpty {
                    Section("On this day") {
                        ForEach(onThisDay) { entry in
                            NavigationLink(value: entry.id) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.title).font(.headline)
                                    Text(DayKey.display(entry.day)).font(.caption).foregroundStyle(.secondary)
                                    if let summary = entry.summary { Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                                }
                            }
                        }
                    }
                }

                Section("Recent check-ins") {
                    if recent.isEmpty {
                        Text("No check-ins yet. They take two seconds and make everything here more accurate.").foregroundStyle(.secondary)
                    }
                    ForEach(recent) { checkIn in
                        HStack(spacing: 12) {
                            MoodBadge(score: Double(checkIn.score)).font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(MoodScale.label(checkIn.score)).font(.subheadline.weight(.medium))
                                if let note = checkIn.note { Text(note).font(.subheadline).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Text(checkIn.at, format: .dateTime.day().month(.abbreviated).hour().minute()).font(.caption).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                try? library.journal?.deleteCheckIn(checkIn.id)
                                library.journalRevision += 1
                            }
                        }
                    }
                }
            }
            .navigationTitle("Mood")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .sheet(isPresented: $checkingIn) { CheckInSheet() }
            .task(id: "\(library.journalRevision)-\(granularity.rawValue)-\(page)") { reload() }
            .onChange(of: granularity) { _, _ in page = 0 }
        }
    }

    @ViewBuilder private var chart: some View {
        if measured.isEmpty {
            ContentUnavailableView("No check-ins here", systemImage: "chart.line.uptrend.xyaxis",
                                   description: Text("Check in after a note, or any time."))
                .frame(height: 180)
        } else {
            Chart {
                ForEach(Array(runs.enumerated()), id: \.offset) { run, items in
                    ForEach(items) { point in
                        LineMark(x: .value("Date", point.start), y: .value("Mood", point.average ?? 0), series: .value("Run", run))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                ForEach(measured) { point in
                    PointMark(x: .value("Date", point.start), y: .value("Mood", point.average ?? 0))
                        .foregroundStyle(MoodScale.color(Int((point.average ?? 3).rounded())))
                        .symbolSize(point.count > 1 ? 60 : 35)
                }
            }
            .chartYScale(domain: 0.8...5.2)
            .chartYAxis {
                AxisMarks(values: [1, 2, 3, 4, 5]) { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Int.self) { Image(systemName: MoodScale.symbol(v)) } }
                }
            }
            .chartXScale(domain: (DayKey.date(window.from ?? "") ?? Date())...(DayKey.date(window.to ?? "") ?? Date()))
            .frame(height: 200)
            .accessibilityLabel("Mood chart, \(measured.count) \(granularity.rawValue)s with check-ins")
        }
    }

    /// Consecutive points with data, so the line breaks across gaps.
    private var runs: [[MoodPoint]] {
        var result: [[MoodPoint]] = [], current: [MoodPoint] = []
        for point in points {
            if point.average == nil { if !current.isEmpty { result.append(current); current = [] } } else { current.append(point) }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    @ViewBuilder private var summary: some View {
        let count = points.reduce(0) { $0 + $1.count }
        if count > 0 {
            let average = measured.reduce(0.0) { $0 + ($1.average ?? 0) * Double($1.count) } / Double(count)
            HStack {
                MoodBadge(score: average).font(.title2)
                VStack(alignment: .leading) {
                    Text(String(format: "%.1f average", average)).font(.headline)
                    Text("\(count) check-ins · \(measured.count) of \(points.count) \(granularity.rawValue)s").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func reload() {
        guard let journal = library.journal else { return }
        points = (try? journal.moodSeries(in: window, by: granularity)) ?? []
        happiest = (try? journal.happiestPeriods(by: granularity == .month ? .month : .week, minimumCheckIns: 2)) ?? []
        recent = Array(((try? journal.checkIns()) ?? []).suffix(15).reversed())
        onThisDay = (try? journal.onThisDay()) ?? []
    }
}

/// One happy stretch: how it compares with usual, and what was going on, in the person's own words.
struct HappyPeriodRow: View {
    let period: HappyPeriod

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                MoodBadge(score: period.average).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(period.range.displayLabel).font(.headline)
                    Text(String(format: "%.1f from %d check-ins · usually %.1f", period.average, period.checkIns, period.baseline))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            let tags = period.people.map { ($0.name, "person.fill") } + period.topics.map { ($0.name, "tag.fill") }
            if !tags.isEmpty {
                Text("Came up more than usual").font(.caption).foregroundStyle(.secondary)
                FlowLayout { ForEach(tags, id: \.0) { Chip(text: $0.0, systemImage: $0.1) } }
            }
            ForEach(period.quotes) { quote in
                NavigationLink(value: quote.entryID) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("“\(quote.text)”").italic()
                        Text(DayKey.display(quote.day)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(period.events) { event in
                Label("\(event.text) · \(DayKey.display(event.day, style: .dateTime.day().month(.abbreviated)))", systemImage: "calendar")
                    .font(.subheadline)
            }
            if let voice = period.voice, let wpm = voice.wordsPerMinute, let usual = voice.usualWordsPerMinute, abs(wpm - usual) >= 10 {
                Text("Supporting detail: you spoke at about \(Int(wpm)) words a minute, compared with \(Int(usual)) usually.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}
