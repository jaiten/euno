import Observation
import XCTest
@testable import Afterword

@MainActor
final class SpeedTests: XCTestCase {
    private func store(_ count: Int = 3) -> LibraryStore {
        let store = LibraryStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.notes = (0..<count).map { i in
            var note = VoiceNote(title: "Note \(i)", filename: "\(i).m4a", digest: "\(i)", recordedAt: Date().addingTimeInterval(-Double(i) * 86_400), duration: 60)
            note.segments = [.init(start: 0, text: "I had lunch with Maya and my girlfriend")]
            note.insight = NoteInsight(summary: "s", suggestedMood: nil, feelings: ["calm"], observation: "", question: "", needsSupport: false, source: .basic)
            note.insight?.people = [.init(name: "Maya", relation: "friend"), .init(name: "maya", relation: nil), .init(name: "girlfriend", relation: nil)]
            return note
        }
        return store
    }
    private func redraws(_ read: () -> Void, when change: () -> Void) -> Bool {
        let told = Told()
        withObservationTracking(read) { told.yes = true }
        change()
        return told.yes
    }
    private final class Told: @unchecked Sendable { var yes = false }

    /// A screen of people or notes isn't drawn again for every step of work going on behind it.
    func testScreensOnlyHearAboutWhatTheyShow() {
        let store = store()
        XCTAssertFalse(redraws({ _ = store.people; _ = store.notes }, when: { store.progress = "Transcribing"; store.reflecting = [UUID()]; store.processing = true }))
        XCTAssertTrue(redraws({ _ = store.progress }, when: { store.progress = "Done" }))
    }

    /// The people are kept between redraws, and that mustn't hide the next change.
    func testKeptPeopleStillFollowTheNotes() {
        let store = store()
        XCTAssertEqual(store.people.count, 2)
        XCTAssertTrue(redraws({ _ = store.people }, when: { store.notes.removeLast() }))
        XCTAssertEqual(store.people.first?.notes.count, 2)
        XCTAssertTrue(redraws({ _ = store.people }, when: { store.peopleEdits.hidden.insert("maya") }))
        XCTAssertEqual(store.people.map(\.id), ["girlfriend"])
    }

    /// Whether "girlfriend" is someone is remembered, but not past a change to the words.
    func testARoleIsJudgedAgainWhenTheWordsChange() {
        let store = store(1)
        XCTAssertTrue(store.people.contains { $0.id == "girlfriend" })
        store.notes[0].segments[0].text = "I had lunch with Maya and I want a girlfriend"
        XCTAssertFalse(store.people.contains { $0.id == "girlfriend" })
    }
}
