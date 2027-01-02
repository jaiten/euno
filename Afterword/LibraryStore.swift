import AVFoundation
import Foundation
import Observation
import SwiftUI

/// Observed piece by piece: a screen redraws only when something it actually shows changes.
@MainActor @Observable
final class LibraryStore {
    /// The app's library, shared with the background tasks that run while the app is closed.
    static let app = LibraryStore()
    var notes: [VoiceNote] = [] { didSet { gathered = nil } }
    /// Everyone in the notes, worked out once and again only when a note or a correction changes.
    @ObservationIgnored private var gathered: [Person]?
    var message: String?
    /// Why the AI couldn't write the last reflection. Shown as a small warning icon, not a banner.
    var aiProblem: String?
    var importing = false
    var processing = false
    var progress = ""
    var paused = false
    /// You tapped Pause: analysis waits for "Analyze now" instead of resuming on its own.
    var pausedByYou = false
    /// Picks the queue back up (after a relaunch or a trip to the background) unless you paused it.
    func resumeIfNeeded() async {
        await untilLoaded()
        // Back from the background mid-note: let the running loop carry on rather than stop after it.
        if !pausedByYou { paused = false }
        guard autoProcess, !pausedByYou, !processing, notes.contains(where: { $0.status == .queued }) else { return }
        await processQueue()
    }
    /// What the companion has learned about the person; see Memory.swift.
    private(set) var memories: [Memory] = []
    /// Quick daily check-ins, newest last.
    private(set) var checkIns: [CheckIn] = []
    /// Your corrections to People: names, relationships, merges, removals.
    var peopleEdits = PeopleEdits() { didSet { gathered = nil } }
    /// Afterword AI's short read on each person, by person key.
    var personSummaries: [String: PersonSummary] = [:]
    var summarizingPeople: Set<String> = []
    /// What Afterword noticed across your notes.
    var patterns = PatternBook()
    var findingPatterns = false
    var patternsFailedAt: Date?
    /// Whether the companion adds new memories after reflecting. Existing ones are still used.
    var learningEnabled = true { didSet { saveMemories() } }
    /// Send each recording (made small) with its transcript, so Afterword AI can hear how you sounded. Off by default.
    var hearVoice = UserDefaults.standard.bool(forKey: "hearVoice") {
        didSet { UserDefaults.standard.set(hearVoice, forKey: "hearVoice") }
    }
    /// The cloud model to use; `.none` reads Settings. Tests inject one along with a mock session.
    @ObservationIgnored var companionCloud: CloudAI.Configuration?? = .none
    @ObservationIgnored var companionSession: URLSession = .shared
    /// The calendar week holding today. Every week summary, on Home and in History, is keyed to calendar weeks,
    /// so the same week always has one story.
    var currentWeek: Period { Period.all(.week, from: Date()).last ?? Period(scope: .week, start: Date(), end: Date()) }
    /// Afterword AI's look back over this week (the same one History shows).
    var weekOverview: WeekOverview? { periodOverviews[currentWeek.id] }
    var overviewLoading: Bool { !periodsLoading.isEmpty }

    var weekFingerprint: String {
        let found = entries(in: currentWeek)
        return WeekOverview.fingerprint(notes: found.notes.filter { $0.hasWords }, checkIns: found.checkIns)
    }

    /// Rewrites this week's overview if its notes or check-ins changed or it's over 12 hours old.
    /// Waits while notes are being analysed, so it's written once with their reflections.
    func refreshWeekOverview(force: Bool = false) async {
        await refreshOverview(for: currentWeek, force: force)
    }

    @ObservationIgnored private var fillingWeeks = false
    /// Writes the summary for every week on Home that doesn't have one yet (or whose notes changed), newest first,
    /// one at a time. Runs alongside the note backlog rather than waiting for it, and stops when the AI says no.
    func fillWeekSummaries() async {
        await untilLoaded()
        guard !fillingWeeks, deepReflectionAvailable else { return }
        fillingWeeks = true
        defer { fillingWeeks = false }
        for period in recentWeeks.reversed() {
            if Task.isCancelled || paused { break }
            let before = periodOverviews[period.id]?.generatedAt
            while !periodsLoading.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            await refreshOverview(for: period)
            if overviewFailedAt[period.id] != nil, periodOverviews[period.id]?.generatedAt == before { break }
        }
    }

    /// Weeks worth showing on Home, oldest first, ending with this week: ones with something recorded.
    var recentWeeks: [Period] {
        let earliest = (notes.map(\.recordedAt) + checkIns.map(\.date)).min() ?? Date()
        let weeks = Period.all(.week, from: earliest, limit: 26)
        return weeks.filter { period in period.isCurrent || notes.contains { period.contains($0.recordedAt) } || checkIns.contains { period.contains($0.date) } }
    }

    /// Feelings in a period from notes' reflections and check-ins' words, added up, biggest first.
    func feelingMix(in period: Period) -> [FeelingShare] {
        var totals: [String: Double] = [:]
        for note in notes where period.contains(note.recordedAt) {
            for part in note.insight?.mix ?? [] { totals[part.feeling.lowercased(), default: 0] += part.share }
        }
        for checkIn in checkIns where period.contains(checkIn.date) {
            let words = checkIn.emotions ?? []
            for word in words { totals[word.lowercased(), default: 0] += 1 / Double(words.count) }
        }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return totals.map { FeelingShare(feeling: $0.key, share: $0.value / sum) }
            .sorted { $0.share != $1.share ? $0.share > $1.share : $0.feeling < $1.feeling }
    }

    // MARK: Looking back over a week or month

    private(set) var periodOverviews: [String: WeekOverview] = [:]
    private(set) var periodsLoading: Set<String> = []

    func entries(in period: Period) -> (notes: [VoiceNote], checkIns: [CheckIn]) {
        (notes.filter { period.contains($0.recordedAt) }.sorted { $0.recordedAt < $1.recordedAt },
         checkIns.filter { period.contains($0.date) }.sorted { $0.date < $1.date })
    }

    @ObservationIgnored private(set) var overviewFailedAt: [String: Date] = [:]
    static let overviewRetryAfter: TimeInterval = 10 * 60

    /// Writes (or rewrites, when its notes changed) the overview for a past or current week or month.
    func refreshOverview(for period: Period, force: Bool = false) async {
        // One look-back at a time: scrolling History shouldn't fire a request per card at once.
        guard periodsLoading.isEmpty, deepReflectionAvailable else { return }
        let found = entries(in: period)
        let notes = found.notes.filter { $0.hasWords }
        guard !notes.isEmpty || !found.checkIns.isEmpty else { return }
        // Months were first written like weeks; the mark has each rewritten once, when you next look at it.
        let fingerprint = WeekOverview.fingerprint(notes: notes, checkIns: found.checkIns) + (period.scope == .month ? "-m4" : "")
        if !force, let existing = periodOverviews[period.id], existing.fingerprint == fingerprint,
           !period.isCurrent || Date().timeIntervalSince(existing.generatedAt) < WeekOverview.freshFor { return }
        // A look-back that just failed (AI busy or offline) waits before trying again. Without this, every
        // card on screen retried the moment the last one gave up: a tight loop of requests and redraws.
        if !force, let failed = overviewFailedAt[period.id], Date().timeIntervalSince(failed) < Self.overviewRetryAfter { return }
        // Its notes are still being read: wait and write it once, not after every note. One that has no summary
        // at all only waits for the notes in hand, so a long backlog doesn't hold it up.
        if !force, notes.contains(where: { $0.status == .processing || reflecting.contains($0.id)
            || ($0.status == .queued && periodOverviews[period.id] != nil) }) { return }
        periodsLoading.insert(period.id)
        defer { periodsLoading.remove(period.id) }
        // Its own task: the card that asked may be redrawn or scrolled away, and that mustn't cancel the request
        // (it used to, every time, and each cancel counted as a failure and waited ten minutes).
        let memoryLines = MemoryBook.promptLines(memories, at: period.end)
        let cloud = companionCloud, session = companionSession, name = period.promptName, end = min(Date(), period.end)
        let checkIns = found.checkIns, isMonth = period.scope == .month
        let health = autoProcess ? HealthSync.shared.lines(from: period.start, to: period.end) : []
        guard var overview = await Task(operation: {
            await WeekOverview.generate(notes: notes, checkIns: checkIns, memories: memoryLines, health: health, period: name, month: isMonth,
                                        cloud: cloud, session: session, now: end)
        }).value else {
            overviewFailedAt[period.id] = Date()
            return
        }
        overviewFailedAt[period.id] = nil
        overview.fingerprint = fingerprint
        periodOverviews[period.id] = overview
        if canSave {
            try? JSONEncoder().encode(periodOverviews).write(to: root.appendingPathComponent("periods.json"), options: Self.keepSafely)
        }
    }

    var deepReflectionAvailable: Bool {
        Companion.appleAvailable || (companionCloud ?? CloudAI.Configuration.current()) != nil
    }
    let root: URL
    let audioDirectory: URL
    private let speech = SpeechService()
    @ObservationIgnored private var canSave = true

    /// Start processing as soon as new recordings arrive. Off in tests.
    let autoProcess: Bool

    init(root: URL? = nil, inboxes: [URL]? = nil, autoProcess: Bool? = nil) {
        self.inboxes = inboxes
        self.autoProcess = autoProcess ?? (root == nil)
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Afterword")
        audioDirectory = self.root.appendingPathComponent("Audio")
        Self.flushSaves()
        if root == nil {
            // The app: read the library in the background so the first screen draws straight away.
            // Nothing is saved until it's in, so an early save can never overwrite it with an empty list.
            canSave = false
            let root = self.root, audio = audioDirectory
            Task {
                let result = await Task.detached(priority: .userInitiated) { Result { try Self.readDisk(root: root, audio: audio) } }.value
                self.finishLoading(result)
            }
        } else {
            // Tests and previews: synchronously, so they can look straight away.
            finishLoading(Result { try Self.readDisk(root: self.root, audio: audioDirectory) })
        }
    }

    /// Encrypted until the phone is first unlocked after a restart, like library.json. Stricter protection made these
    /// files unreadable while the phone was locked, which is when iOS wakes the app at night to work.
    nonisolated static let keepSafely: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    /// A stored file, or nil if there isn't one. Throws when it's there but can't be read (the phone is locked), so
    /// nothing is ever mistaken for empty and written over. One that's damaged is set aside before it's replaced.
    nonisolated static func stored<T: Decodable>(_ type: T.Type, _ name: String, in root: URL) throws -> T? {
        let url = root.appendingPathComponent(name), files = FileManager.default
        guard files.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        if let value = try? JSONDecoder().decode(type, from: data) {
            // Files saved by older versions carry the stricter protection until their next save.
            try? files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            return value
        }
        let aside = root.appendingPathComponent(name + ".damaged")
        if !files.fileExists(atPath: aside.path) { try? files.copyItem(at: url, to: aside) }
        return nil
    }

    /// Everything Afterword keeps on disk, read in one go.
    struct OnDisk: Sendable {
        var notes: [VoiceNote] = []
        var trash: [VoiceNote] = []
        var memories: [Memory]?
        var learning = true
        var periods: [String: WeekOverview] = [:]
        var checkIns: [CheckIn] = []
        var peopleEdits = PeopleEdits()
        var personSummaries: [String: PersonSummary] = [:]
        var patterns = PatternBook()
    }

    nonisolated static func readDisk(root: URL, audio: URL) throws -> OnDisk {
        var disk = OnDisk()
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let index = root.appendingPathComponent("library.json")
        if FileManager.default.fileExists(atPath: index.path) {
            disk.notes = try JSONDecoder().decode([VoiceNote].self, from: Data(contentsOf: index))
            for i in disk.notes.indices where disk.notes[i].status == .processing { disk.notes[i].status = .queued }
            // Older builds called an empty or tiny recording a failure; it's just a quiet note.
            for i in disk.notes.indices where disk.notes[i].status == .failed
                && (disk.notes[i].isTooShortToHear || disk.notes[i].error?.hasPrefix("No speech") == true) {
                disk.notes[i].status = .ready; disk.notes[i].error = nil
            }
        }
        if let stored = try stored([VoiceNote].self, "trash.json", in: root) { disk.trash = stored }
        if let stored = try stored(StoredMemories.self, "memories.json", in: root) {
            var items = stored.items
            // Date memories learned before they carried one by the note they came from.
            let dates = Dictionary(disk.notes.map { ($0.id, $0.recordedAt) }, uniquingKeysWith: { a, _ in a })
            for i in items.indices where items[i].asOf == nil {
                if let source = items[i].sourceNote, let date = dates[source] { items[i].asOf = date }
            }
            disk.memories = items; disk.learning = stored.learning
        }
        if let stored = try stored([String: WeekOverview].self, "periods.json", in: root) { disk.periods = stored }
        if let stored = try stored([CheckIn].self, "checkins.json", in: root) { disk.checkIns = stored.sorted { $0.date < $1.date } }
        if let stored = try stored(PeopleEdits.self, "people.json", in: root) { disk.peopleEdits = stored }
        if let stored = try stored([String: PersonSummary].self, "person-summaries.json", in: root) { disk.personSummaries = stored }
        if let stored = try stored(PatternBook.self, "patterns.json", in: root) { disk.patterns = stored }
        return disk
    }

    private func finishLoading(_ result: Result<OnDisk, Error>) {
        switch result {
        case .success(let disk):
            notes = disk.notes
            trash = disk.trash
            if let items = disk.memories { memories = items; learningEnabled = disk.learning }
            periodOverviews = disk.periods
            checkIns = disk.checkIns
            peopleEdits = disk.peopleEdits
            personSummaries = disk.personSummaries
            patterns = disk.patterns
            canSave = true
            if couldNotOpen { couldNotOpen = false; message = nil }
        case .failure(let error):
            canSave = false
            couldNotOpen = true
            message = "Library could not be opened: \(error.localizedDescription). Existing data has been preserved."
        }
        loaded = true
    }

    /// The library was there but couldn't be read, usually because iOS woke the app before the phone was unlocked.
    @ObservationIgnored private(set) var couldNotOpen = false
    /// Tries again once the app is in front of you.
    func reopenIfNeeded() async {
        guard loaded, couldNotOpen else { return }
        let root = self.root, audio = audioDirectory
        let result = await Task.detached(priority: .userInitiated) { Result { try Self.readDisk(root: root, audio: audio) } }.value
        if couldNotOpen { finishLoading(result) }
    }

    /// Whether the library has been read from disk yet.
    private(set) var loaded = false
    /// Waits until the library is in. Anything that reads or changes notes at launch starts here.
    func untilLoaded() async {
        while !loaded { try? await Task.sleep(for: .milliseconds(20)) }
    }
    /// Saves the library without holding up the screen. With hundreds of notes, encoding the whole
    /// library takes long enough to freeze scrolling, and background work saves after every note.
    /// So `save()` hands a copy to a background queue, and a burst of saves becomes one write of the newest copy.
    @discardableResult func save() -> Bool {
        guard canSave else { return false }
        let url = root.appendingPathComponent("library.json")
        Self.latest.put(notes, for: url)
        Self.saver.async { [weak self] in
            guard let snapshot = Self.latest.take(for: url) else { return }   // a newer save already wrote it
            do { try JSONEncoder().encode(snapshot).write(to: url, options: .atomic) }
            catch { DispatchQueue.main.async { self?.message = "Could not save: \(error.localizedDescription)" } }
        }
        return true
    }
    nonisolated private static let saver = DispatchQueue(label: "afterword.library.save", qos: .userInitiated)
    nonisolated private static let latest = LatestSnapshot()
    /// Waits for any save still on its way to disk. Called before anything reads library.json.
    nonisolated static func flushSaves() { saver.sync {} }
    func audioURL(_ note: VoiceNote) -> URL { audioDirectory.appendingPathComponent(note.filename) }

    // MARK: Check-ins

    func saveCheckIn(_ checkIn: CheckIn) {
        var checkIn = checkIn
        checkIn.note = checkIn.note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !checkIn.isEmpty else { return }
        if let i = checkIns.firstIndex(where: { $0.id == checkIn.id }) { checkIns[i] = checkIn } else { checkIns.append(checkIn) }
        checkIns.sort { $0.date < $1.date }
        saveCheckIns()
        let saved = checkIn
        Task { await HealthSync.shared.save(saved) }
    }
    func deleteCheckIn(_ id: UUID) {
        checkIns.removeAll { $0.id == id }; saveCheckIns()
        Task { await HealthSync.shared.remove(id) }
    }
    private func saveCheckIns() {
        guard canSave else { return }
        do {
            try JSONEncoder().encode(checkIns).write(to: root.appendingPathComponent("checkins.json"), options: Self.keepSafely)
        } catch { message = "Could not save your check-in: \(error.localizedDescription)" }
    }

    // MARK: Companion memory

    fileprivate struct StoredMemories: Codable, Sendable { var learning: Bool; var items: [Memory] }
    func savePersonSummaries() {
        guard canSave else { return }
        try? JSONEncoder().encode(personSummaries)
            .write(to: root.appendingPathComponent("person-summaries.json"), options: Self.keepSafely)
    }
    func savePatterns() {
        guard canSave else { return }
        try? JSONEncoder().encode(patterns).write(to: root.appendingPathComponent("patterns.json"), options: Self.keepSafely)
    }

    func savePeopleEdits() {
        guard canSave else { return }
        try? JSONEncoder().encode(peopleEdits)
            .write(to: root.appendingPathComponent("people.json"), options: Self.keepSafely)
    }
    private func saveMemories() {
        guard canSave else { return }
        try? JSONEncoder().encode(StoredMemories(learning: learningEnabled, items: memories))
            .write(to: root.appendingPathComponent("memories.json"), options: Self.keepSafely)
    }
    /// Adds memories from a backup that aren't here yet.
    func restoreMemories(from file: URL) {
        guard let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(StoredMemories.self, from: data) else { return }
        let ids = Set(memories.map(\.id))
        let new = stored.items.filter { !ids.contains($0.id) }
        guard !new.isEmpty else { return }
        memories += new; saveMemories()
    }
    func addMemory(_ text: String) {
        let text = MemoryBook.clean(text)
        guard !text.isEmpty else { return }
        memories.append(Memory(text: text, sourceNote: nil, addedByYou: true)); saveMemories()
    }
    /// Something said in a chat worth keeping. Nil when it was already known.
    func remember(_ text: String, temporary: Bool = false) -> Memory? {
        let text = MemoryBook.clean(text)
        guard text.count >= 4, text.count <= 300, !memories.contains(where: { MemoryBook.isDuplicate($0.text, text) }) else { return nil }
        let memory = Memory(text: text, sourceNote: nil, addedByYou: true, temporary: temporary ? true : nil, asOf: Date())
        memories.append(memory); saveMemories()
        return memory
    }
    func editMemory(_ id: UUID, text: String) {
        guard let i = memories.firstIndex(where: { $0.id == id }) else { return }
        let text = MemoryBook.clean(text)
        // Clearing the text isn't a way to delete one; Forget is.
        guard !text.isEmpty, text != memories[i].text else { return }
        memories[i].text = text; memories[i].addedByYou = true
        saveMemories()
    }
    func forgetMemory(_ id: UUID) { memories.removeAll { $0.id == id }; saveMemories() }
    func forgetEverything() { memories.removeAll(); saveMemories() }
    func memories(from note: UUID) -> [Memory] { memories.filter { $0.sourceNote == note } }

    /// Everything the companion should know when reflecting on `note`.
    func context(for note: VoiceNote) -> CompanionContext {
        var context = CompanionContext.make(for: note, in: notes, memories: memories, checkIns: checkIns)
        // Who's who, as you corrected it, so the AI writes "Linda" rather than "Mum" next time.
        context.memories += peoplePromptLines
        context.answering = CompanionContext.answering(note, parent: note.replyTo.flatMap { id in notes.first { $0.id == id } })
        if let features = note.features {
            context.voice = VoiceSignals.lines(features, baseline: VoiceSignals.baseline(excluding: note.id, in: notes))
        }
        return context
    }

    /// Notes imported before original names were kept: a still-automatic title is the original name;
    /// otherwise Voice Memos usually wrote it into the file's metadata, so read it from there.
    func recoverOriginalNames() async {
        var changed = false
        for id in notes.filter({ $0.originalName == nil }).map(\.id) {
            guard let note = notes.first(where: { $0.id == id }) else { continue }
            var name: String? = note.hasDefaultTitle ? note.title : nil
            if name == nil, note.compacted != true {
                name = await AudioWorker.metadataTitle(of: audioURL(note))
            }
            guard let index = notes.firstIndex(where: { $0.id == id }) else { continue }
            // "" marks a note whose original name is gone, so it isn't looked for again.
            notes[index].originalName = name ?? ""
            changed = true
        }
        if changed { save() }
    }

    /// What recordings sound like, to recognise the same one in a different file.
    let soundPrints = SoundPrints()

    /// Older notes are being listened to again for their word times.
    @ObservationIgnored var retiming = false

    private(set) var compacting = false
    /// Once a note has been transcribed and measured, its audio is re-encoded at voice quality so 800 imports
    /// don't take gigabytes. It doesn't wait for the AI: that can be days behind on the free allowance.
    func compactAudioIfNeeded() async {
        await untilLoaded()
        guard !compacting, canSave else { return }
        compacting = true
        defer { compacting = false }
        await recoverOriginalNames()
        // Notes that become ready while this runs are picked up too; each is tried once.
        var tried = Set<UUID>()
        while let id = notes.first(where: { $0.canShrink && !reflecting.contains($0.id) && !tried.contains($0.id) })?.id {
            tried.insert(id)
            guard !Task.isCancelled, !(inBackground && paused) else { break }
            // Notes measured by an older version are measured again first, from the original.
            await measurePitchIfNeeded(id)
            // While the AI is reading a note it may be listening to the file, so leave it for the next pass.
            guard let note = notes.first(where: { $0.id == id }), note.canShrink, !reflecting.contains(id) else { continue }
            await shrink(note)
        }
    }

    private func shrink(_ note: VoiceNote) async {
        let source = audioURL(note)
        let temporary = audioDirectory.appendingPathComponent("\(note.digest).compact.m4a")
        let target = audioDirectory.appendingPathComponent("\(note.digest).m4a")
        let done: Bool = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard (try? AudioWorker.compact(source, to: temporary)) != nil else { try? fm.removeItem(at: temporary); return false }
            let before = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let after = (try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
            // Already small (or the encode failed quietly): keep the original.
            guard after > 0, after < before else { try? fm.removeItem(at: temporary); return true }
            do {
                if fm.fileExists(atPath: target.path) {
                    _ = try fm.replaceItemAt(target, withItemAt: temporary)
                } else {
                    try fm.moveItem(at: temporary, to: target)
                }
                return true
            } catch { try? fm.removeItem(at: temporary); return false }
        }.value
        guard done else { return }
        let replaced = source.standardizedFileURL != target.standardizedFileURL && FileManager.default.fileExists(atPath: target.path)
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            if replaced { notes[index].filename = target.lastPathComponent }
            notes[index].compacted = true
            save()
        } else if let index = trash.firstIndex(where: { $0.id == note.id }) {
            if replaced { trash[index].filename = target.lastPathComponent }
            trash[index].compacted = true
            saveTrash()
        } else { return }
        // The index names the small copy now; only then is the original let go.
        if replaced {
            await Task.detached(priority: .utility) {
                Self.flushSaves()
                try? FileManager.default.removeItem(at: source)
            }.value
        }
    }

    /// Notes measured by an older version of the voice analysis are measured again once, before they're reflected on.
    private func measurePitchIfNeeded(_ id: UUID) async {
        guard let note = notes.first(where: { $0.id == id }), note.features != nil,
              (note.features?.analysisVersion ?? 0) < VoiceAnalysis.version else { return }
        let url = audioURL(note)
        let result = await Task.detached(priority: .utility) { try? VoiceAnalysis.measure(url) }.value
        guard let index = notes.firstIndex(where: { $0.id == id }), var features = notes[index].features else { return }
        VoiceAnalysis.apply(result, to: &features, words: notes[index].transcript.split(whereSeparator: \.isWhitespace).count)
        notes[index].features = features
    }

    /// Reflects on one note with full context, stores the result, and learns from it.
    @discardableResult private func generateInsight(for id: UUID) async -> NoteInsight? {
        await measurePitchIfNeeded(id)
        guard let note = notes.first(where: { $0.id == id }), note.hasWords else { return nil }
        var audio: AudioClipInput?
        if hearVoice, note.hasAudio, (companionCloud ?? CloudAI.Configuration.current()) != nil {
            let url = audioURL(note)
            audio = await Task.detached(priority: .utility) {
                (try? AudioClip.wav(from: url)).map { AudioClipInput(wav: $0.data, seconds: $0.seconds, partial: $0.partial) }
            }.value
        }
        let insight = await Companion.insight(title: note.title, transcript: note.transcript, sentiment: note.sentiment,
                                              recordedAt: note.recordedAt, context: context(for: note),
                                              cloud: companionCloud, session: companionSession, audio: audio)
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return nil }
        // Briefly out of reach: keep what the note had (or nothing) and try again later, without a warning.
        if insight.retryLater == true { return insight }
        notes[index].aiFailures = insight.isDeep || !deepReflectionAvailable ? nil : (notes[index].aiFailures ?? 0) + 1
        var stored = insight
        if !learningEnabled { stored.learned = nil }
        notes[index].insight = stored
        if notes[index].hasDefaultTitle, let title = insight.title { notes[index].title = title }
        if !learningEnabled { stored.situations = nil }
        let learned = insight.learned ?? [], situations = insight.situations ?? []
        if learningEnabled, !learned.isEmpty || !situations.isEmpty {
            // Re-reflecting replaces what this note taught, rather than piling up near-duplicates.
            memories.removeAll { $0.sourceNote == id && !$0.addedByYou }
            memories = MemoryBook.merge(learned, into: memories, source: id, asOf: note.recordedAt)
            memories = MemoryBook.merge(situations, into: memories, source: id, temporary: true, asOf: note.recordedAt)
            saveMemories()
            await consolidateMemoriesIfNeeded()
        }
        if let reason = insight.fallbackReason { aiProblem = "\(note.title) got a simple suggestion instead. \(reason)" }
        else if insight.isDeep { aiProblem = nil }
        if insight.isDeep { await addDetails(id) }
        return insight
    }

    private(set) var detailing: Set<UUID> = []
    /// The takeaway, key points and quotes for one note, written once its reflection exists.
    func addDetails(_ id: UUID) async {
        guard !detailing.contains(id), let note = notes.first(where: { $0.id == id }),
              let insight = note.insight, insight.isDeep, !insight.hasOpenTopics, note.hasWords else { return }
        detailing.insert(id)
        defer { detailing.remove(id) }
        let transcript = note.transcript, title = note.title, cloud = companionCloud, session = companionSession
        // Its own task, so closing the note or a redraw doesn't throw the answer away.
        guard let details = await Task(operation: {
                  await Companion.details(for: transcript, title: title, cloud: cloud, session: session)
              }).value,
              let index = notes.firstIndex(where: { $0.id == id }), notes[index].insight != nil else { return }
        notes[index].insight?.apply(details)
        save()
    }

    @ObservationIgnored private var backfillingDetails = false
    /// Notes reflected on before details existed get them, newest first, a few at a time between other work.
    func addDetailsIfNeeded(limit: Int = 25) async {
        await untilLoaded()
        guard !backfillingDetails, deepReflectionAvailable else { return }
        let missing = notes.filter { $0.insight?.isDeep == true && $0.insight?.hasDetails == false && $0.hasWords }
            .sorted { $0.recordedAt > $1.recordedAt }.prefix(limit).map(\.id)
        guard !missing.isEmpty else { return }
        backfillingDetails = true
        defer { backfillingDetails = false }
        for id in missing {
            guard !paused, !Task.isCancelled else { break }
            await addDetails(id)
            if notes.first(where: { $0.id == id })?.insight?.hasDetails != true { break } // AI unavailable; try later
        }
    }

    /// Replaces a note's transcript by hand. The note is analysed again from the new words.
    func setTranscript(_ id: UUID, _ text: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != notes[index].transcript else { return }
        notes[index].segments = trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, text: trimmed)]
        notes[index].timed = nil
        notes[index].sentiment = TextAnalysis.sentiment(trimmed)
        notes[index].features = nil
        // With a transcript, the queue skips speech recognition and only measures the audio and reflects.
        notes[index].status = .queued
        notes[index].error = nil
        notes[index].insight = nil
        notes[index].aiFailures = nil
        notes[index].topics = TextAnalysis.topics(trimmed)
        save()
        if !trimmed.isEmpty { Task { await processQueue() } }
    }

    @ObservationIgnored private var consolidating = false
    @ObservationIgnored private var factsAfterMerge = 0
    private func consolidateMemoriesIfNeeded() async {
        // Only lasting facts are merged; situations expire on their own and keep their dates.
        let learned = memories.filter { !$0.addedByYou && !$0.isSituation }
        guard !consolidating, learned.count > MemoryBook.consolidateAbove,
              learned.count >= factsAfterMerge + MemoryBook.consolidateEvery else { return }
        consolidating = true
        defer { consolidating = false }
        guard let merged = await Companion.consolidate(learned.map(\.text), cloud: companionCloud, session: companionSession) else { return }
        memories = MemoryBook.replace(learned, with: merged, in: memories)
        factsAfterMerge = memories.filter { !$0.addedByYou && !$0.isSituation }.count
        saveMemories()
    }

    /// Notes whose reflection is a simple suggestion and could now get a deeper one.
    var notesWithSimpleReflections: [VoiceNote] {
        notes.filter { $0.status == .ready && $0.hasWords && $0.insight?.isDeep != true && ($0.aiFailures ?? 0) < VoiceNote.aiFailureLimit }
    }

    /// Re-reflects every note that only has a simple suggestion, oldest first so memories build up in order.
    func deepenReflections(quietly: Bool = false) async {
        guard !processing, deepReflectionAvailable else { return }
        processing = true; paused = false
        defer { processing = false; progress = "" }
        let week = currentWeek
        let simple = notesWithSimpleReflections
        let targets = (simple.filter { week.contains($0.recordedAt) }.sorted { $0.recordedAt > $1.recordedAt }
                       + simple.filter { !week.contains($0.recordedAt) }.sorted { $0.recordedAt < $1.recordedAt }).map(\.id)
        var done = 0, failed = 0
        await withTaskGroup(of: Bool.self) { group in
            var running = 0
            func finishOne() async {
                guard let deep = await group.next() else { return }
                running -= 1
                if deep { done += 1 } else { failed += 1 }
            }
            for (number, id) in targets.enumerated() {
                if paused { break }
                // New recordings come first: step aside and let the queue have them.
                if quietly, notes.contains(where: { $0.status == .queued }) { break }
                // Stop early rather than burn through a daily limit on failures.
                if failed >= 3, done == 0 { break }
                while running >= Self.analysesAtOnce { await finishOne() }
                progress = "Reflecting on note \(number + 1) of \(targets.count)"
                reflecting.insert(id)
                running += 1
                group.addTask { @MainActor in
                    let insight = await self.generateInsight(for: id)
                    self.reflecting.remove(id)
                    self.save()
                    return insight?.isDeep == true
                }
            }
            while running > 0 { await finishOne() }
        }
        if failed > 0 { lastDeepenFailure = Date() }
        if failed == 0 {
            if !quietly { message = "Reflected on \(done) \(done == 1 ? "note" : "notes")." }
        } else if !quietly {
            aiProblem = "Reflected on \(done) of \(targets.count) notes. " + (aiProblem.map { "Last problem: \($0)" } ?? "")
        }
    }
    /// Imports audio files and returns the ones whose audio is now in the library
    /// (newly added or already present), so callers can safely discard staged copies.
    @discardableResult func importFiles(_ urls: [URL]) async -> Set<URL> {
        await untilLoaded()
        // Another import is under way: these go next, rather than being dropped without a word.
        while importing { try? await Task.sleep(for: .milliseconds(100)); if Task.isCancelled { return [] } }
        guard canSave else { return [] }
        importing = true
        defer {
            importing = false
            // A share that arrived during this import asked for a drain; run it now.
            if drainRequested { Task { await drainInbox() } }
        }
        var added = 0, duplicates = 0, failures = 0
        var indexed = Set<URL>()
        let directory = audioDirectory
        // Read several files at once (hashing and copying are I/O bound), but add notes in order
        // and save once per batch so a large share stays fast without risking the index.
        let batchSize = 4
        var done = 0
        for start in stride(from: 0, to: urls.count, by: batchSize) {
            let batch = Array(urls[start..<min(start + batchSize, urls.count)])
            let results = await withTaskGroup(of: (Int, Result<ImportedAudio, Error>).self) { group in
                for (offset, url) in batch.enumerated() {
                    group.addTask {
                        do { return (offset, .success(try await AudioWorker.shared.importFile(url, into: directory))) }
                        catch { return (offset, .failure(error)) }
                    }
                }
                var collected = [Result<ImportedAudio, Error>?](repeating: nil, count: batch.count)
                for await (offset, result) in group { collected[offset] = result }
                return collected.compactMap { $0 }
            }
            // The same recording in a different file (renamed, transcribed or re-encoded since) is found by its sound.
            let known = notes + trash   // notes first: a copy of one you have shouldn't bring back a deleted one
            var sameAs = [UUID?](repeating: nil, count: batch.count), sameInBatch = Set<Int>()
            var fresh: [SoundPrints.Recording] = []
            for (k, result) in results.enumerated() {
                guard case .success(let imported) = result, !known.contains(where: { $0.has(digest: imported.digest) }) else { continue }
                let new = SoundPrints.Recording(url: directory.appendingPathComponent(imported.filename), duration: imported.duration, key: imported.digest)
                let near = known.filter { abs($0.duration - new.duration) <= SoundPrint.lengthTolerance }
                if let found = await soundPrints.match(for: new, in: near.map(recording)) { sameAs[k] = near[found].id }
                else if await soundPrints.match(for: new, in: fresh) != nil { sameInBatch.insert(k) }
                else { fresh.append(new) }
            }
            let before = notes.count
            var batchIndexed: [URL] = []
            var learned = false, restoredNow: [UUID] = []
            for (k, (url, result)) in zip(batch, results).enumerated() {
                guard case .success(let imported) = result else { failures += 1; continue }
                let isSame = { (note: VoiceNote) in note.has(digest: imported.digest) || note.id == sameAs[k] }
                if sameInBatch.contains(k) || notes.contains(where: isSame) || trash.contains(where: isSame) {
                    // Already here, perhaps made smaller or under another name: drop the fresh copy unless a note uses it.
                    if !(notes + trash).contains(where: { $0.filename == imported.filename }) {
                        try? FileManager.default.removeItem(at: directory.appendingPathComponent(imported.filename))
                    }
                    indexed.insert(url)
                    if let i = notes.firstIndex(where: isSame) {
                        if !notes[i].has(digest: imported.digest) { notes[i].otherDigests = (notes[i].otherDigests ?? []) + [imported.digest]; learned = true }
                        duplicates += 1
                    } else if let deleted = trash.first(where: isSame) {
                        // Importing a recording that's in Recently deleted brings that note back, reflections and all.
                        restoredNow.append(deleted.id)
                    } else { duplicates += 1 }
                    continue
                }
                var note = VoiceNote(title: VoiceNote.title(forImported: url),
                                     filename: imported.filename, digest: imported.digest,
                                     recordedAt: imported.date, duration: imported.duration)
                note.originalName = note.title
                // Voice Memos' own transcript: keep it, so processing only analyses.
                if let transcript = imported.transcript { note.segments = transcript }
                if let pending = pendingPrompts.removeValue(forKey: url.lastPathComponent) {
                    note.prompt = pending.prompt
                    note.replyTo = pending.replyTo
                }
                notes.append(note)
                batchIndexed.append(url)
            }
            if learned { save() }
            if notes.count > before {
                guard save() else {
                    failures += notes.count - before
                    notes.removeLast(notes.count - before)
                    break
                }
                added += notes.count - before
                indexed.formUnion(batchIndexed)
            }
            for id in restoredNow { restore(id) }
            done += batch.count
            progress = "Importing \(done) of \(urls.count)"
        }
        progress = ""
        var parts: [String] = []
        if added > 0 || duplicates == 0 { parts.append("Imported \(added) \(added == 1 ? "recording" : "recordings").") }
        if duplicates > 0 {
            parts.append(added == 0 && failures == 0
                ? "\(duplicates == 1 ? "That recording is" : "Those \(duplicates) recordings are") already in your library."
                : "Skipped \(duplicates) already in your library.")
        }
        if failures > 0 { parts.append("\(failures) \(failures == 1 ? "file" : "files") could not be read.") }
        // A recording made in Afterword just appears in the list; only problems are worth a message.
        message = quietImport && failures == 0 && duplicates == 0 ? nil : parts.joined(separator: " ")
        quietImport = false
        // Analyse straight after importing; no need to tap Process.
        if added > 0, autoProcess { Task { await processQueue() } }
        return indexed
    }

    /// Folders other apps hand recordings to: Documents/Inbox, where iOS copies a file opened
    /// in Afterword from a share sheet, and the share extension's App Group inbox.
    private func inboxDirectories() -> [URL] {
        if let inboxes { return inboxes }
        // Recordings made in Afterword are staged in a folder the app owns, listed first so `addRecording`
        // uses it. Documents/Inbox is where iOS hands over files from "Open In": apps may read and delete
        // there but not write, so a recording moved into it fails on a real iPhone (the Simulator allows it).
        let recordings = root.appendingPathComponent("Recordings", isDirectory: true)
        var directories = [recordings, FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox")]
        do { directories.append(try SharedInbox.directory()) } catch { message = error.localizedDescription }
        return directories
    }

    func storageUse() async -> StorageUse {
        let root = self.root, audio = audioDirectory, inboxes = inboxDirectories(), deleted = Set(trash.map(\.filename))
        return await Task.detached(priority: .userInitiated) {
            StorageUse.measure(root: root, audio: audio, inboxes: inboxes, temporary: FileManager.default.temporaryDirectory, trashFiles: deleted)
        }.value
    }

    /// Recordings waiting in an inbox: loose files, or files inside a per-recording staging folder.
    /// Hidden entries are copies still being written; ones abandoned for a day are removed.
    nonisolated static func pendingFiles(in inbox: URL) -> [URL] {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]) else { return [] }
        var files: [URL] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if entry.lastPathComponent.hasPrefix(".") {
                if let modified = values?.contentModificationDate, modified < Date().addingTimeInterval(-86_400) {
                    try? manager.removeItem(at: entry)
                }
                continue
            }
            if values?.isDirectory == true {
                let staged = (try? manager.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)) ?? []
                let audio = staged.filter { !$0.lastPathComponent.hasPrefix(".") }
                if audio.isEmpty { try? manager.removeItem(at: entry) }
                files += audio
            } else {
                files.append(entry)
            }
        }
        return files
    }

    @ObservationIgnored private var drainRequested = false
    private let inboxes: [URL]?

    /// Imports everything waiting in the inboxes. Safe to call at any time: a request that
    /// arrives while an import is running is picked up as soon as that import finishes.
    func drainInbox() async {
        await untilLoaded()
        drainRequested = true
        guard !importing else { return }
        while drainRequested {
            drainRequested = false
            let directories = inboxDirectories()
            let files = directories.flatMap(Self.pendingFiles(in:))
            guard !files.isEmpty else { continue }
            let indexed = await importFiles(files)
            // Only discard staged copies that are now safely indexed.
            for file in indexed {
                try? FileManager.default.removeItem(at: file)
                let folder = file.deletingLastPathComponent()
                if !directories.contains(where: { $0.standardizedFileURL == folder.standardizedFileURL }),
                   (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
        }
    }

    /// A recording made in Afterword. It goes through the inbox like a share, so it is imported even
    /// if another import is running, then analysed automatically.
    /// Questions recordings were made to answer, by file name, until they're imported.
    @ObservationIgnored private var pendingPrompts: [String: (prompt: String?, replyTo: UUID?)] = [:]
    @ObservationIgnored private var quietImport = false

    func addRecording(_ url: URL, prompt: String? = nil, replyTo: UUID? = nil) async {
        if prompt != nil || replyTo != nil { pendingPrompts[url.lastPathComponent] = (prompt, replyTo) }
        quietImport = true
        guard let inbox = inboxDirectories().first else { return }
        let folder = inbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        } catch {
            message = "Couldn't save the recording: \(error.localizedDescription)"
            return
        }
        await drainInbox()
    }

    /// A file another app opened in Afterword. Files iOS copied into Documents/Inbox are drained;
    /// anything else is imported directly.
    func open(_ url: URL) async {
        await untilLoaded()
        let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox")
        if url.standardizedFileURL.path.hasPrefix(inbox.standardizedFileURL.path) || !url.isFileURL {
            await drainInbox()
        } else {
            await importFiles([url])
        }
    }
    /// Changes a note by id. Indexes go stale across `await` (a note can be deleted, restored or imported
    /// meanwhile), so code that waits always finds the note again; a note that's gone is left alone.
    private func edit(_ id: UUID, _ change: (inout VoiceNote) -> Void) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        change(&notes[i])
    }

    /// The order notes are analysed in: this week's first, newest first, so the week card fills in quickly;
    /// then everything older from the oldest up, so memories build in the order you lived them.
    func nextInQueue(now: Date = Date()) -> VoiceNote? {
        let queued = notes.filter { $0.status == .queued && (!inBackground || !$0.segments.isEmpty) }
        let week = currentWeek
        if let recent = queued.filter({ week.contains($0.recordedAt) }).max(by: { $0.recordedAt < $1.recordedAt }) { return recent }
        return queued.min { $0.recordedAt < $1.recordedAt }
    }

    /// When Afterword AI last gave up on deepening simple reflections; it waits a while before trying again.
    @ObservationIgnored private(set) var lastDeepenFailure: Date?
    static let deepenRetryAfter: TimeInterval = 15 * 60
    /// Notes that only got a simple word-based reading (the AI was busy or offline) get another go on their own.
    func deepenIfNeeded() async {
        await untilLoaded()
        guard autoProcess, !processing, deepReflectionAvailable, !notesWithSimpleReflections.isEmpty else { return }
        if let failed = lastDeepenFailure, Date().timeIntervalSince(failed) < Self.deepenRetryAfter { return }
        await deepenReflections(quietly: true)
        await resumeIfNeeded()   // new recordings that arrived meanwhile
    }

    func processQueue() async {
        await untilLoaded()
        guard !processing, canSave else { return }
        processing = true; paused = false
        defer { processing = false; progress = "" }
        // Transcribing is heavy work on the phone, so it's one note at a time. The AI's reading happens
        // on the server, so up to `analysesAtOnce` of those overlap while the next note is transcribed.
        await withTaskGroup(of: Void.self) { group in
        var running = 0
        while !paused, let note = nextInQueue() {
            let id = note.id
            // A note that arrived with a transcript (e.g. from Voice Memos) only needs analysis;
            // speech permission, if the older recognizer needs it, is asked for only when transcribing.
            let hasTranscript = !note.segments.isEmpty
            let url = audioURL(note)
            edit(id) { $0.status = .processing; $0.error = nil }
            guard save() else { edit(id) { $0.status = .queued }; break }
            do {
                // A note whose recording you let go has only its words to read.
                let prepared = note.hasAudio ? try await AudioWorker.shared.prepare(url) : nil
                if !hasTranscript {
                    let title = note.title
                    let segments = try await speech.transcribe(file: url) { [weak self] step in
                        self?.progress = "\(title) · \(step)"
                    }
                    edit(id) { $0.segments = segments }
                } else {
                    progress = "Analysing \(note.title)"
                }
                guard let current = notes.first(where: { $0.id == id }) else { continue }
                let text = current.transcript
                // Nothing said (a pocket tap, a second of silence): not a failure, just a quiet note.
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    edit(id) { $0.status = .ready }
                    guard save() else { paused = true; break }
                    continue
                }
                edit(id) { note in
                    if note.topics.isEmpty { note.topics = TextAnalysis.topics(text) }
                    note.sentiment = TextAnalysis.sentiment(text)
                    if let prepared { note.features = VoiceFeatures(rmsDB: prepared.rmsDB, pauseFraction: prepared.pauseFraction,
                        wordsPerMinute: Double(text.split(whereSeparator: \.isWhitespace).count) / max(note.duration / 60, 0.01),
                        pitchHz: prepared.pitch?.median, pitchRange: prepared.pitch?.rangeSemitones, pitchChecked: true) }
                    note.status = .ready
                }
                // The companion's reflection; a suggestion only, so it never touches `mood`.
                if running >= Self.analysesAtOnce { await group.next(); running -= 1 }
                progress = "Reflecting on \(current.title)"
                reflecting.insert(id)
                running += 1
                group.addTask { @MainActor in
                    await self.generateInsight(for: id)
                    self.reflecting.remove(id)
                    self.save()
                }
            } catch is CancellationError { edit(id) { $0.status = .queued } }
            catch {
                edit(id) { note in
                    if note.isTooShortToHear { note.status = .ready; note.segments = [] }
                    else { note.status = .failed; note.error = error.localizedDescription }
                }
            }
            guard save() else { paused = true; break }
        }
        await group.waitForAll()
        }
    }
    /// True while iOS gives Afterword time with the app closed. Only the AI's work happens then:
    /// transcribing on the phone waits until the app is open again.
    var inBackground = false

    /// Everything Afterword AI still has to do, done while iOS allows: the queue, simple readings,
    /// details for older notes, and week summaries. Stops when `paused` is set (iOS taking the time back).
    func backgroundWork() async {
        await untilLoaded()
        guard autoProcess, !pausedByYou, canSave else { return }
        inBackground = true
        defer { inBackground = false }
        paused = false
        await processQueue()
        while processing && !paused { try? await Task.sleep(for: .seconds(1)) }
        guard !paused else { return }
        await compactAudioIfNeeded()
        guard !paused else { return }
        await deepenReflections(quietly: true)
        guard !paused else { return }
        await addDetailsIfNeeded(limit: 200)
        guard !paused else { return }
        await fillWeekSummaries()
    }

    /// Whether there's anything left for the AI to do, so the app asks iOS for background time only when it helps.
    var hasAIWork: Bool {
        notes.contains { ($0.status == .queued && !$0.segments.isEmpty)
            || ($0.insight?.isDeep == true && $0.insight?.hasDetails == false && $0.hasWords) }
            || !notesWithSimpleReflections.isEmpty
            || recentWeeks.contains { periodOverviews[$0.id] == nil }
    }

    /// How many notes the AI reads at once. Requests are paced to the free tier's per-minute limit
    /// (see `AIProvider.minimumInterval`); six notes keep that pace full without each one taking longer.
    static let analysesAtOnce = 6
    var reflecting: Set<UUID> = []
    /// Generate (or regenerate) the companion's reflection for one note on request.
    func reflect(_ id: UUID) async {
        guard let note = notes.first(where: { $0.id == id }), note.hasWords, !reflecting.contains(id) else { return }
        reflecting.insert(id)
        defer { reflecting.remove(id) }
        _ = note
        await Pacer.$urgent.withValue(true) { _ = await generateInsight(for: id) }
        save()
    }
    // MARK: People

    /// Everyone the notes mention, most-mentioned first.
    var people: [Person] {
        // Read even when the answer is ready, so a screen showing people hears about the next change.
        _ = notes; _ = peopleEdits
        if let gathered { return gathered }
        let found = Person.gather(from: notes, edits: peopleEdits)
        gathered = found
        return found
    }

    /// Who's who for the AI: your corrections, and the names used so far, so one person isn't spelled three ways.
    var peoplePromptLines: [String] {
        let people = people
        let names = people.prefix(50).map(\.name)
        return peopleEdits.promptLines(for: people)
            + (names.isEmpty ? [] : ["Names of people in earlier notes, as they're spelled: " + names.joined(separator: ", ")])
    }

    /// The day weeks start on changed: everything drawn from the notes is worked out again.
    func redrawEverything() { notes = notes }

    /// Follow-ups to a note, oldest first.
    func replies(to id: UUID) -> [VoiceNote] { notes.filter { $0.replyTo == id }.sorted { $0.recordedAt < $1.recordedAt } }

    private(set) var findingPeople = false
    /// Notes reflected on before Afterword kept track of people get them looked for once.
    func findPeopleIfNeeded() async {
        guard !findingPeople, !processing else { return }
        let missing = notes.filter { $0.insight != nil && $0.insight?.people == nil && $0.hasWords }.map(\.id)
        guard !missing.isEmpty else { return }
        findingPeople = true
        defer { findingPeople = false }
        for id in missing {
            guard !processing, let note = notes.first(where: { $0.id == id }) else { break }
            guard let found = await Companion.people(in: note.transcript, known: MemoryBook.promptLines(memories) + peoplePromptLines,
                                                     cloud: companionCloud, session: companionSession) else { break }
            guard let index = notes.firstIndex(where: { $0.id == id }) else { continue }
            notes[index].insight?.people = found
        }
        save()
    }

    @ObservationIgnored private var naming = false
    /// Gives notes still called "Recording …" a real heading, once, for notes reflected on before titles existed.
    func nameNotesIfNeeded() async {
        guard !naming, !processing else { return }
        let untitled = notes.filter { note in
            guard let insight = note.insight, insight.isDeep, note.hasWords else { return false }
            return (note.hasDefaultTitle && insight.title == nil) || (insight.feelingMix == nil && insight.feelings.count > 1)
        }.map(\.id)
        guard !untitled.isEmpty else { return }
        naming = true
        defer { naming = false }
        for id in untitled {
            guard !processing, let note = notes.first(where: { $0.id == id }) else { break }
            guard let found = await Companion.titleAndMix(for: note.transcript, feelings: note.insight?.feelings ?? [],
                                                          cloud: companionCloud, session: companionSession) else { break }
            guard let index = notes.firstIndex(where: { $0.id == id }) else { continue }
            if notes[index].hasDefaultTitle, notes[index].insight?.title == nil, let title = found.title {
                notes[index].title = title
                notes[index].insight?.title = title
            }
            // Only feelings this note already has, so the bar and the words always agree.
            let known = Set(notes[index].insight?.feelings.map { $0.lowercased() } ?? [])
            notes[index].insight?.feelingMix = found.mix?.filter { known.contains($0.feeling) }.nilIfEmpty
                ?? notes[index].insight?.mix
        }
        save()
    }

    func acceptSuggestedMood(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }), let mood = notes[i].insight?.suggestedMood else { return }
        notes[i].mood = mood
        save()
    }
    func retry(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }), notes[i].status != .processing else { return }
        notes[i].status = .queued; notes[i].error = nil; save()
    }
    func update(_ note: VoiceNote) {
        guard let i = notes.firstIndex(where: { $0.id == note.id }), notes[i].status != .processing else { return }
        notes[i] = note; save()
    }
    /// Deletes a note's recording for good and keeps everything written down: transcript, topics, your thoughts.
    @discardableResult func keepOnlyWords(_ id: UUID) async -> Bool {
        guard canSave, let note = notes.first(where: { $0.id == id }), note.hasAudio, note.hasWords,
              note.status == .ready, !reflecting.contains(id) else { return false }
        edit(id) { $0.audioRemoved = true }
        guard save() else { edit(id) { $0.audioRemoved = nil }; return false }
        let url = audioURL(note)
        guard !(notes + trash).contains(where: { $0.id != id && $0.filename == note.filename && $0.hasAudio }) else { return true }
        // The library says the recording is gone before it goes.
        await Task.detached(priority: .userInitiated) {
            Self.flushSaves()
            try? FileManager.default.removeItem(at: url)
        }.value
        return true
    }

    // MARK: Recently deleted

    /// Deleted notes, kept with their audio for 30 days so a delete can be undone.
    private(set) var trash: [VoiceNote] = []
    static let keepDeletedFor: TimeInterval = 30 * 86_400

    /// Moves a note to Recently deleted. What Afterword AI learned from it is forgotten now.
    @discardableResult func delete(_ id: UUID) -> Bool {
        guard canSave, var note = notes.first(where: { $0.id == id }) else { return false }
        // The note being transcribed right now finishes first; any other note can go at any time.
        guard note.status != .processing, !reflecting.contains(id) else {
            message = "Afterword is working on that note. Delete it once it's done."
            return false
        }
        note.deletedAt = Date()
        notes.removeAll { $0.id == id }
        trash.insert(note, at: 0)
        guard save(), saveTrash() else { notes.append(note); trash.removeAll { $0.id == id }; return false }
        if memories.contains(where: { $0.sourceNote == id }) { memories.removeAll { $0.sourceNote == id }; saveMemories() }
        return true
    }

    /// Keeps one note per recording and moves the extra copies to Recently deleted. What you added to a copy
    /// (reflection, feeling, follow-ups) and what the AI learned from it carry over to the one that stays.
    /// Returns how many copies were moved.
    @discardableResult func mergeDuplicates(_ groups: [DuplicateGroup]) -> Int {
        guard canSave else { return 0 }
        let (oldNotes, oldTrash, oldMemories) = (notes, trash, memories)
        var moved = 0
        for group in groups {
            for id in group.extras where id != group.keep {
                guard let keep = notes.firstIndex(where: { $0.id == group.keep }), notes[keep].status != .processing, !reflecting.contains(group.keep),
                      var extra = notes.first(where: { $0.id == id }), extra.status != .processing, !reflecting.contains(id) else { continue }
                var note = notes[keep]
                let theirs = extra.reflection.trimmingCharacters(in: .whitespacesAndNewlines)
                if !theirs.isEmpty, !note.reflection.contains(theirs) { note.reflection = note.reflection.isEmpty ? extra.reflection : note.reflection + "\n\n" + theirs }
                if note.mood == .unassigned { note.mood = extra.mood }
                if note.prompt == nil { note.prompt = extra.prompt }
                if note.replyTo == nil, extra.replyTo != note.id { note.replyTo = extra.replyTo }
                if note.replyTo == id { note.replyTo = nil }
                // A file without its own date gets the day it was shared, so the earlier one is when it was recorded.
                // (Exactly midnight UTC means the file only knew the day, not the time.)
                if extra.recordedAt < note.recordedAt, extra.recordedAt.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400) != 0 { note.recordedAt = extra.recordedAt }
                note.otherDigests = Array(Set((note.otherDigests ?? []) + [extra.digest] + (extra.otherDigests ?? [])).subtracting([note.digest])).sorted()
                notes[keep] = note
                for i in notes.indices where notes[i].replyTo == id && notes[i].id != note.id { notes[i].replyTo = note.id }
                for i in memories.indices where memories[i].sourceNote == id { memories[i].sourceNote = note.id }
                extra.deletedAt = Date()
                notes.removeAll { $0.id == id }
                trash.insert(extra, at: 0)
                moved += 1
            }
        }
        guard moved > 0 else { return 0 }
        // Recently deleted first: if it can't be written, nothing has left the library.
        guard saveTrash() else { (notes, trash, memories) = (oldNotes, oldTrash, oldMemories); return 0 }
        save(); saveMemories()
        return moved
    }

    func restore(_ id: UUID) {
        guard var note = trash.first(where: { $0.id == id }) else { return }
        note.deletedAt = nil
        trash.removeAll { $0.id == id }
        notes.append(note)
        save(); saveTrash()
    }

    /// Deletes notes and their audio for good: the given ones, or every one past 30 days.
    func purge(_ ids: Set<UUID>? = nil, now: Date = Date()) {
        let gone = trash.filter { note in
            ids.map { $0.contains(note.id) } ?? (now.timeIntervalSince(note.deletedAt ?? now) > Self.keepDeletedFor)
        }
        guard !gone.isEmpty else { return }
        // Never the audio of a note that's staying.
        let inUse = Set(notes.map(\.filename))
        for note in gone where !inUse.contains(note.filename) { try? FileManager.default.removeItem(at: audioURL(note)) }
        let removed = Set(gone.map(\.id))
        trash.removeAll { removed.contains($0.id) }
        saveTrash()
    }

    @discardableResult private func saveTrash() -> Bool {
        guard canSave else { return false }
        do { try JSONEncoder().encode(trash).write(to: root.appendingPathComponent("trash.json"), options: Self.keepSafely); return true }
        catch { message = "Could not save: \(error.localizedDescription)"; return false }
    }
}

/// The newest copy of the library waiting to be written, per file.
final class LatestSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [URL: [VoiceNote]] = [:]
    func put(_ notes: [VoiceNote], for url: URL) { lock.lock(); waiting[url] = notes; lock.unlock() }
    func take(for url: URL) -> [VoiceNote]? { lock.lock(); defer { lock.unlock() }; return waiting.removeValue(forKey: url) }
}
