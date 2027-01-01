import XCTest
@testable import Afterword

final class SmartSearchTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; c.firstWeekday = 2; return c }
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }

    func testSpotsQuestions() {
        XCTAssertTrue(SmartSearch.isQuestion("how was I feeling about work in october"))
        XCTAssertTrue(SmartSearch.isQuestion("work stuff lately?"))
        XCTAssertFalse(SmartSearch.isQuestion("sister"))
        XCTAssertFalse(SmartSearch.isQuestion("evening walk"))
    }

    func testReadsMonthAndTopic() {
        let q = SmartSearch.parse("how was I feeling about work in October", now: date(2026, 12, 16), calendar: cal)
        XCTAssertEqual(q.rangeLabel, "October 2026")
        XCTAssertTrue(q.range!.contains(date(2026, 10, 15)))
        XCTAssertFalse(q.range!.contains(date(2026, 11, 2)))
        XCTAssertEqual(q.topics.map(\.[0]), ["work"])
        XCTAssertTrue(q.topics[0].contains("boss"))
    }

    func testSeveralMonthsAreAllOfThem() {
        let all = SmartSearch.parse("how did work change from October to December", now: date(2027, 1, 1), calendar: cal).range
        XCTAssertEqual(all?.start, cal.startOfDay(for: date(2026, 10, 1))); XCTAssertEqual(all?.contains(date(2026, 12, 30)), true)
        let years = SmartSearch.parse("between november 2025 and february 2026", now: date(2027, 1, 1), calendar: cal).range
        XCTAssertEqual(years?.start, cal.startOfDay(for: date(2025, 11, 1))); XCTAssertEqual(years?.contains(date(2026, 2, 27)), true); XCTAssertEqual(years?.contains(date(2026, 3, 2)), false)
    }

    func testMonthStillAheadMeansLastYear() {
        let q = SmartSearch.parse("what did I say in november", now: date(2026, 3, 1), calendar: cal)
        XCTAssertEqual(q.rangeLabel, "November 2025")
        XCTAssertTrue(q.topics.isEmpty)
    }

    func testMayIsOnlyTheMonthWhenItReadsLikeOne() {
        XCTAssertNil(SmartSearch.parse("what may have upset me", now: date(2026, 12, 1), calendar: cal).rangeLabel)
        XCTAssertEqual(SmartSearch.parse("how was I in may", now: date(2026, 12, 1), calendar: cal).rangeLabel, "May 2026")
    }

    func testFindsByTimeAndRelatedWords() {
        func note(_ text: String, _ d: Date) -> VoiceNote {
            var n = VoiceNote(title: "n", filename: "n.m4a", digest: UUID().uuidString, recordedAt: d, duration: 5)
            n.segments = [TranscriptSegment(start: 0, text: text)]
            return n
        }
        let notes = [note("my boss was tough today", date(2026, 10, 3)),
                     note("lovely walk", date(2026, 10, 4)),
                     note("work was fine", date(2026, 11, 2))]
        let result = SmartSearch.find("how was I feeling about work in october", in: notes, now: date(2026, 12, 16))
        XCTAssertEqual(result.notes.map(\.transcript), ["my boss was tough today"])
    }

    func testArcIsTidied() {
        XCTAssertEqual(Companion.cleanArc("Tense -> calmer"), "tense → calmer")
        XCTAssertEqual(Companion.cleanArc("flat, then hopeful"), "flat → hopeful")
        XCTAssertNil(Companion.cleanArc("steady"))
        XCTAssertNil(Companion.cleanArc(""))
    }
}

final class RecapTidyTests: XCTestCase {
    func testCapitalisesSentences() {
        XCTAssertEqual(SmartSearch.tidy("you felt tired. the calls helped! then calm"), "You felt tired. The calls helped! Then calm")
        XCTAssertEqual(SmartSearch.tidy("  Already fine.  "), "Already fine.")
    }
}

final class IntentionTests: XCTestCase {
    func testPlaceholdersAreDropped() {
        let raw = Companion.Details(takeaway: "t", keyPoints: ["a"], quotes: [], intentions: ["Nothing stated", "None.", "Call Maya on Sunday"])
        XCTAssertEqual(Companion.clean(raw, transcript: "x")?.intentions, ["Call Maya on Sunday"])
    }
}

final class FullDetailsTests: XCTestCase {
    func testStoryAndThreadsAreRead() {
        let object: [String: Any] = [
            "story": "You talked about work and the gym.",
            "threads": [["topic": "Work deadline", "detail": "You felt blindsided."], ["topic": "", "detail": "dropped"]],
            "takeaway": "t", "key_points": ["a"], "quotes": [], "intentions": ["Talk to Sam about moving in"]]
        let details = Companion.parseDetails(object, transcript: "x")
        XCTAssertEqual(details?.story, "You talked about work and the gym.")
        XCTAssertEqual(details?.threads, [NoteThread(topic: "Work deadline", detail: "You felt blindsided.", points: [])])
    }

    func testOlderDetailsAreNotFull() {
        var insight = Companion.basicInsight(transcript: "hi", sentiment: 0)
        insight.keyPoints = ["a"]
        XCTAssertTrue(insight.hasDetails)
        XCTAssertFalse(insight.hasFullDetails)
        insight.story = "s"
        XCTAssertTrue(insight.hasFullDetails)
    }
}
