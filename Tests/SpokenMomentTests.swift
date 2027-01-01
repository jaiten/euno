import AVFoundation
import XCTest
@testable import Afterword

@MainActor
final class SpokenMomentTests: XCTestCase {
    private func find(_ names: [String], roles: [String] = [], _ segments: [(Double, String)], duration: Double = 60) -> SpokenMoment? {
        SpokenMoment.find(.init(names: names, roles: roles), in: segments.map { .init(start: $0.0, text: $0.1) }, duration: duration)
    }

    func testPlaysTheWordsAroundTheNameNotTheWholeSentence() throws {
        let run = (0..<60).map { "word\($0)" }.joined(separator: " ") + " and then Maya called me about the trip " + (60..<80).map { "word\($0)" }.joined(separator: " ")
        let moment = try XCTUnwrap(find(["Maya"], [(0, "Hi."), (10, run)], duration: 60))
        XCTAssertTrue(moment.quote.contains("Maya called me"))
        XCTAssertLessThan(moment.quote.split(separator: " ").count, 24)
        let clip = moment.clip()
        // 60 of 88 words in, so about two thirds through the phrase rather than at its start.
        XCTAssertGreaterThan(clip.start, 30); XCTAssertLessThan(clip.end, 60); XCTAssertLessThan(clip.end - clip.start, 20)
    }

    func testPausesInsideAPhraseAreAllowedFor() {
        // Ten seconds of phrase, silent from 2 to 8: halfway through the words is 2 seconds of talking in.
        let place = SpokenMoment.Place(start: 0, end: 10, share: 0.75)
        XCTAssertEqual(place.time(), 7.5, accuracy: 0.01)
        XCTAssertEqual(place.time(quiet: [2...8]), 9, accuracy: 0.01)
        XCTAssertEqual(SpokenMoment.Place(start: 0, end: 10, share: 0.25).time(quiet: [2...8]), 1, accuracy: 0.01)
    }

    func testFindsNamesSpelledAnotherWayAndRoles() {
        XCTAssertEqual(find(["Kaitlyn"], [(0, "So I saw Caitlin at the gym today.")])?.heard, "Caitlin")
        XCTAssertNil(find(["Mark"], [(0, "I went to the Market and saw Mary.")]))
        XCTAssertEqual(find(["Linda"], roles: ["my mom"], [(0, "I rang my mom last night and we talked.")])?.heard, "my mom")
        XCTAssertNil(find(["Theo"], [(0, "He said he would be late.")]))
        XCTAssertNil(find(["Theo"], []))
        XCTAssertTrue(find(["Maya"], [(0, "Maya."), (1, "She was so happy about the new place.")])!.quote.contains("happy"), "a name alone isn't context")
    }

    func testFindsAQuoteWhateverThePunctuation() {
        let segments = [TranscriptSegment(start: 0, text: "Okay. I don’t want to go"), TranscriptSegment(start: 5, text: "back there, ever again.")]
        XCTAssertEqual(SpokenMoment.find(quote: "I don't want to go back there ever again", in: segments, duration: 9)?.quote, "I don’t want to go back there, ever again.")
        XCTAssertNil(SpokenMoment.find(quote: "I loved it there", in: segments, duration: 9))
    }

    func testWordsAreGroupedIntoShortTimedPhrases() {
        let words = (0..<25).map { (text: ($0 == 0 ? "" : " ") + "w\($0)", start: Double?(Double($0))) } + [(text: "n't.", start: 25), (text: " Next", start: 26)]
        let phrases = TranscriptSegment.phrases(words)
        XCTAssertEqual(phrases.map(\.start), [0, 10, 20, 26])
        XCTAssertEqual(phrases.map(\.text).joined(separator: " "), words.map(\.text).joined())
    }

    func testSoftSpeechIsNotSilence() {
        // Loud talk, a real pause, then someone speaking quietly for 40 seconds with one pause of their own.
        func part(_ level: Float, _ seconds: Double) -> [Float] { Array(repeating: level, count: Int(seconds / Silences.frame)) }
        let levels = part(-18, 40) + part(-65, 2) + part(-18, 18) + part(-46, 20) + part(-66, 3) + part(-46, 17) + part(-66, 2)
        let found = Silences.spans(levels)
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found[0].lowerBound, 40.2, accuracy: 0.1); XCTAssertEqual(found[0].upperBound, 41.85, accuracy: 0.1)
        XCTAssertFalse(found.contains { $0.contains(70) }, "quiet talking is still talking")
        XCTAssertEqual(Silences.spans(part(-60, 30)), [], "nothing to compare with")
    }

    func testSilencesAreReadFromAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000 * 9)!
            buffer.frameLength = buffer.frameCapacity
            for i in 0..<Int(buffer.frameLength) {
                let t = Double(i) / 16_000
                buffer.floatChannelData![0][i] = (3..<6).contains(t) ? 0 : Float(sin(t * 1_400)) * 0.2
            }
            try file.write(from: buffer)
        }
        let all = Silences.find(in: url)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].lowerBound, 3.2, accuracy: 0.1); XCTAssertEqual(all[0].upperBound, 5.85, accuracy: 0.1)
        XCTAssertEqual(Silences.find(in: url, from: 2, to: 8).first?.lowerBound ?? 0, 3.2, accuracy: 0.1)
    }
}

@MainActor
final class PeopleNamesTests: XCTestCase {
    private var root: URL!
    override func setUp() async throws { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func note(_ words: String, _ people: [String]) -> VoiceNote {
        var note = VoiceNote(title: "t", filename: "a.m4a", digest: words, recordedAt: Date(), duration: 30, status: .ready, segments: [.init(start: 0, text: words)])
        note.insight = NoteInsight(summary: "s", suggestedMood: .calm, feelings: [], observation: "", question: "", needsSupport: false, source: .cloudAI)
        note.insight?.people = people.map { .init(name: $0) }
        return note
    }
    private func library(_ notes: [VoiceNote]) -> LibraryStore {
        let library = LibraryStore(root: root, inboxes: [], autoProcess: false); library.notes = notes; return library
    }

    func testWishingForAGirlfriendIsNotHavingOne() {
        for words in ["I really want a girlfriend.", "I need to get a girlfriend this year", "I want her to be my girlfriend", "my future girlfriend will love this", "He and his girlfriend came over", "my friend's girlfriend was there"] {
            XCTAssertFalse(PersonMention.isMeant("Girlfriend", in: words), words)
        }
        for words in ["My girlfriend came over", "I called my ex girlfriend", "she is my girlfriend now", "my lovely girlfriend made dinner", "me and my gf went out"] {
            XCTAssertTrue(PersonMention.isMeant("Girlfriend", in: words), words)
        }
        XCTAssertTrue(PersonMention.isMeant("Maya", in: "I want a girlfriend")); XCTAssertTrue(PersonMention.isMeant("Mom", in: "Mom called"))
        XCTAssertFalse(PersonMention.isMeant("Kids", in: "when I have kids")); XCTAssertTrue(PersonMention.isMeant("Kids", in: "I picked up my kids"))
        let people = library([note("I want a girlfriend", ["Girlfriend"]), note("My girlfriend rang", ["Girlfriend"])]).people
        XCTAssertEqual(people.map(\.notes.count), [1])
    }

    func testRenamingKeepsTheOldName() {
        let library = library([note("Dev was late", ["Dev"])])
        library.renamePerson("dev", to: "Devan"); library.renamePerson("dev", to: "Devon")
        XCTAssertEqual(library.people.map(\.name), ["Devon"])
        XCTAssertEqual(library.people[0].otherNames, ["dev", "devan"])
        // A later note that uses either name is about the same person.
        library.notes += [note("Devon rang", ["Devon"]), note("Devan rang", ["Devan"])]
        XCTAssertEqual(library.people.map(\.notes.count), [3])
        library.renamePerson("dev", to: "Dev")
        XCTAssertEqual(library.people[0].name, "Dev"); XCTAssertEqual(library.people[0].otherNames, ["devan", "devon"])
        library.splitName("devan")
        XCTAssertEqual(library.people.map(\.name).sorted(), ["Dev", "Devan"])
    }

    func testMergingKeepsANameYouChose() {
        let library = library([note("Dev was late", ["Dev"]), note("Priya too", ["Priya"])])
        library.renamePerson("dev", to: "Devan"); library.mergePeople(["dev"], into: "priya")
        XCTAssertEqual(library.people.map(\.name), ["Priya"]); XCTAssertEqual(library.people[0].otherNames, ["dev", "devan"])
    }

    func testRenamingToSomeoneTakesTheirName() {
        let library = library([note("Dev was late", ["Dev"]), note("Priya too", ["Priya"])])
        library.renamePerson("dev", to: "Ti"); library.renamePerson("dev", to: "priya")
        XCTAssertEqual(library.people.map(\.name), ["Priya"])
    }

    func testNamesFillInOnceThreeAreLeft() {
        let library = library([note("x", ["Maya", "Mark", "Mary", "Mateo"]), note("y", ["Sam Maddox"])])
        XCTAssertEqual(library.peopleStarting("M", besides: []).count, 0, "five could still be meant")
        XCTAssertEqual(Set(library.peopleStarting("mar", besides: []).map(\.name)), ["Mark", "Mary"])
        XCTAssertEqual(library.peopleStarting("mar", besides: ["mary"]).map(\.name), ["Mark"])
        XCTAssertEqual(library.person(called: "maya ", besides: ["mark"])?.name, "Maya"); XCTAssertNil(library.person(called: "Maya", besides: ["maya"]))
        XCTAssertEqual(library.peopleStarting("", besides: []).count, 0)
    }

    func testHiddenPatternsStayOnTheirPage() {
        func pattern(_ title: String) -> Pattern { Pattern(title: title, detail: "d") }
        var book = PatternBook(); book.items = [pattern("A"), pattern("B"), pattern("C")]
        book.hide(book.items[0], true)
        XCTAssertEqual(book.open.map(\.title), ["B", "C"]); XCTAssertEqual(book.away.map(\.title), ["A"])
        book.dismissed = ["D"]
        book.replace(with: [pattern("E"), pattern("D")])
        XCTAssertEqual(book.open.map(\.title), ["E"]); XCTAssertEqual(book.away.map(\.title), ["A"])
        book.hide(book.away[0], false)
        XCTAssertEqual(book.open.map(\.title), ["E", "A"])
        XCTAssertNotNil(try? JSONDecoder().decode(PatternBook.self, from: Data(#"{"items":[],"dismissed":[],"fingerprint":"","generatedAt":0}"#.utf8)))
    }
}
