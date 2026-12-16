import XCTest
@testable import Euno

/// The built-in Euno AI provider, which talks to Euno's own server instead of using a personal key.
final class EunoAITests: XCTestCase {
    override func setUp() { MockURLProtocol.reset() }

    private let config = CloudAI.Configuration(provider: .euno, baseURL: URL(string: "https://euno-ai.example.test/api/v1")!,
                                               model: "gemini-flash-latest", apiKey: nil)
    private var client: CloudAI { CloudAI(configuration: config, session: MockURLProtocol.session(), sleep: { _ in }) }
    private func error(_ message: String) -> Data { try! JSONSerialization.data(withJSONObject: ["error": ["message": message]]) }

    func testSendsInstallIDAndNoPersonalKey() async throws {
        MockURLProtocol.handler = { _, _ in
            (200, [:], try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "Hi"]]]]))
        }
        _ = try await client.chat(system: "s", user: "u", json: false)
        let request = try XCTUnwrap(MockURLProtocol.sent.first?.request)
        XCTAssertEqual(request.url?.absoluteString, "https://euno-ai.example.test/api/v1/chat/completions")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let install = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Euno-Install"))
        XCTAssertNotNil(UUID(uuidString: install))
        XCTAssertEqual(install, EunoAI.installID, "The install ID stays the same between requests")
        XCTAssertEqual(config.displayName, "Euno AI")
    }

    func testLongUsageLimitIsReportedAtOnceWithTheServersMessage() async {
        MockURLProtocol.handler = { _, _ in (429, ["Retry-After": "3600"], self.error("You've reached today's Euno AI limit. It resets tomorrow.")) }
        do {
            _ = try await client.chat(system: "s", user: "u", json: false)
            XCTFail("Expected a limit error")
        } catch {
            XCTAssertEqual(error as? CloudAIError, .limited("You've reached today's Euno AI limit. It resets tomorrow."))
            XCTAssertEqual(error.localizedDescription, "You've reached today's Euno AI limit. It resets tomorrow.")
        }
        XCTAssertEqual(MockURLProtocol.sent.count, 1, "No pointless retries for an hour-long limit")
    }

    func testRejectedAppIsNotBlamedOnAnAPIKey() async {
        MockURLProtocol.handler = { _, _ in (401, [:], self.error("This version of Euno can't use Euno AI. Update the app.")) }
        do {
            _ = try await client.chat(system: "s", user: "u", json: false)
            XCTFail("Expected an error")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("API key"))
            XCTAssertTrue(error.localizedDescription.contains("Update the app"))
        }
    }

    func testEunoAIIsOnlyOfferedWhenTheBuildHasAServer() {
        // CI builds have no EUNO_AI_HOST; local builds may. Either way the offer follows the build.
        let configured = EunoAI.isConfigured
        XCTAssertEqual(AIProvider.available.contains(.euno), configured)
        let defaults = UserDefaults(suiteName: "euno-ai-\(UUID().uuidString)")!
        XCTAssertEqual(AISettings.Stored.load(defaults: defaults).provider, configured ? .euno : .off,
                       "With nothing saved, Euno AI is the default only when the build has a server")
    }
}
