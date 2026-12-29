import XCTest
@testable import Afterword

final class PageLogicTests: XCTestCase {
    private func person(_ name: String, relation: String? = nil, notes: [UUID] = [UUID()]) -> Person {
        Person(id: name.lowercased(), name: name, relation: relation, notes: notes, first: Date(), last: Date(), moods: [:], feelings: [])
    }

    // MARK: People

    func testPeopleEditsSavedBeforeKeepBothStillLoad() throws {
        var edits = PeopleEdits()
        edits.pinned = ["maya"]
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(edits)) as? [String: Any])
        saved["keptApart"] = nil
        let old = try JSONDecoder().decode(PeopleEdits.self, from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertEqual(old.pinned, ["maya"])
        XCTAssertNil(old.keptApart)
    }

    func testLikelyDoubles() {
        XCTAssertTrue(LikelyDoubles.alike(person("Mom"), person("Mum")))
        XCTAssertTrue(LikelyDoubles.alike(person("Sara"), person("Sarah")))
        XCTAssertTrue(LikelyDoubles.alike(person("Dev"), person("Dev Patel")))
        XCTAssertTrue(LikelyDoubles.alike(person("Mom"), person("Linda", relation: "mom")))
        XCTAssertFalse(LikelyDoubles.alike(person("Mom"), person("Dad")))
        XCTAssertFalse(LikelyDoubles.alike(person("Dan"), person("Dana")), "short names differ by a letter all the time")
        XCTAssertFalse(LikelyDoubles.alike(person("Sara", relation: "sister"), person("Sarah", relation: "manager")))
        let shared = UUID()
        XCTAssertFalse(LikelyDoubles.alike(person("Sara", notes: [shared]), person("Sarah", notes: [shared])), "one note naming both means two people")
    }

    func testKeepBothIsRememberedEitherWayRound() {
        let mom = person("Mom"), mum = person("Mum")
        XCTAssertEqual(LikelyDoubles.find(in: [mom, mum]).count, 1)
        var edits = PeopleEdits()
        edits.keptApart = [PeopleEdits.pair("mum", "mom")]
        XCTAssertTrue(LikelyDoubles.find(in: [mom, mum], edits: edits).isEmpty)
    }

    func testOneLetterApart() {
        func apart(_ a: String, _ b: String) -> Bool { LikelyDoubles.oneLetterApart(Array(a), Array(b)) }
        XCTAssertTrue(apart("katy", "kate")); XCTAssertTrue(apart("sarah", "sara")); XCTAssertTrue(apart("jon", "john"))
        XCTAssertFalse(apart("same", "same")); XCTAssertFalse(apart("marta", "maria1")); XCTAssertFalse(apart("abcd", "abdc"))
    }

    // MARK: Notes

    func testIntentionsGoUnderTheTopicTheyBelongTo() {
        let threads = [NoteThread(topic: "Launch", detail: "The launch moved to Monday."), NoteThread(topic: "Sister", detail: "You called your sister.")]
        let placed = NoteThread.place(["Tell Sam the launch moved", "Buy groceries"], in: threads)
        XCTAssertEqual(placed.byTopic, ["Launch": ["Tell Sam the launch moved"]])
        XCTAssertEqual(placed.left, ["Buy groceries"])
    }

    func testOnlyARealQuestionIsAsked() {
        XCTAssertEqual(Companion.cleanQuestion(" \"what would help right now?\" "), "What would help right now?")
        XCTAssertEqual(Companion.cleanQuestion("Think about it."), "")
        XCTAssertEqual(Companion.cleanQuestion("Why?"), "")
        var insight = NoteInsight(summary: "s", suggestedMood: nil, feelings: [], observation: "", question: "", needsSupport: false, source: .cloudAI)
        XCTAssertTrue(insight.questionToAnswer.hasSuffix("?"), "there's always something to answer")
        insight.ask = "What would you tell Sam?"
        XCTAssertEqual(insight.questionToAnswer, "What would you tell Sam?")
    }

    func testEachSentenceKnowsWhenItWasSaid() {
        let segments = [TranscriptSegment(start: 0, text: "I went out."), TranscriptSegment(start: 4, text: "It was cold."), TranscriptSegment(start: 9, text: "I felt better.")]
        let sentences = TranscriptParagraph.make(from: segments).flatMap(\.sentences)
        XCTAssertEqual(sentences.map(\.start), [0, 4, 9])
        XCTAssertEqual(sentences.map { $0.text.trimmingCharacters(in: .whitespaces) }, ["I went out.", "It was cold.", "I felt better."])
    }

    @MainActor func testKeepingOnlyTheWordsDeletesTheRecordingAndNothingElse() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("words-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let library = LibraryStore(root: root, inboxes: [], autoProcess: false)
        var note = VoiceNote(title: "Walk", filename: "walk.m4a", digest: "d", recordedAt: Date(), duration: 60)
        note.status = .ready
        note.segments = [TranscriptSegment(start: 0, text: "I went out.")]
        note.reflection = "mine"
        library.notes = [note]
        try Data("sound".utf8).write(to: library.audioURL(note))

        let done = await library.keepOnlyWords(note.id)
        XCTAssertTrue(done)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.audioURL(note).path))
        let kept = try XCTUnwrap(LibraryStore(root: root, inboxes: [], autoProcess: false).notes.first)
        XCTAssertFalse(kept.hasAudio)
        XCTAssertTrue(kept.hasWords)
        XCTAssertEqual(kept.reflection, "mine")
        let again = await library.keepOnlyWords(note.id)
        XCTAssertFalse(again)
    }

    // MARK: Search, duplicates, patterns

    func testSearchAnswersLeaveOutWhatWasNotMentioned() {
        XCTAssertEqual(SmartSearch.withoutAbsences("You felt proud of the launch. You didn't mention your boss. It ended well.")
            .replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces), "You felt proud of the launch. It ended well.")
        XCTAssertEqual(SmartSearch.asked("how was work in october"), "How was work in October?")
        XCTAssertEqual(SmartSearch.asked("what may i have said in may"), "What may I have said in May?")
        XCTAssertEqual(SmartSearch.asked("work"), "Work")
    }

    func testNotTheSameIsRemembered() throws {
        let name = "duplicates-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let a = VoiceNote(title: "A", filename: "a", digest: "1", recordedAt: Date(), duration: 1)
        let b = VoiceNote(title: "B", filename: "b", digest: "2", recordedAt: Date(), duration: 1)
        XCTAssertFalse(NotDuplicates.contains(a, b, defaults: defaults))
        NotDuplicates.add([a, b], defaults: defaults)
        XCTAssertTrue(NotDuplicates.contains(b, a, defaults: defaults))
    }

    func testSharesByKindOfFeelingAddUp() {
        let shares = FeelingArea.shares(of: [FeelingShare(feeling: "calm", share: 0.5), FeelingShare(feeling: "sad", share: 0.25), FeelingShare(feeling: "relaxed", share: 0.25)])
        XCTAssertEqual(shares.reduce(0) { $0 + $1.share }, 1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(shares.first { $0.area == .lowPleasant }).share, 0.75, accuracy: 0.001)
        XCTAssertTrue(FeelingArea.shares(of: [FeelingShare]()).isEmpty)
    }

    func testADayTakesTheColourItMostlyFeltLike() {
        var checkIn = CheckIn(); checkIn.emotions = ["calm", "relaxed", "sad"]
        XCTAssertEqual(DayEntries(notes: [], checkIns: [checkIn]).area, .lowPleasant)
        XCTAssertNil(DayEntries(notes: [], checkIns: []).area)
    }
}
