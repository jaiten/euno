import Foundation

// MARK: Value types

struct TimelineDay: Identifiable, Equatable {
    var day: String
    var entries: [JournalEntry]
    var checkIns: [MoodCheckIn]
    var id: String { day }
    var averageMood: Double? { checkIns.isEmpty ? nil : Double(checkIns.map(\.score).reduce(0, +)) / Double(checkIns.count) }
}

enum MoodGranularity: String, CaseIterable, Identifiable {
    case day, week, month
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var component: Calendar.Component {
        switch self { case .day: .day; case .week: .weekOfYear; case .month: .month }
    }
}

/// One period of the mood chart. `average` is nil for a period with no check-ins: a gap, never a guess.
struct MoodPoint: Identifiable, Equatable {
    var start: Date
    var range: DayRange
    var average: Double?
    var count: Int
    var low: Int?
    var high: Int?
    var id: String { range.from ?? "" }
}

struct Lift: Equatable, Identifiable {
    var name: String
    /// Entries in the period that mention it.
    var count: Int
    /// How much more often it came up than usual (share in period ÷ share overall).
    var lift: Double
    var id: String { name }
}

struct DatedQuote: Equatable, Identifiable {
    var entryID: UUID
    var day: String
    var text: String
    var source: String
    var id: String { entryID.uuidString + text }
}

/// Voice measurements for a period compared with the person's own usual. Supporting evidence only:
/// the check-in is what says how someone felt.
struct VoiceContext: Equatable {
    var wordsPerMinute: Double?
    var usualWordsPerMinute: Double?
    var loudnessLufs: Double?
    var usualLoudnessLufs: Double?
    var pitchHz: Double?
    var usualPitchHz: Double?
    var segments: Int
}

struct HappyPeriod: Identifiable, Equatable {
    var range: DayRange
    var granularity: MoodGranularity
    var average: Double
    var checkIns: Int
    var baseline: Double
    var topics: [Lift]
    var people: [Lift]
    var events: [DatedQuote]
    var quotes: [DatedQuote]
    var voice: VoiceContext?
    var id: String { range.label }
}

struct SearchQuery: Equatable {
    var text = ""
    var range: DayRange = .all
    var personIDs: Set<Int64> = []
    var topics: Set<String> = []
    var mood: ClosedRange<Int>?
    var kinds: Set<EntryKind>?
    var pinnedOnly = false
    var limit = 200
}

struct SearchHit: Identifiable, Equatable {
    var entry: JournalEntry
    /// The matching segment, when the match is in the transcript.
    var segmentIndex: Int?
    var segmentStart: Double?
    /// Text around the match, with matches wrapped in « ».
    var snippet: String
    var mood: Double?
    var id: String { entry.id.uuidString + "-" + String(segmentIndex ?? -1) }
}

// MARK: Insights

extension JournalStore {
    /// Entries and check-ins grouped by day, newest day first.
    func timeline(in range: DayRange = .all, kinds: Set<EntryKind>? = nil) throws -> [TimelineDay] {
        let entries = try entries(in: range, kinds: kinds)
        let checkIns = try checkIns(in: range)
        var days: [String: TimelineDay] = [:]
        for entry in entries { days[entry.day, default: TimelineDay(day: entry.day, entries: [], checkIns: [])].entries.append(entry) }
        for checkIn in checkIns { days[checkIn.day, default: TimelineDay(day: checkIn.day, entries: [], checkIns: [])].checkIns.append(checkIn) }
        return days.values.sorted { $0.day > $1.day }
    }

    /// The start of the period containing `date`.
    func periodStart(_ date: Date, _ granularity: MoodGranularity) -> Date {
        calendar.dateInterval(of: granularity.component, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    func periodRange(_ start: Date, _ granularity: MoodGranularity) -> DayRange {
        let end = calendar.date(byAdding: granularity.component, value: 1, to: start).flatMap { calendar.date(byAdding: .day, value: -1, to: $0) } ?? start
        return DayRange(from: DayKey.string(start, calendar: calendar), to: DayKey.string(end, calendar: calendar))
    }

    /// Mood from check-ins only, one point per period from the first to the last period in range (or with data),
    /// including empty periods so charts show gaps honestly.
    func moodSeries(in range: DayRange = .all, by granularity: MoodGranularity) throws -> [MoodPoint] {
        let checkIns = try checkIns(in: range)
        let firstDay = range.from.flatMap { DayKey.date($0, calendar: calendar) } ?? checkIns.first.map(\.at)
        let lastDay = range.to.flatMap { DayKey.date($0, calendar: calendar) } ?? checkIns.last.map(\.at)
        guard let firstDay, let lastDay, firstDay <= lastDay else { return [] }
        var buckets: [Date: [Int]] = [:]
        for checkIn in checkIns {
            guard let date = DayKey.date(checkIn.day, calendar: calendar) else { continue }
            buckets[periodStart(date, granularity), default: []].append(checkIn.score)
        }
        var points: [MoodPoint] = []
        var cursor = periodStart(firstDay, granularity)
        let last = periodStart(lastDay, granularity)
        while cursor <= last, points.count < 5000 {
            let scores = buckets[cursor] ?? []
            points.append(MoodPoint(start: cursor, range: periodRange(cursor, granularity),
                                    average: scores.isEmpty ? nil : Double(scores.reduce(0, +)) / Double(scores.count),
                                    count: scores.count, low: scores.min(), high: scores.max()))
            guard let next = calendar.date(byAdding: granularity.component, value: 1, to: cursor) else { break }
            cursor = next
        }
        return points
    }

    /// Mood for one entry: its own check-ins, otherwise the check-ins of its day.
    func mood(for entry: JournalEntry) throws -> Double? {
        let own = try checkIns(entryID: entry.id)
        let scores = (own.isEmpty ? try checkIns(in: DayRange(from: entry.day, to: entry.day)) : own).map(\.score)
        return scores.isEmpty ? nil : Double(scores.reduce(0, +)) / Double(scores.count)
    }

    /// The periods with the highest check-in average, above the person's own usual, with what stood out in them.
    func happiestPeriods(in range: DayRange = .all, by granularity: MoodGranularity = .week, minimumCheckIns: Int = 2,
                         limit: Int = 3) throws -> [HappyPeriod] {
        let all = try checkIns(in: range)
        guard !all.isEmpty else { return [] }
        let baseline = Double(all.map(\.score).reduce(0, +)) / Double(all.count)
        let candidates = try moodSeries(in: range, by: granularity)
            .compactMap { point -> (MoodPoint, Double)? in point.average.map { (point, $0) } }
            .filter { $0.0.count >= minimumCheckIns && $0.1 > baseline }
            .sorted { $0.1 == $1.1 ? $0.0.count > $1.0.count : $0.1 > $1.1 }
            .prefix(limit)

        let everything = try entries(in: range)
        let topicShare = try shares(of: "SELECT et.entry_id AS e, t.name AS n FROM entry_topics et JOIN topics t ON t.id = et.topic_id",
                                    entries: everything)
        let personShare = try shares(of: "SELECT ep.entry_id AS e, p.name AS n FROM entry_people ep JOIN people p ON p.id = ep.person_id",
                                     entries: everything)
        let usualVoice = try voice(in: range)

        return try candidates.map { point, average in
            let inPeriod = everything.filter { point.range.contains($0.day) }
            let ids = Set(inPeriod.map(\.id))
            func lifts(_ table: (byEntry: [UUID: Set<String>], overall: [String: Double])) -> [Lift] {
                var counts: [String: Int] = [:]
                for id in ids { for name in table.byEntry[id] ?? [] { counts[name, default: 0] += 1 } }
                return counts.compactMap { name, count -> Lift? in
                    let share = Double(count) / Double(max(1, ids.count))
                    let lift = share / max(table.overall[name] ?? share, 0.0001)
                    return lift >= 1.2 || everything.count == inPeriod.count ? Lift(name: name, count: count, lift: lift) : nil
                }
                .sorted { ($0.count, $0.lift, $1.name) > ($1.count, $1.lift, $0.name) }
                .prefix(4).map { $0 }
            }
            return HappyPeriod(range: point.range, granularity: granularity, average: average, checkIns: point.count,
                               baseline: baseline, topics: lifts(topicShare), people: lifts(personShare),
                               events: try periodEvents(point.range), quotes: try brightQuotes(point.range),
                               voice: try voice(in: point.range, usual: usualVoice))
        }
    }

    /// For each entry, the names linked by `sql` (columns e, n), and each name's share of all entries.
    private func shares(of sql: String, entries: [JournalEntry]) throws -> (byEntry: [UUID: Set<String>], overall: [String: Double]) {
        let wanted = Set(entries.map(\.id))
        var byEntry: [UUID: Set<String>] = [:]
        for row in try db.query(sql) {
            guard let id = row.string("e").flatMap(UUID.init(uuidString:)), wanted.contains(id), let name = row.string("n") else { continue }
            byEntry[id, default: []].insert(name)
        }
        var counts: [String: Int] = [:]
        for names in byEntry.values { for name in names { counts[name, default: 0] += 1 } }
        return (byEntry, counts.mapValues { Double($0) / Double(max(1, entries.count)) })
    }

    static let brightEmotions: Set<String> = ["happy", "joyful", "excited", "grateful", "proud", "calm", "relieved", "hopeful",
                                               "content", "loved", "peaceful", "energized", "confident", "glad", "delighted"]

    /// The person's own words from a period: positive emotions first, then check-in notes from good days.
    private func brightQuotes(_ range: DayRange) throws -> [DatedQuote] {
        var quotes = try db.query("""
            SELECT em.entry_id, e.day, em.emotion, em.quote FROM emotions em JOIN entries e ON e.id = em.entry_id
            WHERE e.day BETWEEN ? AND ? AND em.quote IS NOT NULL ORDER BY em.intensity DESC, e.day
            """, [.from(range.from), .from(range.to)]).compactMap { row -> DatedQuote? in
            guard Self.brightEmotions.contains(row.string("emotion") ?? ""), let id = row.string("entry_id").flatMap(UUID.init(uuidString:)),
                  let quote = row.string("quote") else { return nil }
            return DatedQuote(entryID: id, day: row.string("day") ?? "", text: quote, source: row.string("emotion") ?? "")
        }
        for checkIn in try checkIns(in: range) where checkIn.score >= 4 {
            if let note = checkIn.note, let entryID = checkIn.entryID {
                quotes.append(DatedQuote(entryID: entryID, day: checkIn.day, text: note, source: "check-in note"))
            }
        }
        var seen = Set<String>()
        return Array(quotes.filter { seen.insert($0.text.lowercased()).inserted }.prefix(4))
    }

    private func periodEvents(_ range: DayRange) throws -> [DatedQuote] {
        try db.query("""
            SELECT ev.entry_id, e.day, ev.description, ev.occurred_on FROM events ev JOIN entries e ON e.id = ev.entry_id
            WHERE e.day BETWEEN ? AND ? ORDER BY e.day LIMIT 5
            """, [.from(range.from), .from(range.to)]).compactMap { row in
            guard let id = row.string("entry_id").flatMap(UUID.init(uuidString:)) else { return nil }
            return DatedQuote(entryID: id, day: row.string("occurred_on") ?? row.string("day") ?? "",
                              text: row.string("description") ?? "", source: "event")
        }
    }

    func voice(in range: DayRange, usual: VoiceContext? = nil) throws -> VoiceContext? {
        var sql = """
            SELECT avg(s.wpm) AS wpm, avg(s.loudness_lufs) AS lufs, avg(s.pitch_median_hz) AS pitch, count(*) AS n
            FROM segments s JOIN entries e ON e.id = s.entry_id WHERE s.wpm IS NOT NULL
            """
        var args: [V?] = []
        if let from = range.from { sql += " AND e.day >= ?"; args.append(.text(from)) }
        if let to = range.to { sql += " AND e.day <= ?"; args.append(.text(to)) }
        guard let row = try db.query(sql, args).first, let n = row.int("n"), n > 0 else { return nil }
        return VoiceContext(wordsPerMinute: row.double("wpm"), usualWordsPerMinute: usual?.wordsPerMinute,
                            loudnessLufs: row.double("lufs"), usualLoudnessLufs: usual?.loudnessLufs,
                            pitchHz: row.double("pitch"), usualPitchHz: usual?.pitchHz, segments: n)
    }

    // MARK: Search

    /// Turns what someone typed into a safe FTS5 query: every word must match, as a prefix.
    static func ftsQuery(_ text: String) -> String? {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { $0.replacingOccurrences(of: "'", with: "") }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        return words.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    /// Searches transcripts, titles and summaries within a date range and filters. With no text, lists the
    /// matching entries. Results are ordered by relevance, then newest first.
    func search(_ query: SearchQuery) throws -> [SearchHit] {
        var filters = ""
        var filterArgs: [V?] = []
        if let from = query.range.from { filters += " AND e.day >= ?"; filterArgs.append(.text(from)) }
        if let to = query.range.to { filters += " AND e.day <= ?"; filterArgs.append(.text(to)) }
        if let kinds = query.kinds { filters += " AND e.kind IN (\(kinds.map { "'\($0.rawValue)'" }.joined(separator: ",")))" }
        if query.pinnedOnly { filters += " AND e.pinned = 1" }
        if !query.personIDs.isEmpty {
            filters += " AND e.id IN (SELECT entry_id FROM entry_people WHERE person_id IN (\(query.personIDs.map(String.init).joined(separator: ","))))"
        }
        if !query.topics.isEmpty {
            filters += " AND e.id IN (SELECT et.entry_id FROM entry_topics et JOIN topics t ON t.id = et.topic_id WHERE t.name IN (\(query.topics.map { _ in "?" }.joined(separator: ","))))"
            filterArgs += query.topics.sorted().map { .text($0) }
        }
        let moodSQL = "coalesce((SELECT avg(score) FROM mood_checkins m WHERE m.entry_id = e.id), (SELECT avg(score) FROM mood_checkins m WHERE m.day = e.day))"
        if let mood = query.mood {
            filters += " AND \(moodSQL) BETWEEN ? AND ?"
            filterArgs += [.int(Int64(mood.lowerBound)), .double(Double(mood.upperBound) + 0.001)]
        }

        guard let match = Self.ftsQuery(query.text) else {
            return try db.query("SELECT e.*, \(moodSQL) AS mood FROM entries e WHERE 1 = 1\(filters) ORDER BY e.recorded_at DESC LIMIT \(query.limit)",
                                filterArgs).map { row in
                SearchHit(entry: Self.entry(from: row), snippet: String((row.string("summary") ?? row.string("transcript") ?? "").prefix(160)),
                          mood: row.double("mood"))
            }
        }

        var hits: [(SearchHit, Double)] = []
        for row in try db.query("""
            SELECT e.*, s.idx AS seg_idx, s.start AS seg_start, \(moodSQL) AS mood,
                   snippet(segments_fts, 0, '«', '»', '…', 14) AS snip, bm25(segments_fts) AS rank
            FROM segments_fts JOIN segments s ON s.id = segments_fts.rowid JOIN entries e ON e.id = s.entry_id
            WHERE segments_fts MATCH ?\(filters) ORDER BY rank LIMIT \(query.limit)
            """, [.text(match)] + filterArgs) {
            hits.append((SearchHit(entry: Self.entry(from: row), segmentIndex: row.int("seg_idx"), segmentStart: row.double("seg_start"),
                                   snippet: row.string("snip") ?? "", mood: row.double("mood")), row.double("rank") ?? 0))
        }
        let found = Set(hits.map(\.0.entry.id))
        for row in try db.query("""
            SELECT e.*, \(moodSQL) AS mood, snippet(entries_fts, -1, '«', '»', '…', 14) AS snip, bm25(entries_fts) AS rank
            FROM entries_fts JOIN entries e ON e.rowid = entries_fts.rowid
            WHERE entries_fts MATCH ?\(filters) ORDER BY rank LIMIT \(query.limit)
            """, [.text(match)] + filterArgs) {
            let entry = Self.entry(from: row)
            guard !found.contains(entry.id) else { continue }
            hits.append((SearchHit(entry: entry, snippet: row.string("snip") ?? "", mood: row.double("mood")), row.double("rank") ?? 0))
        }
        // Lower bm25 is better. Ties go to the newer entry, then to the earlier moment in it.
        return hits.sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            if a.0.entry.recordedAt != b.0.entry.recordedAt { return a.0.entry.recordedAt > b.0.entry.recordedAt }
            return (a.0.segmentIndex ?? -1) < (b.0.segmentIndex ?? -1)
        }.prefix(query.limit).map(\.0)
    }

    /// Entries recorded on this month and day in earlier years.
    func onThisDay(_ date: Date? = nil) throws -> [JournalEntry] {
        let today = DayKey.string(date ?? now(), calendar: calendar)
        return try db.query("SELECT * FROM entries WHERE substr(day, 6) = ? AND day < ? ORDER BY day DESC",
                            [.text(String(today.dropFirst(5))), .text(today)]).map(Self.entry(from:))
    }
}

// MARK: Date ranges in plain words

/// Reads date ranges such as "last month", "in March", "2025", "since May", "past 3 weeks" or
/// "2025-01-01 to 2025-02-15". Returns the range and the text with the date phrase taken out.
enum DateRangeParser {
    struct Result: Equatable { var range: DayRange; var phrase: String; var remainder: String }

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                         "october", "november", "december"]
    static let monthPattern = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"

    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Result? {
        let lower = text.lowercased()
        let today = calendar.startOfDay(for: now)
        func key(_ date: Date) -> String { DayKey.string(date, calendar: calendar) }
        func add(_ component: Calendar.Component, _ value: Int, _ date: Date) -> Date { calendar.date(byAdding: component, value: value, to: date) ?? date }
        func interval(_ component: Calendar.Component, _ date: Date) -> DayRange {
            guard let i = calendar.dateInterval(of: component, for: date) else { return DayRange(from: key(date), to: key(date)) }
            return DayRange(from: key(i.start), to: key(add(.day, -1, i.end)))
        }
        func monthIndex(_ name: String) -> Int? { months.firstIndex { $0.hasPrefix(String(name.prefix(3))) }.map { $0 + 1 } }
        /// A month name means its most recent occurrence that is not in the future, unless a year is given.
        func month(_ name: String, year: Int?) -> DayRange? {
            guard let m = monthIndex(name) else { return nil }
            let currentYear = calendar.component(.year, from: today), currentMonth = calendar.component(.month, from: today)
            let y = year ?? (m > currentMonth ? currentYear - 1 : currentYear)
            guard let date = calendar.date(from: DateComponents(year: y, month: m, day: 1)) else { return nil }
            return interval(.month, date)
        }
        /// The start of a single date phrase, used by "since" and "from … to …".
        func point(_ phrase: String) -> DayRange? {
            let p = phrase.trimmingCharacters(in: .whitespaces)
            if let d = DayKey.date(p, calendar: calendar), p.count == 10 { return DayRange(from: key(d), to: key(d)) }
            if p == "today" { return DayRange(from: key(today), to: key(today)) }
            if p == "yesterday" { let d = add(.day, -1, today); return DayRange(from: key(d), to: key(d)) }
            if let r = match(p, "^(\\d{4})-(\\d{2})$"), let y = Int(r[1]), let m = Int(r[2]),
               let d = calendar.date(from: DateComponents(year: y, month: m, day: 1)) { return interval(.month, d) }
            if let r = match(p, "^(\\d{4})$"), let y = Int(r[1]), let d = calendar.date(from: DateComponents(year: y, month: 1, day: 1)) {
                return interval(.year, d)
            }
            if let r = match(p, "^\(monthPattern)(?:\\s+(\\d{4}))?$") { return month(r[1], year: Int(r[2])) }
            return nil
        }

        typealias Rule = (pattern: String, make: ([String]) -> DayRange?)
        let rules: [Rule] = [
            ("\\b(?:from|between)\\s+(.+?)\\s+(?:to|and|until|through)\\s+(.+?)(?=[\\s?.!,]*$|\\s+(?:about|when|what|how|did|was|were)\\b)", { r in
                guard let a = point(r[1]), let b = point(r[2]) else { return nil }
                return DayRange(from: a.from, to: b.to) }),
            ("\\b(\\d{4}-\\d{2}-\\d{2})\\s*(?:to|-|–|until|through)\\s*(\\d{4}-\\d{2}-\\d{2})\\b", { r in
                guard let a = point(r[1]), let b = point(r[2]) else { return nil }
                return DayRange(from: a.from, to: b.to) }),
            ("\\bsince\\s+(\\d{4}-\\d{2}-\\d{2}|\\d{4}-\\d{2}|\\d{4}|yesterday|\(monthPattern)(?:\\s+\\d{4})?)\\b", { r in
                point(r[1]).map { DayRange(from: $0.from, to: key(today)) } }),
            ("\\b(?:in the |over the )?(?:last|past)\\s+(\\d+|two|three|four|five|six|seven|eight|nine|ten|twelve)\\s+(days?|weeks?|months?|years?)\\b", { r in
                let words = ["two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "twelve": 12]
                guard let n = Int(r[1]) ?? words[r[1]], n > 0 else { return nil }
                let unit: Calendar.Component = r[2].hasPrefix("day") ? .day : r[2].hasPrefix("week") ? .weekOfYear : r[2].hasPrefix("month") ? .month : .year
                return DayRange(from: key(add(.day, 1, add(unit, -n, today))), to: key(today)) }),
            ("\\btoday\\b", { _ in DayRange(from: key(today), to: key(today)) }),
            ("\\byesterday\\b", { _ in let d = add(.day, -1, today); return DayRange(from: key(d), to: key(d)) }),
            ("\\bthis\\s+(week|month|year)\\b", { r in
                let unit: Calendar.Component = r[1] == "week" ? .weekOfYear : r[1] == "month" ? .month : .year
                let i = interval(unit, today)
                return DayRange(from: i.from, to: key(today)) }),
            ("\\blast\\s+(week|month|year)\\b", { r in
                let unit: Calendar.Component = r[1] == "week" ? .weekOfYear : r[1] == "month" ? .month : .year
                return interval(unit, add(unit, -1, today)) }),
            ("\\b(?:on\\s+)?(\\d{4}-\\d{2}-\\d{2})\\b", { r in point(r[1]) }),
            ("\\b(?:in\\s+)?(\\d{4}-\\d{2})\\b", { r in point(r[1]) }),
            ("\\b(?:in|during)\\s+\(monthPattern)(?:\\s+(\\d{4}))?\\b", { r in month(r[1], year: Int(r[2])) }),
            ("\\b\(monthPattern)\\s+(\\d{4})\\b", { r in month(r[1], year: Int(r[2])) }),
            ("\\b(?:in|during)\\s+(20\\d{2}|19\\d{2})\\b", { r in point(r[1]) }),
            ("\\b(20\\d{2})\\b", { r in point(r[1]) }),
        ]
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive]) else { continue }
            let ns = lower as NSString
            guard let m = regex.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)) else { continue }
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            guard let range = rule.make(groups) else { continue }
            let original = text as NSString
            let remainder = original.replacingCharacters(in: m.range, with: " ")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Result(range: range, phrase: original.substring(with: m.range).trimmingCharacters(in: .whitespaces), remainder: remainder)
        }
        return nil
    }

    private static func match(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }
}
