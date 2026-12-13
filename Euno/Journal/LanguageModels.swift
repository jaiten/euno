import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Which model reads transcripts. Stored in UserDefaults under `storageKey`. Default: on-device when the
/// phone has Apple Intelligence, otherwise the built-in rules. Claude is opt-in and needs the person's own key.
enum ReflectionBackend: String, CaseIterable, Identifiable {
    case basic, appleOnDevice, claude
    static let storageKey = "reflectionBackend"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .basic: "Basic (rules, on device)"
        case .appleOnDevice: "Apple on-device model"
        case .claude: "Claude (hosted, opt-in)"
        }
    }
    static var current: ReflectionBackend {
        if let stored = UserDefaults.standard.string(forKey: storageKey).flatMap(ReflectionBackend.init(rawValue:)) { return stored }
        return AppleOnDeviceModel.isAvailable ? .appleOnDevice : .basic
    }
}

enum LanguageModelError: LocalizedError {
    case unavailable(String), refused, truncated, http(Int, String), missingKey
    var errorDescription: String? {
        switch self {
        case .unavailable(let why): why
        case .refused: "The model declined this request."
        case .truncated: "The model's answer was cut off."
        case .http(let code, let message): "The model service returned \(code): \(message)"
        case .missingKey: "Add an Anthropic API key in Settings to use Claude."
        }
    }
}

// MARK: Claude (hosted)

/// Calls the Claude Messages API over HTTPS. Used only after the person turns it on and adds their own key.
/// Transcript text is sent to Anthropic; the README recommends a key from an organization with zero data retention.
final class ClaudeLanguageModel: LanguageModel {
    static let defaultModel = "claude-opus-5-5"
    let model: String
    let apiKey: String
    let session: URLSession
    var endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    init(apiKey: String, model: String = ClaudeLanguageModel.defaultModel, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    var name: String { "Claude (\(model))" }
    var isOnDevice: Bool { false }
    var maxInputWords: Int { 100_000 }

    func generateJSON(system: String, prompt: String, schema: [String: Any]) async throws -> String {
        let request = try Self.request(endpoint: endpoint, apiKey: apiKey, model: model, system: system, prompt: prompt, schema: schema)
        let (data, response) = try await session.data(for: request)
        return try Self.text(from: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Builds the request: structured JSON output, medium effort, and server-side fallbacks so a refusal on one
    /// model can be answered by another without a second round trip.
    static func request(endpoint: URL, apiKey: String, model: String, system: String, prompt: String,
                        schema: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": system,
            "messages": [["role": "user", "content": prompt]],
            "output_config": ["effort": "medium", "format": ["type": "json_schema", "schema": schema]],
            "fallbacks": "default",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Reads the text blocks of a Messages API response, turning refusals, truncation and errors into throws.
    static func text(from data: Data, status: Int) throws -> String {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = ((object?["error"] as? [String: Any])?["message"] as? String) ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw LanguageModelError.http(status, message)
        }
        switch object?["stop_reason"] as? String {
        case "refusal": throw LanguageModelError.refused
        case "max_tokens": throw LanguageModelError.truncated
        default: break
        }
        let blocks = object?["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw LanguageModelError.unavailable("The model returned no text.") }
        return text
    }
}

// MARK: Apple on-device

/// Apple's on-device foundation model (iOS 26 and later, on phones with Apple Intelligence). Nothing leaves the phone.
final class AppleOnDeviceModel: LanguageModel {
    var name: String { "Apple on-device model" }
    var isOnDevice: Bool { true }
    /// The on-device context window is small (about 4,000 tokens), so transcripts are chunked.
    var maxInputWords: Int { 1200 }

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    func generateJSON(system: String, prompt: String, schema: [String: Any]) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                throw LanguageModelError.unavailable("Apple Intelligence is not available on this device.")
            }
            let schemaText = String(decoding: try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]), as: UTF8.self)
            let session = LanguageModelSession(instructions: system + "\nAnswer with one JSON object matching this JSON schema, and nothing else:\n" + schemaText)
            do {
                return try await session.respond(to: prompt).content
            } catch let error as LanguageModelSession.GenerationError {
                if case .guardrailViolation = error { throw LanguageModelError.refused }
                throw error
            }
        }
        #endif
        throw LanguageModelError.unavailable("The on-device model needs iOS 26 with Apple Intelligence.")
    }
}

/// A scripted model for tests and previews: returns canned answers in order and records what it was asked.
final class FakeLanguageModel: LanguageModel {
    var answers: [String]
    private(set) var prompts: [String] = []
    var name = "Fake model"
    var isOnDevice = true
    var maxInputWords = 10_000

    init(_ answers: [String]) { self.answers = answers }

    func generateJSON(system: String, prompt: String, schema: [String: Any]) async throws -> String {
        prompts.append(prompt)
        guard !answers.isEmpty else { throw LanguageModelError.unavailable("No scripted answer left.") }
        return answers.removeFirst()
    }
}
