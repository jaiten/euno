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

    init(root: URL? = nil) {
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
    func importFiles(_ urls: [URL]) async {
        guard !importing, canSave else { return }
        importing = true
        defer { importing = false }
        var added = 0, duplicates = 0, failures = 0
        for (index, url) in urls.enumerated() {
            progress = "Importing \(index + 1) of \(urls.count)"
            do {
                let imported = try await AudioWorker.shared.importFile(url, into: audioDirectory)
                if notes.contains(where: { $0.digest == imported.digest }) { duplicates += 1; continue }
                notes.append(VoiceNote(title: url.deletingPathExtension().lastPathComponent,
                                       filename: imported.filename, digest: imported.digest,
                                       recordedAt: imported.date, duration: imported.duration))
                guard save() else {
                    notes.removeLast()
                    failures += 1
                    break
                }
                added += 1
            } catch { failures += 1 }
        }
        progress = ""
        message = "Imported \(added). Skipped \(duplicates) duplicates. \(failures) files could not be read."
    }
    func drainInbox() async {
        guard !importing else { return }
        do {
            let directory = try SharedInbox.directory()
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { !$0.lastPathComponent.hasPrefix(".") }
            guard !files.isEmpty else { return }
            await importFiles(files)
            // Only discard staged copies that are now safely indexed.
            for file in files {
                let imported = try? await AudioWorker.shared.importFile(file, into: audioDirectory)
                if let imported, notes.contains(where: { $0.digest == imported.digest }) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        } catch { message = error.localizedDescription }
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
