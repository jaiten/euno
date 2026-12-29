import XCTest
@testable import Afterword

@MainActor
final class PatternsAndHealthTests: XCTestCase {
    private var root: URL!
    private let cloud = CloudAI.Configuration(provider: .custom, baseURL: URL(string: "https://ai.test/v1")!, model: "m", apiKey: nil)
    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: Date()) }
    private func day(_ ago: Int) -> Date { calendar.date(byAdding: .day, value: -ago, to: today)! }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        MockURLProtocol.reset(); AIAllowance.clear()
    }
    override func tearDown() async throws { MockURLProtocol.reset(); try? FileManager.default.removeItem(at: root) }

    private func note(_ i: Int) -> VoiceNote {
        VoiceNote(title: "n\(i)", filename: "\(i).m4a", digest: "\(i)", recordedAt: day(i).addingTimeInterval(3_600), duration: 9,
                  status: .ready, segments: [.init(start: 0, text: "Words \(i)")])
    }

    func testOverlappingSleepCountsOnceOnTheDayYouWake() {
        let midnight = day(3)
        func at(_ hours: Double) -> Date { midnight.addingTimeInterval(hours * 3_600) }
        // Phone and watch: 10 pm to 2 am, 1 am to 6 am, then a gap and 6:30 to 7.
        let nights = HealthDay.sleepByDay([DateInterval(start: at(-2), end: at(2)), DateInterval(start: at(1), end: at(6)),
                                           DateInterval(start: at(6.5), end: at(7))])
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights[midnight] ?? 0, 8.5, accuracy: 0.001)
        // A stretch that ends before midnight still belongs to the next morning.
        XCTAssertEqual(HealthDay.sleepByDay([DateInterval(start: at(-2), end: at(-0.5))]).keys.first, midnight)
    }

    func testHealthLines() {
        var day = HealthDay(date: today)
        XCTAssertTrue(day.isEmpty); XCTAssertNil(day.short)
        day.sleep = 7.17; day.exercise = 32; day.workouts = ["Running"]; day.steps = 8_204
        XCTAssertEqual(day.short, "Slept 7h 10m · Running, 32 min")
        XCTAssertTrue(day.line.contains("slept 7h 10m, 32 min exercise, workouts: running, 8204 steps"))
    }

    func testCountsNeedEnoughDaysAndARealDifference() {
        var leaning: [Date: Double] = [:], health: [Date: HealthDay] = [:]
        for i in 0..<10 {
            leaning[day(i)] = i < 5 ? -0.5 : 0.5
            health[day(i)] = HealthDay(date: day(i), sleep: i < 5 ? 5 : 8)
        }
        let found = PatternFinder.counts(leaning: leaning, health: health)
        XCTAssertTrue(found.contains("Days after under 6.5 hours of sleep: 5 of 5 were harder days. Days after more sleep: 0 of 5 were."))
        // Three short nights aren't enough to say anything.
        XCTAssertFalse(PatternFinder.counts(leaning: leaning.filter { $0.key >= day(2) || $0.key < day(4) && $0.key >= day(9) }, health: health)
            .contains { $0.contains("sleep") })
        XCTAssertTrue(PatternFinder.counts(leaning: leaning, health: [:]).allSatisfy { !$0.contains("sleep") && !$0.contains("exercise") })
    }

    func testPatternsNeedSomethingBehindThem() throws {
        let notes = (0..<4).map(note)
        let reply: [String: Any] = ["patterns": [
            ["title": "Two behind it.", "detail": "d", "question": "Why?", "notes": [1, 3, 3, 99]],
            ["title": "One note", "detail": "d", "notes": [2]],
            ["title": "", "detail": "d", "notes": [1, 2]],
        ]]
        let found = try XCTUnwrap(PatternFinder.parse(reply, notes: notes, hasCounts: false))
        XCTAssertEqual(found.map(\.title), ["Two behind it"])
        XCTAssertEqual(found[0].notes, [notes[0].id, notes[2].id])
        XCTAssertEqual(PatternFinder.parse(reply, notes: notes, hasCounts: true)?.count, 2)
        XCTAssertNil(PatternFinder.parse(["other": 1], notes: notes, hasCounts: true))
    }

    func testFindsKeepsAndForgetsPatterns() async throws {
        let library = LibraryStore(root: root, inboxes: [], autoProcess: false)
        library.companionCloud = .some(cloud); library.companionSession = MockURLProtocol.session()
        library.notes = (0..<4).map(note)
        await library.findPatternsIfNeeded()
        XCTAssertTrue(library.patterns.items.isEmpty, "Too few notes to ask about")
        library.notes = (0..<6).map(note)
        let answer = #"{"patterns":[{"title":"Runs help","detail":"You felt better after runs.","notes":[1,2]}]}"#
        let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer]]]])
        MockURLProtocol.handler = { _, _ in (200, [:], body) }
        await library.findPatternsIfNeeded()
        let pattern = try XCTUnwrap(library.patterns.items.first)
        XCTAssertEqual(pattern.title, "Runs help")
        LibraryStore.flushSaves()
        XCTAssertEqual(LibraryStore(root: root, inboxes: [], autoProcess: false).patterns.items, [pattern])
        library.dismissPattern(pattern.id)
        await library.findPatternsIfNeeded(force: true)
        XCTAssertTrue(library.patterns.items.isEmpty, "One you said wasn't right came back")
        XCTAssertEqual(library.patterns.dismissed, ["Runs help"])
    }

    func testAnswersAreWrittenOutEvenlyAndCompletely() {
        let target = "A long enough answer to take several steps to write out, letter by letter."
        var now = "", steps = 0
        while now != target { let next = ChatStore.next(after: now, toward: target); XCTAssertGreaterThan(next.count, now.count); now = next; steps += 1 }
        XCTAssertGreaterThan(steps, 5)
        XCTAssertEqual(ChatStore.next(after: "Something else", toward: target), target)
        XCTAssertFalse(String(AnswerText.fadingIn("This is **bold and unfinish").characters).contains("*"))
        XCTAssertEqual(String(AnswerText.fadingIn("").characters), "")
    }

    func testAnswerLengthReachesTheModel() {
        for length in AnswerLength.allCases {
            XCTAssertTrue(ChatContext.instructions(canLearn: true, needsTitle: false, length: length).contains(length.rule))
        }
        XCTAssertEqual(Set(AnswerLength.allCases.map(\.rule)).count, 3)
    }
}
