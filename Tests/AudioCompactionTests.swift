import AVFoundation
import XCTest
@testable import Afterword

final class AudioCompactionTests: XCTestCase {
    /// A 6-second 44.1 kHz stereo WAV with a voice-like 180 Hz tone, standing in for an imported recording.
    private func makeRecording(at url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(44_100 * 6)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for c in 0..<2 {
            for i in 0..<Int(frames) {
                let t = Double(i) / 44_100
                buffer.floatChannelData![c][i] = Float(0.3 * sin(2 * .pi * 180 * t) + 0.15 * sin(2 * .pi * 360 * t))
            }
        }
        try file.write(from: buffer)
    }

    func testCompactedCopyIsSmallerMonoAndSameLength() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("original.wav")
        let output = folder.appendingPathComponent("small.m4a")
        try makeRecording(at: source)

        try AudioWorker.compact(source, to: output)

        let before = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let after = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        XCTAssertLessThan(after, before / 10)
        let small = try AVAudioFile(forReading: output)
        XCTAssertEqual(small.fileFormat.channelCount, 1)
        XCTAssertEqual(small.fileFormat.sampleRate, AudioWorker.compactRate)
        XCTAssertEqual(Double(small.length) / small.fileFormat.sampleRate, 6, accuracy: 0.2)
        // Still sounds like the voice: the pitch tracker finds the tone around 180 Hz.
        let pitch = try XCTUnwrap(PitchTracker.measure(output))
        XCTAssertEqual(pitch.median, 180, accuracy: 30)
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testLeftoverPiecesGoButUnsavedRecordingsAndNotesStay() throws {
        let temporary = try folder(), audio = try folder(), fm = FileManager.default
        let pieces = temporary.appendingPathComponent(UUID().uuidString), recording = temporary.appendingPathComponent(UUID().uuidString)
        for d in [pieces, recording] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let data = Data(count: 50_000)
        try data.write(to: pieces.appendingPathComponent("0.caf"))
        let unsaved = recording.appendingPathComponent("Recording.m4a"); try data.write(to: unsaved)
        let note = audio.appendingPathComponent("abc.m4a"); try data.write(to: note)
        let half = audio.appendingPathComponent("abc.compact.m4a"); try data.write(to: half)

        XCTAssertEqual(StorageUse.removeLeftovers(temporary: temporary, audio: audio), 0, "may still be in use")
        XCTAssertGreaterThanOrEqual(StorageUse.removeLeftovers(temporary: temporary, audio: audio, olderThan: 0), 100_000)

        XCTAssertFalse(fm.fileExists(atPath: pieces.path))
        XCTAssertFalse(fm.fileExists(atPath: half.path))
        XCTAssertTrue(fm.fileExists(atPath: unsaved.path))
        XCTAssertTrue(fm.fileExists(atPath: note.path))
    }

    func testPiecesCoverTheWholeRecording() throws {
        let folder = try folder(), source = folder.appendingPathComponent("a.wav"), piece = folder.appendingPathComponent("p.caf")
        try makeRecording(at: source)
        XCTAssertEqual(try AudioWorker.chunkCount(source), 1)
        try AudioWorker.writeChunk(0, of: source, to: piece)
        XCTAssertEqual(try AVAudioFile(forReading: piece).length, try AVAudioFile(forReading: source).length)
    }

    /// A note with no AI reading, or nothing said at all, still gets smaller, and the index follows the file.
    @MainActor func testNotesShrinkWithoutWaitingForTheAI() async throws {
        let root = try folder()
        let store = LibraryStore(root: root, inboxes: [], autoProcess: false)
        let source = store.audioDirectory.appendingPathComponent("abc.wav")
        try makeRecording(at: source)
        var note = VoiceNote(title: "Quiet", filename: "abc.wav", digest: "abc", recordedAt: Date(), duration: 6)
        note.originalName = "Quiet"; note.status = .ready
        store.notes = [note]
        let before = await store.storageUse().recordings

        await store.compactAudioIfNeeded()

        XCTAssertEqual(store.notes[0].filename, "abc.m4a")
        XCTAssertEqual(store.shrinkable, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let after = await store.storageUse().recordings
        XCTAssertLessThan(after, before / 5)
        let reopened = LibraryStore(root: root, inboxes: [], autoProcess: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: reopened.audioURL(reopened.notes[0]).path))
    }
}
