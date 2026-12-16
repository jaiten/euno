import XCTest
@testable import Afterword

final class DateScrubberTests: XCTestCase {
    func testFractionAndOffsetRoundTrip() {
        let metrics = ScrollMetrics(offset: 0, minOffset: -100, maxOffset: 1900)
        XCTAssertEqual(metrics.fraction(at: -100), 0)
        XCTAssertEqual(metrics.fraction(at: 1900), 1)
        XCTAssertEqual(metrics.fraction(at: 900), 0.5, accuracy: 0.0001)
        XCTAssertEqual(metrics.offset(for: 0.25), 400, accuracy: 0.0001)
        XCTAssertEqual(metrics.offset(for: 2), 1900, "clamped")
        XCTAssertEqual(ScrollMetrics(offset: 0, minOffset: 0, maxOffset: 0).fraction(at: 0), 0, "nothing to scroll")
    }
}

@MainActor
final class WeekAndQueueTests: XCTestCase {
    func testWeeksRunMondayToSunday() {
        var utc = Calendar.weeks; utc.firstWeekday = 2; utc.timeZone = TimeZone(identifier: "America/Toronto")!
        // Sunday Dec 20 2026 belongs to the week that started Monday Dec 14.
        let sunday = utc.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 21))!
        let week = Period.all(.week, from: sunday, now: sunday, calendar: utc).last!
        XCTAssertEqual(utc.component(.weekday, from: week.start), 2)
        XCTAssertEqual(utc.component(.day, from: week.start), 14)
        XCTAssertTrue(week.contains(sunday))
    }

    func testWeekStartSetting() {
        defer { UserDefaults.standard.removeObject(forKey: WeekStart.key) }
        UserDefaults.standard.set(0, forKey: WeekStart.key)
        XCTAssertEqual(Calendar.weeks.firstWeekday, Calendar.current.firstWeekday, "region default")
        UserDefaults.standard.set(2, forKey: WeekStart.key)
        XCTAssertEqual(Calendar.weeks.firstWeekday, 2)
        XCTAssertTrue(WeekStart.range.hasSuffix(Calendar.current.weekdaySymbols[0]), "Monday weeks end on Sunday")
    }

    func testThisWeekFirstThenOldestUp() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory, inboxes: [], autoProcess: false)
        func note(_ title: String, daysAgo: Double) -> VoiceNote {
            VoiceNote(title: title, filename: "\(title).m4a", digest: title, recordedAt: Date().addingTimeInterval(-daysAgo * 86_400), duration: 5)
        }
        store.notes = [note("old", daysAgo: 400), note("older", daysAgo: 800), note("today", daysAgo: 0)]
        XCTAssertEqual(store.nextInQueue()?.title, "today")
        store.notes.removeAll { $0.title == "today" }
        XCTAssertEqual(store.nextInQueue()?.title, "older")
    }
}
