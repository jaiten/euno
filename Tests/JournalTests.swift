import XCTest
@testable import Euno

/// Journal tests. Every transcript here is invented; no real recordings or real people.
final class JournalTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2 // weeks start Monday
        return c
    }()
    /// "Now" for every test: Friday 2026-03-20, noon UTC.
    lazy var now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 20, hour: 12))!

    func makeStore() throws -> JournalStore {
        try JournalStore(path: ":memory:", calendar: calendar, now: { [now] in now })
    }

    func day(_ key: String, hour: Int = 9) -> Date {
        calendar.date(byAdding: .hour, value: hour, to: DayKey.date(key, calendar: calendar)!)!
    }

    @discardableResult
    func add(_ store: JournalStore, _ day: String, _ sentences: [String], title: String? = nil, mood: Int? = nil,
             note: String? = nil, wpm: Double? = nil) throws -> JournalEntry {
        var start = 0.0
        let segments = sentences.enumerated().map { index, text -> JournalSegment in
            defer { start += 5 }
            return JournalSegment(index: index, start: start, end: start + 4, text: text, wordsPerMinute: wpm,
                                  speakingShare: 0.8, pauseBefore: index == 0 ? nil : 1, loudnessLufs: -20, pitchMedianHz: 180)
        }
        let entry = try store.upsertEntry(id: UUID(), title: title ?? "Note \(day)", recordedAt: self.day(day),
                                          duration: start, segments: segments)
        if let mood { try store.addCheckIn(score: mood, note: note, entryID: entry.id, at: self.day(day, hour: 10)) }
        return entry
    }

    // MARK: Schema and entries

    func testSchemaCreatesTablesAndVersion() throws {
        let store = try makeStore()
        XCTAssertEqual(try store.db.scalarInt("PRAGMA user_version"), JournalStore.schemaVersion)
        let tables = Set(try store.db.query("SELECT name FROM sqlite_master WHERE type IN ('table')").compactMap { $0.string("name") })
        for table in ["entries", "segments", "people", "person_aliases", "topics", "mood_checkins", "commitments", "corrections",
                      "segments_fts", "entries_fts"] {
            XCTAssertTrue(tables.contains(table), table)
        }
        XCTAssertEqual(try store.db.scalarInt("PRAGMA secure_delete"), 1)
        XCTAssertEqual(try store.db.scalarInt("PRAGMA foreign_keys"), 1)
    }

    func testUpsertKeepsDayAndReplacesSegmentsWhenTextChanges() throws {
        let store = try makeStore()
        let entry = try add(store, "2026-03-02", ["Went for a run by the river.", "Felt calm after."])
        XCTAssertEqual(entry.day, "2026-03-02")
        XCTAssertEqual(entry.transcript, "Went for a run by the river. Felt calm after.")
        try store.saveExtraction(EntryExtraction(summary: "You ran.", topics: ["running"]), for: entry.id, model: "test")
        XCTAssertEqual(try store.entry(entry.id)?.extractionStatus, .done)

        // Same text: extraction is kept.
        try store.upsertEntry(id: entry.id, title: "Run", recordedAt: day("2026-03-02"), duration: 10,
                              segments: try store.segments(entry.id))
        XCTAssertEqual(try store.entry(entry.id)?.extractionStatus, .done)
        // New text: segments replaced, extraction cleared.
        try store.upsertEntry(id: entry.id, title: "Run", recordedAt: day("2026-03-02"), duration: 10,
                              segments: [JournalSegment(index: 0, start: 0, end: 3, text: "Short walk instead.")])
        XCTAssertEqual(try store.segments(entry.id).map(\.text), ["Short walk instead."])
        XCTAssertEqual(try store.entry(entry.id)?.extractionStatus, .pending)
        XCTAssertNil(try store.entry(entry.id)?.summary)
    }

    func testDeleteCascadesAndRemovesOrphans() throws {
        let store = try makeStore()
        let entry = try add(store, "2026-03-03", ["Lunch with Priya at the noodle place."], mood: 4)
        try store.saveExtraction(EntryExtraction(topics: ["food"], people: [.init(name: "Priya", relationship: "friend", mentions: 1, quote: nil)],
                                                 commitments: [.init(text: "Call Priya", dueOn: nil, quote: nil)]), for: entry.id, model: "t")
        XCTAssertEqual(try store.people().count, 1)
        try store.deleteEntry(entry.id)
        XCTAssertNil(try store.entry(entry.id))
        XCTAssertTrue(try store.people().isEmpty)
        XCTAssertTrue(try store.topics().isEmpty)
        XCTAssertTrue(try store.checkIns().isEmpty)
        XCTAssertTrue(try store.commitments().isEmpty)
        XCTAssertTrue(try store.search(SearchQuery(text: "noodle")).isEmpty)
    }

    func testDeleteEverythingEmptiesDatabase() throws {
        let store = try makeStore()
        try add(store, "2026-03-03", ["A test entry about gardening."], mood: 3)
        _ = try store.applyCorrection(kind: .word, wrong: "gardening", right: "gardens")
        try store.deleteEverything()
        XCTAssertTrue(try store.entries().isEmpty)
        XCTAssertTrue(try store.checkIns().isEmpty)
        XCTAssertTrue(try store.corrections(includeUndone: true).isEmpty)
        XCTAssertTrue(try store.search(SearchQuery(text: "garden")).isEmpty)
    }

    func testCheckInsValidateScore() throws {
        let store = try makeStore()
        XCTAssertThrowsError(try store.addCheckIn(score: 0))
        XCTAssertThrowsError(try store.addCheckIn(score: 6))
        let checkIn = try store.addCheckIn(score: 4, note: "  good day  ")
        XCTAssertEqual(checkIn.note, "good day")
        XCTAssertEqual(checkIn.day, "2026-03-20")
        try store.updateCheckIn(checkIn.id, score: 2, note: nil)
        XCTAssertEqual(try store.checkIns().first?.score, 2)
    }

    func testSafetyFlagOnEntry() throws {
        let store = try makeStore()
        let flagged = try add(store, "2026-03-04", ["Some days I feel like I want to die."])
        let plain = try add(store, "2026-03-04", ["Dinner was good."])
        XCTAssertTrue(try store.entry(flagged.id)!.safetyFlag)
        XCTAssertFalse(try store.entry(plain.id)!.safetyFlag)
        XCTAssertEqual(SafetyScreen.matches(in: "I’ve been thinking I'd be better off dead"), ["better off dead"])
    }

    // MARK: Extraction

    func testExtractionKeepsOnlyWhatTheTranscriptSupports() async throws {
        let transcript = "Had coffee with Maya today. I'm really proud of the talk I gave. I'll send her the slides tomorrow."
        let answer = """
        Here you go:
        ```json
        {"summary": "You talked about your talk.", "topics": ["Work", "work", "public speaking"],
         "people": [{"name": "Maya", "relationship": "Colleague", "quote": "coffee with Maya"},
                    {"name": "Bob", "relationship": null, "quote": "Bob was there"}],
         "events": [{"description": "Gave a talk", "date": "2026-03-20", "quote": "the talk I gave"},
                    {"description": "Made up", "date": null, "quote": "this never happened"}],
         "emotions": [{"emotion": "Proud", "intensity": 9, "quote": "I’m really proud of the talk I gave"},
                      {"emotion": "angry", "intensity": 3, "quote": "furious at everyone"}],
         "commitments": [{"text": "Send Maya the slides", "due": "2026-02-30", "quote": "I'll send her the slides tomorrow"}]}
        ```
        """
        let model = FakeLanguageModel([answer])
        let result = try await EntryExtractor.extract(transcript: transcript, day: "2026-03-20", knownPeople: ["maya"], model: model)
        XCTAssertEqual(result.topics, ["work", "public speaking"])
        XCTAssertEqual(result.people.map(\.name), ["maya"]) // known spelling wins; Bob is not in the text
        XCTAssertEqual(result.people.first?.relationship, "colleague")
        XCTAssertEqual(result.events.map(\.description), ["Gave a talk"])
        XCTAssertEqual(result.emotions.map(\.emotion), ["proud"])
        XCTAssertEqual(result.emotions.first?.intensity, 5) // clamped
        XCTAssertEqual(result.commitments.count, 1)
        XCTAssertNil(result.commitments.first?.dueOn) // not a real date
        XCTAssertTrue(model.prompts.first?.contains("Known people: maya") ?? false)
    }

    func testExtractionRejectsUnreadableAnswer() async {
        let model = FakeLanguageModel(["sorry, no JSON here"])
        do {
            _ = try await EntryExtractor.extract(transcript: "Hello there.", day: "2026-03-20", knownPeople: [], model: model)
            XCTFail("expected an error")
        } catch {}
    }

    func testLongTranscriptsAreChunked() async throws {
        let sentence = "I walked the dog with Sam near the lake. "
        let transcript = String(repeating: sentence, count: 30)
        let chunk = #"{"summary":"Walk.","topics":["dog walks"],"people":[{"name":"Sam","relationship":null,"quote":"with Sam"}],"events":[],"emotions":[],"commitments":[]}"#
        let model = FakeLanguageModel(Array(repeating: chunk, count: 10))
        model.maxInputWords = 100
        let result = try await EntryExtractor.extract(transcript: transcript, day: "2026-03-20", knownPeople: [], model: model)
        XCTAssertGreaterThan(model.prompts.count, 1)
        XCTAssertEqual(result.topics, ["dog walks"])
        XCTAssertEqual(result.people.map(\.name), ["Sam"])
        XCTAssertEqual(result.people.first?.mentions, 30)
    }

    func testBasicExtractorFindsCommitmentsEmotionsAndPeople() async throws {
        let transcript = """
        Today I met Jordan for climbing. I was so happy afterwards. I'm not sad about work anymore. \
        I'm going to book another climbing session on Friday. Climbing really helps.
        """
        let result = try await EntryExtractor.extract(transcript: transcript, day: "2026-03-20", knownPeople: ["Alex"], model: nil)
        XCTAssertEqual(result.people.map(\.name), ["Jordan"])
        XCTAssertEqual(result.emotions.map(\.emotion), ["happy"]) // "not sad" is skipped
        XCTAssertEqual(result.emotions.first?.intensity, 4)
        XCTAssertEqual(result.commitments.map(\.text), ["I'm going to book another climbing session on Friday."])
        XCTAssertTrue(result.topics.contains("climbing"))
    }

    func testSaveExtractionLinksPeopleThroughAliases() throws {
        let store = try makeStore()
        let first = try add(store, "2026-03-05", ["Talked to Jon about the move."])
        let record = try store.applyCorrection(kind: .name, wrong: "Jon", right: "John", remember: true)
        XCTAssertEqual(record.replacements, 1)
        let second = try add(store, "2026-03-06", ["Jon helped carry boxes."])
        XCTAssertEqual(try store.entry(second.id)?.transcript, "John helped carry boxes.") // auto-corrected on the way in
        try store.saveExtraction(EntryExtraction(people: [.init(name: "jon", relationship: "brother", mentions: 1, quote: nil)]),
                                 for: first.id, model: "t")
        XCTAssertEqual(try store.people().map(\.name), ["John"])
        XCTAssertEqual(try store.people().first?.relationship, "brother")
    }

    // MARK: Corrections

    func testNameCorrectionJustThisNoteThenEverywhereAndUndo() throws {
        let store = try makeStore()
        let a = try add(store, "2026-03-01", ["Dinner with Kathryn. Kathryn made soup."])
        let b = try add(store, "2026-03-02", ["Kathryn called."])
        for entry in [a, b] {
            try store.saveExtraction(EntryExtraction(summary: "You saw Kathryn.", people: [.init(name: "Kathryn", relationship: nil, mentions: 1, quote: nil)]),
                                     for: entry.id, model: "t")
        }
        XCTAssertEqual(try store.previewCorrection(wrong: "Kathryn"), CorrectionPreview(entries: 2, occurrences: 3))

        let local = try store.applyCorrection(kind: .name, wrong: "Kathryn", right: "Katherine", scope: a.id, remember: false)
        XCTAssertEqual(local.replacements, 2) // transcript occurrences, as in the preview
        XCTAssertEqual(try store.entry(a.id)?.transcript, "Dinner with Katherine. Katherine made soup.")
        XCTAssertEqual(try store.entry(a.id)?.summary, "You saw Katherine.")
        XCTAssertEqual(try store.entry(b.id)?.transcript, "Kathryn called.")
        XCTAssertEqual(Set(try store.people().map(\.name)), ["Kathryn", "Katherine"])

        let everywhere = try store.applyCorrection(kind: .name, wrong: "Kathryn", right: "Katherine", remember: true)
        XCTAssertEqual(try store.entry(b.id)?.transcript, "Katherine called.")
        XCTAssertEqual(try store.people().map(\.name), ["Katherine"])
        XCTAssertEqual(try store.person(named: "kathryn")?.name, "Katherine") // alias remembered
        XCTAssertEqual(try store.autoCorrect("kathryn said hi"), "Katherine said hi") // names use the spelling as typed

        try store.undoCorrection(everywhere.id)
        XCTAssertEqual(try store.entry(b.id)?.transcript, "Kathryn called.")
        XCTAssertNil(try store.person(named: "Kathryn").flatMap { $0.name == "Katherine" ? $0 : nil })
        XCTAssertEqual(try store.autoCorrect("Kathryn said hi"), "Kathryn said hi")
        XCTAssertEqual(try store.corrections().map(\.id), [local.id])
        _ = try store.applyCorrection(kind: .word, wrong: "soop", right: "soup", remember: true)
        XCTAssertEqual(try store.autoCorrect("hot soop"), "hot soup")
        let remembered = try XCTUnwrap(try store.corrections().first)
        try store.forgetCorrection(remembered.id)
        XCTAssertEqual(try store.autoCorrect("hot soop"), "hot soop")
    }

    func testWordCorrectionIsWholeWordAndKeepsCase() throws {
        let store = try makeStore()
        let entry = try add(store, "2026-03-01", ["The cue was long. Cuen is not a word. CUE again."])
        _ = try store.applyCorrection(kind: .word, wrong: "cue", right: "queue")
        XCTAssertEqual(try store.entry(entry.id)?.transcript, "The queue was long. Cuen is not a word. QUEUE again.")
        XCTAssertEqual(try store.search(SearchQuery(text: "queue")).count, 1)
        XCTAssertEqual(TextCorrection.replace(in: "new york is new", wrong: "new york", right: "New York", preserveCase: false).text, "New York is new")
    }

    func testNameMatcherSuggestsLikelySpellings() {
        let people = [Person(id: 1, name: "Katherine", mentions: 12), Person(id: 2, name: "Kathryn", mentions: 1),
                      Person(id: 3, name: "Marcus", mentions: 5)]
        XCTAssertEqual(NameMatcher.suggestion(for: people[1], among: people)?.name, "Katherine")
        XCTAssertNil(NameMatcher.suggestion(for: people[0], among: people))
        XCTAssertNil(NameMatcher.suggestion(for: people[2], among: people))
        XCTAssertEqual(NameMatcher.candidates(for: "Markus", among: people).first?.name, "Marcus")
        XCTAssertEqual(NameMatcher.soundex("Robert"), NameMatcher.soundex("Rupert"))
    }

    // MARK: Insights

    /// Four weeks of invented entries: climbing and Sam in the good week, deadlines in the hard one.
    func seedMonth(_ store: JournalStore) async throws {
        let plan: [(String, [String], Int, String?)] = [
            ("2026-02-23", ["Deadline stress again. I feel tired."], 2, nil),
            ("2026-02-25", ["Worked late on the deadline. I'm stressed."], 2, "long day"),
            ("2026-03-02", ["Went climbing with Sam. I was so happy at the top."], 5, "best day in ages"),
            ("2026-03-04", ["Climbing again with Sam, feeling proud of the new route."], 5, nil),
            ("2026-03-06", ["Quiet evening, read a book."], 4, nil),
            ("2026-03-10", ["Normal day at work, nothing special."], 3, nil),
            ("2026-03-12", ["Groceries and laundry. I'll call Mum on Sunday."], 3, nil),
            ("2026-03-17", ["Deadline moved again, a bit annoyed."], 3, nil),
        ]
        for (day, sentences, mood, note) in plan {
            let entry = try add(store, day, sentences, mood: mood, note: note, wpm: mood >= 4 ? 170 : 130)
            let extraction = try await EntryExtractor.extract(transcript: entry.transcript, day: day, knownPeople: ["Sam"], model: nil)
            try store.saveExtraction(extraction, for: entry.id, model: "basic")
        }
    }

    func testMoodSeriesUsesCheckInsAndKeepsGaps() async throws {
        let store = try makeStore()
        try await seedMonth(store)
        let weeks = try store.moodSeries(by: .week)
        XCTAssertEqual(weeks.map { $0.range.from }, ["2026-02-23", "2026-03-02", "2026-03-09", "2026-03-16"])
        XCTAssertEqual(weeks.map(\.average), [2, 14.0 / 3.0, 3, 3])
        XCTAssertEqual(weeks[1].count, 3)

        let days = try store.moodSeries(in: DayRange(from: "2026-03-01", to: "2026-03-07"), by: .day)
        XCTAssertEqual(days.count, 7)
        XCTAssertNil(days[0].average) // 03-01: no check-in, a gap
        XCTAssertEqual(days[1].average, 5)

        let months = try store.moodSeries(by: .month)
        XCTAssertEqual(months.map { $0.range.label }, ["2026-02-01 to 2026-02-28", "2026-03-01 to 2026-03-31"])
    }

    func testHappiestPeriodExplainsWhy() async throws {
        let store = try makeStore()
        try await seedMonth(store)
        let best = try XCTUnwrap(try store.happiestPeriods(by: .week).first)
        XCTAssertEqual(best.range, DayRange(from: "2026-03-02", to: "2026-03-08"))
        XCTAssertEqual(best.checkIns, 3)
        XCTAssertGreaterThan(best.average, best.baseline)
        XCTAssertEqual(best.people.map(\.name), ["Sam"])
        XCTAssertTrue(best.topics.map(\.name).contains("climbing"))
        XCTAssertTrue(best.quotes.contains { $0.text.contains("so happy at the top") && $0.day == "2026-03-02" })
        XCTAssertTrue(best.quotes.contains { $0.text == "best day in ages" }, "\(best.quotes)")
        XCTAssertEqual(best.voice?.wordsPerMinute, 170)
        XCTAssertEqual(try store.happiestPeriods(by: .week).count, 1) // only one week beats the usual
    }

    func testTimelineAndOnThisDay() throws {
        let store = try makeStore()
        try add(store, "2025-03-20", ["A year ago I started the garden."])
        try add(store, "2026-03-19", ["Yesterday's note."], mood: 4)
        try store.addCheckIn(score: 3, at: day("2026-03-18"))
        let timeline = try store.timeline()
        XCTAssertEqual(timeline.map(\.day), ["2026-03-19", "2026-03-18", "2025-03-20"])
        XCTAssertEqual(timeline[0].averageMood, 4)
        XCTAssertTrue(timeline[1].entries.isEmpty)
        XCTAssertEqual(try store.onThisDay().map(\.day), ["2025-03-20"])
    }

    func testSearchWithRangeFiltersAndSnippets() async throws {
        let store = try makeStore()
        try await seedMonth(store)
        let hits = try store.search(SearchQuery(text: "climb"))
        XCTAssertEqual(Set(hits.map(\.entry.day)), ["2026-03-02", "2026-03-04"])
        XCTAssertTrue(hits.allSatisfy { $0.snippet.contains("«") && $0.segmentStart == 0 })

        XCTAssertEqual(try store.search(SearchQuery(text: "deadline", range: DayRange(from: "2026-03-01", to: nil))).map(\.entry.day),
                       ["2026-03-17"])
        XCTAssertEqual(try store.search(SearchQuery(text: "deadline", mood: 1...2)).count, 2)
        let sam = try XCTUnwrap(try store.person(named: "Sam"))
        XCTAssertEqual(try store.search(SearchQuery(personIDs: [sam.id])).count, 2)
        XCTAssertEqual(try store.search(SearchQuery(topics: ["climbing"], mood: 5...5)).count, 2, "\((try? store.topics()) ?? [])")
        XCTAssertEqual(try store.search(SearchQuery(range: DayRange(from: "2026-03-10", to: "2026-03-12"))).count, 2)
        XCTAssertTrue(try store.search(SearchQuery(text: "\"unbalanced * quote OR")).isEmpty) // no FTS syntax errors
    }

    func testDateRangeParser() {
        func parse(_ text: String) -> DayRange? { DateRangeParser.parse(text, now: now, calendar: calendar)?.range }
        XCTAssertEqual(parse("how was today"), DayRange(from: "2026-03-20", to: "2026-03-20"))
        XCTAssertEqual(parse("yesterday"), DayRange(from: "2026-03-19", to: "2026-03-19"))
        XCTAssertEqual(parse("this week"), DayRange(from: "2026-03-16", to: "2026-03-20"))
        XCTAssertEqual(parse("last week"), DayRange(from: "2026-03-09", to: "2026-03-15"))
        XCTAssertEqual(parse("last month"), DayRange(from: "2026-02-01", to: "2026-02-28"))
        XCTAssertEqual(parse("this year"), DayRange(from: "2026-01-01", to: "2026-03-20"))
        XCTAssertEqual(parse("in the past 7 days"), DayRange(from: "2026-03-14", to: "2026-03-20"))
        XCTAssertEqual(parse("last two weeks"), DayRange(from: "2026-03-07", to: "2026-03-20"))
        XCTAssertEqual(parse("what happened in March"), DayRange(from: "2026-03-01", to: "2026-03-31"))
        XCTAssertEqual(parse("in May"), DayRange(from: "2025-05-01", to: "2025-05-31")) // most recent May
        XCTAssertEqual(parse("december 2024"), DayRange(from: "2024-12-01", to: "2024-12-31"))
        XCTAssertEqual(parse("2025"), DayRange(from: "2025-01-01", to: "2025-12-31"))
        XCTAssertEqual(parse("2025-07"), DayRange(from: "2025-07-01", to: "2025-07-31"))
        XCTAssertEqual(parse("on 2026-01-05"), DayRange(from: "2026-01-05", to: "2026-01-05"))
        XCTAssertEqual(parse("2026-01-05 to 2026-02-10"), DayRange(from: "2026-01-05", to: "2026-02-10"))
        XCTAssertEqual(parse("from January to February"), DayRange(from: "2026-01-01", to: "2026-02-28"))
        XCTAssertEqual(parse("since February"), DayRange(from: "2026-02-01", to: "2026-03-20"))
        XCTAssertNil(parse("what makes me happy"))
        XCTAssertEqual(DateRangeParser.parse("when was I happiest last month?", now: now, calendar: calendar)?.remainder,
                       "when was I happiest ?")
    }

    // MARK: Assistant

    func testAssistantKeepsOnlyVerifiedCitations() async throws {
        let store = try makeStore()
        try await seedMonth(store)
        let reply = """
        {"answer": "Your happiest days were 2026-03-02 and 2026-03-04, when you went climbing with Sam. On 2026-01-01 too.",
         "citations": [{"excerpt_id": "E1", "quote": "PLACEHOLDER"},
                       {"excerpt_id": "E99", "quote": "anything"},
                       {"excerpt_id": "E1", "quote": "words that are not there"}]}
        """
        // Find which excerpt id the climbing entry gets, then script the model with a real quote from it.
        let assistant = ReflectionAssistant(store: store, model: nil)
        let context = try assistant.gather(question: "when was I happiest", range: .all)
        let climbing = try XCTUnwrap(context.excerpts.first { $0.text.contains("so happy at the top") })
        let model = FakeLanguageModel([reply.replacingOccurrences(of: "\"E1\", \"quote\": \"PLACEHOLDER\"",
                                                                  with: "\"\(climbing.id)\", \"quote\": \"I was so happy at the top\"")])
        let answer = await ReflectionAssistant(store: store, model: model).ask("When was I happiest?")
        XCTAssertFalse(answer.showSupport)
        XCTAssertEqual(answer.model, "Fake model")
        XCTAssertEqual(answer.citations.map(\.quote), ["I was so happy at the top"])
        XCTAssertEqual(answer.citations.first?.excerpt.day, "2026-03-02")
        XCTAssertEqual(answer.droppedCitations, 2)
        XCTAssertEqual(answer.unverifiedDates, ["2026-01-01"])
        XCTAssertTrue(model.prompts.first?.contains("[\(climbing.id)] 2026-03-02") ?? false)
    }

    func testAssistantOfflineAnswerCitesDates() async throws {
        let store = try makeStore()
        try await seedMonth(store)
        let answer = await ReflectionAssistant(store: store, model: nil).ask("What did I say about deadlines last month?")
        XCTAssertNil(answer.model)
        XCTAssertEqual(answer.range, DayRange(from: "2026-02-01", to: "2026-02-28"))
        XCTAssertTrue(answer.text.contains("2 entries"), answer.text)
        XCTAssertEqual(Set(answer.citations.map(\.excerpt.day)), ["2026-02-23", "2026-02-25"])
        XCTAssertTrue(answer.citations.allSatisfy { QuoteMatcher.contains($0.excerpt.text, $0.quote) })
    }

    func testAssistantShowsSupportFirstForSelfHarm() async throws {
        let store = try makeStore()
        let model = FakeLanguageModel([])
        let answer = await ReflectionAssistant(store: store, model: model).ask("I keep thinking about hurting myself")
        XCTAssertTrue(answer.showSupport)
        XCTAssertTrue(model.prompts.isEmpty) // nothing is sent to a model
    }

    func testAssistantFallsBackWhenModelFails() async throws {
        let store = try makeStore()
        try await seedMonth(store)
        let answer = await ReflectionAssistant(store: store, model: FakeLanguageModel(["not json"])).ask("climbing")
        XCTAssertNil(answer.model)
        XCTAssertFalse(answer.citations.isEmpty)
    }

    // MARK: Claude request shape

    func testClaudeRequestAndResponseHandling() throws {
        let request = try ClaudeLanguageModel.request(endpoint: URL(string: "https://example.invalid/v1/messages")!, apiKey: "test-key",
                                                      model: ClaudeLanguageModel.defaultModel, system: "sys", prompt: "hi",
                                                      schema: ReflectionAssistant.schema)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "test-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        XCTAssertNil(body["thinking"])
        XCTAssertEqual(((body["output_config"] as? [String: Any])?["format"] as? [String: Any])?["type"] as? String, "json_schema")

        let ok = #"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\"a\":1}"}]}"#
        XCTAssertEqual(try ClaudeLanguageModel.text(from: Data(ok.utf8), status: 200), #"{"a":1}"#)
        XCTAssertThrowsError(try ClaudeLanguageModel.text(from: Data(#"{"stop_reason":"refusal","content":[]}"#.utf8), status: 200))
        XCTAssertThrowsError(try ClaudeLanguageModel.text(from: Data(#"{"error":{"message":"bad key"}}"#.utf8), status: 401)) { error in
            XCTAssertTrue(error.localizedDescription.contains("bad key"))
        }
    }
}
