import XCTest
@testable import Afterword

@MainActor
final class ChatTests: XCTestCase {
    private var root: URL!
    private let cloud = CloudAI.Configuration(provider: .custom, baseURL: URL(string: "https://ai.test/v1")!, model: "m", apiKey: nil)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        MockURLProtocol.reset(); AIAllowance.clear()
    }
    override func tearDown() async throws { MockURLProtocol.reset(); try? FileManager.default.removeItem(at: root) }

    private func note(_ title: String, _ words: String, daysAgo: Double) -> VoiceNote {
        VoiceNote(title: title, filename: "\(title).m4a", digest: title, recordedAt: Date().addingTimeInterval(-daysAgo * 86_400), duration: 9,
                  status: .ready, segments: [.init(start: 0, text: words)])
    }
    private func library(_ notes: [VoiceNote]) -> LibraryStore {
        let library = LibraryStore(root: root, inboxes: [], autoProcess: false)
        library.notes = notes
        library.companionCloud = .some(cloud); library.companionSession = MockURLProtocol.session()
        return library
    }
    nonisolated private static func events(_ pieces: [String]) -> Data {
        let lines = pieces.map { piece -> String in
            let json = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": piece]]]])
            return "data: " + String(data: json, encoding: .utf8)! + "\n\n"
        }
        return Data((lines.joined() + "data: [DONE]\n\n").utf8)
    }
    nonisolated private static let stream = ["Content-Type": "text/event-stream"]
    private func wait(_ store: ChatStore) async {
        for _ in 0..<400 where store.isAnswering(store.current) { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.isAnswering(store.current))
    }

    func testInstructionsAreSplitFromWords() {
        let reply = ChatReply("You were **torn** [2, 3].\n\n- One\n\n**NOTES:** 2, 3\nREMEMBER: Has a sister, Maya\nREMEMBER FOR NOW: Is job hunting\nTITLE: The new job")
        XCTAssertEqual(reply.text, "You were **torn**.\n\n- One")
        XCTAssertEqual(reply.notes, [2, 3])
        XCTAssertEqual(reply.remember, ["Has a sister, Maya"])
        XCTAssertEqual(reply.rememberForNow, ["Is job hunting"])
        XCTAssertEqual(reply.title, "The new job")
    }

    /// The model once saved an example out of its own instructions as a fact about the person.
    func testInstructionsHoldNothingThatCouldBeSavedAsAFact() {
        for learn in [true, false] {
            let lines = (ChatContext.instructions(canLearn: learn, needsTitle: true) + "\n" + ChatContext.lookUpRule).components(separatedBy: "\n")
            for line in lines where ["REMEMBER", "TITLE:", "LOOKUP:", "NOTES:", "READ ALL:", "SHOW NOTES:", "QUOTE:", "FOLLOW UP:"].contains(where: line.hasPrefix) {
                XCTAssertTrue(line.contains(": <") && line.hasSuffix(">"), line)
            }
        }
        XCTAssertEqual(ChatReply("Ok.\nTITLE: <A new start>").title, "A new start")
    }

    func testHalfWrittenInstructionsNeverShow() {
        let raw = "Fine.\nREMEMBER: Has a dog"
        for end in raw.indices { 
            let text = ChatReply(String(raw[...end]), finished: false).text
            XCTAssertTrue("Fine.".hasPrefix(text), text)
        }
        XCTAssertEqual(ChatReply("Fine.\nREMEMBER: Has a", finished: false).remember, [])
        XCTAssertEqual(ChatReply("Notes help. Remember: be kind", finished: true).text, "Notes help. Remember: be kind")
    }

    func testFindsTheNoteThatMattersAndAlwaysTheLatest() {
        var notes = (1...30).map { note("Day \($0)", "work was fine and I started early", daysAgo: Double($0)) }
        notes.append(note("Trip", "we booked flights to Lisbon to see Maya", daysAgo: 200))
        let context = ChatContext(library(notes))
        let found = context.relevant(to: ["when did I talk about work and lisbon"])
        XCTAssertEqual(context.notes[found[0]].title, "Trip")
        XCTAssertTrue(found.contains(context.notes.count - 1))
        // A month that has no notes doesn't hide the topic.
        let march = context.relevant(to: ["my trip to Lisbon is in \(Date().addingTimeInterval(-300 * 86_400).formatted(.dateTime.month(.wide)))"])
        XCTAssertEqual(context.notes[march[0]].title, "Trip")
        // Whole words only: "art" isn't in "started".
        XCTAssertEqual(Set(context.relevant(to: ["art"])), Set(context.notes.indices.suffix(3)))
    }

    func testALargeLibraryFitsTheServersLimit() {
        let long = String(repeating: "I talked about work and the launch again today. ", count: 200)
        let notes = (0..<900).map { note("A fairly long title for note number \($0)", long, daysAgo: Double($0)) }
        let library = library(notes)
        for i in 0..<80 { library.addMemory("Memory number \(i) " + String(repeating: "word ", count: 30)) }
        let messages = (0..<60).map { Chat.Message(role: $0 % 2 == 0 ? .you : .afterword, text: String(repeating: "work ", count: 400)) } + [.init(role: .you, text: "how is work")]
        let turns = ChatContext(library).turns(for: messages, lookedUp: ["launch"], needsTitle: true, canLookUp: true)
        XCTAssertLessThan(turns.reduce(0) { $0 + $1.content.count }, 80_000)
        XCTAssertLessThanOrEqual(turns.count, 40)
        XCTAssertEqual(turns[0].role, "system"); XCTAssertEqual(turns[1].role, "user")
        XCTAssertEqual(turns.last?.content, "how is work")
        XCTAssertTrue(turns[0].content.contains("Earlier notes, by month"))
    }

    func testAnswersRememberAndSurviveARelaunch() async {
        let library = library([note("Trip", "flights to Lisbon", daysAgo: 3)])
        MockURLProtocol.handler = { _, _ in (200, Self.stream, Self.events(["You booked ", "flights.\nNOTES: 1, 9\nREMEM", "BER: Has a sister, Maya\nTITLE: Lisbon trip"])) }
        let store = ChatStore(library: library)
        store.send("  What about Lisbon? ")
        await wait(store)
        let chat = store.chat(store.current)
        XCTAssertEqual(chat?.messages.map(\.text), ["What about Lisbon?", "You booked flights."])
        XCTAssertEqual(chat?.title, "Lisbon trip")
        XCTAssertEqual(chat?.messages.last?.notes, [library.notes[0].id])
        XCTAssertEqual(library.memories.map(\.text), ["Has a sister, Maya"])
        XCTAssertEqual(MockURLProtocol.sent.first?.body?["stream"] as? Bool, true)
        XCTAssertEqual(ChatStore(library: library).chats, store.chats)
        // Undo takes it out of memory again.
        if let message = chat?.messages.last, let saved = message.saved.first { store.unsave(saved.id, in: message.id, chat: chat!.id) }
        XCTAssertTrue(library.memories.isEmpty)
        XCTAssertEqual(store.chat(store.current)?.messages.last?.saved, [])
    }

    func testLooksUpNotesThenAnswers() async {
        let store = ChatStore(library: library((0..<30).map { note("Note \($0)", $0 == 29 ? "the pottery class with Theo" : "an ordinary day", daysAgo: Double($0)) }))
        MockURLProtocol.handler = { _, n in (200, Self.stream, Self.events([n == 1 ? "LOOKUP: pottery" : "With Theo.\nNOTES: 1"])) }
        store.send("Who did I go to that class with?")
        await wait(store)
        XCTAssertEqual(store.chat(store.current)?.messages.last?.text, "With Theo.")
        XCTAssertEqual(MockURLProtocol.sent.count, 2)
        let system = ((MockURLProtocol.sent.last?.body?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        XCTAssertTrue(system.contains("the pottery class with Theo"))
        XCTAssertTrue(system.contains("You already looked up: pottery"))
    }

    /// It used to keep "let me look" as the answer and wait to be asked again.
    func testLooksEvenWhenItTalksFirst() async {
        let store = ChatStore(library: library([note("Class", "pottery with Theo", daysAgo: 1)]))
        MockURLProtocol.handler = { _, n in (200, Self.stream, Self.events([n == 1 ? "Let me check.\nLOOKUP: pottery" : "With Theo."])) }
        store.send("Who was there?"); await wait(store)
        XCTAssertEqual(store.chat(store.current)?.messages.map(\.text), ["Who was there?", "With Theo."])
    }

    func testReadsEveryNoteWithoutBeingAskedTwice() async {
        for first in ["READ ALL: how work has changed", "I'll need to go through all your voice notes to answer that."] {
            MockURLProtocol.reset()
            let store = ChatStore(library: library((0..<40).map { note("Note \($0)", "work thing number \($0)", daysAgo: Double($0)) }))
            MockURLProtocol.handler = { _, _ in
                let system = ((MockURLProtocol.sent.last?.body?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
                if system.hasPrefix("You are reading one part") {
                    return (200, ["Content-Type": "application/json"], Data(#"{"choices":[{"message":{"content":"[3] Work got calmer."}}]}"#.utf8))
                }
                return (200, Self.stream, Self.events([system.contains("YOU HAVE NOW READ EVERY NOTE") && system.contains("Work got calmer") ? "It got calmer.\nNOTES: 3" : first]))
            }
            store.send("How has work changed?"); await wait(store)
            let answer = store.chat(store.current)?.messages.last
            XCTAssertEqual(answer?.text, "It got calmer."); XCTAssertEqual(answer?.read, 40)
        }
        XCTAssertFalse(ChatReply("I'll be honest: that sounds hard.").onlyPromises)
        XCTAssertFalse(ChatReply("In your notes you said you need to look after yourself. That matters.").onlyPromises)
    }

    func testEveryNoteFitsInTheParts() {
        let long = String(repeating: "I talked about work again today. ", count: 200)
        let context = ChatContext(library((0..<900).map { note("Note \($0)", long, daysAgo: Double($0) / 3) }))
        let parts = context.parts(for: "what have I said about work")
        XCTAssertEqual(parts.reduce(0) { $0 + $1.count }, 900)
        XCTAssertLessThanOrEqual(parts.count, 8)
        XCTAssertTrue(parts.allSatisfy { $0.text.count < 60_000 })
        let month = Date().formatted(.dateTime.month(.wide).year())
        XCTAssertLessThan(context.parts(for: "what did I say in \(month)").reduce(0) { $0 + $1.count }, 200)
    }

    func testShownNotesQuotesAndNextSteps() async {
        let library = library([note("Trip", "We booked flights to Lisbon, finally.", daysAgo: 3), note("Later", "Lisbon was lovely.", daysAgo: 1)])
        MockURLProtocol.handler = { _, _ in (200, Self.stream, Self.events(["Twice.\nSHOW NOTES: 2, 1\nQUOTE: 1 | we booked flights to Lisbon finally\nQUOTE: 2 | I never said this at all\nFOLLOW UP: How did I feel about it?"])) }
        let store = ChatStore(library: library)
        store.send("When did I mention Lisbon?"); await wait(store)
        let answer = store.chat(store.current)?.messages.last
        XCTAssertEqual(answer?.text, "Twice."); XCTAssertEqual(answer?.showNotes, true); XCTAssertEqual(answer?.notes.count, 2)
        XCTAssertEqual(answer?.quotes?.map(\.text), ["We booked flights to Lisbon, finally."])
        XCTAssertEqual(answer?.next, ["How did I feel about it?"])
        let system = ((MockURLProtocol.sent.last?.body?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        XCTAssertTrue(system.contains("\"lisbon\": 2 notes"))
        XCTAssertEqual(ChatReply("Quote: be kind").text, "Quote: be kind")
        // Saying it differently starts again from there; older chats without any of this still open.
        store.resend(store.chat(store.current)!.messages[0].id, as: "And Porto?", in: store.current!); await wait(store)
        XCTAssertEqual(store.chat(store.current)?.messages.count, 2)
        XCTAssertEqual(store.chat(store.current)?.messages.first?.text, "And Porto?")
        XCTAssertNotNil(try? JSONDecoder().decode(Chat.Message.self, from: Data(#"{"id":"\#(UUID())","role":"afterword","text":"a","date":0,"notes":[],"saved":[]}"#.utf8)))
    }

    func testWithLearningOffOnlyWhatYouAskIsRemembered() async {
        let library = library([]); library.learningEnabled = false
        MockURLProtocol.handler = { _, n in (200, Self.stream, Self.events(["Okay.\nREMEMBER: Likes fact number \(n)"])) }
        let store = ChatStore(library: library)
        store.send("I like tea"); await wait(store)
        XCTAssertTrue(library.memories.isEmpty)
        store.send("Remember that I like tea"); await wait(store)
        XCTAssertEqual(library.memories.count, 1)
    }

    func testAFailureKeepsYourMessageAndCanBeRetried() async {
        MockURLProtocol.handler = { _, n in n == 1 ? (403, [:], Data()) : (200, Self.stream, Self.events(["Hi."])) }
        let store = ChatStore(library: library([]))
        store.send("Hello"); await wait(store)
        let id = store.current!
        XCTAssertNotNil(store.problems[id])
        XCTAssertEqual(store.chat(id)?.messages.count, 1)
        store.retry(id); await wait(store)
        XCTAssertNil(store.problems[id])
        XCTAssertEqual(store.chat(id)?.messages.last?.text, "Hi.")
    }

    /// The app was closed mid-answer: the question is still there, and gets its answer next time.
    func testAnAnswerCutOffByClosingTheAppIsPickedUp() async throws {
        let library = library([])
        let stuck = Chat(messages: [.init(role: .you, text: "Hello")], waiting: true)
        let stopped = Chat(messages: [.init(role: .you, text: "Never mind")])
        try JSONEncoder().encode([stuck, stopped]).write(to: root.appendingPathComponent("chats.json"))
        MockURLProtocol.handler = { _, _ in (200, Self.stream, Self.events(["Hi."])) }
        let store = ChatStore(library: library)
        XCTAssertTrue(store.hasWaiting)
        await store.answerWaiting()
        XCTAssertEqual(store.current, stuck.id)
        XCTAssertEqual(store.chat(stuck.id)?.messages.last?.text, "Hi.")
        XCTAssertEqual(store.chat(stopped.id)?.messages.count, 1)
        XCTAssertFalse(store.hasWaiting)
        XCTAssertFalse(ChatStore(library: library).hasWaiting)
    }

    /// iOS cut the connection while you were elsewhere: no error, it just asks again.
    func testAnAnswerCutOffInTheBackgroundIsAskedForAgain() async {
        MockURLProtocol.handler = { _, n in n == 1 ? (403, [:], Data()) : (200, Self.stream, Self.events(["Hi."])) }
        let store = ChatStore(library: library([]))
        store.send("Hello"); store.appLeft()
        for _ in 0..<200 where store.chat(store.current)?.messages.count != 2 { store.resume(); try? await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(store.chat(store.current)?.messages.last?.text, "Hi.")
        XCTAssertNil(store.problems[store.current!])
        XCTAssertFalse(store.hasWaiting)
    }

    /// Gemini really does this when it's busy: half an answer, then an error in the body, all under a 200.
    func testAnAnswerCutOffHalfwayIsAskedForAgain() async {
        MockURLProtocol.handler = { _, n in
            let whole = Self.events(["The sky is blue because of how light scatters."])
            let cut = Data("data: {\"choices\":[{\"delta\":{\"content\":\"The sky is\"}}]}\n\n[{\"error\":{\"code\":503}}]".utf8)
            return (200, Self.stream, n == 1 ? cut : whole)
        }
        let store = ChatStore(library: library([]))
        store.send("Why is the sky blue?"); await wait(store)
        XCTAssertEqual(MockURLProtocol.sent.count, 2)
        XCTAssertEqual(store.chat(store.current)?.messages.last?.text, "The sky is blue because of how light scatters.")
        XCTAssertTrue(CloudAI.endsStream(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#))
        XCTAssertFalse(CloudAI.endsStream(#"data: {"choices":[{"delta":{"content":"a"},"finish_reason":null}]}"#))
    }

    func testAServerThatDoesntStreamStillAnswers() async {
        MockURLProtocol.handler = { _, _ in (200, ["Content-Type": "application/json"], Data(#"{"choices":[{"message":{"content":"All at once."}}]}"#.utf8)) }
        let store = ChatStore(library: library([]))
        store.send("Hello"); await wait(store)
        XCTAssertEqual(store.chat(store.current)?.messages.last?.text, "All at once.")
    }

    func testUnreadableChatsAreNeverOverwritten() throws {
        let library = library([])
        let file = root.appendingPathComponent("chats.json")
        try Data("not json".utf8).write(to: file)
        let store = ChatStore(library: library)
        store.send("Hello"); store.stop(store.current!)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "not json")
    }

    func testABackupBringsChatsBackWithoutReplacingAny() throws {
        let library = library([])
        let mine = Chat(title: "Mine", messages: [.init(role: .you, text: "a")]), theirs = Chat(title: "Theirs", messages: [.init(role: .you, text: "b")])
        try JSONEncoder().encode([mine]).write(to: root.appendingPathComponent("chats.json"))
        let store = ChatStore(library: library)
        var changed = mine; changed.title = "Older"
        let backup = root.appendingPathComponent("backup.json")
        try JSONEncoder().encode([changed, theirs]).write(to: backup)
        ChatStore.restore(from: backup, into: root)
        XCTAssertEqual(store.chats.map(\.title), ["Mine", "Theirs"])
        XCTAssertTrue(Backup.dataFiles.contains("chats.json"))
    }

    /// iOS wakes the app on a locked phone, when files can be there but unreadable. That must never look like "nothing saved".
    func testFilesThatCantBeReadAreNeverWrittenOver() async throws {
        let first = LibraryStore(root: root, inboxes: [], autoProcess: false)
        first.addMemory("Has a sister, Maya"); first.renamePerson("maya", to: "Maya R")
        let file = root.appendingPathComponent("memories.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let locked = LibraryStore(root: root, inboxes: [], autoProcess: false)
        XCTAssertTrue(locked.couldNotOpen)
        locked.addMemory("Written while locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await locked.reopenIfNeeded()
        XCTAssertFalse(locked.couldNotOpen)
        XCTAssertNil(locked.message)
        XCTAssertEqual(locked.memories.map(\.text), ["Has a sister, Maya"])
        XCTAssertEqual(locked.peopleEdits, first.peopleEdits)
    }

    func testDamagedFilesAreSetAside() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("half a fi".utf8).write(to: root.appendingPathComponent("checkins.json"))
        _ = LibraryStore(root: root, inboxes: [], autoProcess: false)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("checkins.json.damaged"), encoding: .utf8), "half a fi")
    }

    func testABackupBringsPeopleCorrectionsBack() {
        var here = PeopleEdits(), saved = PeopleEdits()
        saved.merge("mum", into: "linda"); saved.names["linda"] = "Linda"; saved.about["linda"] = "My mother"; saved.hidden = ["siri"]
        here.names["linda"] = "Mom"
        here.restore(saved)
        XCTAssertEqual(here.key(for: "Mum"), "linda")
        XCTAssertEqual(here.names["linda"], "Mom")
        XCTAssertEqual(here.about["linda"], "My mother")
        XCTAssertTrue(here.hidden.contains("siri"))
        XCTAssertTrue(Backup.dataFiles.contains("people.json"))
    }

    func testTheWordsUnderAFeelingBarMatchIt() {
        // Settled is the biggest part, spread over three words none of which is in the top three.
        let mix = [("happy", 0.2), ("anxious", 0.19), ("tired", 0.17), ("calm", 0.16), ("grateful", 0.15), ("content", 0.13)].map { FeelingShare(feeling: $0.0, share: $0.1) }
        XCTAssertEqual(FeelingArea.leading(mix).map(\.feeling), ["calm", "happy", "anxious"])
        XCTAssertEqual(FeelingArea.leading([FeelingShare(feeling: "calm", share: 0.6), FeelingShare(feeling: "grateful", share: 0.4)]).map(\.feeling), ["calm", "grateful"])
        XCTAssertEqual(FeelingArea.leading([]), [])
    }

    func testAnswersDrawBoldAndLists() {
        XCTAssertEqual(String(AnswerText.styled("# Plan\n- **One** thing\n2 * 3").characters), "Plan\n\u{2022}  One thing\n2 * 3")
    }
}
