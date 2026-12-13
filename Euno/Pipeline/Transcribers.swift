import Foundation
import Security

/// Which recognizer turns segments into text. Stored in UserDefaults under `TranscriptionBackend.storageKey`.
enum TranscriptionBackend: String, CaseIterable, Identifiable {
    case appleOnDevice, whisperOnDevice, hosted
    static let storageKey = "transcriptionBackend"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appleOnDevice: "Apple Speech (on device)"
        case .whisperOnDevice: "Whisper small.en (on device)"
        case .hosted: "Hosted Whisper API"
        }
    }
    static var current: TranscriptionBackend {
        UserDefaults.standard.string(forKey: storageKey).flatMap(TranscriptionBackend.init(rawValue:)) ?? .appleOnDevice
    }
}

/// Apple's on-device recognizer. Each segment is written to a temporary WAV for `SFSpeechURLRecognitionRequest`.
@MainActor
final class AppleSpeechTranscriber: SegmentTranscriber {
    let name = "apple-speech (on device, en-US)"
    private let speech: SpeechService
    init(speech: SpeechService) { self.speech = speech }

    func transcribe(_ samples: [Float], sampleRate: Int) async throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        try WAV.encode(samples, sampleRate: sampleRate).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            return try await speech.recognize(url, offset: 0).map(\.text).joined(separator: " ")
        } catch let error as NSError where error.domain == "kAFAssistantErrorDomain" && error.code == 1110 {
            return "" // "No speech detected" for a segment is an empty transcript, not a failure.
        }
    }
}

/// An OpenAI-compatible `/audio/transcriptions` endpoint. Off unless the person opts in and supplies a key;
/// only the speech segments (not the whole file) are uploaded.
final class HostedTranscriber: SegmentTranscriber {
    struct Configuration: Equatable {
        static let baseURLKey = "hostedTranscriptionBaseURL", modelKey = "hostedTranscriptionModel", consentKey = "hostedTranscriptionConsent"
        static let defaultBaseURL = "https://api.openai.com/v1", defaultModel = "whisper-1"
        var baseURL: URL
        var model: String

        static var stored: Configuration? {
            let defaults = UserDefaults.standard
            guard let url = URL(string: defaults.string(forKey: baseURLKey) ?? defaultBaseURL), url.scheme == "https" else { return nil }
            return Configuration(baseURL: url, model: defaults.string(forKey: modelKey).flatMap { $0.isEmpty ? nil : $0 } ?? defaultModel)
        }
    }

    let name: String
    private let configuration: Configuration
    private let apiKey: String
    private let session: URLSession

    init(configuration: Configuration, apiKey: String, session: URLSession = .shared) {
        self.configuration = configuration
        self.apiKey = apiKey
        self.session = session
        name = "\(configuration.model) (hosted, \(configuration.baseURL.host ?? "api"))"
    }

    func request(for samples: [Float], sampleRate: Int) -> URLRequest {
        let boundary = "euno-\(UUID().uuidString)"
        var request = URLRequest(url: configuration.baseURL.appendingPathComponent("audio/transcriptions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", configuration.model)
        field("language", "en")
        field("response_format", "json")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"segment.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(WAV.encode(samples, sampleRate: sampleRate))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        return request
    }

    func transcribe(_ samples: [Float], sampleRate: Int) async throws -> String {
        let (data, response) = try await session.data(for: request(for: samples, sampleRate: sampleRate))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail = (try? JSONDecoder().decode(APIError.self, from: data))?.error.message ?? "HTTP \(status)"
            throw NSError(domain: "Euno.Hosted", code: status,
                          userInfo: [NSLocalizedDescriptionKey: "Hosted transcription failed: \(detail)"])
        }
        return try JSONDecoder().decode(Response.self, from: data).text
    }

    private struct Response: Decodable { let text: String }
    private struct APIError: Decodable { struct Body: Decodable { let message: String }; let error: Body }
}

/// A secret kept in the Keychain (this device only), never in UserDefaults or the library index.
struct KeychainSecret {
    let service: String
    var account = "api-key"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func load() -> String? {
        var item: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData as String] = true
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves `value`; an empty value deletes the secret.
    @discardableResult func save(_ value: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return true }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

/// The hosted transcription API key.
enum HostedAPIKey {
    static let secret = KeychainSecret(service: "Euno.HostedTranscription")
    static func load() -> String? { secret.load() }
    @discardableResult static func save(_ key: String) -> Bool { secret.save(key) }
}
