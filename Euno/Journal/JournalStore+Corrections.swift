import Foundation

/// A correction the person made ("Jon" → "John"), its reach and whether future transcripts get it automatically.
struct CorrectionRecord: Identifiable, Equatable {
    enum Kind: String { case name, word }
    var id: Int64
    var kind: Kind
    var wrong: String
    var right: String
    var scopeEntryID: UUID?
    var remember: Bool
    var replacements: Int
    var createdAt: Date
    var undone: Bool
}

struct CorrectionPreview: Equatable {
    var entries: Int
    var occurrences: Int
}

extension JournalStore {
    /// Text of one entry before a correction, so it can be undone exactly.
    private struct Snapshot: Codable {
        var segments: [String]
        var transcript: String
        var summary: String?
        var people: [Mention]
        var events: [[String?]]
        var emotions: [String?]
        var commitments: [[String?]]
        struct Mention: Codable { var name: String; var mentions: Int }
    }

    /// How many entries and occurrences a correction would change.
    func previewCorrection(wrong: String, scope entryID: UUID? = nil) throws -> CorrectionPreview {
        let entries = try affectedEntries(wrong: wrong, scope: entryID)
        let occurrences = entries.reduce(0) { $0 + TextCorrection.count(in: $1.transcript, of: wrong) }
        return CorrectionPreview(entries: entries.filter { TextCorrection.count(in: $0.transcript, of: wrong) > 0 }.count,
                                 occurrences: occurrences)
    }

    /// Replaces `wrong` with `right` in transcripts, segments and extracted text, either in one entry or everywhere.
    /// For names it also moves the person links to the right person (creating or merging) and, when `remember`
    /// is set, adds an alias so extraction and future transcripts use the right spelling.
    @discardableResult
    func applyCorrection(kind: CorrectionRecord.Kind, wrong: String, right: String, scope entryID: UUID? = nil,
                         remember: Bool = true) throws -> CorrectionRecord {
        let wrong = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = right.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wrong.isEmpty, !right.isEmpty, wrong != right else {
            throw SQLiteDatabase.Failure(message: "Enter both the wrong and the right spelling.")
        }
        let preserveCase = kind == .word
        return try db.transaction {
            try db.run("INSERT INTO corrections (kind, wrong, right, scope_entry_id, remember, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                       [.text(kind.rawValue), .text(wrong), .text(right), .from(entryID?.uuidString), .from(remember),
                        .double(now().timeIntervalSince1970)])
            let correctionID = db.lastInsertID
            var total = 0
            let wrongPerson = kind == .name ? try person(named: wrong) : nil
            let targetID: Int64? = kind == .name ? try findOrCreatePerson(right) : nil

            for entry in try affectedEntries(wrong: wrong, scope: entryID) {
                let id = V.text(entry.id.uuidString)
                let snapshot = try snapshot(entry.id)
                var changed = 0
                func fix(_ text: String?) -> String? {
                    guard let text else { return nil }
                    let result = TextCorrection.replace(in: text, wrong: wrong, right: right, preserveCase: preserveCase)
                    changed += result.count
                    return result.text
                }
                for row in try db.query("SELECT id, text FROM segments WHERE entry_id = ?", [id]) {
                    let before = row.string("text") ?? ""
                    let after = fix(before) ?? before
                    if after != before { try db.run("UPDATE segments SET text = ? WHERE id = ?", [.text(after), .int(Int64(row.int("id") ?? 0))]) }
                }
                let textChanges = changed
                let transcript = try segments(entry.id).map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
                try db.run("UPDATE entries SET transcript = ?, summary = ?, updated_at = ? WHERE id = ?",
                           [.text(transcript.isEmpty ? (fix(entry.transcript) ?? "") : transcript), .from(fix(entry.summary)),
                            .double(now().timeIntervalSince1970), id])
                for row in try db.query("SELECT id, description, quote FROM events WHERE entry_id = ?", [id]) {
                    try db.run("UPDATE events SET description = ?, quote = ? WHERE id = ?",
                               [.from(fix(row.string("description"))), .from(fix(row.string("quote"))), .int(Int64(row.int("id") ?? 0))])
                }
                for row in try db.query("SELECT id, quote FROM emotions WHERE entry_id = ?", [id]) {
                    try db.run("UPDATE emotions SET quote = ? WHERE id = ?", [.from(fix(row.string("quote"))), .int(Int64(row.int("id") ?? 0))])
                }
                for row in try db.query("SELECT id, text, quote FROM commitments WHERE entry_id = ?", [id]) {
                    try db.run("UPDATE commitments SET text = ?, quote = ? WHERE id = ?",
                               [.from(fix(row.string("text"))), .from(fix(row.string("quote"))), .int(Int64(row.int("id") ?? 0))])
                }
                var linkChanged = false
                if let targetID {
                    // Move the misspelled person's link onto the right person, merging mention counts.
                    if let wrongPerson, wrongPerson.id != targetID,
                       let existing = try db.query("SELECT mentions FROM entry_people WHERE entry_id = ? AND person_id = ?", [id, .int(wrongPerson.id)]).first {
                        try db.run("DELETE FROM entry_people WHERE entry_id = ? AND person_id = ?", [id, .int(wrongPerson.id)])
                        try link(targetID, entry: id, mentions: existing.int("mentions") ?? 1)
                        linkChanged = true
                    } else if textChanges > 0 {
                        try link(targetID, entry: id, mentions: textChanges)
                        linkChanged = true
                    }
                }
                guard changed > 0 || linkChanged else { continue }
                total += textChanges // what the person reads in the transcript, matching the preview
                let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
                try db.run("INSERT INTO correction_edits (correction_id, entry_id, before_json) VALUES (?, ?, ?)",
                           [.int(correctionID), id, .text(json)])
            }

            var aliasAdded = false
            if kind == .name, let targetID {
                if let wrongPerson, wrongPerson.id != targetID {
                    let remaining = try db.scalarInt("SELECT count(*) FROM entry_people WHERE person_id = ?", [.int(wrongPerson.id)]) ?? 0
                    // Everywhere (or nothing left): fold the misspelled person into the right one, keeping notes and aliases.
                    if entryID == nil || remaining == 0 {
                        try db.run("""
                            INSERT INTO entry_people (entry_id, person_id, mentions) SELECT entry_id, ?, mentions FROM entry_people WHERE person_id = ?
                            ON CONFLICT (entry_id, person_id) DO UPDATE SET mentions = mentions + excluded.mentions
                            """, [.int(targetID), .int(wrongPerson.id)])
                        try db.run("UPDATE people SET relationship = coalesce(relationship, ?) WHERE id = ?",
                                   [.from(wrongPerson.relationship), .int(targetID)])
                        try db.run("UPDATE person_aliases SET person_id = ? WHERE person_id = ?", [.int(targetID), .int(wrongPerson.id)])
                        try db.run("DELETE FROM people WHERE id = ?", [.int(wrongPerson.id)])
                    }
                }
                if remember, try db.scalarInt("SELECT count(*) FROM person_aliases WHERE alias = ?", [.text(wrong)]) == 0 {
                    try db.run("INSERT INTO person_aliases (alias, person_id) VALUES (?, ?)", [.text(wrong), .int(targetID)])
                    aliasAdded = true
                }
            }
            try db.run("DELETE FROM people WHERE id NOT IN (SELECT person_id FROM entry_people) AND id NOT IN (SELECT person_id FROM person_aliases)")
            try db.run("UPDATE corrections SET replacements = ?, alias_added = ? WHERE id = ?", [.int(Int64(total)), .from(aliasAdded), .int(correctionID)])
            return try correction(correctionID)!
        }
    }

    /// Restores every entry a correction touched to its exact earlier text and links, and forgets the remembered spelling.
    func undoCorrection(_ id: Int64) throws {
        guard let record = try correction(id), !record.undone else { return }
        try db.transaction {
            let aliasAdded = try db.query("SELECT alias_added FROM corrections WHERE id = ?", [.int(id)]).first?.bool("alias_added") ?? false
            if aliasAdded { try db.run("DELETE FROM person_aliases WHERE alias = ?", [.text(record.wrong)]) }
            for row in try db.query("SELECT entry_id, before_json FROM correction_edits WHERE correction_id = ?", [.int(id)]) {
                guard let entryText = row.string("entry_id"), let data = row.string("before_json")?.data(using: .utf8),
                      let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { continue }
                let entry = V.text(entryText)
                let segmentRows = try db.query("SELECT id FROM segments WHERE entry_id = ? ORDER BY idx", [entry])
                for (row, text) in zip(segmentRows, snapshot.segments) {
                    try db.run("UPDATE segments SET text = ? WHERE id = ?", [.text(text), .int(Int64(row.int("id") ?? 0))])
                }
                try db.run("UPDATE entries SET transcript = ?, summary = ? WHERE id = ?", [.text(snapshot.transcript), .from(snapshot.summary), entry])
                try db.run("DELETE FROM entry_people WHERE entry_id = ?", [entry])
                for mention in snapshot.people {
                    try link(try findOrCreatePerson(mention.name), entry: entry, mentions: mention.mentions)
                }
                for (row, values) in zip(try db.query("SELECT id FROM events WHERE entry_id = ? ORDER BY id", [entry]), snapshot.events) {
                    try db.run("UPDATE events SET description = ?, quote = ? WHERE id = ?",
                               [.from(values.first ?? nil), .from(values.count > 1 ? values[1] : nil), .int(Int64(row.int("id") ?? 0))])
                }
                for (row, quote) in zip(try db.query("SELECT id FROM emotions WHERE entry_id = ? ORDER BY id", [entry]), snapshot.emotions) {
                    try db.run("UPDATE emotions SET quote = ? WHERE id = ?", [.from(quote), .int(Int64(row.int("id") ?? 0))])
                }
                for (row, values) in zip(try db.query("SELECT id FROM commitments WHERE entry_id = ? ORDER BY id", [entry]), snapshot.commitments) {
                    try db.run("UPDATE commitments SET text = ?, quote = ? WHERE id = ?",
                               [.from(values.first ?? nil), .from(values.count > 1 ? values[1] : nil), .int(Int64(row.int("id") ?? 0))])
                }
            }
            try db.run("UPDATE corrections SET undone_at = ? WHERE id = ?", [.double(now().timeIntervalSince1970), .int(id)])
            try db.run("DELETE FROM people WHERE id NOT IN (SELECT person_id FROM entry_people) AND id NOT IN (SELECT person_id FROM person_aliases)")
        }
    }

    func corrections(includeUndone: Bool = false) throws -> [CorrectionRecord] {
        try db.query("SELECT * FROM corrections \(includeUndone ? "" : "WHERE undone_at IS NULL") ORDER BY id DESC")
            .map(Self.correction(from:))
    }

    func correction(_ id: Int64) throws -> CorrectionRecord? {
        try db.query("SELECT * FROM corrections WHERE id = ?", [.int(id)]).first.map(Self.correction(from:))
    }

    /// Stops applying a remembered correction to new transcripts without changing past entries.
    func forgetCorrection(_ id: Int64) throws {
        try db.run("UPDATE corrections SET remember = 0 WHERE id = ?", [.int(id)])
    }

    /// Applies every remembered, not-undone correction to new text, oldest first.
    func autoCorrect(_ text: String) throws -> String {
        var result = text
        for row in try db.query("SELECT kind, wrong, right FROM corrections WHERE remember = 1 AND undone_at IS NULL ORDER BY id") {
            result = TextCorrection.replace(in: result, wrong: row.string("wrong") ?? "", right: row.string("right") ?? "",
                                            preserveCase: row.string("kind") == "word").text
        }
        return result
    }

    private static func correction(from row: SQLiteDatabase.Row) -> CorrectionRecord {
        CorrectionRecord(id: Int64(row.int("id") ?? 0), kind: CorrectionRecord.Kind(rawValue: row.string("kind") ?? "") ?? .word,
                         wrong: row.string("wrong") ?? "", right: row.string("right") ?? "",
                         scopeEntryID: row.string("scope_entry_id").flatMap(UUID.init(uuidString:)), remember: row.bool("remember"),
                         replacements: row.int("replacements") ?? 0,
                         createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0), undone: row.double("undone_at") != nil)
    }

    private func affectedEntries(wrong: String, scope entryID: UUID?) throws -> [JournalEntry] {
        if let entryID { return try entry(entryID).map { [$0] } ?? [] }
        // Cheap prefilter; the whole-word match happens in TextCorrection. Names may also only exist as a person link.
        let person = try self.person(named: wrong)
        return try db.query("""
            SELECT * FROM entries WHERE transcript LIKE ?1 OR summary LIKE ?1
               OR id IN (SELECT entry_id FROM entry_people WHERE person_id = ?2)
            """, [.text("%\(wrong)%"), .int(person?.id ?? -1)]).map(Self.entry(from:))
    }

    private func snapshot(_ id: UUID) throws -> Snapshot {
        let entryID = V.text(id.uuidString)
        let entry = try self.entry(id)
        return Snapshot(
            segments: try segments(id).map(\.text), transcript: entry?.transcript ?? "", summary: entry?.summary,
            people: try db.query("SELECT p.name, ep.mentions FROM entry_people ep JOIN people p ON p.id = ep.person_id WHERE ep.entry_id = ?",
                                 [entryID]).map { Snapshot.Mention(name: $0.string("name") ?? "", mentions: $0.int("mentions") ?? 1) },
            events: try db.query("SELECT description, quote FROM events WHERE entry_id = ? ORDER BY id", [entryID])
                .map { [$0.string("description"), $0.string("quote")] },
            emotions: try db.query("SELECT quote FROM emotions WHERE entry_id = ? ORDER BY id", [entryID]).map { $0.string("quote") },
            commitments: try db.query("SELECT text, quote FROM commitments WHERE entry_id = ? ORDER BY id", [entryID])
                .map { [$0.string("text"), $0.string("quote")] })
    }

    private func link(_ personID: Int64, entry: V, mentions: Int) throws {
        try db.run("""
            INSERT INTO entry_people (entry_id, person_id, mentions) VALUES (?, ?, ?)
            ON CONFLICT (entry_id, person_id) DO UPDATE SET mentions = mentions + excluded.mentions
            """, [entry, .int(personID), .int(Int64(max(1, mentions)))])
    }

    // MARK: Settings stored with the journal (so "delete everything" removes them too)

    func safetyPlan() throws -> SafetyPlan {
        guard let json = try db.query("SELECT value FROM app_settings WHERE key = 'safety_plan'").first?.string("value"),
              let plan = try? JSONDecoder().decode(SafetyPlan.self, from: Data(json.utf8)) else { return SafetyPlan() }
        return plan
    }

    func saveSafetyPlan(_ plan: SafetyPlan) throws {
        let json = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        try db.run("INSERT INTO app_settings (key, value) VALUES ('safety_plan', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                   [.text(json)])
    }
}
