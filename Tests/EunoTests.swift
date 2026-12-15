import AVFoundation
import XCTest
@testable import Euno

final class EunoTests: XCTestCase {
    func testSearchRequiresAllTermsAcrossFields() {
        var note = VoiceNote(title: "After work", filename: "a.m4a", digest: "abc", recordedAt: Date(), duration: 60)
        note.segments = [TranscriptSegment(start: 0, text: "I talked about the garden")]
        note.mood = .calm
        XCTAssertTrue(note.matches("GARDEN calm"))
        XCTAssertFalse(note.matches("garden anxious"))
        XCTAssertTrue(note.matches(""))
    }
    func testRoundTripPreservesCorrectionsAndTimestamps() throws {
        var note = VoiceNote(title: "Monday", filename: "a.m4a", digest: "abc", recordedAt: Date(timeIntervalSince1970: 100), duration: 90)
        note.mood = .mixed; note.topics = ["family"]
        note.segments = [TranscriptSegment(start: 46, text: "Family")]
        let decoded = try JSONDecoder().decode(VoiceNote.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(decoded.id, note.id)
        XCTAssertEqual(decoded.segments.first?.start, 46)
        XCTAssertEqual(decoded.mood, .mixed)
        XCTAssertEqual(decoded.recordedAt, note.recordedAt)
    }
    @MainActor func testInterruptedQueueRecoversAfterRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory)
        var note = VoiceNote(title: "Interrupted", filename: "a.m4a", digest: "abc", recordedAt: Date(), duration: 5)
        note.status = .processing
        store.notes = [note]; store.save()
        let reopened = LibraryStore(root: directory)
        XCTAssertEqual(reopened.notes.first?.status, .queued)
    }
    func testEmptyTextHasNoSentimentOrTopics() {
        XCTAssertNil(TextAnalysis.sentiment("  "))
        XCTAssertEqual(TextAnalysis.topics(""), [])
    }
    @MainActor func testCorruptIndexIsPreserved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let index = directory.appendingPathComponent("library.json")
        let original = Data("damaged index".utf8)
        try original.write(to: index)
        let store = LibraryStore(root: directory)
        XCTAssertNotNil(store.message)
        XCTAssertFalse(store.save())
        XCTAssertEqual(try Data(contentsOf: index), original)
    }

    // MARK: Voice Memos transfer

    /// Writes a short tone as a .wav, the format AVAudioFile can create in tests.
    private func makeAudio(at url: URL, seconds: Double = 0.5, frequency: Double = 440) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let frames = AVAudioFrameCount(16_000 * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = Float(sin(2 * .pi * frequency * Double(i) / 16_000) * 0.3) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    func testImportTitleKeepsVoiceMemosName() {
        XCTAssertEqual(VoiceNote.title(forImported: URL(fileURLWithPath: "/x/Grocery thoughts.m4a")), "Grocery thoughts")
        let legacy = URL(fileURLWithPath: "/x/\(UUID().uuidString)-New Recording 12.m4a")
        XCTAssertEqual(VoiceNote.title(forImported: legacy), "New Recording 12")
        XCTAssertEqual(VoiceNote.title(forImported: URL(fileURLWithPath: "/x/\(UUID().uuidString).m4a")).count, 36)
    }

    func testSharedFilenameUsesSuggestedName() {
        let source = URL(fileURLWithPath: "/tmp/abc123.m4a")
        XCTAssertEqual(SharedInbox.filename(suggested: "Walk home", source: source), "Walk home.m4a")
        XCTAssertEqual(SharedInbox.filename(suggested: "Walk home.m4a", source: source), "Walk home.m4a")
        XCTAssertEqual(SharedInbox.filename(suggested: "a/b: c", source: source), "a-b- c.m4a")
        XCTAssertEqual(SharedInbox.filename(suggested: nil, source: source), "abc123.m4a")
    }

    @MainActor func testDrainImportsStagedFoldersAndLooseFilesThenCleansUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let shareInbox = base.appendingPathComponent("Share"), openInbox = base.appendingPathComponent("Open")
        let staged = shareInbox.appendingPathComponent(UUID().uuidString)
        let pending = shareInbox.appendingPathComponent(".\(UUID().uuidString)")
        for dir in [staged, openInbox, pending] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try makeAudio(at: staged.appendingPathComponent("Morning walk.wav"), frequency: 300)
        try makeAudio(at: openInbox.appendingPathComponent("Call with Sam.wav"), frequency: 500)
        try makeAudio(at: pending.appendingPathComponent("Still copying.wav"), frequency: 700)

        let store = LibraryStore(root: base.appendingPathComponent("Library"), inboxes: [openInbox, shareInbox])
        await store.drainInbox()

        XCTAssertEqual(Set(store.notes.map(\.title)), ["Morning walk", "Call with Sam"])
        XCTAssertTrue(store.notes.allSatisfy { $0.status == .queued && $0.duration > 0.4 })
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path), "staging folder should be removed once indexed")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: openInbox.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path), "partial copies must be left alone")

        // Sharing the same recording again is recognised as a duplicate and still cleaned up.
        let again = shareInbox.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: again, withIntermediateDirectories: true)
        try makeAudio(at: again.appendingPathComponent("Morning walk copy.wav"), frequency: 300)
        await store.drainInbox()
        XCTAssertEqual(store.notes.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.path))
    }

    @MainActor func testDrainRequestedDuringImportIsNotLost() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let inbox = base.appendingPathComponent("Inbox"), picked = base.appendingPathComponent("picked.wav")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try makeAudio(at: picked, frequency: 350)
        let store = LibraryStore(root: base.appendingPathComponent("Library"), inboxes: [inbox])
        let pickerImport = Task { await store.importFiles([picked]) }
        await Task.yield()
        try makeAudio(at: inbox.appendingPathComponent("Shared meanwhile.wav"), frequency: 650)
        await store.drainInbox()
        _ = await pickerImport.value
        for _ in 0..<50 where store.notes.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(Set(store.notes.map(\.title)), ["picked", "Shared meanwhile"])
    }

    func testRecordingDateComesFromAudioMetadata() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let wav = base.appendingPathComponent("raw.wav"), m4a = base.appendingPathComponent("Voice memo.m4a")
        try makeAudio(at: wav, seconds: 1)
        let recorded = Date(timeIntervalSince1970: 1_700_000_000)
        let item = AVMutableMetadataItem()
        item.keySpace = .common; item.key = AVMetadataKey.commonKeyCreationDate as NSString
        item.value = ISO8601DateFormatter().string(from: recorded) as NSString
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: wav), presetName: AVAssetExportPresetAppleM4A))
        export.metadata = [item]
        try await export.export(to: m4a, as: .m4a)

        let date = await AudioWorker.recordingDate(of: m4a)
        XCTAssertEqual(try XCTUnwrap(date).timeIntervalSince1970, recorded.timeIntervalSince1970, accuracy: 1)
        let imported = try await AudioWorker.shared.importFile(m4a, into: base)
        XCTAssertEqual(imported.date.timeIntervalSince1970, recorded.timeIntervalSince1970, accuracy: 1)
        let plain = await AudioWorker.recordingDate(of: wav)
        XCTAssertNil(plain)
    }

    @MainActor func testProcessingNeverRedoesAnalysedOrFailedNotes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory)
        var ready = VoiceNote(title: "Done", filename: "a.m4a", digest: "a", recordedAt: Date(), duration: 5)
        ready.status = .ready; ready.segments = [TranscriptSegment(start: 0, text: "kept as is")]; ready.topics = ["garden"]
        var failed = VoiceNote(title: "Broken", filename: "b.m4a", digest: "b", recordedAt: Date(), duration: 5)
        failed.status = .failed; failed.error = "earlier failure"
        store.notes = [ready, failed]; store.save()
        await store.processQueue()
        XCTAssertEqual(store.notes.map(\.status), [.ready, .failed])
        XCTAssertEqual(store.notes.first?.transcript, "kept as is")
        XCTAssertEqual(store.notes.first?.topics, ["garden"])
        XCTAssertNil(store.message, "no permission prompt or error when nothing is queued")
    }
}
