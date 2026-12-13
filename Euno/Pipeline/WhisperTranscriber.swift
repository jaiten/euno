import Foundation
#if canImport(SherpaOnnxC)
import SherpaOnnxC

/// On-device Whisper through sherpa-onnx's C API. One recognizer is loaded per instance;
/// decoding runs on the actor's executor, off the main thread.
final class WhisperTranscriber: SegmentTranscriber {
    struct Model {
        var encoder: URL
        var decoder: URL
        var tokens: URL
        var name = "whisper-small.en (sherpa-onnx)"
    }

    let name: String
    private let worker: Worker

    init(model: Model, threads: Int = 2) throws {
        for file in [model.encoder, model.decoder, model.tokens] where !FileManager.default.fileExists(atPath: file.path) {
            throw WhisperError.missingFile(file.lastPathComponent)
        }
        name = model.name
        worker = try Worker(model: model, threads: threads)
    }

    func transcribe(_ samples: [Float], sampleRate: Int) async throws -> String {
        try await worker.decode(samples, sampleRate: sampleRate)
    }

    enum WhisperError: LocalizedError {
        case missingFile(String), couldNotLoad
        var errorDescription: String? {
            switch self {
            case .missingFile(let name): "Whisper model file \(name) is missing. Download the model again in Settings."
            case .couldNotLoad: "The Whisper model could not be loaded. Delete and download it again in Settings."
            }
        }
    }

    private actor Worker {
        private let recognizer: OpaquePointer

        init(model: Model, threads: Int) throws {
            // C strings must outlive recognizer creation; sherpa-onnx copies them into its own config.
            let strings = [model.encoder.path, model.decoder.path, "en", "transcribe", model.tokens.path, "cpu", "greedy_search"]
                .map { (value: String) -> UnsafeMutablePointer<CChar> in strdup(value)! }
            defer { strings.forEach { free($0) } }
            // Zero-initialised C struct: every field not set below keeps sherpa-onnx's default.
            var config = SherpaOnnxOfflineRecognizerConfig()
            config.feat_config.sample_rate = 16000
            config.feat_config.feature_dim = 80
            config.model_config.whisper.encoder = UnsafePointer(strings[0])
            config.model_config.whisper.decoder = UnsafePointer(strings[1])
            config.model_config.whisper.language = UnsafePointer(strings[2])
            config.model_config.whisper.task = UnsafePointer(strings[3])
            config.model_config.whisper.tail_paddings = -1
            config.model_config.tokens = UnsafePointer(strings[4])
            config.model_config.num_threads = Int32(threads)
            config.model_config.provider = UnsafePointer(strings[5])
            config.decoding_method = UnsafePointer(strings[6])
            guard let recognizer = SherpaOnnxCreateOfflineRecognizer(&config) else { throw WhisperError.couldNotLoad }
            self.recognizer = recognizer
        }

        deinit { SherpaOnnxDestroyOfflineRecognizer(recognizer) }

        func decode(_ samples: [Float], sampleRate: Int) throws -> String {
            guard !samples.isEmpty else { return "" }
            guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else { throw WhisperError.couldNotLoad }
            defer { SherpaOnnxDestroyOfflineStream(stream) }
            samples.withUnsafeBufferPointer {
                SherpaOnnxAcceptWaveformOffline(stream, Int32(sampleRate), $0.baseAddress, Int32($0.count))
            }
            SherpaOnnxDecodeOfflineStream(recognizer, stream)
            guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return "" }
            defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
            return result.pointee.text.map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }
}
#endif
