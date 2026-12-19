import XCTest
@testable import Afterword

/// The built-in Afterword AI provider, which talks to Afterword's own server instead of using a personal key.
final class AfterwordAITests: XCTestCase {
    override func setUp() { MockURLProtocol.reset(); AIAllowance.clear() }
    override func tearDown() { AIAllowance.clear() }

    private let config = CloudAI.Configuration(provider: .afterword, baseURL: URL(string: "https://afterword-ai.example.test/api/v1")!,
                                               model: "gemini-flash-latest", apiKey: nil)
    private var client: CloudAI { CloudAI(configuration: config, session: MockURLProtocol.session(), sleep: { _ in }) }
    private func error(_ message: String) -> Data { try! JSONSerialization.data(withJSONObject: ["error": ["message": message]]) }

    func testSendsInstallIDAndNoPersonalKey() async throws {
        MockURLProtocol.handler = { _, _ in
            (200, [:], try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "Hi"]]]]))
        }
        _ = try await client.chat(system: "s", user: "u", json: false)
        let request = try XCTUnwrap(MockURLProtocol.sent.first?.request)
        XCTAssertEqual(request.url?.absoluteString, "https://afterword-ai.example.test/api/v1/chat/completions")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let install = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Afterword-Install"))
        XCTAssertNotNil(UUID(uuidString: install))
        XCTAssertEqual(install, AfterwordAI.installID, "The install ID stays the same between requests")
        XCTAssertEqual(config.displayName, "Afterword AI")
    }

    func testLongUsageLimitIsReportedAtOnceWithTheServersMessage() async {
        MockURLProtocol.handler = { _, _ in (429, ["Retry-After": "3600"], self.error("You've reached today's Afterword AI limit. It resets tomorrow.")) }
        do {
            _ = try await client.chat(system: "s", user: "u", json: false)
            XCTFail("Expected a limit error")
        } catch {
            XCTAssertEqual(error as? CloudAIError, .limited("You've reached today's Afterword AI limit. It resets tomorrow."))
            XCTAssertEqual(error.localizedDescription, "You've reached today's Afterword AI limit. It resets tomorrow.")
        }
        XCTAssertEqual(MockURLProtocol.sent.count, 1, "No pointless retries for an hour-long limit")
        // Until it resets, nothing more is sent at all.
        XCTAssertNotNil(AIAllowance.blockedUntil)
        do { _ = try await client.chat(system: "s", user: "u", json: false); XCTFail("Expected a limit error") } catch {}
        XCTAssertEqual(MockURLProtocol.sent.count, 1)
    }

    func testRequestsUsedTodayAreCountedAndStartAgainEachPacificDay() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "used-today-test"))
        defaults.removePersistentDomain(forName: "used-today-test")
        defer { defaults.removePersistentDomain(forName: "used-today-test") }
        // 11 pm and, two hours later, 1 am in Los Angeles.
        let late = Date(timeIntervalSince1970: 1_797_663_600), next = late.addingTimeInterval(7_200)
        AIAllowance.count(3, now: late, defaults: defaults)
        AIAllowance.count(1, now: late, defaults: defaults)
        XCTAssertEqual(AIAllowance.usedToday(now: late, defaults: defaults), 4)
        XCTAssertEqual(AIAllowance.usedToday(now: next, defaults: defaults), 0)
        AIAllowance.count(2, now: next, defaults: defaults)
        XCTAssertEqual(AIAllowance.usedToday(now: next, defaults: defaults), 2)
    }

    func testTheServersCountOfRequestsIsAdded() async throws {
        let before = AIAllowance.usedToday()
        MockURLProtocol.handler = { _, _ in
            (200, ["X-Afterword-Requests": "3"], try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "Hi"]]]]))
        }
        _ = try await client.chat(system: "s", user: "u", json: false)
        // At least: the app hosting the tests may make requests of its own.
        XCTAssertGreaterThanOrEqual(AIAllowance.usedToday(), before + 3)
    }

    func testABlockSavedByAnOlderVersionIsIgnored() {
        UserDefaults.standard.set(Date().addingTimeInterval(3600), forKey: "aiBlockedUntil")
        defer { UserDefaults.standard.removeObject(forKey: "aiBlockedUntil") }
        XCTAssertNil(AIAllowance.blockedUntil)
    }

    func testADroppedConnectionIsTriedAgain() async throws {
        MockURLProtocol.dropFirst = 1
        MockURLProtocol.handler = { _, _ in
            (200, [:], try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "Hi"]]]]))
        }
        let reply = try await client.chat(system: "s", user: "u", json: false)
        XCTAssertEqual(reply, "Hi")
        XCTAssertEqual(MockURLProtocol.sent.count, 2)
    }

    func testBriefOutagesAreTemporaryAndSetupProblemsAreNot() {
        XCTAssertTrue(CloudAIError.network("lost").isTemporary)
        XCTAssertTrue(CloudAIError.server(503, "").isTemporary)
        XCTAssertTrue(CloudAIError.timedOut.isTemporary)
        XCTAssertFalse(CloudAIError.server(401, "").isTemporary)
        XCTAssertTrue(CloudAIError.limited("today's limit").isTemporary, "Notes wait for the reset rather than keeping a simple reading")
        XCTAssertFalse(CloudAIError.unauthorized.isTemporary)
    }

    func testRejectedAppIsNotBlamedOnAnAPIKey() async {
        MockURLProtocol.handler = { _, _ in (401, [:], self.error("This version of Afterword can't use Afterword AI. Update the app.")) }
        do {
            _ = try await client.chat(system: "s", user: "u", json: false)
            XCTFail("Expected an error")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("API key"))
            XCTAssertTrue(error.localizedDescription.contains("Update the app"))
        }
    }

    func testAfterwordAIIsOnlyOfferedWhenTheBuildHasAServer() {
        // CI builds have no AFTERWORD_AI_HOST; local builds may. Either way the offer follows the build.
        let configured = AfterwordAI.isConfigured
        XCTAssertEqual(AIProvider.available.contains(.afterword), configured)
        let defaults = UserDefaults(suiteName: "afterword-ai-\(UUID().uuidString)")!
        XCTAssertEqual(AISettings.Stored.load(defaults: defaults).provider, configured ? .afterword : .off,
                       "With nothing saved, Afterword AI is the default only when the build has a server")
    }
}
