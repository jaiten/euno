import XCTest
@testable import Afterword

final class TopicsAndCheckInTests: XCTestCase {
    func testTopicsKeepTheirSpecificsAndOnlyRealQuotes() throws {
        let transcript = "So work moved the launch up to Monday and I haven't told Sam yet. Then I called my sister."
        let details = try XCTUnwrap(Companion.parseDetails([
            "story": "Work moved the launch.", "takeaway": "Telling Sam matters.",
            "threads": [
                ["topic": "Launch", "gist": "The launch moved to Monday.", "points": ["You haven't told Sam", "None"],
                 "quote": "moved the launch up to Monday", "feeling": "Stressed"],
                ["topic": "launch", "gist": "A repeat."],
                ["topic": "Sister", "gist": "You called your sister.", "points": [], "quote": "words nobody said here", "feeling": "purple"],
            ],
        ], transcript: transcript))
        XCTAssertEqual(details.threads.map(\.topic), ["Launch", "Sister"])
        XCTAssertEqual(details.threads[0].points, ["You haven't told Sam"])
        XCTAssertEqual(details.threads[0].quote, "Moved the launch up to Monday")
        XCTAssertEqual(details.threads[0].feeling, "stressed")
        XCTAssertNil(details.threads[1].quote)
        XCTAssertNil(details.threads[1].feeling)
        // The gists stand in for key points, which search and backups still read.
        XCTAssertEqual(details.keyPoints, ["The launch moved to Monday.", "You called your sister."])
    }

    func testOlderTopicsFoldToTheirFirstSentence() throws {
        let stored = Data(#"{"topic":"Work","detail":"The deadline moved. You felt blindsided. You want to push back."}"#.utf8)
        let old = try JSONDecoder().decode(NoteThread.self, from: stored)
        XCTAssertNil(old.points)
        XCTAssertEqual(old.gist, "The deadline moved.")
        XCTAssertEqual(old.more, ["You felt blindsided.", "You want to push back."])

        var insight = NoteInsight(summary: "s", suggestedMood: nil, feelings: [], observation: "", question: "", needsSupport: false, source: .cloudAI)
        insight.keyPoints = ["a"]; insight.story = "s"; insight.threads = [old]
        XCTAssertTrue(insight.hasFullDetails)
        XCTAssertFalse(insight.hasOpenTopics, "opening the note should fetch the specifics")
        insight.threads = [NoteThread(topic: "Work", detail: "g", points: [])]
        XCTAssertTrue(insight.hasOpenTopics, "asked once; not again")
    }

    func testFeelingSpot() {
        XCTAssertEqual(FeelingSpot(x: -0.9, y: 0.9).area, .highUnpleasant)
        XCTAssertEqual(FeelingSpot(x: 0.2, y: -0.1).area, .lowPleasant)
        XCTAssertEqual(FeelingSpot(x: 0.2, y: -0.1).intensity, 1)
        XCTAssertEqual(FeelingSpot(x: 5, y: 0), FeelingSpot(x: 1, y: 0))
        for area in FeelingArea.allCases {
            for level in 1...3 {
                let spot = FeelingSpot(area: area, intensity: level)
                XCTAssertEqual(spot.area, area); XCTAssertEqual(spot.intensity, level)
                XCTAssertEqual(spot.weights.reduce(0) { $0 + $1.weight }, 1, accuracy: 0.0001)
            }
        }
    }

    func testRemarkComparesWithLastTime() {
        let now = Date()
        var yesterday = CheckIn(); yesterday.date = now.addingTimeInterval(-86_400); yesterday.mood = .calm; yesterday.ratings = [.energy: 2, .stress: 3]
        var today = CheckIn(); today.date = now; today.mood = .calm; today.ratings = [.energy: 5, .stress: 2]
        XCTAssertEqual(CheckIns.remark(for: today, among: [yesterday, today]), "More energy than last time.")
        today.ratings = [:]
        XCTAssertEqual(CheckIns.remark(for: today, among: [yesterday, today]), "2 days in a row.")
        XCTAssertEqual(CheckIns.remark(for: today, among: [today]), "Your first check-in.")
    }

    func testCheckInSpreadsheetIncludesRatings() {
        var checkIn = CheckIn(); checkIn.emotions = ["calm"]; checkIn.ratings = [.energy: 4, .stress: 1]; checkIn.note = "walk"
        let lines = Backup.csv([checkIn]).split(separator: "\n")
        XCTAssertEqual(lines[0], "date,feelings,how strongly,energy,sleep,stress,connection,doing,with,note")
        XCTAssertTrue(lines[1].hasSuffix(#""calm","",4,,1,,"","","walk""#), String(lines[1]))
    }

    func testRecordingBarsKeepTheLoudMoments() {
        var levels = [Float](repeating: 0.1, count: 56); levels[30] = 0.9
        let bars = RecordingPresence.bars(levels)
        XCTAssertEqual(bars.count, RecordingAttributes.barCount)
        XCTAssertEqual(bars.max() ?? 0, 0.9, accuracy: 0.001)
        XCTAssertEqual(RecordingPresence.bars([0.5]).count, RecordingAttributes.barCount)
        let state = RecordingAttributes.ContentState.recording(elapsed: 60, paused: true, levels: [], now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(state.startedAt, Date(timeIntervalSince1970: 40)); XCTAssertEqual(state.pausedAt, 60)
    }

    // MARK: Using the AI sparingly

    func testWeekFingerprintIsTheSameEveryLaunch() {
        // A fixed value: were it to depend on the launch, every week's summary would be rewritten each time.
        XCTAssertEqual(WeekOverview.fingerprint(notes: [], checkIns: []), "v4-" + String(UInt64(14_695_981_039_346_656_037), radix: 36) + "-0")
        var checkIn = CheckIn(); checkIn.id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!; checkIn.mood = .calm
        let first = WeekOverview.fingerprint(notes: [], checkIns: [checkIn])
        XCTAssertEqual(first, WeekOverview.fingerprint(notes: [], checkIns: [checkIn]))
        checkIn.note = "x"
        XCTAssertNotEqual(first, WeekOverview.fingerprint(notes: [], checkIns: [checkIn]))
    }

    func testCutOffRepliesAreRecognised() {
        XCTAssertTrue(CloudAI.wasCutOff(Data(#"{"choices":[{"finish_reason":"length","message":{"content":"half"}}]}"#.utf8)))
        XCTAssertFalse(CloudAI.wasCutOff(Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"all"}}]}"#.utf8)))
        XCTAssertFalse(CloudAI.wasCutOff(Data("nope".utf8)))
    }

    func testMergingMemoriesKeepsWhatWasLearnedMeanwhile() {
        let note = UUID(), then = Date(timeIntervalSince1970: 1_000_000)
        let sent = [Memory(text: "Has a sister, Maya", sourceNote: note, asOf: then), Memory(text: "Likes running", asOf: then),
                    Memory(text: "Running helps after hard days", asOf: then)]
        let meanwhile = Memory(text: "Works at a bakery")
        let result = MemoryBook.replace(sent, with: ["Has a sister, Maya", "Running resets them after hard days at work"], in: sent + [meanwhile])
        XCTAssertEqual(result.map(\.text), ["Has a sister, Maya", "Running resets them after hard days at work", "Works at a bakery"])
        XCTAssertEqual(result[0].sourceNote, note)
        XCTAssertEqual(result[1].date, then)
    }

    func testUrgentRequestsDontWaitBehindTheBacklog() async {
        let pacer = Pacer()
        await pacer.wait(for: .afterword)
        let start = Date()
        await Pacer.$urgent.withValue(true) { await pacer.wait(for: .afterword) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testSearchFeelingsAreSharesOfEverythingFelt() {
        let words = ["happy", "calm", "sad", "tired", "anxious", "proud", "lonely", "angry"]
        var note = VoiceNote(title: "A", filename: "a.m4a", digest: "a", recordedAt: Date(), duration: 10)
        var insight = NoteInsight(summary: "s", suggestedMood: nil, feelings: words, observation: "", question: "", needsSupport: false, source: .cloudAI)
        insight.feelingMix = words.map { FeelingShare(feeling: $0, share: 0.125) }
        note.insight = insight
        let mix = SmartSearch.combinedMix([note])
        XCTAssertEqual(mix.count, 5)
        for part in mix { XCTAssertEqual(part.share, 0.125, accuracy: 0.001, "not stretched to fill 100%") }
    }

    @MainActor func testClearingAMemorysTextKeepsIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        store.addMemory("Training for a 10K in May")
        let id = try XCTUnwrap(store.memories.last?.id)
        store.editMemory(id, text: "  ")
        XCTAssertEqual(store.memories.last?.text, "Training for a 10K in May")
        store.editMemory(id, text: "Training for a half marathon")
        XCTAssertEqual(store.memories.last?.text, "Training for a half marathon")
    }
}
