import AVFoundation
import XCTest
@testable import Afterword

final class DuplicateTests: XCTestCase {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("duplicates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// Four seconds of speech-like sound: syllables of changing loudness and pitch, different for each seed.
    private func makeVoice(at url: URL, seed: UInt64, loudness: Float = 0.4) throws {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func random() -> Float { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Float(state % 1_000) / 1_000 }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let frames = 44_100 * 4, syllable = 8_000
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        var level: Float = 0, pitch: Float = 200, phase: Float = 0
        for i in 0..<frames {
            if i % syllable == 0 { level = random(); pitch = 120 + random() * 500 }
            phase += 2 * .pi * pitch / 44_100
            let shape = sin(.pi * Float(i % syllable) / Float(syllable))
            buffer.floatChannelData![0][i] = loudness * level * shape * (sin(phase) + 0.4 * sin(3 * phase))
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    /// Saves the sound as an .m4a carrying a name, the way Voice Memos shares a memo.
    private func export(_ wav: URL, named name: String, to url: URL) async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Needs iOS 18 to write test m4a files") }
        let title = AVMutableMetadataItem()
        title.keySpace = .common; title.key = AVMetadataKey.commonKeyTitle as NSString; title.value = name as NSString
        let session = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: wav), presetName: AVAssetExportPresetAppleM4A))
        session.metadata = [title]
        try await session.export(to: url, as: .m4a)
    }

    @MainActor private func store(_ base: URL) -> LibraryStore {
        LibraryStore(root: base.appendingPathComponent("Library"), inboxes: [], autoProcess: false)
    }

    @MainActor func testARenamedMemoIsRecognisedEvenAfterItWasMadeSmaller() async throws {
        let base = try folder(), wav = base.appendingPathComponent("raw.wav")
        try makeVoice(at: wav, seed: 1)
        let first = base.appendingPathComponent("New Recording 12.m4a"), renamed = base.appendingPathComponent("Untitled recording.m4a")
        try await export(wav, named: "New Recording 12", to: first)
        try await export(wav, named: "Untitled recording", to: renamed)
        let library = store(base)
        await library.importFiles([first])
        library.notes[0].status = .ready
        await library.compactAudioIfNeeded()

        let indexed = await library.importFiles([renamed])
        XCTAssertEqual(library.notes.map(\.title), ["New Recording 12"])
        XCTAssertEqual(indexed, [renamed], "the shared copy can be discarded")
        XCTAssertEqual(library.notes[0].otherDigests?.count, 1, "the files differ, so this was found by sound, and is remembered")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.audioDirectory.path).count, 1, "no second copy of the audio")

        // Deleted, then imported again under the other name: the note comes back rather than a new one.
        let id = library.notes[0].id
        library.delete(id)
        await library.importFiles([renamed])
        XCTAssertEqual(library.notes.map(\.id), [id])
        XCTAssertTrue(library.trash.isEmpty)
    }

    @MainActor func testDifferentRecordingsOfTheSameLengthAreAllKept() async throws {
        let base = try folder()
        let files = (1...6).map { base.appendingPathComponent("\($0).wav") }
        for (i, file) in files.enumerated() { try makeVoice(at: file, seed: UInt64(i + 10)) }
        // Silent ones of the same length have nothing to tell them apart, so both stay.
        let silent = ["s1", "s2"].map { base.appendingPathComponent("\($0).wav") }
        for (i, file) in silent.enumerated() { try makeVoice(at: file, seed: UInt64(i + 30), loudness: 0.0005) }
        let library = store(base)
        await library.importFiles(files + silent)
        XCTAssertEqual(library.notes.count, 8)
        let found = await library.findDuplicates()
        XCTAssertEqual(found, [])
    }

    @MainActor func testTidyingKeepsWhatYouAddedAndCanBeUndone() async throws {
        let base = try folder(), wav = base.appendingPathComponent("raw.wav")
        try makeVoice(at: wav, seed: 2)
        let a = base.appendingPathComponent("A.m4a"), b = base.appendingPathComponent("B.m4a"), other = base.appendingPathComponent("Other.wav")
        try await export(wav, named: "A", to: a); try await export(wav, named: "B", to: b)
        try makeVoice(at: other, seed: 3)
        let library = store(base)
        await library.importFiles([a, other])
        // A copy that got in before sounds were compared.
        let imported = try await AudioWorker.shared.importFile(b, into: library.audioDirectory)
        var copy = VoiceNote(title: "B", filename: imported.filename, digest: imported.digest, recordedAt: Date(timeIntervalSince1970: 1_700_000_100), duration: imported.duration)
        copy.mood = .calm
        library.notes.append(copy)
        let original = try XCTUnwrap(library.notes.first { $0.title == "A" }), keptOther = try XCTUnwrap(library.notes.first { $0.title == "Other" })
        library.notes[library.notes.firstIndex { $0.id == original.id }!].reflection = "My words"
        library.notes[library.notes.firstIndex { $0.id == keptOther.id }!].replyTo = copy.id

        let groups = await library.findDuplicates()
        XCTAssertEqual(groups, [DuplicateGroup(keep: original.id, extras: [copy.id])])
        XCTAssertEqual(library.mergeDuplicates(groups), 1)

        let kept = try XCTUnwrap(library.notes.first { $0.id == original.id })
        XCTAssertEqual(Set(library.notes.map(\.id)), [original.id, keptOther.id])
        XCTAssertEqual(kept.reflection, "My words")
        XCTAssertEqual(kept.mood, .calm)
        XCTAssertEqual(kept.recordedAt, copy.recordedAt)
        XCTAssertEqual(library.replies(to: original.id).map(\.id), [keptOther.id], "follow-ups point to the note that stays")
        XCTAssertEqual(library.trash.map(\.id), [copy.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.audioURL(copy).path), "the copy can still be restored")

        // Importing that file again doesn't bring the copy back, and emptying the trash leaves the kept audio.
        await library.importFiles([b])
        XCTAssertEqual(library.notes.count, 2)
        library.purge(Set(library.trash.map(\.id)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.audioURL(kept).path))
    }
}
