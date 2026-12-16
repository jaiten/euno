import UserNotifications
import XCTest
@testable import Afterword

final class CheckInTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()
    private let now = ISO8601DateFormatter().date(from: "2026-12-15T18:00:00Z")!
    private func daysAgo(_ n: Double) -> Date { now.addingTimeInterval(-n * 86_400) }
    private func checkIn(_ daysAgo: Double, _ mood: Mood = .unassigned, ratings: [CheckIn.Measure: Int] = [:], note: String = "") -> CheckIn {
        CheckIn(date: self.daysAgo(daysAgo), mood: mood, ratings: ratings, note: note)
    }

    func testTodayAndStreak() {
        let items = [checkIn(0.1), checkIn(1), checkIn(2), checkIn(4)]
        XCTAssertNotNil(CheckIns.today(items, now: now, calendar: calendar))
        XCTAssertEqual(CheckIns.streak(items, now: now, calendar: calendar), 3)
        // Not checked in yet today: a streak ending yesterday still counts.
        XCTAssertNil(CheckIns.today(Array(items.dropFirst()), now: now, calendar: calendar))
        XCTAssertEqual(CheckIns.streak(Array(items.dropFirst()), now: now, calendar: calendar), 2)
        XCTAssertEqual(CheckIns.streak([checkIn(3)], now: now, calendar: calendar), 0)
    }

    func testPointsAverageEachDayAndSkipOldOnes() {
        let items = [checkIn(0.1, ratings: [.energy: 2]), checkIn(0.2, ratings: [.energy: 4, .sleep: 5]), checkIn(40, ratings: [.energy: 1])]
        let points = CheckIns.points(items, days: 30, now: now, calendar: calendar)
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points.first { $0.measure == .energy }?.value, 3)
        XCTAssertEqual(points.first { $0.measure == .sleep }?.value, 5)
    }

    func testChangesNeedEnoughDataAndAMeaningfulShift() {
        let items = [
            checkIn(20, ratings: [.sleep: 2, .stress: 2, .energy: 3]), checkIn(18, ratings: [.sleep: 2, .stress: 2, .energy: 3]),
            checkIn(3, ratings: [.sleep: 4, .stress: 4, .energy: 3]), checkIn(1, ratings: [.sleep: 4, .stress: 5]),
        ]
        let changes = CheckIns.changes(items, days: 14, now: now, calendar: calendar)
        XCTAssertEqual(changes.map { $0.measure }, [CheckIn.Measure.sleep, .stress]) // energy has one recent rating only
        XCTAssertEqual(CheckIns.sentence(for: changes[0]), "Sleep is up from 2.0 to 4.0.")
        XCTAssertTrue(CheckIns.sentence(for: changes[1]).hasSuffix("worth keeping an eye on."), "More stress isn't framed as good")
    }

    func testLineDescribesRatingsInWords() {
        let line = checkIn(1, .anxious, ratings: [.energy: 1, .stress: 5], note: "  big deadline ").line(relativeTo: now)
        XCTAssertTrue(line.contains("feeling anxious"))
        XCTAssertTrue(line.contains("energy very low"))
        XCTAssertTrue(line.contains("stress overwhelmed"))
        XCTAssertTrue(line.hasSuffix("Note: big deadline"))
    }

    func testContextIncludesOnlyTheWeekBeforeTheNote() {
        let note = VoiceNote(title: "Today", filename: "t.m4a", digest: "t", recordedAt: now, duration: 10)
        let items = [checkIn(10, .sad), checkIn(2, .calm, ratings: [.sleep: 4]), checkIn(-1, .happy)]
        let context = CompanionContext.make(for: note, in: [note], memories: [], checkIns: items)
        XCTAssertEqual(context.checkIns.count, 1)
        XCTAssertTrue(context.prompt.contains("check-ins"))
        XCTAssertTrue(context.prompt.contains("feeling calm; sleep well"))
    }

    @MainActor func testStoreSavesEditsAndDeletesCheckIns() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(root: directory, inboxes: [], autoProcess: false)
        store.saveCheckIn(CheckIn()) // empty: ignored
        XCTAssertTrue(store.checkIns.isEmpty)
        var item = checkIn(0, .calm, ratings: [.energy: 3], note: " ok ")
        store.saveCheckIn(item)
        XCTAssertEqual(store.checkIns.first?.note, "ok")
        item.mood = .happy
        store.saveCheckIn(item)
        XCTAssertEqual(store.checkIns.count, 1)
        let reopened = LibraryStore(root: directory, inboxes: [], autoProcess: false)
        XCTAssertEqual(reopened.checkIns.first?.mood, .happy)
        XCTAssertEqual(reopened.checkIns.first?.ratings[.energy], 3)
        reopened.deleteCheckIn(item.id)
        XCTAssertTrue(LibraryStore(root: directory, inboxes: [], autoProcess: false).checkIns.isEmpty)
    }

    func testWeeklyMoodsCountCheckInsToo() {
        let entries: [(date: Date, mood: Mood)] = [(daysAgo(0.1), .calm), (daysAgo(0.2), .calm), (daysAgo(0.3), .unassigned)]
        let weekly = History.weeklyMoods(entries, now: now, calendar: calendar)
        XCTAssertEqual(weekly.map(\.count), [2])
    }

    func testRemindersOpenTheRightPlace() {
        typealias R = CheckInReminder
        let tap = UNNotificationDefaultActionIdentifier
        XCTAssertTrue(R.destination(identifier: R.voiceIdentifier, action: tap).record)
        XCTAssertFalse(R.destination(identifier: R.voiceIdentifier, action: tap).checkIn)
        XCTAssertTrue(R.destination(identifier: R.identifier, action: tap).checkIn)
        XCTAssertFalse(R.destination(identifier: R.identifier, action: tap).record)
        // Either reminder's buttons go where they say.
        XCTAssertTrue(R.destination(identifier: R.identifier, action: R.recordAction).record)
        XCTAssertTrue(R.destination(identifier: R.voiceIdentifier, action: R.checkInAction).checkIn)
        XCTAssertFalse(R.destination(identifier: "other", action: tap).record)
        XCTAssertFalse(R.destination(identifier: R.identifier, action: UNNotificationDismissActionIdentifier).checkIn)
    }
}

final class MixedCheckInTests: XCTestCase {
    func testMixedFeelingsAndIntensityReachTheAI() {
        var checkIn = CheckIn()
        checkIn.area = .lowUnpleasant
        checkIn.emotions = ["sad", "calm"]
        checkIn.intensity = 3
        let line = checkIn.line(relativeTo: checkIn.date)
        XCTAssertTrue(line.contains("feeling very sad, calm (a mix)"), line)
        XCTAssertEqual(checkIn.intensityWord, "very")
    }

    func testQuotesMustBeInTheTranscriptAndHaveTimes() {
        let segments = [TranscriptSegment(start: 0, text: "I went for a walk."),
                        TranscriptSegment(start: 4.5, text: "Honestly, I'm feeling calmer now,"),
                        TranscriptSegment(start: 9, text: "maybe a little nervous still.")]
        let transcript = segments.map(\.text).joined(separator: " ")
        XCTAssertTrue(QuoteFinder.contains("im feeling calmer now maybe a little nervous", in: transcript))
        XCTAssertFalse(QuoteFinder.contains("I felt completely at peace today", in: transcript))
        XCTAssertEqual(QuoteFinder.time(of: "I'm feeling calmer now, maybe a little", in: segments), 4.5)
        let details = Companion.clean(.init(takeaway: "you needed rest", keyPoints: ["- Went for a walk"],
                                            quotes: ["feeling calmer now", "something I never said here"]), transcript: transcript)
        XCTAssertEqual(details?.quotes, ["Feeling calmer now"])
        XCTAssertEqual(details?.keyPoints, ["Went for a walk"])
        XCTAssertEqual(details?.takeaway, "You needed rest")
    }

    func testTranscriptParagraphsKeepTheirStartTimes() {
        let words = (0..<200).map { TranscriptSegment(start: Double($0), text: $0 % 20 == 19 ? "end." : "word") }
        let paragraphs = TranscriptParagraph.make(from: words)
        XCTAssertGreaterThan(paragraphs.count, 1)
        XCTAssertEqual(paragraphs.first?.start, 0)
        XCTAssertTrue(paragraphs.dropFirst().allSatisfy { $0.start > 0 })
    }
}
