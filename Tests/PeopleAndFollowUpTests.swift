import XCTest
@testable import Afterword

final class PeopleAndFollowUpTests: XCTestCase {
    private func note(_ title: String, daysAgo: Double, mood: Mood = .unassigned, suggested: Mood? = nil,
                      feelings: [String] = [], people: [PersonMention]?) -> VoiceNote {
        var note = VoiceNote(title: title, filename: "\(title).m4a", digest: title,
                             recordedAt: Date().addingTimeInterval(-daysAgo * 86_400), duration: 30)
        note.mood = mood
        note.segments = [TranscriptSegment(start: 0, text: "Text of \(title)")]
        note.insight = NoteInsight(summary: "You talked about \(title).", suggestedMood: suggested, feelings: feelings,
                                   observation: "It mattered to you.", question: "What would help?", needsSupport: false,
                                   source: .cloudAI, people: people)
        return note
    }

    // MARK: People

    func testMentionsAreReadInEveryShapeTheModelsWrite() {
        XCTAssertEqual(PersonMention.parse("Maya (sister)"), PersonMention(name: "Maya", relation: "sister"))
        XCTAssertEqual(PersonMention.parse("Sam – Coworker"), PersonMention(name: "Sam", relation: "coworker"))
        XCTAssertEqual(PersonMention.parse("my mom"), PersonMention(name: "Mom", relation: nil))
        XCTAssertNil(PersonMention.parse("I"))
        XCTAssertNil(PersonMention.parse(""))
        let parsed = Companion.parsePeople([["name": "Maya", "relation": "sister"], "maya (sister)", ["name": "me"], "Jordan"])
        XCTAssertEqual(parsed.map(\.name), ["Maya", "Jordan"], "duplicates and the speaker are dropped")
    }

    func testCloudReflectionsCarryPeople() throws {
        let insight = try Companion.parseCloudInsight(["summary": "You talked about dinner.", "mood": "happy",
                                                       "people": [["name": "Maya", "relation": "sister"]]], model: "test")
        XCTAssertEqual(insight.people, [PersonMention(name: "Maya", relation: "sister")])
        let older = try Companion.parseCloudInsight(["summary": "You talked about work."], model: "test")
        XCTAssertEqual(older.people, [])
    }

    func testPeopleAreGatheredWithHowThoseNotesFelt() {
        let maya = PersonMention(name: "Maya", relation: "sister")
        let notes = [
            note("Dinner", daysAgo: 1, mood: .happy, feelings: ["grateful"], people: [maya, PersonMention(name: "Sam")]),
            note("Call", daysAgo: 3, suggested: .calm, feelings: ["grateful", "relieved"], people: [PersonMention(name: "maya")]),
            note("Fight", daysAgo: 5, mood: .frustrated, people: [maya]),
            note("Old", daysAgo: 9, people: nil),
        ]
        let people = Person.gather(from: notes)
        XCTAssertEqual(people.map(\.name), ["Maya", "Sam"])
        let found = people[0]
        XCTAssertEqual(found.relation, "sister")
        XCTAssertEqual(found.notes.count, 3)
        XCTAssertEqual(found.notes.first, notes[0].id, "newest first")
        XCTAssertEqual(found.moods, [.happy: 1, .calm: 1, .frustrated: 1], "own mood first, else the suggestion")
        XCTAssertEqual(found.feelings.first, "grateful")
        XCTAssertEqual(found.moodShares.map(\.share).reduce(0, +), 1, accuracy: 0.001)
        let memories = [Memory(text: "Has a sister, Maya, in Lisbon"), Memory(text: "Mayan history fascinates them")]
        XCTAssertEqual(found.memories(in: memories).map(\.text), ["Has a sister, Maya, in Lisbon"])
    }

    // MARK: Follow-ups

    func testAFollowUpTellsTheCompanionWhatItAnswers() {
        let parent = note("Hard week", daysAgo: 1, people: [])
        var reply = note("Reply", daysAgo: 0, people: [])
        reply.replyTo = parent.id
        reply.prompt = "What would help?"
        let text = CompanionContext.answering(reply, parent: parent)
        XCTAssertTrue(text.contains("You talked about Hard week."))
        XCTAssertTrue(text.contains("What would help?"))
        XCTAssertTrue(text.contains("next turn"))
        var context = CompanionContext()
        context.answering = text
        XCTAssertFalse(context.isEmpty)
        XCTAssertTrue(context.prompt.hasPrefix("This note is my spoken answer"))

        var answer = note("Answer", daysAgo: 0, people: [])
        answer.prompt = "What felt lighter this week?"
        XCTAssertTrue(CompanionContext.answering(answer, parent: nil).contains("What felt lighter this week?"))
        XCTAssertEqual(CompanionContext.answering(note("Plain", daysAgo: 0, people: []), parent: nil), "")
    }

    // MARK: Check-ins

    func testFeelingWordsMapToMoods() {
        XCTAssertEqual(FeelingArea.highUnpleasant.mood(for: "angry"), .frustrated)
        XCTAssertEqual(FeelingArea.highUnpleasant.mood(for: "anxious"), .anxious)
        XCTAssertEqual(FeelingArea.highPleasant.mood(for: "excited"), .excited)
        XCTAssertEqual(FeelingArea.highPleasant.mood(for: "proud"), .happy)
        XCTAssertEqual(FeelingArea.lowUnpleasant.mood(for: "lonely"), .sad)
        XCTAssertEqual(FeelingArea.lowPleasant.mood(for: nil), .calm)
        for area in FeelingArea.allCases { XCTAssertEqual(Set(area.words).count, area.words.count) }
    }

    func testCheckInsDescribeWordsActivityAndCompany() throws {
        var checkIn = CheckIn(date: Date().addingTimeInterval(-3_600))
        XCTAssertTrue(checkIn.isEmpty)
        checkIn.area = .highPleasant
        checkIn.emotions = ["proud", "hopeful"]
        checkIn.doing = ["Working"]
        checkIn.with = ["Coworkers"]
        XCTAssertFalse(checkIn.isEmpty)
        XCTAssertEqual(checkIn.feelingText, "proud & hopeful")
        let line = checkIn.line(relativeTo: Date())
        XCTAssertTrue(line.contains("feeling proud, hopeful (high energy, pleasant)"), line)
        XCTAssertTrue(line.contains("doing: working"), line)
        XCTAssertTrue(line.contains("with: coworkers"), line)

        // Check-ins saved before the mood grid still load.
        let old = #"{"id":"7C9D1A52-1B7E-4B53-9E4A-4A4C3B0C1F00","date":700000000,"mood":"calm","ratings":{"sleep":4},"note":""}"#
        let decoded = try JSONDecoder().decode(CheckIn.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.mood, .calm)
        XCTAssertNil(decoded.area)
        XCTAssertEqual(decoded.feelingText, "calm")
    }
}
