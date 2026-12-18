import XCTest
@testable import Afterword

final class WeekOverviewTests: XCTestCase {
    private let config = CloudAI.Configuration(provider: .custom, baseURL: URL(string: "https://ai.example.test/v1")!,
                                               model: "test-model", apiKey: "k", preferOverApple: true)
    override func setUp() { MockURLProtocol.reset(); AIAllowance.clear() }

    private func note(_ text: String, daysAgo: Double, now: Date) -> VoiceNote {
        var note = VoiceNote(title: "n", filename: "f", digest: UUID().uuidString, recordedAt: now.addingTimeInterval(-daysAgo * 86_400), duration: 30)
        note.segments = [TranscriptSegment(start: 0, text: text)]
        note.status = .ready
        return note
    }

    func testWindowIsTheLastSevenDays() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var checkIn = CheckIn(); checkIn.date = now.addingTimeInterval(-86_400); checkIn.mood = .calm
        var old = CheckIn(); old.date = now.addingTimeInterval(-9 * 86_400)
        let window = WeekOverview.window(notes: [note("recent", daysAgo: 2, now: now), note("old", daysAgo: 8, now: now)],
                                         checkIns: [old, checkIn], now: now)
        XCTAssertEqual(window.notes.map(\.transcript), ["recent"])
        XCTAssertEqual(window.checkIns.map(\.id), [checkIn.id])
    }

    func testRefreshesOnlyWhenTheWeekChangesOrItGetsOld() {
        let now = Date()
        let a = note("a", daysAgo: 1, now: now), b = note("b", daysAgo: 0, now: now)
        let print = WeekOverview.fingerprint(notes: [a], checkIns: [])
        XCTAssertEqual(print, WeekOverview.fingerprint(notes: [a], checkIns: []))
        XCTAssertNotEqual(print, WeekOverview.fingerprint(notes: [a, b], checkIns: []))
        let fresh = WeekOverview(feeling: "f", helped: [], weighing: [], questions: [], generatedAt: now, fingerprint: print)
        XCTAssertFalse(WeekOverview.needsRefresh(fresh, fingerprint: print, now: now))
        XCTAssertTrue(WeekOverview.needsRefresh(fresh, fingerprint: "other", now: now))
        XCTAssertTrue(WeekOverview.needsRefresh(fresh, fingerprint: print, now: now.addingTimeInterval(13 * 3_600)))
        XCTAssertTrue(WeekOverview.needsRefresh(nil, fingerprint: print, now: now))
    }

    func testParsesAndTidiesTheModelsReply() throws {
        let parsed = try XCTUnwrap(WeekOverview.parse([
            "feeling": " You had a stretched week that eased by Friday. ",
            "helped": ["- Walks after work", "", "Calling your sister", "Sleep", "Music", "Too many"],
            "story": "  A longer look.  ",
            "weighing": ["The presentation"],
            "questions": ["What made Friday feel lighter?"],
        ], model: "m"))
        XCTAssertEqual(parsed.feeling, "You had a stretched week that eased by Friday.")
        XCTAssertEqual(parsed.helped, ["Walks after work", "Calling your sister", "Sleep", "Music"])
        XCTAssertEqual(parsed.story, "A longer look.")
        XCTAssertEqual(parsed.questions.count, 1)
        XCTAssertNil(WeekOverview.parse(["helped": ["x"]], model: nil), "no overview without the main paragraph")
    }

    @MainActor func testStoreWritesAndKeepsTheOverview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory, inboxes: [], autoProcess: false)
        store.companionCloud = .some(config)
        store.companionSession = MockURLProtocol.session()
        let content = #"{"feeling": "You had a tiring but steady week.", "helped": ["Walks"], "weighing": ["Work"], "questions": ["What would rest look like?"]}"#
        MockURLProtocol.handler = { _, _ in
            (200, [:], try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": content]]]]))
        }
        store.notes = [note("Long walk after a tiring day at work.", daysAgo: 0, now: Date())]
        await store.refreshWeekOverview()
        XCTAssertEqual(store.weekOverview?.helped, ["Walks"])
        XCTAssertEqual(MockURLProtocol.sent.count, 1)
        let prompt = try XCTUnwrap((MockURLProtocol.sent.first?.body?["messages"] as? [[String: Any]])?.last?["content"] as? String)
        XCTAssertTrue(prompt.contains("Long walk"), prompt)

        // Unchanged week: no second request.
        await store.refreshWeekOverview()
        XCTAssertEqual(MockURLProtocol.sent.count, 1)

        let reopened = LibraryStore(root: directory, inboxes: [], autoProcess: false)
        XCTAssertEqual(reopened.weekOverview?.questions, ["What would rest look like?"])
    }
}
