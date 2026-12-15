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

    init(root: URL? = nil, inboxes: [URL]? = nil) {
        self.inboxes = inboxes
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
        for (index, url) in urls.enumerated() {
            progress = "Importing \(index + 1) of \(urls.count)"
            do {
                let imported = try await AudioWorker.shared.importFile(url, into: audioDirectory)
                if notes.contains(where: { $0.digest == imported.digest }) { duplicates += 1; indexed.insert(url); continue }
                notes.append(VoiceNote(title: VoiceNote.title(forImported: url),
                                       filename: imported.filename, digest: imported.digest,
                                       recordedAt: imported.date, duration: imported.duration))
                guard save() else {
                    notes.removeLast()
                    failures += 1
                    break
                }
                added += 1
                indexed.insert(url)
            } catch { failures += 1 }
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
        if added > 0 { parts.append("Tap Process to transcribe.") }
        message = parts.joined(separator: " ")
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
        do { try await speech.authorize() } catch { message = error.localizedDescription; return }
        while !paused, let id = notes.first(where: { $0.status == .queued })?.id {
            guard let index = notes.firstIndex(where: { $0.id == id }) else { break }
            let url = audioURL(notes[index])
            notes[index].status = .processing; notes[index].error = nil
            guard save() else { notes[index].status = .queued; return }
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                let prepared = try await AudioWorker.shared.prepare(url, temporary: temporary)
                var segments: [TranscriptSegment] = []
                for (chunk, chunkURL) in prepared.chunks.enumerated() {
                    if paused { throw CancellationError() }
                    progress = "\(notes[index].title) · part \(chunk + 1)/\(prepared.chunks.count)"
                    segments += try await speech.recognize(chunkURL, offset: Double(chunk) * 45)
                }
                notes[index].segments = segments
                let text = notes[index].transcript
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw NSError(domain: "Euno", code: 2, userInfo: [NSLocalizedDescriptionKey: "No speech was recognized. Paste a transcript or retry."])
                }
                notes[index].topics = TextAnalysis.topics(text)
                notes[index].sentiment = TextAnalysis.sentiment(text)
                notes[index].features = VoiceFeatures(rmsDB: prepared.rmsDB, pauseFraction: prepared.pauseFraction,
                    wordsPerMinute: Double(text.split(whereSeparator: \.isWhitespace).count) / max(notes[index].duration / 60, 0.01))
                notes[index].status = .ready
            } catch is CancellationError { notes[index].status = .queued }
            catch { notes[index].status = .failed; notes[index].error = error.localizedDescription }
            try? FileManager.default.removeItem(at: temporary)
            guard save() else { paused = true; return }
        }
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
