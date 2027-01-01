import XCTest
@testable import Afterword

@MainActor
final class RetimingTests: XCTestCase {
    /// One word a second, as the transcriber gives them.
    private func heard(_ text: String, from: Double = 0) -> [TranscriptSegment] {
        text.split(separator: " ").enumerated().map { .init(start: from + Double($0.offset), text: String($0.element)) }
    }

    func testOlderNotesGetRealTimesAndKeepTheirWords() throws {
        let text = "It's really early and nobody else is up yet so I made coffee, and then Maya gets in at eleven which is fine by me. I rang Mum."
        // Heard a little differently: a name, a number, a word missed and one added.
        let segments = try XCTUnwrap(Retiming.retimed(text, heard: heard("Its really early and nobody is up yet so I just made coffee and then Mario gets in at 11 which is fine by me I rang mom")))
        XCTAssertEqual(segments.map(\.text).joined(separator: " "), text)
        XCTAssertEqual(segments.map(\.start), segments.map(\.start).sorted())
        XCTAssertTrue(segments.allSatisfy { $0.text.split(separator: " ").count <= 10 })
        let maya = try XCTUnwrap(SpokenMoment.find(.init(names: ["Maya"]), in: segments, duration: 30))
        let clip = maya.clip()
        XCTAssertTrue(clip.start < 15 && clip.end > 16, "the clip holds the moment she's named")
        XCTAssertEqual(try XCTUnwrap(segments.last).start, 24, accuracy: 1)
    }

    func testTimesThatDontFitAreNotUsed() {
        XCTAssertNil(Retiming.retimed("I went to the lake with Theo and we swam", heard: heard("completely different words about the budget and a meeting")))
        XCTAssertNil(Retiming.retimed("Some words", heard: []))
        let typed = "First line of it\nand a second line"
        XCTAssertEqual(Retiming.retimed(typed, heard: heard("First line of it and a second line"))?.map(\.text).joined(separator: " "), typed, "line breaks someone typed are kept")
    }

    func testLongNotesAreTimedQuickly() throws {
        let words = (0..<12_000).map { "w\($0 % 900)" }
        let text = words.joined(separator: " ")
        let began = Date()
        let segments = try XCTUnwrap(Retiming.retimed(text, heard: heard(words.enumerated().filter { $0.offset % 11 != 0 }.map(\.element).joined(separator: " "))))
        XCTAssertEqual(segments.map(\.text).joined(separator: " "), text)
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
    }

    func testOnlyLooselyTimedNotesAreListenedToOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory)
        let long = (0..<40).map { "word\($0)" }.joined(separator: " ")
        func note(_ name: String, _ text: String) -> VoiceNote {
            var note = VoiceNote(title: name, filename: name, digest: name, recordedAt: Date(), duration: 40)
            note.status = .ready; note.segments = [.init(start: 0, text: text)]; return note
        }
        var wordsOnly = note("gone", long); wordsOnly.audioRemoved = true
        store.notes = [note("old", long), note("short", "Just this."), note("wrong", long), note("broken", long), wordsOnly]
        var asked: [String] = []
        let listen: @MainActor (URL) async throws -> [TranscriptSegment] = { url in
            asked.append(url.lastPathComponent)
            if url.lastPathComponent == "broken" { throw CocoaError(.fileReadCorruptFile) }
            return url.lastPathComponent == "old" ? self.heard(long) : self.heard("nothing like it")
        }
        await store.retimeNotes(listen: listen)
        XCTAssertEqual(Set(asked), ["old", "wrong", "broken"])
        XCTAssertEqual(store.notes[0].segments.map(\.start), [0, 10, 20, 30]); XCTAssertEqual(store.notes[0].transcript, long)
        XCTAssertEqual(store.notes[2].segments.count, 1, "left as it was")
        XCTAssertEqual(store.untimed, 1, "the one that couldn't be read waits for another go")
        asked = []
        await store.retimeNotes(listen: listen)
        XCTAssertEqual(asked, ["broken"])
    }
}
