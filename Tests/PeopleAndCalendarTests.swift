import XCTest
@testable import Afterword

final class PeopleEditsTests: XCTestCase {
    private func note(_ title: String, people: [PersonMention], transcript: String = "", daysAgo: Double = 0) -> VoiceNote {
        var note = VoiceNote(title: title, filename: "\(title).m4a", digest: title, recordedAt: Date().addingTimeInterval(-daysAgo * 86_400), duration: 30)
        note.insight = NoteInsight(summary: "You talked.", suggestedMood: nil, feelings: [], observation: "", question: "",
                                   needsSupport: false, source: .cloudAI)
        note.insight?.people = people
        return note
    }

    func testMergeFoldsNamesTogether() {
        let notes = [note("a", people: [.init(name: "Linda", relation: "mom")]),
                     note("b", people: [.init(name: "Mom")]),
                     note("c", people: [.init(name: "Mum")])]
        XCTAssertEqual(Person.gather(from: notes).count, 3)
        var edits = PeopleEdits()
        edits.merge("mom", into: "linda")
        edits.merge("mum", into: "linda")
        let people = Person.gather(from: notes, edits: edits)
        XCTAssertEqual(people.count, 1)
        XCTAssertEqual(people[0].name, "Linda")
        XCTAssertEqual(people[0].notes.count, 3)
        XCTAssertEqual(people[0].otherNames, ["mom", "mum"])
    }

    func testMergeChainsFollowThrough() {
        var edits = PeopleEdits()
        edits.merge("mum", into: "mom")
        edits.merge("mom", into: "linda")
        XCTAssertEqual(edits.key(for: "Mum"), "linda")
        edits.split("mum")
        XCTAssertEqual(edits.key(for: "Mum"), "mum")
    }

    func testCorrectionsWinAndRemovalsHide() {
        let notes = [note("a", people: [.init(name: "Sam", relation: "sister")]), note("b", people: [.init(name: "Sam"), .init(name: "Starbucks")])]
        var edits = PeopleEdits()
        edits.relations["sam"] = ""          // the AI's "sister" was wrong, and there's nothing to put instead
        edits.names["sam"] = "Sam Lee"
        edits.hidden.insert("starbucks")
        edits.notInNote[notes[1].id] = ["sam"]
        let people = Person.gather(from: notes, edits: edits)
        XCTAssertEqual(people.map(\.name), ["Sam Lee"])
        XCTAssertNil(people[0].relation)
        XCTAssertEqual(people[0].notes, [notes[0].id])
    }

    func testPinnedComesFirst() {
        let notes = [note("a", people: [.init(name: "Ana")]), note("b", people: [.init(name: "Ana")]), note("c", people: [.init(name: "Bo")])]
        var edits = PeopleEdits()
        edits.pinned.insert("bo")
        XCTAssertEqual(Person.gather(from: notes, edits: edits).map(\.name), ["Bo", "Ana"])
    }

    func testPromptLinesOnlyForCorrectedPeople() {
        let notes = [note("a", people: [.init(name: "Linda", relation: "mom")]), note("b", people: [.init(name: "Mom")]), note("c", people: [.init(name: "Jo")])]
        var edits = PeopleEdits()
        edits.merge("mom", into: "linda")
        let lines = edits.promptLines(for: Person.gather(from: notes, edits: edits))
        XCTAssertEqual(lines, ["Person: Linda (mom), also called Mom"])
    }
}

final class PersonMentionsTests: XCTestCase {
    func testFindsTheSentencesThatNameThem() {
        let text = "Work was long. Then I called Maya and she said the move is off. Dinner was fine. My sister laughed at me."
        let words = PersonMentions.words(name: "Maya", otherNames: [], relation: "sister")
        XCTAssertEqual(PersonMentions.snippets(in: text, words: words),
                       ["Then I called Maya and she said the move is off.", "My sister laughed at me."])
    }

    func testWholeWordsOnly() {
        XCTAssertTrue(PersonMentions.snippets(in: "Samantha came over.", words: ["Sam"]).isEmpty)
    }

    func testLongSentencesAreCutAroundTheName() {
        let filler = Array(repeating: "and then", count: 30).joined(separator: " ")
        let snippet = PersonMentions.snippets(in: filler + " I saw Theo " + filler + ".", words: ["Theo"]).first ?? ""
        XCTAssertTrue(snippet.contains("Theo"))
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertLessThanOrEqual(snippet.split(separator: " ").count, 31)
    }
}

final class CalendarGridTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; c.firstWeekday = 2; return c }

    func testMonthStartsOnTheRightWeekday() {
        // December 1, 2026 is a Tuesday: one blank (Monday) before it when weeks start on Monday.
        let days = CalendarGrid.days(inMonthOf: cal.date(from: DateComponents(year: 2026, month: 12, day: 10))!, calendar: cal)
        XCTAssertNil(days[0])
        XCTAssertEqual(cal.component(.day, from: days[1]!), 1)
        XCTAssertEqual(days.compactMap { $0 }.count, 31)
        XCTAssertEqual(days.count % 7, 0)
        XCTAssertEqual(CalendarGrid.weekdayLetters(calendar: cal).first, cal.veryShortStandaloneWeekdaySymbols[1])
    }

    func testWeekHasSevenDaysFromItsFirst() {
        let week = CalendarGrid.days(inWeekOf: cal.date(from: DateComponents(year: 2026, month: 12, day: 17))!, calendar: cal)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(cal.component(.weekday, from: week[0]), 2)
        XCTAssertEqual(cal.component(.day, from: week[0]), 14)
    }
}

final class CombinedDetailsTests: XCTestCase {
    func testOneReplyCarriesTheReadingAndTheBreakdown() throws {
        let object: [String: Any] = [
            "summary": "You talked about the launch.", "mood": "anxious", "feelings": ["tense"], "observation": "You slowed down at the end.",
            "story": "Priya moved the launch to Monday.", "threads": [["topic": "Launch", "detail": "It feels too tight."]],
            "takeaway": "You know your limits.", "key_points": ["Launch moved to Monday"],
            "quotes": ["moved the launch up to Monday"], "intentions": ["Tell Priya Monday is too tight"]]
        var insight = try Companion.parseCloudInsight(object, model: "test")
        let details = try XCTUnwrap(Companion.parseDetails(object, transcript: "Priya moved the launch up to Monday, which is a lot."))
        insight.apply(details)
        XCTAssertEqual(insight.story, "Priya moved the launch to Monday.")
        XCTAssertEqual(insight.threads?.first?.topic, "Launch")
        XCTAssertEqual(insight.quotes, ["Moved the launch up to Monday"])
        XCTAssertTrue(insight.hasFullDetails)
    }
}

final class PersonSummaryTests: XCTestCase {
    func testPromptCarriesWhoTheyAreAndWhereTheyCameUp() {
        var note = VoiceNote(title: "Walk", filename: "w.m4a", digest: "w", recordedAt: Date(), duration: 30)
        note.segments = [TranscriptSegment(start: 0, text: "I called Maya on the way back. Then dinner.")]
        note.insight = NoteInsight(summary: "You talked about a walk.", suggestedMood: nil, feelings: [], observation: "", question: "",
                                   needsSupport: false, source: .cloudAI)
        note.insight?.people = [.init(name: "Maya", relation: "sister")]
        let person = Person.gather(from: [note])[0]
        let prompt = PersonSummary.prompt(for: person, notes: [note])
        XCTAssertTrue(prompt.contains("Person: Maya (sister)"))
        XCTAssertTrue(prompt.contains("About them: I called Maya on the way back."))
        XCTAssertFalse(prompt.contains("Then dinner"))
    }

    func testFingerprintChangesWithNotesAndCorrections() {
        let a = Person(id: "maya", name: "Maya", relation: nil, notes: [UUID()], first: Date(), last: Date(), moods: [:], feelings: [])
        var b = a; b.relation = "sister"
        var c = a; c.notes.append(UUID())
        XCTAssertNotEqual(PersonSummary.fingerprint(for: a), PersonSummary.fingerprint(for: b))
        XCTAssertNotEqual(PersonSummary.fingerprint(for: a), PersonSummary.fingerprint(for: c))
    }
}
