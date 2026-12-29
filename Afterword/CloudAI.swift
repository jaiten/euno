import Foundation
import Security

/// A cloud (or local-network) language model Afterword can use for reflections when Apple Intelligence isn't available.
/// Everything speaks the OpenAI-compatible chat API, which Gemini, Groq, Ollama and most others offer.
enum AIProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, afterword, gemini, groq, ollama, custom
    var id: String { rawValue }

    /// Choices to show: Afterword AI only when this build has a server configured.
    static var available: [AIProvider] { allCases.filter { $0 != .afterword || AfterwordAI.isConfigured } }

    var name: String {
        switch self {
        case .off: "Off"
        case .afterword: "Afterword AI"
        case .gemini: "Google Gemini"
        case .groq: "Groq"
        case .ollama: "Ollama on your Mac"
        case .custom: "Custom"
        }
    }

    var tagline: String {
        switch self {
        case .off: "Simple suggestions from word choice only."
        case .afterword: "Built in. Nothing to set up."
        case .gemini: "Free API key. Best quality. Transcripts are sent to Google."
        case .groq: "Free API key. Very fast open models. Transcripts are sent to Groq."
        case .ollama: "Free and private. Runs on your Mac; works on the same Wi-Fi."
        case .custom: "Any OpenAI-compatible endpoint."
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .groq: "https://api.groq.com/openai/v1"
        case .afterword: AfterwordAI.baseURL?.absoluteString ?? ""
        case .off, .ollama, .custom: ""
        }
    }

    /// Example address shown in the empty field.
    var addressHint: String {
        switch self {
        case .ollama: "http://your-mac.local:11434/v1"
        case .custom: "https://example.com/v1"
        default: defaultBaseURL
        }
    }

    /// A sensible starting model; the settings screen lists what the provider actually offers.
    /// Gemini's alias always points at Google's current Flash model, so it survives model retirements.
    var defaultModel: String {
        switch self {
        case .gemini: "gemini-flash-latest"
        case .afterword: "gemini-flash-lite-latest"
        case .groq: "openai/gpt-oss-120b"
        case .ollama: "gemma3:12b"
        case .off, .custom: ""
        }
    }

    var needsKey: Bool { self == .gemini || self == .groq }
    var keyOptional: Bool { self == .custom }

    var keyURL: URL? {
        switch self {
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .groq: URL(string: "https://console.groq.com/keys")
        default: nil
        }
    }

    /// Reasoning models think before answering. "low" reads a note as well as "medium" did in our tests, about a third
    /// faster, and rarely spends the reply's length on thinking. Small jobs ask for "minimal" themselves.
    var reasoningEffort: String? {
        switch self {
        case .gemini, .groq, .afterword: "low"
        default: nil
        }
    }

    /// Spacing between requests so a free tier's per-minute limit isn't hit when many notes are processed.
    var minimumInterval: TimeInterval {
        switch self {
        case .gemini: 6
        case .groq: 2.5
        // Afterword's server shares the work between two free Gemini models, each with 15 requests a minute.
        // 24 a minute leaves room for its retries when one of them is overloaded.
        case .afterword: 2.5
        default: 0
        }
    }

    /// Local models can take a while to load into memory on the first request.
    var timeout: TimeInterval { self == .ollama ? 180 : 90 }

    var privacyNote: String {
        switch self {
        case .off: "Nothing leaves your iPhone."
        case .afterword: "Each note's transcript and title, what Afterword remembers about you, and summaries of related notes are sent through Afterword's server to Google's Gemini model to write the reflection. Afterword's server doesn't store or log them. Audio stays on your iPhone unless you turn on Hear my voice."
        case .gemini: "Each note's transcript and title, what Afterword remembers about you, and summaries of related notes are sent to Google to write the reflection. On the free tier Google may use this data to improve its products and people may review it. Audio never leaves your iPhone."
        case .groq: "Each note's transcript and title, what Afterword remembers about you, and summaries of related notes are sent to Groq to write the reflection. Groq may keep requests for up to 30 days for troubleshooting. Audio never leaves your iPhone."
        case .ollama: "Transcripts and memories go only to your Mac over your Wi-Fi. Nothing reaches the internet."
        case .custom: "Transcripts and memories are sent to the server you enter. Audio never leaves your iPhone."
        }
    }
}

/// When the AI said its allowance is used up for a while (the free daily limit), Afterword stops asking until it resets,
/// rather than sending request after request that can only fail. Kept across launches.
enum AIAllowance {
    // "2": blocks saved by 1.0.26 and earlier could be wrong (a small backup model running out counted as everything), so they're ignored.
    private static let untilKey = "aiBlockedUntil2", messageKey = "aiBlockedMessage"
    static var blockedUntil: Date? {
        guard let until = UserDefaults.standard.object(forKey: untilKey) as? Date, until > Date() else { return nil }
        return until
    }
    static var message: String { UserDefaults.standard.string(forKey: messageKey) ?? "Afterword AI has used today's allowance." }
    static func block(for seconds: TimeInterval, message: String) {
        UserDefaults.standard.set(Date().addingTimeInterval(min(seconds, 36 * 3600)), forKey: untilKey)
        UserDefaults.standard.set(message, forKey: messageKey)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: untilKey) }

    // MARK: Today's use

    /// Free requests a day across the server's two quick models (500 each).
    static let dailyRequests = 1_000
    private static let usedKey = "aiRequestsUsed", usedDayKey = "aiRequestsDay"
    private static let lock = NSLock()
    /// Google's day, which starts at midnight Pacific time.
    private static func day(_ date: Date) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        return calendar.startOfDay(for: date).timeIntervalSince1970
    }
    /// Requests this iPhone has used of today's allowance, counting the server's retries.
    static func usedToday(now: Date = Date(), defaults: UserDefaults = .standard) -> Int {
        lock.withLock { defaults.double(forKey: usedDayKey) == day(now) ? defaults.integer(forKey: usedKey) : 0 }
    }
    static func count(_ requests: Int, now: Date = Date(), defaults: UserDefaults = .standard) {
        guard requests > 0 else { return }
        lock.withLock {
            let today = day(now)
            let before = defaults.double(forKey: usedDayKey) == today ? defaults.integer(forKey: usedKey) : 0
            defaults.set(today, forKey: usedDayKey)
            defaults.set(before + requests, forKey: usedKey)
        }
    }
}

enum CloudAIError: LocalizedError, Equatable {
    case notConfigured
    case badURL
    case unauthorized
    case rateLimited
    case modelNotFound(String)
    case server(Int, String)
    case network(String)
    case timedOut
    case unreadable
    /// A usage limit that won't clear within a minute, with the server's explanation.
    case limited(String)

    /// Out of reach for now (offline, overloaded, the app paused mid-request), rather than set up wrongly.
    var isTemporary: Bool {
        switch self {
        case .rateLimited, .network, .timedOut, .limited: true
        case .server(let code, _): code >= 500
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notConfigured: "No AI model is set up."
        case .badURL: "The server address isn't a valid URL."
        case .unauthorized: "The AI service turned this request down. Try again later."
        case .rateLimited: "The free tier's request limit was reached. Try again in a minute, or tomorrow if the daily limit is used up."
        case .modelNotFound(let model): "The model \"\(model)\" isn't available right now."
        case .server(let code, let message): "The AI service returned an error (\(code))\(message.isEmpty ? "" : ": \(message)")."
        case .network(let message): "Couldn't reach Afterword AI: \(message)"
        case .timedOut: "The AI service took too long to answer."
        case .unreadable: "The AI's answer couldn't be read."
        case .limited(let message): message
        }
    }
}

struct CloudAI: Sendable {
    struct Configuration: Sendable, Equatable {
        var provider: AIProvider
        var baseURL: URL
        var model: String
        var apiKey: String?
        /// Use the cloud model even where Apple Intelligence is available.
        var preferOverApple = false

        var displayName: String { provider == .afterword ? "Afterword AI" : "\(model) via \(provider.name)" }

        /// The model behind reflections when Apple Intelligence isn't available: always Afterword AI,
        /// or nil in builds without an Afterword AI server.
        static func current(defaults: UserDefaults = .standard) -> Configuration? {
            guard let url = AfterwordAI.baseURL else { return nil }
            return Configuration(provider: .afterword, baseURL: url, model: AIProvider.afterword.defaultModel, apiKey: nil)
        }
    }

    let configuration: Configuration
    var session: URLSession = .shared
    /// Waits between retries; replaced in tests so they don't sleep.
    var sleep: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    // MARK: Chat

    /// Sends one system + user message pair and returns the reply text.
    /// Retries rate limits and transient server errors, and drops optional parameters a server rejects.
    /// `effort` overrides how much the model thinks first, for small jobs that don't need it.
    func chat(system: String, user: String, json: Bool, maxTokens: Int = 2_000, audio: Data? = nil, effort: String? = nil) async throws -> String {
        if AIAllowance.blockedUntil != nil { throw CloudAIError.limited(AIAllowance.message) }
        var options = RequestOptions(json: json, reasoning: configuration.provider.reasoningEffort.map { effort ?? $0 })
        var attempt = 0
        while true {
            attempt += 1
            await Pacer.shared.wait(for: configuration.provider)
            let data: Data, response: URLResponse
            do {
                (data, response) = try await send(path: "chat/completions", body: body(system: system, user: user, maxTokens: maxTokens, options: options, audio: audio))
            } catch let error as CloudAIError where error == .timedOut || { if case .network = error { return true }; return false }() {
                // A dropped connection (often iOS pausing the app mid-request) is worth another try, like a busy server.
                guard attempt < 3, !Task.isCancelled else { throw error }
                await sleep(attempt == 1 ? 4 : 12)
                continue
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let used = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Afterword-Requests").flatMap(Int.init) { AIAllowance.count(used) }
            switch status {
            case 200..<300:
                if Self.wasCutOff(data) {
                    // Thinking used up the room for the answer: ask once more without it. Half an answer is never kept.
                    guard let effort = options.reasoning, effort != "minimal" else { throw CloudAIError.unreadable }
                    options.reasoning = "minimal"
                    continue
                }
                return try Self.content(from: data)
            case 400:
                let message = Self.errorMessage(from: data)
                // Not every model supports JSON mode or reasoning effort; retry plainly before giving up.
                let lowered = message.lowercased()
                if options.json || options.reasoning != nil,
                   ["response_format", "json", "reasoning", "thinking", "unsupported", "not supported", "invalid argument"].contains(where: lowered.contains) {
                    if options.reasoning != nil { options.reasoning = nil } else { options.json = false }
                    continue
                }
                throw CloudAIError.server(400, message)
            case 401, 403:
                if configuration.provider == .afterword { throw CloudAIError.server(status, Self.errorMessage(from: data)) }
                throw CloudAIError.unauthorized
            case 404:
                throw CloudAIError.modelNotFound(configuration.model)
            case 429, 500, 502, 503, 504:
                let retryAfter = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                // A limit that lasts longer than a minute: say so now instead of retrying.
                if status == 429, let retryAfter, retryAfter > 60 {
                    let message = Self.errorMessage(from: data)
                    AIAllowance.block(for: retryAfter, message: message.isEmpty ? CloudAIError.rateLimited.localizedDescription : message)
                    throw message.isEmpty ? CloudAIError.rateLimited : CloudAIError.limited(message)
                }
                guard attempt < 3 else { throw status == 429 ? CloudAIError.rateLimited : CloudAIError.server(status, Self.errorMessage(from: data)) }
                await sleep(min(retryAfter ?? (attempt == 1 ? 4 : 12), 30))
            default:
                throw CloudAIError.server(status, Self.errorMessage(from: data))
            }
        }
    }

    /// One turn of a conversation as the model reads it.
    struct Turn: Sendable, Equatable { var role: String; var content: String }

    /// Sends a whole conversation and hands back the answer as it's written: `onText` gets everything so far, each time
    /// more arrives. Gemini sometimes gives up halfway when it's busy, without saying so in the status: an answer that
    /// never reached its end is asked for again rather than passed off as whole.
    func converse(_ turns: [Turn], maxTokens: Int = 3_000, onText: @escaping @Sendable (String) async -> Void) async throws -> String {
        if AIAllowance.blockedUntil != nil { throw CloudAIError.limited(AIAllowance.message) }
        var effort = configuration.provider.reasoningEffort
        var attempt = 0
        while true {
            attempt += 1
            try Task.checkCancellation()
            await Pacer.shared.wait(for: configuration.provider)
            var body: [String: Any] = ["model": configuration.model, "messages": turns.map { ["role": $0.role, "content": $0.content] },
                                       "temperature": 0.7, "max_completion_tokens": maxTokens, "stream": true]
            if let effort { body["reasoning_effort"] = effort }
            var text = ""
            do {
                let (bytes, response) = try await session.bytes(for: try request(path: "chat/completions", body: body))
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                if let used = http?.value(forHTTPHeaderField: "X-Afterword-Requests").flatMap(Int.init) { AIAllowance.count(used) }
                if (200..<300).contains(status), http?.value(forHTTPHeaderField: "Content-Type")?.contains("event-stream") == true {
                    var ended = false
                    for try await line in bytes.lines {
                        if Self.endsStream(line) { ended = true }
                        guard let piece = Self.streamed(line) else { continue }
                        text += piece
                        await onText(text)
                    }
                    if ended, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
                    guard attempt < 3 else {
                        throw ended ? CloudAIError.unreadable : CloudAIError.server(503, "The answer was cut short because the AI is busy. Try again.")
                    }
                    await sleep(1)
                    continue
                }
                // Not streamed: an error, or a server that answers all at once.
                var data = Data()
                for try await byte in bytes { data.append(byte) }
                switch status {
                case 200..<300:
                    text = try Self.content(from: data)
                    await onText(text)
                    return text
                case 400 where effort != nil:
                    effort = nil   // not every model takes a thinking level
                case 401, 403: throw CloudAIError.unauthorized
                case 404: throw CloudAIError.modelNotFound(configuration.model)
                case 429, 500, 502, 503, 504:
                    let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                    let message = Self.errorMessage(from: data)
                    if status == 429, let retryAfter, retryAfter > 60 {
                        AIAllowance.block(for: retryAfter, message: message.isEmpty ? CloudAIError.rateLimited.localizedDescription : message)
                        throw message.isEmpty ? CloudAIError.rateLimited : CloudAIError.limited(message)
                    }
                    guard attempt < 3 else { throw status == 429 ? CloudAIError.rateLimited : CloudAIError.server(status, message) }
                    await sleep(min(retryAfter ?? 3, 10))
                default: throw CloudAIError.server(status, Self.errorMessage(from: data))
                }
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                guard attempt < 3 else {
                    throw error.code == .timedOut ? CloudAIError.timedOut : CloudAIError.network(error.localizedDescription)
                }
                await sleep(2)
            }
        }
    }

    /// Whether a line says the answer is complete.
    static func endsStream(_ line: String) -> Bool {
        guard line.hasPrefix("data:") else { return false }
        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if json == "[DONE]" { return true }
        let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return ((object?["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String) != nil
    }

    /// The words in one line of a streamed answer, or nil for the lines that carry none.
    static func streamed(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard json != "[DONE]", let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let delta = (object["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any] else { return nil }
        return delta["content"] as? String
    }

    /// Model IDs the provider offers, best guesses for journaling first.
    func models() async throws -> [String] {
        let (data, response) = try await send(path: "models", body: nil)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if status == 401 || status == 403 { throw CloudAIError.unauthorized }
            throw CloudAIError.server(status, Self.errorMessage(from: data))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["data"] as? [[String: Any]] else { throw CloudAIError.unreadable }
        let ids = list.compactMap { $0["id"] as? String }.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
        return Self.chatModels(ids)
    }

    /// Drops embedding, speech, image and moderation models, which can't write reflections.
    static func chatModels(_ ids: [String]) -> [String] {
        let excluded = ["embed", "tts", "whisper", "audio", "image", "imagen", "veo", "guard", "moderation", "transcribe",
                        "live", "lyria", "nano-banana", "aqa", "vision-preview", "distil", "playai", "compound", "omni", "genie"]
        return Array(Set(ids)).filter { id in !excluded.contains { id.lowercased().contains($0) } }.sorted()
    }

    // MARK: Plumbing

    struct RequestOptions { var json: Bool; var reasoning: String? }

    private func body(system: String, user: String, maxTokens: Int, options: RequestOptions, audio: Data? = nil) -> [String: Any] {
        // A recording goes alongside the text as an OpenAI-style audio part, which Gemini understands.
        let content: Any = audio.map { clip -> [[String: Any]] in
            [["type": "text", "text": user], ["type": "input_audio", "input_audio": ["data": clip.base64EncodedString(), "format": "wav"]]]
        } ?? user
        var body: [String: Any] = [
            "model": configuration.model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": content]],
            "temperature": 0.6,
            "max_completion_tokens": maxTokens
        ]
        if options.json { body["response_format"] = ["type": "json_object"] }
        if let effort = options.reasoning { body["reasoning_effort"] = effort }
        return body
    }

    private func request(path: String, body: [String: Any]?) throws -> URLRequest {
        let base = configuration.baseURL.absoluteString.hasSuffix("/") ? configuration.baseURL : configuration.baseURL.appendingPathComponent("")
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else { throw CloudAIError.badURL }
        var request = URLRequest(url: url, timeoutInterval: configuration.provider.timeout)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = configuration.apiKey, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if configuration.provider == .afterword {
            request.setValue(AfterwordAI.appToken, forHTTPHeaderField: "X-Afterword-Token")
            request.setValue(AfterwordAI.installID, forHTTPHeaderField: "X-Afterword-Install")
        }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        return request
    }

    private func send(path: String, body: [String: Any]?) async throws -> (Data, URLResponse) {
        let request = try request(path: path, body: body)
        do {
            return try await session.data(for: request)
        } catch let error as URLError {
            if error.code == .timedOut { throw CloudAIError.timedOut }
            if error.code == .cancelled { throw CancellationError() }
            throw CloudAIError.network(error.localizedDescription)
        }
    }

    /// The reply hit its length limit before it was finished.
    static func wasCutOff(_ data: Data) -> Bool {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((object?["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String) == "length"
    }

    static func content(from data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else { throw CloudAIError.unreadable }
        var text = (message["content"] as? String) ?? ""
        // Some local reasoning models put their thinking inline.
        while let start = text.range(of: "<think>"), let end = text.range(of: "</think>", range: start.upperBound..<text.endIndex) {
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw CloudAIError.unreadable }
        return text
    }

    static func errorMessage(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) {
            if let dict = object as? [String: Any] {
                if let error = dict["error"] as? [String: Any], let message = error["message"] as? String { return message }
                if let message = dict["error"] as? String { return message }
                if let message = dict["message"] as? String { return message }
            }
            if let list = object as? [[String: Any]], let error = list.first?["error"] as? [String: Any],
               let message = error["message"] as? String { return message }
        }
        return String(data: data.prefix(300), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The first JSON object in a reply, tolerating code fences and stray text around it.
    static func jsonObject(in text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

/// Afterword's own hosted model (see `server/`): people use it without an API key.
/// The server address and app token come from the build (`AFTERWORD_AI_HOST`, `AFTERWORD_AI_TOKEN` in Signing.local.xcconfig).
enum AfterwordAI {
    static var baseURL: URL? {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "afterwordAIURL"), let url = URL(string: override) { return url }
        #endif
        guard let host = (Bundle.main.object(forInfoDictionaryKey: "AfterwordAIHost") as? String)?
            .trimmingCharacters(in: .whitespaces), !host.isEmpty, !host.hasPrefix("$(") else { return nil }
        return URL(string: host.contains("://") ? host : "https://\(host)/api/v1")
    }
    static var isConfigured: Bool { baseURL != nil }
    static var appToken: String {
        let token = Bundle.main.object(forInfoDictionaryKey: "AfterwordAIToken") as? String ?? ""
        return token.hasPrefix("$(") ? "" : token
    }
    /// A random ID for this install, so usage limits apply per phone. It identifies nothing else.
    /// Kept in the Keychain so it survives reinstalls; falls back to app storage where the Keychain
    /// isn't available (unsigned simulator builds), so it never changes between requests.
    static var installID: String {
        lock.lock(); defer { lock.unlock() }
        if let cachedID { return cachedID }
        let id = [Keychain.read(account: "install-id"), UserDefaults.standard.string(forKey: "afterwordInstallID")]
            .compactMap { $0 }.first { UUID(uuidString: $0) != nil } ?? UUID().uuidString
        if Keychain.read(account: "install-id") != id, Keychain.save(id, account: "install-id") != errSecSuccess {
            UserDefaults.standard.set(id, forKey: "afterwordInstallID")
        }
        cachedID = id
        return id
    }
    nonisolated(unsafe) private static var cachedID: String?
    private static let lock = NSLock()
}

/// Keeps requests to one provider at least `minimumInterval` apart.
actor Pacer {
    static let shared = Pacer()
    private var next: [AIProvider: Date] = [:]
    /// Set around work someone is looking at (a search, a note they just opened), so it doesn't queue behind the backlog.
    @TaskLocal static var urgent = false
    func wait(for provider: AIProvider) async {
        let interval = provider.minimumInterval
        guard interval > 0 else { return }
        let now = Date()
        if Self.urgent {
            // Goes now; the backlog's next free slot moves back by one to make up for it.
            next[provider] = max(now, next[provider] ?? now).addingTimeInterval(interval)
            return
        }
        let start = max(now, next[provider] ?? now)
        next[provider] = start.addingTimeInterval(interval)
        let delay = start.timeIntervalSince(now)
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
    }
}

/// API keys live in the iPhone's Keychain, only on this device, never in iCloud backups or the repo.
enum Keychain {
    static let service = "com.afterword.ai-keys"

    static func read(account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult static func save(_ value: String, account: String) -> OSStatus {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return errSecSuccess }
        var item = base
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }
}

/// The AI choices the person made in Settings. Keys are kept separately in the Keychain.
@MainActor
final class AISettings: ObservableObject {
    struct Entry: Codable, Equatable { var baseURL: String; var model: String }
    struct Stored: Codable, Equatable {
        var provider: AIProvider = .off
        var entries: [AIProvider: Entry] = [:]
        var preferOverApple = false

        func entry(for provider: AIProvider) -> Entry {
            entries[provider] ?? Entry(baseURL: provider.defaultBaseURL, model: provider.defaultModel)
        }
        static let key = "aiSettings"
        /// With nothing saved, Afterword AI is on when this build has it, so there's nothing to set up.
        static func load(defaults: UserDefaults = .standard) -> Stored {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
                ?? Stored(provider: AfterwordAI.isConfigured ? .afterword : .off)
        }
        func save(defaults: UserDefaults = .standard) {
            if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
        }
    }

    @Published var stored: Stored { didSet { stored.save(defaults: defaults) } }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        stored = Stored.load(defaults: defaults)
    }

    var provider: AIProvider {
        get { stored.provider }
        set { stored.provider = newValue }
    }
    var baseURL: String {
        get { stored.entry(for: provider).baseURL }
        set { var entry = stored.entry(for: provider); entry.baseURL = newValue; stored.entries[provider] = entry }
    }
    var model: String {
        get { stored.entry(for: provider).model }
        set { var entry = stored.entry(for: provider); entry.model = newValue; stored.entries[provider] = entry }
    }
    var preferOverApple: Bool {
        get { stored.preferOverApple }
        set { stored.preferOverApple = newValue }
    }
    func apiKey(for provider: AIProvider) -> String { Keychain.read(account: provider.rawValue) ?? "" }
    func setAPIKey(_ key: String, for provider: AIProvider) {
        Keychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines), account: provider.rawValue)
        objectWillChange.send()
    }
    var configuration: CloudAI.Configuration? { CloudAI.Configuration.current(defaults: defaults) }
}
extension AIProvider: CodingKeyRepresentable {}
