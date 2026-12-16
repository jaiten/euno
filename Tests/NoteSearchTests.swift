import XCTest
@testable import Afterword

final class NoteSearchTests: XCTestCase {
    private func note(_ title: String, _ segments: [(Double, String)], daysAgo: Double = 0) -> VoiceNote {
        var note = VoiceNote(title: title, filename: "f", digest: UUID().uuidString,
                             recordedAt: Date(timeIntervalSince1970: 1_700_000_000 - daysAgo * 86_400), duration: 120)
        note.segments = segments.map { TranscriptSegment(start: $0.0, text: $0.1) }
        note.status = .ready
        return note
    }

    private func highlighted(_ hit: NoteSearch.Hit) -> [String] { hit.highlights.map { String(hit.snippet[$0]) } }

    func testTranscriptMatchShowsTheWordInContextAndWhenItWasSaid() throws {
        let walk = note("Walk", [(0, "I went for a long walk after work today."),
                                 (12.5, "Then I called my sister and we laughed about old times."),
                                 (30, "Feeling calmer now.")])
        let hit = try XCTUnwrap(NoteSearch.search("sister", in: [walk]).first)
        XCTAssertEqual(hit.source, .transcript)
        XCTAssertEqual(hit.time, 12.5)
        XCTAssertTrue(hit.snippet.contains("called my sister and we laughed"), hit.snippet)
        XCTAssertEqual(highlighted(hit), ["sister"])
    }

    func testLongTranscriptsAreTrimmedAtWordBoundaries() throws {
        let words = (1...80).map { "word\($0)" }.joined(separator: " ")
        let long = note("Long", [(0, words + " the presentation " + words)])
        let hit = try XCTUnwrap(NoteSearch.search("Presentation", in: [long]).first)
        XCTAssertTrue(hit.snippet.hasPrefix("…word"), hit.snippet)
        XCTAssertTrue(hit.snippet.hasSuffix("…"), hit.snippet)
        XCTAssertLessThan(hit.snippet.count, 200)
        XCTAssertEqual(highlighted(hit), ["presentation"])
    }

    func testAnalysisMatchesAreLabelledAndRankedAfterThingsYouSaid() {
        var analysed = note("Tuesday", [(0, "Busy day at the office.")], daysAgo: 0)
        analysed.insight = NoteInsight(summary: "You sounded stretched thin.", suggestedMood: .anxious, feelings: ["anxious", "tired"],
                                       observation: "", question: "", needsSupport: false, source: .cloudAI)
        let said = note("Monday", [(0, "I felt anxious before the call.")], daysAgo: 1)
        let hits = NoteSearch.search("anxious", in: [analysed, said])
        XCTAssertEqual(hits.map(\.noteID), [said.id, analysed.id], "what you said ranks first even though it's older")
        XCTAssertEqual(hits.last?.source, .feelings)
        XCTAssertEqual(hits.last?.source.label, "Feelings")
        XCTAssertNil(hits.last?.time)
    }

    func testEveryWordMustMatchAndPhrasesAreFoundWhole() throws {
        let a = note("A", [(0, "My sister called about the trip.")])
        let b = note("B", [(0, "The trip was long.")])
        XCTAssertEqual(NoteSearch.search("sister trip", in: [a, b]).map(\.noteID), [a.id])
        let hit = try XCTUnwrap(NoteSearch.search("the trip", in: [a]).first)
        XCTAssertEqual(highlighted(hit).first?.lowercased(), "the")
        XCTAssertTrue(NoteSearch.search("   ", in: [a]).isEmpty)
    }

    func testTitleMatchHasNoTime() throws {
        let n = note("Gym session", [(0, "Short one today.")])
        let hit = try XCTUnwrap(NoteSearch.search("gym", in: [n]).first)
        XCTAssertEqual(hit.source, .title)
        XCTAssertNil(hit.time)
    }
}
