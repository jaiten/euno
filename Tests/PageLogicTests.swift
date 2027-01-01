import XCTest
@testable import Afterword

final class PageLogicTests: XCTestCase {
    private func person(_ name: String, relation: String? = nil, notes: [UUID] = [UUID()]) -> Person {
        Person(id: name.lowercased(), name: name, relation: relation, notes: notes, first: Date(), last: Date(), moods: [:], feelings: [])
    }

    // MARK: People

    func testPeopleEditsSavedBeforeKeepBothStillLoad() throws {
        var edits = PeopleEdits()
        edits.pinned = ["maya"]
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(edits)) as? [String: Any])
        saved["keptApart"] = nil
        let old = try JSONDecoder().decode(PeopleEdits.self, from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertEqual(old.pinned, ["maya"])
        XCTAssertNil(old.keptApart)
    }

    func testLikelyDoubles() {
        XCTAssertTrue(LikelyDoubles.alike(person("Mom"), person("Mum")))
        XCTAssertTrue(LikelyDoubles.alike(person("Sara"), person("Sarah")))
        XCTAssertTrue(LikelyDoubles.alike(person("Dev"), person("Dev Patel")))
        XCTAssertTrue(LikelyDoubles.alike(person("Mom"), person("Linda", relation: "mom")))
        XCTAssertFalse(LikelyDoubles.alike(person("Mom"), person("Dad")))
        XCTAssertFalse(LikelyDoubles.alike(person("Dan"), person("Dana")), "short names differ by a letter all the time")
        XCTAssertFalse(LikelyDoubles.alike(person("Sara", relation: "sister"), person("Sarah", relation: "manager")))
        let shared = UUID()
        XCTAssertFalse(LikelyDoubles.alike(person("Sara", notes: [shared]), person("Sarah", notes: [shared])), "one note naming both means two people")
    }

    func testKeepBothIsRememberedEitherWayRound() {
        let mom = person("Mom"), mum = person("Mum")
        XCTAssertEqual(LikelyDoubles.find(in: [mom, mum]).count, 1)
        var edits = PeopleEdits()
        edits.keptApart = [PeopleEdits.pair("mum", "mom")]
        XCTAssertTrue(LikelyDoubles.find(in: [mom, mum], edits: edits).isEmpty)
    }

    func testOneLetterApart() {
        func apart(_ a: String, _ b: String) -> Bool { LikelyDoubles.oneLetterApart(Array(a), Array(b)) }
        XCTAssertTrue(apart("katy", "kate")); XCTAssertTrue(apart("sarah", "sara")); XCTAssertTrue(apart("jon", "john"))
        XCTAssertFalse(apart("same", "same")); XCTAssertFalse(apart("marta", "maria1")); XCTAssertFalse(apart("abcd", "abdc"))
    }

    // MARK: Notes

    func testIntentionsGoUnderTheTopicTheyBelongTo() {
        let threads = [NoteThread(topic: "Launch", detail: "The launch moved to Monday."), NoteThread(topic: "Sister", detail: "You called your sister.")]
        let placed = NoteThread.place(["Tell Sam the launch moved", "Buy groceries"], in: threads)
        XCTAssertEqual(placed.byTopic, ["Launch": ["Tell Sam the launch moved"]])
        XCTAssertEqual(placed.left, ["Buy groceries"])
    }

    func testOnlyARealQuestionIsAsked() {
        XCTAssertEqual(Companion.cleanQuestion(" \"what would help right now?\" "), "What would help right now?")
        XCTAssertEqual(Companion.cleanQuestion("Think about it."), "")
        XCTAssertEqual(Companion.cleanQuestion("Why?"), "")
        var insight = NoteInsight(summary: "s", suggestedMood: nil, feelings: [], observation: "", question: "", needsSupport: false, source: .cloudAI)
        XCTAssertTrue(insight.questionToAnswer.hasSuffix("?"), "there's always something to answer")
        insight.ask = "What would you tell Sam?"
        XCTAssertEqual(insight.questionToAnswer, "What would you tell Sam?")
    }

    func testEachSentenceKnowsWhenItWasSaid() {
        let segments = [TranscriptSegment(start: 0, text: "I went out."), TranscriptSegment(start: 4, text: "It was cold."), TranscriptSegment(start: 9, text: "I felt better.")]
        let sentences = TranscriptParagraph.make(from: segments).flatMap(\.sentences)
        XCTAssertEqual(sentences.map(\.start), [0, 4, 9])
        XCTAssertEqual(sentences.map { $0.text.trimmingCharacters(in: .whitespaces) }, ["I went out.", "It was cold.", "I felt better."])
    }

    @MainActor func testKeepingOnlyTheWordsDeletesTheRecordingAndNothingElse() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("words-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let library = LibraryStore(root: root, inboxes: [], autoProcess: false)
        var note = VoiceNote(title: "Walk", filename: "walk.m4a", digest: "d", recordedAt: Date(), duration: 60)
        note.status = .ready
        note.segments = [TranscriptSegment(start: 0, text: "I went out.")]
        note.reflection = "mine"
        library.notes = [note]
        try Data("sound".utf8).write(to: library.audioURL(note))

        let done = await library.keepOnlyWords(note.id)
        XCTAssertTrue(done)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.audioURL(note).path))
        let kept = try XCTUnwrap(LibraryStore(root: root, inboxes: [], autoProcess: false).notes.first)
        XCTAssertFalse(kept.hasAudio)
        XCTAssertTrue(kept.hasWords)
        XCTAssertEqual(kept.reflection, "mine")
        let again = await library.keepOnlyWords(note.id)
        XCTAssertFalse(again)
    }

    // MARK: Search, duplicates, patterns

    func testSearchAnswersLeaveOutWhatWasNotMentioned() {
        XCTAssertEqual(SmartSearch.withoutAbsences("You felt proud of the launch. You didn't mention your boss. It ended well.")
            .replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces), "You felt proud of the launch. It ended well.")
        XCTAssertEqual(SmartSearch.asked("how was work in october"), "How was work in October?")
        XCTAssertEqual(SmartSearch.asked("what may i have said in may"), "What may I have said in May?")
        XCTAssertEqual(SmartSearch.asked("work"), "Work")
    }

    func testNotTheSameIsRemembered() throws {
        let name = "duplicates-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let a = VoiceNote(title: "A", filename: "a", digest: "1", recordedAt: Date(), duration: 1)
        let b = VoiceNote(title: "B", filename: "b", digest: "2", recordedAt: Date(), duration: 1)
        XCTAssertFalse(NotDuplicates.contains(a, b, defaults: defaults))
        NotDuplicates.add([a, b], defaults: defaults)
        XCTAssertTrue(NotDuplicates.contains(b, a, defaults: defaults))
    }

    func testSharesByKindOfFeelingAddUp() {
        let shares = FeelingArea.shares(of: [FeelingShare(feeling: "calm", share: 0.5), FeelingShare(feeling: "sad", share: 0.25), FeelingShare(feeling: "relaxed", share: 0.25)])
        XCTAssertEqual(shares.reduce(0) { $0 + $1.share }, 1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(shares.first { $0.area == .lowPleasant }).share, 0.75, accuracy: 0.001)
        XCTAssertTrue(FeelingArea.shares(of: [FeelingShare]()).isEmpty)
    }

    func testADayTakesTheColourItMostlyFeltLike() {
        var checkIn = CheckIn(); checkIn.emotions = ["calm", "relaxed", "sad"]
        XCTAssertEqual(DayEntries(notes: [], checkIns: [checkIn]).area, .lowPleasant)
        XCTAssertNil(DayEntries(notes: [], checkIns: []).area)
    }
}

final class PeopleSortingTests: XCTestCase {
    private func person(_ name: String, relation: String? = nil, notes: [UUID] = [UUID()]) -> Person {
        Person(id: name.lowercased(), name: name, relation: relation, notes: notes, first: Date(), last: Date(), moods: [:], feelings: [])
    }

    func testWordsForNobodyInParticularAreLeftOut() {
        for name in ["He", "him", "She", "They", "Two girls", "two friends", "Some guy", "A girl", "Girl at the gym", "the other guy", "Friends", "friend",
                     "His girlfriend", "her mom", "Random guy", "3 people", "Everyone at work", "He/him", "him and her", "someone else", "a couple of girls", "this one guy", "Friend from school"] {
            XCTAssertTrue(PersonMention.isVague(name), name)
        }
        for name in ["Grandparents", "Mom", "Parents", "Manager", "Best friend", "Roommate", "Maya", "Will", "Guy Smith", "An", "An Nguyen", "Sam and Maya", "Two brothers",
                     "Maya's mom", "Dr. Lin", "Kids", "Heather", "Theo", "Young Kim", "Ex", "Work friend", "Little brother"] {
            XCTAssertFalse(PersonMention.isVague(name), name)
        }
        XCTAssertEqual(Companion.parsePeople([["name": "He"], ["name": "Two girls"], ["name": "Maya"], ["name": "Grandparents"]]).map(\.name), ["Maya", "Grandparents"])
    }

    func testOldNotesLoseThemTooUnlessYouTouchedThem() {
        var note = VoiceNote(title: "a", filename: "a.m4a", digest: "a", recordedAt: Date().addingTimeInterval(0), duration: 30)
        note.insight = NoteInsight(summary: "s", suggestedMood: .calm, feelings: [], observation: "", question: "", needsSupport: false, source: .cloudAI)
        note.insight?.people = [.init(name: "Him"), .init(name: "Two girls"), .init(name: "Maya")]
        XCTAssertEqual(Person.gather(from: [note]).map(\.name), ["Maya"])
        var edits = PeopleEdits()
        edits.names["him"] = "Theo"
        XCTAssertEqual(Set(Person.gather(from: [note], edits: edits).map(\.name)), ["Maya", "Theo"])
    }

    func testRelationshipKinds() {
        func kind(_ relation: String?, _ name: String = "Sam") -> RelationGroup { RelationGroup.of(person(name, relation: relation)) }
        XCTAssertEqual(kind("sister"), .family); XCTAssertEqual(kind("mother-in-law"), .family); XCTAssertEqual(kind("partner's mom"), .family)
        XCTAssertEqual(kind("best friend"), .friends); XCTAssertEqual(kind("friend from work"), .friends); XCTAssertEqual(kind("friend's mom"), .other)
        XCTAssertEqual(kind("ex-girlfriend"), .partner); XCTAssertEqual(kind("co-worker"), .work); XCTAssertEqual(kind("professor"), .school)
        XCTAssertEqual(kind("physio"), .other); XCTAssertEqual(kind(nil), .notSet)
        XCTAssertEqual(kind(nil, "Mom"), .family); XCTAssertEqual(kind(nil, "Grandparents"), .family); XCTAssertEqual(kind(nil, "Grace Law"), .notSet)
        XCTAssertEqual(kind("family"), .family); XCTAssertEqual(kind("classmate"), .school)
    }

    func testMoreSpellingsAreCaught() {
        for (a, b) in [("Kaitlyn", "Caitlin"), ("Mohammed", "Muhammad"), ("Sean", "Shaun"), ("Mike", "Michael"), ("Karl", "Carl"), ("José", "Jose"), ("Dr. Lin", "Lin"),
                       ("Sara", "Sarah Lee"), ("Stephen", "Steven"), ("Uncle Raj", "Raj"), ("Priya Shah", "Preya Shah")] {
            XCTAssertTrue(LikelyDoubles.alike(person(a), person(b)), "\(a) and \(b)")
        }
        for (a, b) in [("Maya", "Maya's mom"), ("Maya", "Mila"), ("Sarah Lee", "Sarah Kim"), ("Dan", "Don"), ("Marcus", "Maria"), ("Priya", "Theo")] {
            XCTAssertFalse(LikelyDoubles.alike(person(a), person(b)), "\(a) and \(b)")
        }
        XCTAssertTrue(LikelyDoubles.alike(person("Sara", relation: "friend"), person("Sarah", relation: "coworker")), "one person can be both")
    }

    func testAPairIsSettledByMergingOrKeepingApart() {
        var edits = PeopleEdits()
        edits.keptApart = [PeopleEdits.pair("sara", "sarah lee")]
        XCTAssertEqual(PeopleEdits.open(["sara", "sarah"], edits: edits, known: ["sara", "sarah"]), ["sara", "sarah"])
        edits.merge("sara", into: "sarah")
        XCTAssertNil(PeopleEdits.open(["sara", "sarah"], edits: edits, known: ["sarah"]))
        XCTAssertNil(PeopleEdits.open(["sara", "sarah lee"], edits: edits, known: ["sarah", "sarah lee"]), "sarah took over what you said about sara")
    }

    func testSearchComesOutWhenYouScrollUp() {
        var bar = SearchReveal()
        func at(_ offset: CGFloat, top: CGFloat = -60, holding: Bool = true) { bar.moved(to: .init(offset: offset, minOffset: top, maxOffset: 2_000), holding: holding) }
        at(-60); at(300); at(600)
        XCTAssertFalse(bar.shown)
        at(590); XCTAssertFalse(bar.shown)          // a small wobble isn't scrolling up
        at(560); XCTAssertTrue(bar.shown)
        at(560, top: -120); at(590, top: -120)      // the bar itself moved the top; then on down the page
        XCTAssertFalse(bar.shown)
        // Pulling down at the top brings it out, and letting go doesn't put it away again.
        at(-60); bar.set(false); at(-60); at(-90)
        XCTAssertTrue(bar.shown)
        at(-150, top: -120, holding: false); at(-120, top: -120, holding: false); at(-90, top: -120)
        XCTAssertTrue(bar.shown)
        // Bouncing at the bottom isn't scrolling up.
        bar.set(false); at(2_000); at(2_080, holding: false); at(2_000, holding: false)
        XCTAssertFalse(bar.shown)
    }

    func testSlidingAlongTheBarStopsAtTheEnds() {
        XCTAssertEqual(BarSlide.place(from: 0, moved: -2), 0)
        XCTAssertEqual(BarSlide.place(from: 2, moved: 5), 3)
        // Halfway isn't there yet, whichever side it came from.
        XCTAssertEqual(BarSlide.tab(at: 0.55, now: 0), 0)
        XCTAssertEqual(BarSlide.tab(at: 0.45, now: 1), 1)
        XCTAssertEqual(BarSlide.tab(at: 0.7, now: 0), 1)
        XCTAssertEqual(BarSlide.tab(at: 2.9, now: 0), 3)
        // A flick is one tab, never past the ends, and never one more after a slide.
        XCTAssertEqual(BarSlide.landing(from: 1, now: 1, heading: 0.5), 2)
        XCTAssertEqual(BarSlide.landing(from: 1, now: 1, heading: -3), 0)
        XCTAssertEqual(BarSlide.landing(from: 3, now: 3, heading: 1), 3)
        XCTAssertEqual(BarSlide.landing(from: 0, now: 0, heading: -1), 0)
        XCTAssertEqual(BarSlide.landing(from: 1, now: 1, heading: 0.2), 1)
        XCTAssertEqual(BarSlide.landing(from: 0, now: 2, heading: 3), 2)
    }

    func testFirstNamesStillCountAfterARename() {
        func words(_ id: String, _ name: String) -> [String] {
            Person(id: id, name: name, notes: [], first: Date(), last: Date(), moods: [:], feelings: []).spoken.names.map { $0.lowercased() }
        }
        XCTAssertEqual(words("dev patel", "Devan"), ["devan", "dev patel", "dev"])
        XCTAssertEqual(words("dr. lin", "Dr. Lin"), ["dr. lin"])
        XCTAssertEqual(words("maya", "Maya"), ["maya"])
    }

    func testAQuoteKnowsWhereItStartsAndEnds() {
        let segments = [TranscriptSegment(start: 0, text: "Long day."), TranscriptSegment(start: 4, text: "I handed them to Dev,"),
                        TranscriptSegment(start: 7, text: "and he said go home."), TranscriptSegment(start: 11, text: "So I did.")]
        let middle = QuoteFinder.span(of: "…handed them to Dev, and he said go home.", in: segments)
        XCTAssertEqual(middle?.start, 4); XCTAssertEqual(middle?.end, 11)
        let last = QuoteFinder.span(of: "So I did.", in: segments)
        XCTAssertEqual(last?.start, 11); XCTAssertNil(last?.end)
        XCTAssertNil(QuoteFinder.span(of: "never said", in: segments))
    }

    func testTheOverviewOpensWithOneSentence() {
        XCTAssertEqual(PersonSummary.opening(of: "Dev is your manager, and you talk about him mostly around deadlines. Lately it's calmer."),
                       "Dev is your manager, and you talk about him mostly around deadlines.")
        XCTAssertEqual(PersonSummary.opening(of: "Dev is your manager. You see him most days at work. It's calmer."), "Dev is your manager. You see him most days at work.")
        XCTAssertEqual(PersonSummary.opening(of: "No full stop"), "No full stop")
    }

    func testComparingHundredsOfPeopleIsQuick() {
        let people = (0..<400).map { person("Name\($0) \(["Lee", "Kim", "Shah"][$0 % 3])") }
        let start = Date()
        _ = LikelyDoubles.find(in: people)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}
