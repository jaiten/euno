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
    /// Bumped whenever the journal database changes, so journal views reload.
    @Published var journalRevision = 0
    /// A note that just finished processing and has no mood check-in yet.
    @Published var checkInPrompt: UUID?
    @Published var extracting = false
    /// The most recent correction, offered for one-tap undo.
    @Published var lastCorrection: Int64?
    let root: URL
    let audioDirectory: URL
    let reportDirectory: URL
    let whisperModel: WhisperModelStore
    /// Entries, people, topics, mood check-ins and corrections (journal.sqlite). Nil if it could not be opened.
    var journal: JournalStore?
    private let speech = SpeechService()
    private var canSave = true

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Euno")
        audioDirectory = self.root.appendingPathComponent("Audio")
        reportDirectory = self.root.appendingPathComponent("Reports")
        whisperModel = WhisperModelStore(root: self.root)
        do {
            try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: reportDirectory, withIntermediateDirectories: true)
            let index = self.root.appendingPathComponent("library.json")
            if FileManager.default.fileExists(atPath: index.path) {
                notes = try JSONDecoder().decode([VoiceNote].self, from: Data(contentsOf: index))
                for i in notes.indices where notes[i].status == .processing { notes[i].status = .queued }
            }
        } catch { canSave = false; message = "Library could not be opened: \(error.localizedDescription). Existing data has been preserved." }
        openJournal()
    }
    @discardableResult func save() -> Bool {
        guard canSave else { return false }
        do {
            try JSONEncoder().encode(notes).write(to: root.appendingPathComponent("library.json"), options: .atomic)
            return true
        } catch { message = "Could not save: \(error.localizedDescription)"; return false }
    }
    func audioURL(_ note: VoiceNote) -> URL { audioDirectory.appendingPathComponent(note.filename) }
    /// Timestamped transcript and pace report for a processed note (see `VoiceAnalysisReport`).
    func reportURL(_ id: UUID) -> URL { reportDirectory.appendingPathComponent("\(id.uuidString).json") }
    func report(_ id: UUID) -> VoiceAnalysisReport? {
        guard let data = try? Data(contentsOf: reportURL(id)) else { return nil }
        return try? VoiceAnalysisReport.decoder.decode(VoiceAnalysisReport.self, from: data)
    }
    func removeReport(_ id: UUID) { try? FileManager.default.removeItem(at: reportURL(id)) }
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
        let transcriber: SegmentTranscriber
        do { transcriber = try await makeTranscriber() } catch { message = error.localizedDescription; return }
        while !paused, let id = notes.first(where: { $0.status == .queued })?.id {
            guard let index = notes.firstIndex(where: { $0.id == id }) else { break }
            let url = audioURL(notes[index])
            notes[index].status = .processing; notes[index].error = nil
            guard save() else { notes[index].status = .queued; return }
            do {
                progress = "\(notes[index].title) · finding pauses"
                let (samples, analysis) = try await AudioWorker.shared.analyze(url)
                var texts: [String] = []
                for segment in analysis.segments {
                    if paused { throw CancellationError() }
                    progress = "\(notes[index].title) · segment \(texts.count + 1)/\(analysis.segments.count)"
                    texts.append(try await transcriber.transcribe(analysis.audio(for: segment, in: samples), sampleRate: analysis.sampleRate))
                }
                let report = VoiceAnalyzer.report(analysis, texts: texts, filename: notes[index].filename, transcriber: transcriber.name)
                notes[index].segments = report.segments.filter { !$0.text.isEmpty }
                    .map { TranscriptSegment(start: $0.start, end: $0.end, text: $0.text) }
                let text = notes[index].transcript
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw NSError(domain: "Euno", code: 2, userInfo: [NSLocalizedDescriptionKey: "No speech was recognized. Paste a transcript or retry."])
                }
                try VoiceAnalysisReport.encoder.encode(report).write(to: reportURL(id), options: .atomic)
                notes[index].topics = TextAnalysis.topics(text)
                notes[index].sentiment = TextAnalysis.sentiment(text)
                notes[index].features = VoiceFeatures(report)
                notes[index].status = .ready
                ingest(notes[index], report: report)
                if checkInPrompt == nil, (try? journal?.checkIns(entryID: id).isEmpty) ?? false { checkInPrompt = id }
            } catch is CancellationError { notes[index].status = .queued }
            catch { notes[index].status = .failed; notes[index].error = error.localizedDescription }
            guard save() else { paused = true; return }
        }
        await extractPending()
    }

    /// Builds the recognizer chosen in Settings, failing with a readable reason when it cannot run.
    private func makeTranscriber() async throws -> SegmentTranscriber {
        switch TranscriptionBackend.current {
        case .appleOnDevice:
            try await speech.authorize()
            return AppleSpeechTranscriber(speech: speech)
        case .whisperOnDevice:
            #if canImport(SherpaOnnxC)
            whisperModel.refresh()
            guard let model = whisperModel.model else { throw failure("Download the Whisper model in Settings before processing.") }
            progress = "Loading Whisper…"
            // Loading ~375 MB of weights takes a moment; keep it off the main actor.
            return try await Task.detached(priority: .userInitiated) { try WhisperTranscriber(model: model) }.value
            #else
            throw failure("This build does not include sherpa-onnx. Run scripts/fetch-sherpa-onnx.sh and rebuild.")
            #endif
        case .hosted:
            guard UserDefaults.standard.bool(forKey: HostedTranscriber.Configuration.consentKey) else {
                throw failure("Allow uploads to the hosted API in Settings first.")
            }
            guard let configuration = HostedTranscriber.Configuration.stored else { throw failure("The hosted API address must start with https://.") }
            guard let key = HostedAPIKey.load(), !key.isEmpty else { throw failure("Add an API key for the hosted service in Settings.") }
            return HostedTranscriber(configuration: configuration, apiKey: key)
        }
    }

    private func failure(_ text: String) -> NSError {
        NSError(domain: "Euno", code: 3, userInfo: [NSLocalizedDescriptionKey: text])
    }
    func retry(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }), notes[i].status != .processing else { return }
        notes[i].status = .queued; notes[i].error = nil; save()
    }
    func update(_ note: VoiceNote) {
        guard let i = notes.firstIndex(where: { $0.id == note.id }), notes[i].status != .processing else { return }
        // A hand-edited transcript no longer matches the report's per-segment text and pace.
        if note.transcript != notes[i].transcript { removeReport(note.id) }
        notes[i] = note; save()
        ingest(note, report: report(note.id))
        Task { await extractPending() }
    }
    func delete(_ id: UUID) {
        guard canSave, !processing, let note = notes.first(where: { $0.id == id }) else { return }
        let previous = notes
        notes.removeAll { $0.id == id }
        do {
            try JSONEncoder().encode(notes).write(to: root.appendingPathComponent("library.json"), options: .atomic)
            try FileManager.default.removeItem(at: audioURL(note))
            removeReport(id)
            try journal?.deleteEntry(id)
            journalRevision += 1
        } catch { notes = previous; save(); message = error.localizedDescription }
    }
}
