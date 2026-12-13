import Foundation

/// The journal database: entries, segments, people, topics, extraction results, mood check-ins
/// and corrections. All text stays on device; deletes cascade and `secure_delete` scrubs freed pages.
final class JournalStore {
    typealias V = SQLiteDatabase.Value
    static let schemaVersion = 1

    let db: SQLiteDatabase
    var calendar: Calendar
    var now: () -> Date

    init(path: String, calendar: Calendar = .current, now: @escaping () -> Date = Date.init) throws {
        db = try SQLiteDatabase(path: path)
        self.calendar = calendar
        self.now = now
        try migrate()
    }

    // MARK: Schema

    private func migrate() throws {
        let version = try db.scalarInt("PRAGMA user_version") ?? 0
        guard version < Self.schemaVersion else { return }
        try db.transaction {
            try db.execute(Self.schemaV1)
            try db.execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    static let schemaV1 = """
    CREATE TABLE IF NOT EXISTS entries (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL DEFAULT 'journal' CHECK (kind IN ('journal', 'therapy', 'meeting')),
        title TEXT NOT NULL,
        recorded_at REAL NOT NULL,
        day TEXT NOT NULL,
        duration REAL NOT NULL DEFAULT 0,
        transcript TEXT NOT NULL DEFAULT '',
        summary TEXT,
        pinned INTEGER NOT NULL DEFAULT 0,
        consent_confirmed_at REAL,
        safety_flag INTEGER NOT NULL DEFAULT 0,
        extraction_status TEXT NOT NULL DEFAULT 'pending',
        extraction_model TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS entries_day ON entries(day);

    CREATE TABLE IF NOT EXISTS segments (
        id INTEGER PRIMARY KEY,
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        idx INTEGER NOT NULL,
        start REAL NOT NULL DEFAULT 0,
        end REAL NOT NULL DEFAULT 0,
        text TEXT NOT NULL,
        wpm REAL, articulation_wpm REAL, speaking_share REAL, pause_before REAL,
        loudness_lufs REAL, pitch_median_hz REAL,
        UNIQUE (entry_id, idx)
    );

    CREATE TABLE IF NOT EXISTS people (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        relationship TEXT,
        created_at REAL NOT NULL
    );
    CREATE TABLE IF NOT EXISTS person_aliases (
        alias TEXT PRIMARY KEY COLLATE NOCASE,
        person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS entry_people (
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE,
        mentions INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY (entry_id, person_id)
    );

    CREATE TABLE IF NOT EXISTS topics (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE
    );
    CREATE TABLE IF NOT EXISTS entry_topics (
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        topic_id INTEGER NOT NULL REFERENCES topics(id) ON DELETE CASCADE,
        PRIMARY KEY (entry_id, topic_id)
    );

    CREATE TABLE IF NOT EXISTS events (
        id INTEGER PRIMARY KEY,
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        description TEXT NOT NULL,
        occurred_on TEXT,
        quote TEXT
    );
    CREATE TABLE IF NOT EXISTS emotions (
        id INTEGER PRIMARY KEY,
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        emotion TEXT NOT NULL,
        intensity INTEGER NOT NULL CHECK (intensity BETWEEN 1 AND 5),
        quote TEXT
    );
    CREATE TABLE IF NOT EXISTS commitments (
        id INTEGER PRIMARY KEY,
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        text TEXT NOT NULL,
        due_on TEXT,
        status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done', 'dropped')),
        quote TEXT,
        created_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS mood_checkins (
        id INTEGER PRIMARY KEY,
        entry_id TEXT REFERENCES entries(id) ON DELETE CASCADE,
        at REAL NOT NULL,
        day TEXT NOT NULL,
        score INTEGER NOT NULL CHECK (score BETWEEN 1 AND 5),
        note TEXT
    );
    CREATE INDEX IF NOT EXISTS mood_checkins_day ON mood_checkins(day);

    CREATE TABLE IF NOT EXISTS corrections (
        id INTEGER PRIMARY KEY,
        kind TEXT NOT NULL CHECK (kind IN ('name', 'word')),
        wrong TEXT NOT NULL,
        right TEXT NOT NULL,
        scope_entry_id TEXT,
        remember INTEGER NOT NULL DEFAULT 0,
        alias_added INTEGER NOT NULL DEFAULT 0,
        replacements INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        undone_at REAL
    );
    CREATE TABLE IF NOT EXISTS correction_edits (
        correction_id INTEGER NOT NULL REFERENCES corrections(id) ON DELETE CASCADE,
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        before_json TEXT NOT NULL,
        PRIMARY KEY (correction_id, entry_id)
    );

    CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );

    CREATE VIRTUAL TABLE IF NOT EXISTS segments_fts USING fts5(
        text, content='segments', content_rowid='id', tokenize='unicode61 remove_diacritics 2'
    );
    CREATE TRIGGER IF NOT EXISTS segments_ai AFTER INSERT ON segments BEGIN
        INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
    END;
    CREATE TRIGGER IF NOT EXISTS segments_ad AFTER DELETE ON segments BEGIN
        INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
    END;
    CREATE TRIGGER IF NOT EXISTS segments_au AFTER UPDATE OF text ON segments BEGIN
        INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
        INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
    END;

    CREATE VIRTUAL TABLE IF NOT EXISTS entries_fts USING fts5(
        title, summary, content='entries', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2'
    );
    CREATE TRIGGER IF NOT EXISTS entries_ai AFTER INSERT ON entries BEGIN
        INSERT INTO entries_fts(rowid, title, summary) VALUES (new.rowid, new.title, coalesce(new.summary, ''));
    END;
    CREATE TRIGGER IF NOT EXISTS entries_ad AFTER DELETE ON entries BEGIN
        INSERT INTO entries_fts(entries_fts, rowid, title, summary) VALUES ('delete', old.rowid, old.title, coalesce(old.summary, ''));
    END;
    CREATE TRIGGER IF NOT EXISTS entries_au AFTER UPDATE OF title, summary ON entries BEGIN
        INSERT INTO entries_fts(entries_fts, rowid, title, summary) VALUES ('delete', old.rowid, old.title, coalesce(old.summary, ''));
        INSERT INTO entries_fts(rowid, title, summary) VALUES (new.rowid, new.title, coalesce(new.summary, ''));
    END;
    """

    // MARK: Entries

    /// Inserts or updates an entry from a processed note. Remembered corrections are applied to the text first.
    /// A changed transcript replaces the segments and clears earlier extraction results; check-ins, pin and kind are kept.
    @discardableResult
    func upsertEntry(id: UUID, title: String, recordedAt: Date, duration: Double,
                     segments: [JournalSegment], kind: EntryKind? = nil) throws -> JournalEntry {
        let corrected = try segments.map { segment -> JournalSegment in
            var copy = segment
            copy.text = try autoCorrect(segment.text)
            return copy
        }
        let transcript = corrected.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
        let day = DayKey.string(recordedAt, calendar: calendar)
        let stamp = now().timeIntervalSince1970
        let flagged = SafetyScreen.matches(in: transcript).isEmpty == false
        try db.transaction {
            let existing = try db.query("SELECT transcript FROM entries WHERE id = ?", [.text(id.uuidString)]).first
            if let existing {
                try db.run("""
                    UPDATE entries SET title = ?, recorded_at = ?, day = ?, duration = ?, updated_at = ?\(kind == nil ? "" : ", kind = ?")
                    WHERE id = ?
                    """, [.text(title), .double(recordedAt.timeIntervalSince1970), .text(day), .double(duration), .double(stamp)]
                    + (kind.map { [V.text($0.rawValue)] } ?? []) + [.text(id.uuidString)])
                guard existing.string("transcript") != transcript else { return }
                try clearExtraction(id)
                try db.run("DELETE FROM segments WHERE entry_id = ?", [.text(id.uuidString)])
                try db.run("UPDATE entries SET transcript = ?, safety_flag = ?, extraction_status = 'pending' WHERE id = ?",
                           [.text(transcript), .from(flagged), .text(id.uuidString)])
            } else {
                try db.run("""
                    INSERT INTO entries (id, kind, title, recorded_at, day, duration, transcript, safety_flag, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.text(id.uuidString), .text((kind ?? .journal).rawValue), .text(title), .double(recordedAt.timeIntervalSince1970),
                          .text(day), .double(duration), .text(transcript), .from(flagged), .double(stamp), .double(stamp)])
            }
            for (index, segment) in corrected.enumerated() {
                try db.run("""
                    INSERT INTO segments (entry_id, idx, start, end, text, wpm, articulation_wpm, speaking_share, pause_before, loudness_lufs, pitch_median_hz)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.text(id.uuidString), .int(Int64(index)), .double(segment.start), .double(segment.end), .text(segment.text),
                          .from(segment.wordsPerMinute), .from(segment.articulationWordsPerMinute), .from(segment.speakingShare),
                          .from(segment.pauseBefore), .from(segment.loudnessLufs), .from(segment.pitchMedianHz)])
            }
        }
        return try entry(id)!
    }

    func entry(_ id: UUID) throws -> JournalEntry? {
        try db.query("SELECT * FROM entries WHERE id = ?", [.text(id.uuidString)]).first.map(Self.entry(from:))
    }

    func entries(in range: DayRange = .all, kinds: Set<EntryKind>? = nil) throws -> [JournalEntry] {
        var sql = "SELECT * FROM entries WHERE 1 = 1"
        var args: [V?] = []
        if let from = range.from { sql += " AND day >= ?"; args.append(.text(from)) }
        if let to = range.to { sql += " AND day <= ?"; args.append(.text(to)) }
        if let kinds { sql += " AND kind IN (\(kinds.map { "'\($0.rawValue)'" }.joined(separator: ",")))" }
        return try db.query(sql + " ORDER BY recorded_at DESC", args).map(Self.entry(from:))
    }

    func segments(_ id: UUID) throws -> [JournalSegment] {
        try db.query("SELECT * FROM segments WHERE entry_id = ? ORDER BY idx", [.text(id.uuidString)]).map { row in
            JournalSegment(index: row.int("idx") ?? 0, start: row.double("start") ?? 0, end: row.double("end") ?? 0,
                           text: row.string("text") ?? "", wordsPerMinute: row.double("wpm"),
                           articulationWordsPerMinute: row.double("articulation_wpm"), speakingShare: row.double("speaking_share"),
                           pauseBefore: row.double("pause_before"), loudnessLufs: row.double("loudness_lufs"),
                           pitchMedianHz: row.double("pitch_median_hz"))
        }
    }

    func setPinned(_ id: UUID, _ pinned: Bool) throws {
        try db.run("UPDATE entries SET pinned = ? WHERE id = ?", [.from(pinned), .text(id.uuidString)])
    }

    func setKind(_ id: UUID, _ kind: EntryKind, consentConfirmed: Bool) throws {
        try db.run("UPDATE entries SET kind = ?, consent_confirmed_at = ? WHERE id = ?",
                   [.text(kind.rawValue), consentConfirmed ? .double(now().timeIntervalSince1970) : .null, .text(id.uuidString)])
    }

    /// Deletes the entry and everything derived from it (segments, links, extraction, check-ins tied to it, search rows).
    func deleteEntry(_ id: UUID) throws {
        try db.transaction {
            try db.run("DELETE FROM entries WHERE id = ?", [.text(id.uuidString)])
            try deleteOrphans()
        }
    }

    /// Removes everything. The caller also deletes audio, reports and the database file.
    func deleteEverything() throws {
        try db.transaction {
            for table in ["app_settings", "correction_edits", "corrections", "mood_checkins", "commitments", "emotions", "events", "entry_topics",
                          "topics", "entry_people", "person_aliases", "people", "segments", "entries"] {
                try db.run("DELETE FROM \(table)")
            }
        }
        try db.execute("INSERT INTO segments_fts(segments_fts) VALUES ('rebuild'); INSERT INTO entries_fts(entries_fts) VALUES ('rebuild')")
        try db.execute("VACUUM")
    }

    private func deleteOrphans() throws {
        try db.run("DELETE FROM people WHERE id NOT IN (SELECT person_id FROM entry_people) AND id NOT IN (SELECT person_id FROM person_aliases)")
        try db.run("DELETE FROM topics WHERE id NOT IN (SELECT topic_id FROM entry_topics)")
    }

    static func entry(from row: SQLiteDatabase.Row) -> JournalEntry {
        JournalEntry(id: UUID(uuidString: row.string("id") ?? "") ?? UUID(),
                     kind: EntryKind(rawValue: row.string("kind") ?? "") ?? .journal,
                     title: row.string("title") ?? "", recordedAt: Date(timeIntervalSince1970: row.double("recorded_at") ?? 0),
                     day: row.string("day") ?? "", duration: row.double("duration") ?? 0, transcript: row.string("transcript") ?? "",
                     summary: row.string("summary"), pinned: row.bool("pinned"),
                     consentConfirmedAt: row.double("consent_confirmed_at").map(Date.init(timeIntervalSince1970:)),
                     safetyFlag: row.bool("safety_flag"),
                     extractionStatus: ExtractionStatus(rawValue: row.string("extraction_status") ?? "") ?? .pending,
                     extractionModel: row.string("extraction_model"))
    }

    // MARK: Mood check-ins

    @discardableResult
    func addCheckIn(score: Int, note: String? = nil, entryID: UUID? = nil, at date: Date? = nil) throws -> MoodCheckIn {
        guard (1...5).contains(score) else { throw SQLiteDatabase.Failure(message: "Mood score must be 1–5") }
        let at = date ?? now()
        let day = DayKey.string(at, calendar: calendar)
        let cleaned = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        try db.run("INSERT INTO mood_checkins (entry_id, at, day, score, note) VALUES (?, ?, ?, ?, ?)",
                   [.from(entryID?.uuidString), .double(at.timeIntervalSince1970), .text(day), .int(Int64(score)),
                    .from(cleaned?.isEmpty == false ? cleaned : nil)])
        return MoodCheckIn(id: db.lastInsertID, entryID: entryID, at: at, day: day, score: score, note: cleaned)
    }

    func updateCheckIn(_ id: Int64, score: Int, note: String?) throws {
        guard (1...5).contains(score) else { return }
        try db.run("UPDATE mood_checkins SET score = ?, note = ? WHERE id = ?", [.int(Int64(score)), .from(note), .int(id)])
    }

    func deleteCheckIn(_ id: Int64) throws { try db.run("DELETE FROM mood_checkins WHERE id = ?", [.int(id)]) }

    func checkIns(in range: DayRange = .all, entryID: UUID? = nil) throws -> [MoodCheckIn] {
        var sql = "SELECT * FROM mood_checkins WHERE 1 = 1"
        var args: [V?] = []
        if let from = range.from { sql += " AND day >= ?"; args.append(.text(from)) }
        if let to = range.to { sql += " AND day <= ?"; args.append(.text(to)) }
        if let entryID { sql += " AND entry_id = ?"; args.append(.text(entryID.uuidString)) }
        return try db.query(sql + " ORDER BY at", args).map { row in
            MoodCheckIn(id: Int64(row.int("id") ?? 0), entryID: row.string("entry_id").flatMap(UUID.init(uuidString:)),
                        at: Date(timeIntervalSince1970: row.double("at") ?? 0), day: row.string("day") ?? "",
                        score: row.int("score") ?? 3, note: row.string("note"))
        }
    }

    // MARK: Extraction results

    /// Stores validated extraction for an entry, replacing earlier results. People resolve through aliases
    /// (remembered name corrections) before new people are created.
    func saveExtraction(_ result: EntryExtraction, for id: UUID, model: String) throws {
        let entryID = V.text(id.uuidString)
        try db.transaction {
            try clearExtraction(id)
            try db.run("UPDATE entries SET summary = ?, extraction_status = 'done', extraction_model = ?, updated_at = ? WHERE id = ?",
                       [.from(result.summary), .text(model), .double(now().timeIntervalSince1970), entryID])
            for person in result.people {
                let personID = try findOrCreatePerson(person.name, relationship: person.relationship)
                try db.run("""
                    INSERT INTO entry_people (entry_id, person_id, mentions) VALUES (?, ?, ?)
                    ON CONFLICT (entry_id, person_id) DO UPDATE SET mentions = mentions + excluded.mentions
                    """, [entryID, .int(personID), .int(Int64(max(1, person.mentions)))])
            }
            for topic in result.topics {
                try db.run("INSERT INTO topics (name) VALUES (?) ON CONFLICT (name) DO NOTHING", [.text(topic)])
                try db.run("INSERT OR IGNORE INTO entry_topics (entry_id, topic_id) SELECT ?, id FROM topics WHERE name = ?",
                           [entryID, .text(topic)])
            }
            for event in result.events {
                try db.run("INSERT INTO events (entry_id, description, occurred_on, quote) VALUES (?, ?, ?, ?)",
                           [entryID, .text(event.description), .from(event.occurredOn), .from(event.quote)])
            }
            for emotion in result.emotions {
                try db.run("INSERT INTO emotions (entry_id, emotion, intensity, quote) VALUES (?, ?, ?, ?)",
                           [entryID, .text(emotion.emotion), .int(Int64(emotion.intensity)), .from(emotion.quote)])
            }
            for commitment in result.commitments {
                // A commitment already marked done or dropped for this entry is not added again.
                try db.run("""
                    INSERT INTO commitments (entry_id, text, due_on, quote, created_at)
                    SELECT ?1, ?2, ?3, ?4, ?5 WHERE NOT EXISTS (SELECT 1 FROM commitments WHERE entry_id = ?1 AND text = ?2)
                    """, [entryID, .text(commitment.text), .from(commitment.dueOn), .from(commitment.quote),
                          .double(now().timeIntervalSince1970)])
            }
            try deleteOrphans()
        }
    }

    func markExtractionFailed(_ id: UUID) throws {
        try db.run("UPDATE entries SET extraction_status = 'failed' WHERE id = ?", [.text(id.uuidString)])
    }

    private func clearExtraction(_ id: UUID) throws {
        let entryID = V.text(id.uuidString)
        for table in ["entry_people", "entry_topics", "events", "emotions"] {
            try db.run("DELETE FROM \(table) WHERE entry_id = ?", [entryID])
        }
        // Commitments the person has already acted on are kept.
        try db.run("DELETE FROM commitments WHERE entry_id = ? AND status = 'open'", [entryID])
        try db.run("UPDATE entries SET summary = NULL WHERE id = ?", [entryID])
    }

    func pendingExtraction() throws -> [JournalEntry] {
        try db.query("SELECT * FROM entries WHERE extraction_status = 'pending' AND transcript != '' ORDER BY recorded_at")
            .map(Self.entry(from:))
    }

    // MARK: People and topics

    func person(named name: String) throws -> Person? {
        let row = try db.query("""
            SELECT p.* FROM people p WHERE p.name = ?1
            UNION SELECT p.* FROM people p JOIN person_aliases a ON a.person_id = p.id WHERE a.alias = ?1
            LIMIT 1
            """, [.text(name)]).first
        return row.map { Person(id: Int64($0.int("id") ?? 0), name: $0.string("name") ?? "", relationship: $0.string("relationship")) }
    }

    @discardableResult
    func findOrCreatePerson(_ name: String, relationship: String? = nil) throws -> Int64 {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = try person(named: cleaned) {
            if let relationship, existing.relationship == nil {
                try db.run("UPDATE people SET relationship = ? WHERE id = ?", [.text(relationship), .int(existing.id)])
            }
            return existing.id
        }
        try db.run("INSERT INTO people (name, relationship, created_at) VALUES (?, ?, ?)",
                   [.text(cleaned), .from(relationship), .double(now().timeIntervalSince1970)])
        return db.lastInsertID
    }

    func people() throws -> [Person] {
        try db.query("""
            SELECT p.id, p.name, p.relationship, coalesce(sum(ep.mentions), 0) AS mentions
            FROM people p LEFT JOIN entry_people ep ON ep.person_id = p.id
            GROUP BY p.id ORDER BY mentions DESC, p.name
            """).map { Person(id: Int64($0.int("id") ?? 0), name: $0.string("name") ?? "", relationship: $0.string("relationship"),
                              mentions: $0.int("mentions") ?? 0) }
    }

    func updatePerson(_ id: Int64, relationship: String?) throws {
        try db.run("UPDATE people SET relationship = ? WHERE id = ?", [.from(relationship), .int(id)])
    }

    func aliases(of personID: Int64) throws -> [String] {
        try db.query("SELECT alias FROM person_aliases WHERE person_id = ? ORDER BY alias", [.int(personID)]).compactMap { $0.string("alias") }
    }

    func topics() throws -> [Topic] {
        try db.query("""
            SELECT t.id, t.name, count(et.entry_id) AS mentions FROM topics t
            LEFT JOIN entry_topics et ON et.topic_id = t.id GROUP BY t.id ORDER BY mentions DESC, t.name
            """).map { Topic(id: Int64($0.int("id") ?? 0), name: $0.string("name") ?? "", mentions: $0.int("mentions") ?? 0) }
    }

    // MARK: Commitments

    func commitments(status: Commitment.Status? = nil) throws -> [Commitment] {
        var sql = "SELECT c.*, e.day FROM commitments c JOIN entries e ON e.id = c.entry_id"
        var args: [V?] = []
        if let status { sql += " WHERE c.status = ?"; args.append(.text(status.rawValue)) }
        return try db.query(sql + " ORDER BY e.recorded_at DESC", args).map(Self.commitment(from:))
    }

    func setCommitment(_ id: Int64, status: Commitment.Status) throws {
        try db.run("UPDATE commitments SET status = ? WHERE id = ?", [.text(status.rawValue), .int(id)])
    }

    static func commitment(from row: SQLiteDatabase.Row) -> Commitment {
        Commitment(id: Int64(row.int("id") ?? 0), entryID: UUID(uuidString: row.string("entry_id") ?? "") ?? UUID(),
                   day: row.string("day") ?? "", text: row.string("text") ?? "", dueOn: row.string("due_on"),
                   status: Commitment.Status(rawValue: row.string("status") ?? "") ?? .open, quote: row.string("quote"))
    }

    // MARK: Detail

    func detail(_ id: UUID) throws -> EntryDetail? {
        guard let entry = try entry(id) else { return nil }
        let entryID = V.text(id.uuidString)
        let everyone = try people()
        let linked = try db.query("""
            SELECT p.id, p.name, p.relationship, ep.mentions FROM entry_people ep JOIN people p ON p.id = ep.person_id
            WHERE ep.entry_id = ? ORDER BY ep.mentions DESC, p.name
            """, [entryID]).map { row -> EntryPerson in
            let person = Person(id: Int64(row.int("id") ?? 0), name: row.string("name") ?? "", relationship: row.string("relationship"),
                                mentions: everyone.first { $0.id == Int64(row.int("id") ?? 0) }?.mentions ?? 0)
            return EntryPerson(person: person, mentions: row.int("mentions") ?? 1,
                               suggestion: NameMatcher.suggestion(for: person, among: everyone))
        }
        return EntryDetail(
            entry: entry, segments: try segments(id), people: linked,
            topics: try db.query("SELECT t.name FROM entry_topics et JOIN topics t ON t.id = et.topic_id WHERE et.entry_id = ? ORDER BY t.name",
                                 [entryID]).compactMap { $0.string("name") },
            events: try db.query("SELECT * FROM events WHERE entry_id = ? ORDER BY id", [entryID]).map {
                EntryEvent(description: $0.string("description") ?? "", occurredOn: $0.string("occurred_on"), quote: $0.string("quote")) },
            emotions: try db.query("SELECT * FROM emotions WHERE entry_id = ? ORDER BY intensity DESC", [entryID]).map {
                EntryEmotion(emotion: $0.string("emotion") ?? "", intensity: $0.int("intensity") ?? 3, quote: $0.string("quote")) },
            commitments: try db.query("SELECT c.*, e.day FROM commitments c JOIN entries e ON e.id = c.entry_id WHERE c.entry_id = ? ORDER BY c.id",
                                      [entryID]).map(Self.commitment(from:)),
            checkIns: try checkIns(entryID: id))
    }

    // MARK: Export

    /// Everything in the database as JSON, for the person to keep.
    func exportJSON() throws -> Data {
        var tables: [String: Any] = ["schema_version": Self.schemaVersion, "exported_at": ISO8601DateFormatter().string(from: now())]
        for table in ["entries", "segments", "people", "person_aliases", "entry_people", "topics", "entry_topics", "events",
                      "emotions", "commitments", "mood_checkins", "corrections"] {
            tables[table] = try db.query("SELECT * FROM \(table)").map { row -> [String: Any] in
                var object: [String: Any] = [:]
                for (key, value) in row.values {
                    switch value {
                    case .null: object[key] = NSNull()
                    case .int(let v): object[key] = v
                    case .double(let v): object[key] = v
                    case .text(let v): object[key] = v
                    }
                }
                return object
            }
        }
        return try JSONSerialization.data(withJSONObject: tables, options: [.prettyPrinted, .sortedKeys])
    }
}
