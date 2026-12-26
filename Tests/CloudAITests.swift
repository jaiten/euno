import XCTest
@testable import Afterword

/// Answers URLSession requests from a test's handler and records what was sent.
final class MockURLProtocol: URLProtocol {
    struct Sent { let request: URLRequest; let body: [String: Any]? }
    nonisolated(unsafe) static var handler: ((URLRequest, Int) -> (Int, [String: String], Data))?
    nonisolated(unsafe) static var sent: [Sent] = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }
    /// The first this-many requests fail as if the connection dropped.
    nonisolated(unsafe) static var dropFirst = 0
    static func reset() { handler = nil; sent = []; dropFirst = 0 }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            bodyData = data
        }
        let body = bodyData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        Self.sent.append(Sent(request: request, body: body))
        if Self.sent.count <= Self.dropFirst {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let (status, headers, data) = Self.handler?(request, Self.sent.count) ?? (500, [:], Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class CloudAITests: XCTestCase {
    override func setUp() { MockURLProtocol.reset(); AIAllowance.clear() }

    private let config = CloudAI.Configuration(provider: .custom, baseURL: URL(string: "https://ai.example.test/v1")!,
                                               model: "test-model", apiKey: "secret", preferOverApple: true)

    private func client(_ configuration: CloudAI.Configuration? = nil) -> CloudAI {
        CloudAI(configuration: configuration ?? config, session: MockURLProtocol.session(), sleep: { _ in })
    }

    private func reply(_ content: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": content]]]])
    }

    private let goodInsight = """
        ```json
        {"summary": "You finished the presentation and felt relieved, though worry lingered.",
         "mood": "Mixed", "feelings": ["Relieved", "worried", ""],
         "observation": "Dinner with Sam seemed to settle you.", "question": "What helped most?",
         "needs_support": false, "remember": ["Has a close friend, Sam", "  "]}
        ```
        """

    // MARK: Client

    func testChatSendsOpenAICompatibleRequestAndStripsThinking() async throws {
        MockURLProtocol.handler = { _, _ in (200, [:], self.reply("<think>hmm</think>\n Hello there ")) }
        var gemini = config; gemini.provider = .gemini
        let text = try await client(gemini).chat(system: "sys", user: "hi", json: true)
        XCTAssertEqual(text, "Hello there")
        let sent = try XCTUnwrap(MockURLProtocol.sent.first)
        XCTAssertEqual(sent.request.url?.absoluteString, "https://ai.example.test/v1/chat/completions")
        XCTAssertEqual(sent.request.httpMethod, "POST")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        XCTAssertEqual(sent.body?["model"] as? String, "test-model")
        XCTAssertEqual((sent.body?["response_format"] as? [String: String])?["type"], "json_object")
        XCTAssertEqual(sent.body?["reasoning_effort"] as? String, "low")
        let messages = try XCTUnwrap(sent.body?["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
    }

    func testRetriesRateLimitThenSucceeds() async throws {
        MockURLProtocol.handler = { _, n in n == 1 ? (429, ["Retry-After": "1"], Data()) : (200, [:], self.reply("ok")) }
        let text = try await client().chat(system: "s", user: "u", json: false)
        XCTAssertEqual(text, "ok")
        XCTAssertEqual(MockURLProtocol.sent.count, 2)
    }

    func testGivesUpAfterRepeatedRateLimits() async {
        MockURLProtocol.handler = { _, _ in (429, [:], Data(#"{"error":{"message":"quota"}}"#.utf8)) }
        do { _ = try await client().chat(system: "s", user: "u", json: false); XCTFail("expected an error") }
        catch { XCTAssertEqual(error as? CloudAIError, .rateLimited) }
        XCTAssertEqual(MockURLProtocol.sent.count, 3)
    }

    func testDropsUnsupportedOptionsOnBadRequest() async throws {
        MockURLProtocol.handler = { _, n in
            n < 3 ? (400, [:], Data(#"[{"error":{"message":"Invalid argument: response_format is not supported"}}]"#.utf8))
                  : (200, [:], self.reply("plain"))
        }
        var groq = config; groq.provider = .groq
        let text = try await client(groq).chat(system: "s", user: "u", json: true)
        XCTAssertEqual(text, "plain")
        XCTAssertNotNil(MockURLProtocol.sent[0].body?["reasoning_effort"])
        XCTAssertNil(MockURLProtocol.sent[1].body?["reasoning_effort"])
        XCTAssertNotNil(MockURLProtocol.sent[1].body?["response_format"])
        XCTAssertNil(MockURLProtocol.sent[2].body?["response_format"])
    }

    func testFriendlyErrors() async {
        for (status, expected) in [(401, CloudAIError.unauthorized), (404, .modelNotFound("test-model"))] {
            MockURLProtocol.reset()
            MockURLProtocol.handler = { _, _ in (status, [:], Data()) }
            do { _ = try await client().chat(system: "s", user: "u", json: false); XCTFail() }
            catch { XCTAssertEqual(error as? CloudAIError, expected) }
        }
        XCTAssertTrue(CloudAIError.unauthorized.localizedDescription.contains("turned this request down"))
    }

    func testModelListKeepsOnlyChatModels() async throws {
        let list: [String: Any] = ["data": ["models/gemini-flash-latest", "models/text-embedding-004", "gemini-4-hydrogen",
                                            "whisper-large-v3", "openai/gpt-oss-120b", "imagen-4"].map { ["id": $0] }]
        MockURLProtocol.handler = { _, _ in (200, [:], try! JSONSerialization.data(withJSONObject: list)) }
        let models = try await client().models()
        XCTAssertEqual(models, ["gemini-4-hydrogen", "gemini-flash-latest", "openai/gpt-oss-120b"])
        XCTAssertEqual(MockURLProtocol.sent.first?.request.url?.absoluteString, "https://ai.example.test/v1/models")
        XCTAssertEqual(MockURLProtocol.sent.first?.request.httpMethod, "GET")
    }

    func testFindsJSONInsideChatter() {
        XCTAssertEqual(CloudAI.jsonObject(in: "Sure! ```json\n{\"a\": 1}\n``` Hope that helps")?["a"] as? Int, 1)
        XCTAssertNil(CloudAI.jsonObject(in: "no json here"))
    }

    // MARK: Companion

    func testCloudReflectionIsParsedValidatedAndCarriesContext() async throws {
        MockURLProtocol.handler = { _, _ in (200, [:], self.reply(self.goodInsight)) }
        let context = CompanionContext(memories: ["Works as a nurse"], recent: ["yesterday – Shift: long night"], related: [])
        let insight = await Companion.insight(title: "Presentation", transcript: "It went fine but I worried all morning. Dinner with Sam helped.",
                                              sentiment: 0.1, recordedAt: Date(), context: context, cloud: config,
                                              session: MockURLProtocol.session())
        XCTAssertEqual(insight.source, .cloudAI)
        XCTAssertEqual(insight.suggestedMood, .mixed)
        XCTAssertEqual(insight.feelings, ["relieved", "worried"])
        XCTAssertEqual(insight.learned, ["Has a close friend, Sam"])
        XCTAssertEqual(insight.model, "test-model via Custom")
        XCTAssertFalse(insight.needsSupport)
        let prompt = try XCTUnwrap((MockURLProtocol.sent.first?.body?["messages"] as? [[String: String]])?.last?["content"])
        XCTAssertTrue(prompt.contains("Works as a nurse"))
        XCTAssertTrue(prompt.contains("Shift: long night"))
        XCTAssertTrue(prompt.contains("Dinner with Sam helped."))
    }

    func testCrisisLanguageAlwaysShowsSupportEvenIfModelMissesIt() async {
        MockURLProtocol.handler = { _, _ in (200, [:], self.reply(self.goodInsight)) }
        let insight = await Companion.insight(title: "Night", transcript: "Some days I want to die.", sentiment: -0.8,
                                              cloud: config, session: MockURLProtocol.session())
        XCTAssertEqual(insight.source, .cloudAI)
        XCTAssertTrue(insight.needsSupport)
    }

    func testFailedCloudCallFallsBackWithAReason() async {
        MockURLProtocol.handler = { _, _ in (401, [:], Data()) }
        let insight = await Companion.insight(title: "Day", transcript: "A good, calm day.", sentiment: 0.5,
                                              cloud: config, session: MockURLProtocol.session())
        XCTAssertEqual(insight.source, .basic)
        XCTAssertEqual(insight.suggestedMood, .happy)
        XCTAssertTrue(insight.fallbackReason?.contains("turned this request down") == true)
    }

    func testUnusableModelReplyFallsBack() async {
        MockURLProtocol.handler = { _, _ in (200, [:], self.reply(#"{"mood": "happy"}"#)) }
        let insight = await Companion.insight(title: "Day", transcript: "Fine.", sentiment: 0,
                                              cloud: config, session: MockURLProtocol.session())
        XCTAssertEqual(insight.source, .basic)
        XCTAssertNotNil(insight.fallbackReason)
    }

    // MARK: Memory

    func testMemoryMergeSkipsDuplicatesAndJunk() {
        let existing = [Memory(text: "Has a sister, Maya, who lives in Lisbon")]
        let merged = MemoryBook.merge(["has a sister Maya who lives in Lisbon", "- running helps them reset", "ok", "Running helps them reset"],
                                      into: existing, source: nil)
        XCTAssertEqual(merged.map(\.text), ["Has a sister, Maya, who lives in Lisbon", "Running helps them reset"])
    }

    func testMemoryLimitKeepsYourOwnAndNewest() {
        var memories = (0..<MemoryBook.hardLimit).map { Memory(text: "Fact number \($0) about life", createdAt: Date(timeIntervalSince1970: Double($0))) }
        memories.insert(Memory(text: "Mine", createdAt: .distantPast, addedByYou: true), at: 0)
        let trimmed = MemoryBook.trimmed(memories)
        XCTAssertEqual(trimmed.count, MemoryBook.hardLimit)
        XCTAssertTrue(trimmed.contains { $0.text == "Mine" })
        XCTAssertFalse(trimmed.contains { $0.text == "Fact number 0 about life" })
    }

    func testContextUsesEarlierNotesAndRelatedTopicsOnly() {
        func note(_ title: String, _ day: Double, _ topics: [String]) -> VoiceNote {
            var n = VoiceNote(title: title, filename: "\(title).m4a", digest: title, recordedAt: Date(timeIntervalSince1970: day * 86_400), duration: 10)
            n.segments = [TranscriptSegment(start: 0, text: "About \(title)")]; n.topics = topics
            return n
        }
        let notes = [note("knee", 1, ["knee", "running"]), note("work1", 2, ["work"]), note("a", 10, []), note("b", 11, []),
                     note("c", 12, []), note("d", 13, []), note("e", 14, []), note("now", 15, ["running", "race"]), note("later", 20, ["running"])]
        let context = CompanionContext.make(for: notes[7], in: notes, memories: [Memory(text: "Training for a race")], recentCount: 3, relatedCount: 2)
        XCTAssertEqual(context.memories.count, 1)
        XCTAssertTrue(context.memories[0].hasPrefix("Training for a race (noted "), "memories carry when they were said")
        XCTAssertEqual(context.recent.map { $0.components(separatedBy: " – ").last!.components(separatedBy: ":").first! }, ["c", "d", "e"])
        XCTAssertEqual(context.related.count, 1)
        XCTAssertTrue(context.related[0].contains("knee"))
        XCTAssertFalse(context.prompt.contains("later"))
    }

    @MainActor
    func testStoreLearnsFromReflectionsAndForgetsWithDeletedNotes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = LibraryStore(root: directory, inboxes: [], autoProcess: false)
        store.companionCloud = .some(config)
        store.companionSession = MockURLProtocol.session()
        MockURLProtocol.handler = { _, _ in (200, [:], self.reply(self.goodInsight)) }
        var note = VoiceNote(title: "Dinner", filename: "dinner.m4a", digest: "x", recordedAt: Date(), duration: 30)
        note.segments = [TranscriptSegment(start: 0, text: "Dinner with Sam helped after a hard week.")]
        note.status = .ready
        store.notes = [note]
        FileManager.default.createFile(atPath: store.audioURL(note).path, contents: Data())

        await store.reflect(note.id)
        XCTAssertEqual(store.notes[0].insight?.source, .cloudAI)
        XCTAssertEqual(store.memories.map(\.text), ["Has a close friend, Sam"])
        XCTAssertEqual(store.memories.first?.sourceNote, note.id)

        // Reflecting again replaces rather than duplicates what this note taught.
        await store.reflect(note.id)
        XCTAssertEqual(store.memories.count, 1)

        // Memories persist with the library.
        let reopened = LibraryStore(root: directory, inboxes: [], autoProcess: false)
        XCTAssertEqual(reopened.memories.map(\.text), ["Has a close friend, Sam"])

        store.addMemory("training for a half marathon")
        XCTAssertEqual(store.memories.last?.text, "Training for a half marathon")
        store.delete(note.id)
        XCTAssertEqual(store.memories.map(\.text), ["Training for a half marathon"])

        store.learningEnabled = false
        var second = note; second.id = UUID(); second.digest = "y"
        store.notes = [second]
        await store.reflect(second.id)
        XCTAssertNil(store.notes[0].insight?.learned)
        XCTAssertEqual(store.memories.count, 1)
    }

    func testOldInsightsWithoutNewFieldsStillDecode() throws {
        let old = #"{"summary":"s","feelings":[],"observation":"o","question":"q","needsSupport":false,"source":"onDeviceAI","generatedAt":0}"#
        let insight = try JSONDecoder().decode(NoteInsight.self, from: Data(old.utf8))
        XCTAssertNil(insight.learned); XCTAssertNil(insight.model); XCTAssertTrue(insight.isDeep)
    }

    func testKeychainRoundTrip() throws {
        let account = "test-\(UUID().uuidString)"
        let status = Keychain.save("abc123", account: account)
        if status == errSecMissingEntitlement { throw XCTSkip("Keychain unavailable in this test host") }
        XCTAssertEqual(Keychain.read(account: account), "abc123")
        Keychain.save("", account: account)
        XCTAssertNil(Keychain.read(account: account))
    }

    func testReflectionsAlwaysUseAfterwordAIWhenTheBuildHasIt() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "afterword-tests-\(UUID().uuidString)"))
        // An older build's saved model choice no longer matters.
        var old = AISettings.Stored(provider: .ollama)
        old.entries[.ollama] = AISettings.Entry(baseURL: "http://studio.local:11434/v1", model: "gemma3:12b")
        old.save(defaults: defaults)
        let configuration = CloudAI.Configuration.current(defaults: defaults)
        XCTAssertEqual(configuration?.provider, AfterwordAI.isConfigured ? .afterword : nil)
        XCTAssertEqual(configuration?.preferOverApple ?? false, false, "Apple Intelligence always comes first when available")
    }

    /// Runs against the real Gemini API when a key is provided:
    /// TEST_RUNNER_GEMINI_API_KEY=... xcodebuild test ... -only-testing:AfterwordTests/CloudAITests/testLiveGemini
    func testLiveGemini() async throws {
        guard let key = ProcessInfo.processInfo.environment["GEMINI_API_KEY"], !key.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_GEMINI_API_KEY to run against Gemini")
        }
        let live = CloudAI.Configuration(provider: .gemini, baseURL: URL(string: AIProvider.gemini.defaultBaseURL)!,
                                         model: AIProvider.gemini.defaultModel, apiKey: key, preferOverApple: true)
        let insight = try await Companion.cloudInsight(
            title: "Long week",
            transcript: "Honestly this week wore me out. My manager moved the deadline up again and I stayed late three nights. My sister Maya called on Thursday and we laughed for an hour, first time I relaxed all week. I keep saying I'll start running again and I haven't.",
            recordedAt: Date(), context: CompanionContext(memories: ["Works in product design"]),
            client: CloudAI(configuration: live))
        print("LIVE GEMINI:", insight)
        XCTAssertFalse(insight.summary.isEmpty)
        XCTAssertNotNil(insight.suggestedMood)
        XCTAssertFalse(insight.needsSupport)
    }

    /// Reads one invented note through Afterword's real server: TEST_RUNNER_AFTERWORD_LIVE=1 xcodebuild test …
    func testLiveAfterwordTopics() async throws {
        guard ProcessInfo.processInfo.environment["AFTERWORD_LIVE"] == "1", let live = CloudAI.Configuration.current() else {
            throw XCTSkip("Set TEST_RUNNER_AFTERWORD_LIVE=1 to run against Afterword's server")
        }
        let transcript = """
            Okay so I'm out walking, it's cold but it's nice. Work was a lot today. Priya told me the launch moved up to Monday and \
            honestly I just sat there, I didn't say anything. I'm annoyed at myself because I knew we weren't ready, the payments part \
            still breaks, and I should have said that in the meeting. I think I'll message her tonight. Um, then Mom called. She sounded \
            really good actually, she's been doing the physio every day and she walked to the lake by herself. I almost cried, I was so \
            relieved. I want to go see her in January, maybe the second weekend, I haven't looked at flights yet. The other thing is I \
            started running again. Just twenty minutes, but I slept properly for the first time in like two weeks. I forget every time \
            that it helps this much. And I don't know, I've been thinking about whether I even want the lead role if it comes up. Part of \
            me does, and part of me thinks I just want to be good at my actual job. I haven't decided.
            """
        let started = Date()
        let insight = try await Companion.cloudInsight(title: "Walk", transcript: transcript, recordedAt: Date(), context: CompanionContext(),
                                                       client: CloudAI(configuration: live))
        print("LIVE SECONDS", Date().timeIntervalSince(started))
        print("LIVE JSON " + String(decoding: try JSONEncoder().encode(insight), as: UTF8.self))
        let threads = try XCTUnwrap(insight.threads)
        XCTAssertGreaterThanOrEqual(threads.count, 3)
        XCTAssertTrue(threads.contains { !($0.points ?? []).isEmpty })
        XCTAssertTrue(threads.contains { $0.quote != nil })
    }
}
