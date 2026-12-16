import XCTest
@testable import Afterword

final class DateScrubberTests: XCTestCase {
    private func notes(_ monthsBack: [Int]) -> [VoiceNote] {
        let cal = Calendar.current
        let base = cal.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        return monthsBack.map { back in
            VoiceNote(title: "n", filename: "n.m4a", digest: UUID().uuidString,
                      recordedAt: cal.date(byAdding: .month, value: -back, to: base)!, duration: 5)
        }
    }

    func testMonthsShareTheTrackByCount() {
        // 6 notes in December, 2 in November, 1 in a year-ago month.
        let layout = ScrubberLayout.make(notes([0, 0, 0, 0, 0, 0, 1, 1, 12]), height: 300)
        XCTAssertEqual(layout.months.map(\.count), [6, 2, 1])
        XCTAssertEqual(layout.months.map(\.first), [0, 6, 8])
        XCTAssertEqual(layout.months.last.map { $0.top + $0.height } ?? 0, 300, accuracy: 0.5)
        XCTAssertGreaterThan(layout.months[0].height, layout.months[1].height)
        XCTAssertGreaterThanOrEqual(layout.months[2].height, 18, "a quiet month still has room to land on")
    }

    func testTopOfEachMonthLocksOntoItsFirstNote() {
        let layout = ScrubberLayout.make(notes([0, 0, 0, 0, 0, 0, 1, 1, 12]), height: 300)
        let nov = layout.months[1]
        XCTAssertEqual(layout.index(at: nov.top + 1), 6)
        XCTAssertEqual(layout.index(at: nov.top + nov.height * 0.2), 6, "inside the detent")
        XCTAssertEqual(layout.index(at: nov.top + nov.height * 0.95), 7)
        XCTAssertEqual(layout.index(at: -50), 0)
        XCTAssertEqual(layout.index(at: 999), 8)
    }

    func testPositionRoundTrips() {
        let layout = ScrubberLayout.make(notes(Array(repeating: 0, count: 20) + Array(repeating: 3, count: 10)), height: 400)
        for i in 0..<30 { XCTAssertEqual(layout.index(at: layout.position(of: i)), i) }
    }
}
