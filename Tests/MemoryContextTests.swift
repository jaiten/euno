import XCTest
@testable import Afterword

final class MemoryContextTests: XCTestCase {
    private let day: TimeInterval = 86_400

    func testSituationsCarryDatesAndExpire() {
        let now = Date()
        let japan = Memory(text: "Is travelling in Japan", temporary: true, asOf: now.addingTimeInterval(-90 * day))
        let job = Memory(text: "Is waiting to hear about a job offer", temporary: true, asOf: now.addingTimeInterval(-3 * day))
        let sister = Memory(text: "Has a sister, Maya", asOf: now.addingTimeInterval(-200 * day))
        XCTAssertTrue(japan.isStale(at: now))
        XCTAssertFalse(job.isStale(at: now))
        XCTAssertFalse(sister.isStale(at: now), "lasting facts never go stale")

        let lines = MemoryBook.promptLines([japan, job, sister], at: now)
        XCTAssertEqual(lines.count, 2, "a three-month-old trip is no longer mentioned")
        XCTAssertTrue(lines[0].hasPrefix("Has a sister, Maya (noted "))
        XCTAssertTrue(lines[1].contains("a situation as of"))
        XCTAssertTrue(lines[1].contains("may have changed"))

        // Reflecting on an old note sees the trip as current then, and not a situation from later.
        let then = now.addingTimeInterval(-88 * day)
        let old = MemoryBook.promptLines([japan, job, sister], at: then)
        XCTAssertTrue(old.contains { $0.hasPrefix("Is travelling in Japan") })
        XCTAssertFalse(old.contains { $0.hasPrefix("Is waiting") })
    }

    func testSayingASituationAgainKeepsItCurrent() {
        let now = Date()
        var memories = MemoryBook.merge(["Is travelling in Japan"], into: [], source: nil, temporary: true, asOf: now.addingTimeInterval(-40 * day))
        memories = MemoryBook.merge(["is travelling in Japan"], into: memories, source: nil, temporary: true, asOf: now)
        XCTAssertEqual(memories.count, 1)
        XCTAssertEqual(memories[0].date.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 1)
        XCTAssertTrue(memories[0].isSituation)
        // Long-over situations are dropped from storage; ones you added stay.
        let ancient = Memory(text: "Was moving flats", temporary: true, asOf: now.addingTimeInterval(-400 * day))
        var yours = ancient; yours.id = UUID(); yours.addedByYou = true
        XCTAssertEqual(MemoryBook.trimmed([ancient, yours], now: now).map(\.id), [yours.id])
    }

    func testCloudReflectionsSeparateSituations() throws {
        let insight = try Companion.parseCloudInsight(["summary": "You talked about Tokyo.", "remember": ["Loves ramen"],
                                                       "situations": ["Is travelling in Japan"]], model: "test")
        XCTAssertEqual(insight.learned, ["Loves ramen"])
        XCTAssertEqual(insight.situations, ["Is travelling in Japan"])
    }

    func testPeriodsStepBackThroughWeeksAndMonths() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!
        let earliest = ISO8601DateFormatter().date(from: "2026-10-03T12:00:00Z")!
        let months = Period.all(.month, from: earliest, now: now, calendar: calendar)
        XCTAssertEqual(months.count, 3)
        XCTAssertTrue(months.last!.contains(now))
        XCTAssertTrue(months.first!.contains(earliest))
        let weeks = Period.all(.week, from: earliest, now: now, calendar: calendar)
        XCTAssertTrue(weeks.first!.contains(earliest))
        XCTAssertTrue(weeks.last!.contains(now))
        XCTAssertTrue(zip(weeks, weeks.dropFirst()).allSatisfy { $0.end == $1.start }, "weeks are back to back")
    }
}
