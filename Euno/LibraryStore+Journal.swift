import Foundation
import UserNotifications

/// The opt-in Claude backend: the person's own key, kept in the Keychain.
enum ClaudeSettings {
    static let key = KeychainSecret(service: "Euno.Claude")
    static let consentKey = "claudeConsent"
    static var consented: Bool { UserDefaults.standard.bool(forKey: consentKey) }
}

/// Keeps the journal database in step with the library: processed notes become entries, extraction runs in the
/// background, and corrections flow back into note transcripts and reports.
extension LibraryStore {
    var journalURL: URL { root.appendingPathComponent("journal.sqlite") }

    func openJournal() {
        do {
            let store = try JournalStore(path: journalURL.path)
            #if os(iOS)
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: journalURL.path + suffix) {
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                       ofItemAtPath: journalURL.path + suffix)
            }
            #endif
            journal = store
            for note in notes where note.status == .ready && (try? store.entry(note.id)) == nil { ingest(note, report: report(note.id)) }
            Task { await extractPending() }
        } catch {
            message = "Your journal could not be opened: \(error.localizedDescription)"
        }
    }

    /// Adds or refreshes a processed note's entry, with per-segment voice measurements when a report exists.
    func ingest(_ note: VoiceNote, report: VoiceAnalysisReport?) {
        guard let journal, note.status == .ready, !note.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try journal.upsertEntry(id: note.id, title: note.title, recordedAt: note.recordedAt, duration: note.duration,
                                    segments: Self.journalSegments(note, report: report))
            journalRevision += 1
        } catch { message = "Could not add \(note.title) to your journal: \(error.localizedDescription)" }
    }

    /// Note segments as journal segments. Older notes stored one segment per word; those are grouped into
    /// passages of about 30 words so search snippets read naturally.
    static func journalSegments(_ note: VoiceNote, report: VoiceAnalysisReport?) -> [JournalSegment] {
        let spoken = note.segments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if spoken.count > 1, !spoken.contains(where: { $0.end != nil }) {
            return stride(from: 0, to: spoken.count, by: 30).enumerated().map { index, start in
                let slice = spoken[start..<min(start + 30, spoken.count)]
                return JournalSegment(index: index, start: slice.first!.start, end: slice.last!.start,
                                      text: slice.map(\.text).joined(separator: " "))
            }
        }
        return spoken.enumerated().map { index, segment in
            let measured = report?.segments.first { abs($0.start - segment.start) < 0.01 && !$0.text.isEmpty }
            return JournalSegment(index: index, start: segment.start, end: segment.end ?? measured?.end ?? segment.start,
                                  text: segment.text, wordsPerMinute: measured?.wordsPerMinute,
                                  articulationWordsPerMinute: measured?.articulationWordsPerMinute,
                                  speakingShare: measured?.speakingShare, pauseBefore: measured?.pauseBefore,
                                  loudnessLufs: measured?.loudness.lufs, pitchMedianHz: measured?.pitch?.medianHz)
        }
    }

    // MARK: Extraction

    /// The model chosen in Settings, or nil for the built-in rules.
    func makeLanguageModel() -> LanguageModel? {
        switch ReflectionBackend.current {
        case .basic: return nil
        case .appleOnDevice: return AppleOnDeviceModel.isAvailable ? AppleOnDeviceModel() : nil
        case .claude:
            guard ClaudeSettings.consented, let key = ClaudeSettings.key.load(), !key.isEmpty else { return nil }
            return ClaudeLanguageModel(apiKey: key)
        }
    }

    /// Finds topics, people, events, emotions and commitments in entries that have not been read yet.
    /// Therapy and meeting recordings wait for recording consent and are never sent to a hosted model.
    func extractPending() async {
        guard let journal, !extracting else { return }
        extracting = true
        defer { extracting = false }
        let model = makeLanguageModel()
        guard let pending = try? journal.pendingExtraction() else { return }
        for entry in pending {
            if entry.kind.needsConsent, entry.consentConfirmedAt == nil { continue }
            let chosen = (entry.kind == .journal || model?.isOnDevice == true) ? model : nil
            do {
                let known = try journal.people().map(\.name)
                let result = try await EntryExtractor.extract(transcript: entry.transcript, day: entry.day, knownPeople: known,
                                                              model: chosen, topicHint: chosen == nil ? { TextAnalysis.topics($0) } : nil)
                // The transcript may have changed while the model was reading it.
                guard try journal.entry(entry.id)?.transcript == entry.transcript else { continue }
                try journal.saveExtraction(result, for: entry.id, model: chosen?.name ?? "Basic rules")
            } catch {
                try? journal.markExtractionFailed(entry.id)
            }
            journalRevision += 1
        }
    }

    /// Reads an entry again, for example after switching to a better model.
    func reextract(_ id: UUID) {
        guard let journal, let entry = try? journal.entry(id) else { return }
        _ = try? journal.db.run("UPDATE entries SET extraction_status = 'pending' WHERE id = ?", [.text(entry.id.uuidString)])
        journalRevision += 1
        Task { await extractPending() }
    }

    // MARK: Corrections

    /// Applies a name or word fix, then copies the corrected text back into the notes and their reports.
    @discardableResult
    func applyCorrection(kind: CorrectionRecord.Kind, wrong: String, right: String, scope: UUID?, remember: Bool) -> CorrectionRecord? {
        guard let journal else { return nil }
        do {
            let record = try journal.applyCorrection(kind: kind, wrong: wrong, right: right, scope: scope, remember: remember)
            syncTextFromJournal()
            lastCorrection = record.id
            message = record.replacements == 0
                ? "Saved “\(record.right)”. No text needed changing."
                : "Changed \(record.replacements) \(record.replacements == 1 ? "place" : "places") to “\(record.right)”."
            return record
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    func undoCorrection(_ id: Int64) {
        guard let journal else { return }
        do {
            try journal.undoCorrection(id)
            syncTextFromJournal()
            if lastCorrection == id { lastCorrection = nil }
            message = "Correction undone."
        } catch { message = error.localizedDescription }
    }

    /// Copies segment text from the journal into notes (and report JSON) wherever it differs.
    func syncTextFromJournal() {
        guard let journal else { return }
        var changed = false
        for index in notes.indices where notes[index].status == .ready {
            guard let segments = try? journal.segments(notes[index].id), !segments.isEmpty else { continue }
            let spoken = notes[index].segments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            guard segments.map(\.text) != spoken.map(\.text) else { continue }
            if spoken.count == segments.count {
                var updated: [TranscriptSegment] = []
                var cursor = 0
                for segment in notes[index].segments {
                    var copy = segment
                    if !segment.text.trimmingCharacters(in: .whitespaces).isEmpty { copy.text = segments[cursor].text; cursor += 1 }
                    updated.append(copy)
                }
                notes[index].segments = updated
            } else {
                notes[index].segments = segments.map { TranscriptSegment(start: $0.start, end: $0.end, text: $0.text) }
            }
            if var report = report(notes[index].id) {
                for i in report.segments.indices {
                    if let match = segments.first(where: { abs($0.start - report.segments[i].start) < 0.01 }) {
                        report.segments[i].text = match.text
                    }
                }
                try? VoiceAnalysisReport.encoder.encode(report).write(to: reportURL(notes[index].id), options: .atomic)
            }
            changed = true
        }
        if changed { save() }
        journalRevision += 1
    }

    // MARK: Check-ins

    func checkIn(score: Int, note: String?, entryID: UUID?) {
        do {
            try journal?.addCheckIn(score: score, note: note, entryID: entryID)
            journalRevision += 1
        } catch { message = error.localizedDescription }
    }

    // MARK: Privacy

    /// Writes everything in the journal to a JSON file the person can save or share.
    func exportJournal() throws -> URL {
        guard let journal else { throw NSError(domain: "Euno", code: 4, userInfo: [NSLocalizedDescriptionKey: "The journal is not open."]) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Euno-journal-\(DayKey.string(Date())).json")
        try journal.exportJSON().write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// Deletes every recording, transcript, report, journal entry, check-in, correction, saved key and reminder.
    func deleteEverything(includingModel: Bool) {
        guard !processing else { message = "Pause processing first."; return }
        let fm = FileManager.default
        for directory in [audioDirectory, reportDirectory] {
            for file in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: file) }
        }
        notes = []
        save()
        do { try journal?.deleteEverything() } catch { message = "Journal delete failed: \(error.localizedDescription)" }
        HostedAPIKey.save("")
        ClaudeSettings.key.save("")
        for key in [ClaudeSettings.consentKey, HostedTranscriber.Configuration.consentKey, ReminderSettings.enabledKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        if includingModel { whisperModel.delete() }
        for file in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.hasPrefix("Euno-journal-") { try? fm.removeItem(at: file) }
        checkInPrompt = nil
        journalRevision += 1
        message = "Everything was deleted from Euno on this device."
    }
}

/// A gentle daily reminder to record or check in, delivered locally (no server).
enum ReminderSettings {
    static let enabledKey = "dailyReminder"
    static let hourKey = "dailyReminderHour"
    static let minuteKey = "dailyReminderMinute"
    static let identifier = "euno.daily-checkin"

    static func schedule(hour: Int, minute: Int) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        let content = UNMutableNotificationContent()
        content.title = "How are you today?"
        content.body = "A quick check-in or a minute of voice note."
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hour, minute: minute), repeats: true)
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        do { try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) } catch { return false }
        return true
    }

    static func cancel() { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier]) }
}
