import Speech

@MainActor
final class SpeechService {
    private var task: SFSpeechRecognitionTask?
    private var continuation: CheckedContinuation<[TranscriptSegment], Error>?
    private var timeout: Task<Void, Never>?
    private var requestID: UUID?

    func authorize() async throws {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { throw failure("Allow Speech Recognition in Settings to transcribe. You can still paste a transcript.") }
    }
    func recognize(_ url: URL, offset: Double) async throws -> [TranscriptSegment] {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw failure("On-device English recognition is unavailable. Download speech support in iOS settings or paste a transcript.")
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            self.requestID = id
            self.continuation = continuation
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    if let result, result.isFinal {
                        let segments = result.bestTranscription.segments.map {
                            TranscriptSegment(start: offset + $0.timestamp, text: $0.substring)
                        }
                        self?.finish(.success(segments), id: id)
                    } else if let error {
                        // Recognizer errors are cryptic ("Failed to initialize recognizer"); say what to do instead.
                        self?.finish(.failure(self?.failure("Speech recognition couldn't run on this device just now. Try again, or paste a transcript.") ?? error), id: id)
                    }
                }
            }
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                self?.finish(.failure(self?.failure("Speech recognition timed out. Retry this recording.") ?? CocoaError(.userCancelled)), id: id)
            }
        }
    }
    private func finish(_ result: Result<[TranscriptSegment], Error>, id: UUID) {
        guard requestID == id, let continuation else { return }
        self.continuation = nil
        requestID = nil
        timeout?.cancel(); timeout = nil
        task?.cancel(); task = nil
        continuation.resume(with: result)
    }
    private func failure(_ message: String) -> NSError {
        NSError(domain: "Afterword.Speech", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

