import AVFoundation
import Foundation
import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published var notes: [VoiceNote] = []
    @Published var message: String?
    @Published var importing = false
    @Published var processing = false
    @Published var progress = ""
    @Published var paused = false
    let root: URL
    let audioDirectory: URL
    private let speech = SpeechService()
    private var canSave = true

    /// Start processing as soon as new recordings arrive. Off in tests.
    let autoProcess: Bool

    init(root: URL? = nil, inboxes: [URL]? = nil, autoProcess: Bool? = nil) {
        self.inboxes = inboxes
        self.autoProcess = autoProcess ?? (root == nil)
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Euno")
        audioDirectory = self.root.appendingPathComponent("Audio")
        do {
            try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
            let index = self.root.appendingPathComponent("library.json")
            if FileManager.default.fileExists(atPath: index.path) {
                notes = try JSONDecoder().decode([VoiceNote].self, from: Data(contentsOf: index))
                for i in notes.indices where notes[i].status == .processing { notes[i].status = .queued }
            }
        } catch { canSave = false; message = "Library could not be opened: \(error.localizedDescription). Existing data has been preserved." }
    }
    @discardableResult func save() -> Bool {
        guard canSave else { return false }
        do {
            try JSONEncoder().encode(notes).write(to: root.appendingPathComponent("library.json"), options: .atomic)
            return true
        } catch { message = "Could not save: \(error.localizedDescription)"; return false }
    }
    func audioURL(_ note: VoiceNote) -> URL { audioDirectory.appendingPathComponent(note.filename) }
    /// Imports audio files and returns the ones whose audio is now in the library
    /// (newly added or already present), so callers can safely discard staged copies.
    @discardableResult func importFiles(_ urls: [URL]) async -> Set<URL> {
        guard !importing, canSave else { return [] }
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
            let before = notes.count
            var batchIndexed: [URL] = []
            for (url, result) in zip(batch, results) {
                guard case .success(let imported) = result else { failures += 1; continue }
                if notes.contains(where: { $0.digest == imported.digest }) { duplicates += 1; indexed.insert(url); continue }
                var note = VoiceNote(title: VoiceNote.title(forImported: url),
                                     filename: imported.filename, digest: imported.digest,
                                     recordedAt: imported.date, duration: imported.duration)
                // Voice Memos' own transcript: keep it, so processing only analyses.
                if let transcript = imported.transcript { note.segments = transcript }
                notes.append(note)
                batchIndexed.append(url)
            }
            if notes.count > before {
                guard save() else {
                    failures += notes.count - before
                    notes.removeLast(notes.count - before)
                    break
                }
                added += notes.count - before
                indexed.formUnion(batchIndexed)
            }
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
        message = parts.joined(separator: " ")
        // Analyse straight after importing; no need to tap Process.
        if added > 0, autoProcess { Task { await processQueue() } }
        return indexed
    }

    /// Folders other apps hand recordings to: Documents/Inbox, where iOS copies a file opened
    /// in Euno from a share sheet, and the share extension's App Group inbox.
    private func inboxDirectories() -> [URL] {
        if let inboxes { return inboxes }
        var directories = [FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox")]
        do { directories.append(try SharedInbox.directory()) } catch { message = error.localizedDescription }
        return directories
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

    private var drainRequested = false
    private let inboxes: [URL]?

    /// Imports everything waiting in the inboxes. Safe to call at any time: a request that
    /// arrives while an import is running is picked up as soon as that import finishes.
    func drainInbox() async {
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

    /// A recording made in Euno. It goes through the inbox like a share, so it is imported even
    /// if another import is running, then analysed automatically.
    func addRecording(_ url: URL) async {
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

    /// A file another app opened in Euno. Files iOS copied into Documents/Inbox are drained;
    /// anything else is imported directly.
    func open(_ url: URL) async {
        let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox")
        if url.standardizedFileURL.path.hasPrefix(inbox.standardizedFileURL.path) || !url.isFileURL {
            await drainInbox()
        } else {
            await importFiles([url])
        }
    }
    func processQueue() async {
        guard !processing, canSave else { return }
        processing = true; paused = false
        defer { processing = false; progress = "" }
        var authorized = false
        while !paused, let id = notes.first(where: { $0.status == .queued })?.id {
            guard let index = notes.firstIndex(where: { $0.id == id }) else { break }
            // A note that arrived with a transcript (e.g. from Voice Memos) only needs analysis,
            // so speech permission is requested only once a note actually needs transcribing.
            let hasTranscript = !notes[index].segments.isEmpty
            if !hasTranscript, !authorized {
                do { try await speech.authorize(); authorized = true } catch { message = error.localizedDescription; return }
            }
            let url = audioURL(notes[index])
            notes[index].status = .processing; notes[index].error = nil
            guard save() else { notes[index].status = .queued; return }
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                let prepared = try await AudioWorker.shared.prepare(url, temporary: temporary)
                if !hasTranscript {
                    var segments: [TranscriptSegment] = []
                    for (chunk, chunkURL) in prepared.chunks.enumerated() {
                        if paused { throw CancellationError() }
                        progress = "\(notes[index].title) · part \(chunk + 1)/\(prepared.chunks.count)"
                        segments += try await speech.recognize(chunkURL, offset: Double(chunk) * 45)
                    }
                    notes[index].segments = segments
                } else {
                    progress = "Analysing \(notes[index].title)"
                }
                let text = notes[index].transcript
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw NSError(domain: "Euno", code: 2, userInfo: [NSLocalizedDescriptionKey: "No speech was recognized. Paste a transcript or retry."])
                }
                if notes[index].topics.isEmpty { notes[index].topics = TextAnalysis.topics(text) }
                notes[index].sentiment = TextAnalysis.sentiment(text)
                notes[index].features = VoiceFeatures(rmsDB: prepared.rmsDB, pauseFraction: prepared.pauseFraction,
                    wordsPerMinute: Double(text.split(whereSeparator: \.isWhitespace).count) / max(notes[index].duration / 60, 0.01))
                notes[index].status = .ready
                // The companion's reflection; a suggestion only, so it never touches `mood`.
                let title = notes[index].title, sentiment = notes[index].sentiment
                progress = "Reflecting on \(title)"
                let insight = await Companion.insight(title: title, transcript: text, sentiment: sentiment)
                if let current = notes.firstIndex(where: { $0.id == id }) { notes[current].insight = insight }
            } catch is CancellationError { notes[index].status = .queued }
            catch { notes[index].status = .failed; notes[index].error = error.localizedDescription }
            try? FileManager.default.removeItem(at: temporary)
            guard save() else { paused = true; return }
        }
    }
    @Published var reflecting: Set<UUID> = []
    /// Generate (or regenerate) the companion's reflection for one note on request.
    func reflect(_ id: UUID) async {
        guard let note = notes.first(where: { $0.id == id }), !note.transcript.isEmpty, !reflecting.contains(id) else { return }
        reflecting.insert(id)
        defer { reflecting.remove(id) }
        let insight = await Companion.insight(title: note.title, transcript: note.transcript, sentiment: note.sentiment)
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].insight = insight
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
    func delete(_ id: UUID) {
        guard canSave, !processing, let note = notes.first(where: { $0.id == id }) else { return }
        let previous = notes
        notes.removeAll { $0.id == id }
        do {
            try JSONEncoder().encode(notes).write(to: root.appendingPathComponent("library.json"), options: .atomic)
            try FileManager.default.removeItem(at: audioURL(note))
        } catch { notes = previous; save(); message = error.localizedDescription }
    }
}
