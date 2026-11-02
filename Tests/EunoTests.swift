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
}

