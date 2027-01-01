import AVFoundation
import CoreMedia
import Speech

@MainActor
final class SpeechService {
    private var task: SFSpeechRecognitionTask?
    private var continuation: CheckedContinuation<[TranscriptSegment], Error>?
    private var timeout: Task<Void, Never>?
    private var requestID: UUID?

    private var authorized = false

    /// Apple's newer on-device transcriber (iOS 26, the engine behind Voice Memos and Notes) is usable here.
    /// It is more accurate, punctuates, and takes a whole recording at once.
    static var modernAvailable: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { return SpeechTranscriber.isAvailable }
        #endif
        return false
    }

    /// Transcribes a recording: the newer transcriber on the whole file when it's available, otherwise
    /// (or if it fails) the older recognizer on 45-second chunks, written and deleted one at a time. `most` is how many words a phrase may have. `status` reports progress to show.
    func transcribe(file: URL, most: Int = 10, status: (String) -> Void) async throws -> [TranscriptSegment] {
        #if compiler(>=6.2)
        if #available(iOS 26, *), Self.modernAvailable {
            do {
                status("Transcribing")
                return try await ModernTranscriber.transcribe(file, most: most, download: { status("Downloading speech model") })
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Fall through to the older recognizer, which works on every iOS version.
            }
        }
        #endif
        if !authorized { try await authorize(); authorized = true }
        var segments: [TranscriptSegment] = []
        let count = try AudioWorker.chunkCount(file)
        for index in 0..<count {
            try Task.checkCancellation()
            status("part \(index + 1)/\(count)")
            let chunk = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: chunk) }
            try await Task.detached(priority: .utility) { try AudioWorker.writeChunk(index, of: file, to: chunk) }.value
            segments += try await recognize(chunk, offset: Double(index) * AudioWorker.chunkSeconds)
        }
        return segments
    }

    /// Transcribing needs a permission that was refused; only iOS Settings can turn it back on.
    static var isDenied: Bool { !modernAvailable && [.denied, .restricted].contains(SFSpeechRecognizer.authorizationStatus()) }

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


#if compiler(>=6.2)
/// Apple's SpeechAnalyzer + SpeechTranscriber (iOS 26). Runs entirely on the iPhone; the language model
/// is a one-time system download shared with other apps.
@available(iOS 26, *)
enum ModernTranscriber {
    static func transcribe(_ url: URL, locale: Locale = .current, most: Int = 10, download: () -> Void = {}) async throws -> [TranscriptSegment] {
        var supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        if supported == nil { supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let supported else { throw CocoaError(.featureUnsupported) }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            download()
            try await request.downloadAndInstall()
        }
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task {
            var segments: [TranscriptSegment] = []
            for try await result in transcriber.results {
                let words = result.text.runs.map { run -> (text: String, start: Double?) in
                    let start = run.audioTimeRange?.start.seconds
                    return (String(result.text[run.range].characters), start.flatMap { $0.isFinite ? max(0, $0) : nil })
                }
                // Timed word by word, so a name in a long sentence can be played from where it's said.
                if words.contains(where: { $0.start != nil }) {
                    var phrases = TranscriptSegment.phrases(words, most: most)
                    if let first = phrases.first, first.start == 0 { phrases[0].start = max(0, result.range.start.seconds.isFinite ? result.range.start.seconds : 0) }
                    segments += phrases
                } else if let segment = segment(text: String(result.text.characters), start: result.range.start) { segments.append(segment) }
            }
            return segments
        }
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            throw error
        }
        return try await collector.value
    }

    /// One phrase of the transcript, timed from the start of the recording.
    static func segment(text: String, start: CMTime) -> TranscriptSegment? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let seconds = start.seconds
        return TranscriptSegment(start: seconds.isFinite ? max(0, seconds) : 0, text: text)
    }
}
#endif
