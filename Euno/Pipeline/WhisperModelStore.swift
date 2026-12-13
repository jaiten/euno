import CryptoKit
import Foundation

/// Downloads, verifies and stores the Whisper small.en (int8) model for sherpa-onnx.
/// The ~375 MB model is not bundled with the app; it lives in Application Support and is excluded from backups.
@MainActor
final class WhisperModelStore: ObservableObject {
    struct ModelFile {
        let name: String
        let bytes: Int64
        let sha256: String
    }

    /// Pinned to one revision of csukuangfj/sherpa-onnx-whisper-small.en so the checksums stay valid.
    static let revision = "d9533f69affd85061aee349af7fea5cb2996dbbe"
    static let baseURL = URL(string: "https://huggingface.co/csukuangfj/sherpa-onnx-whisper-small.en/resolve/\(revision)/")!
    static let files = [
        ModelFile(name: "small.en-encoder.int8.onnx", bytes: 112_442_483, sha256: "8bdac288f369aa94ee2194059238c465ed82ea9d47ee8fa4a8c0a891873e462f"),
        ModelFile(name: "small.en-decoder.int8.onnx", bytes: 262_223_042, sha256: "710ccf890e10f3faa15f51ec346081a2723c9f3adb6e4da81c6573a5a6f877fb"),
        ModelFile(name: "small.en-tokens.txt", bytes: 835_554, sha256: "306cd27f03c1a714eca7108e03d66b7dc042abe8c258b44c199a7ed9838dd930"),
    ]
    static var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    @Published private(set) var installed = false
    @Published private(set) var downloading = false
    @Published private(set) var progress = 0.0
    @Published var error: String?

    let directory: URL
    private var task: Task<Void, Never>?

    init(root: URL? = nil) {
        directory = (root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Euno"))
            .appendingPathComponent("Models/whisper-small.en")
        refresh()
    }

    func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    #if canImport(SherpaOnnxC)
    var model: WhisperTranscriber.Model? {
        installed ? .init(encoder: url(Self.files[0].name), decoder: url(Self.files[1].name), tokens: url(Self.files[2].name)) : nil
    }
    #endif

    /// Installed means every file is present at its expected size; checksums are verified at download time.
    func refresh() {
        installed = Self.files.allSatisfy { file in
            let size = (try? FileManager.default.attributesOfItem(atPath: url(file.name).path)[.size] as? NSNumber)?.int64Value
            return size == file.bytes
        }
    }

    func download() {
        guard !downloading else { return }
        downloading = true; error = nil; progress = 0
        task = Task {
            defer { downloading = false; task = nil; refresh() }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var done: Int64 = 0
                for file in Self.files {
                    let destination = url(file.name)
                    if (try? Self.sha256(of: destination)) == file.sha256 { done += file.bytes; continue }
                    let (temporary, response) = try await URLSession.shared.download(from: Self.baseURL.appendingPathComponent(file.name),
                                                                                    delegate: ProgressDelegate { [weak self] written in
                        Task { @MainActor in self?.progress = Double(done + written) / Double(Self.totalBytes) }
                    })
                    try Task.checkCancellation()
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StoreError.http(file.name) }
                    let digest = try await Task.detached { try Self.sha256(of: temporary) }.value
                    guard digest == file.sha256 else {
                        try? FileManager.default.removeItem(at: temporary)
                        throw StoreError.checksum(file.name)
                    }
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: temporary, to: destination)
                    done += file.bytes
                    progress = Double(done) / Double(Self.totalBytes)
                }
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var folder = directory
                try folder.setResourceValues(values)
            } catch is CancellationError {
            } catch let urlError as URLError where urlError.code == .cancelled {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() { task?.cancel() }

    func delete() {
        cancel()
        try? FileManager.default.removeItem(at: directory)
        refresh()
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 4_194_304), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    enum StoreError: LocalizedError {
        case http(String), checksum(String)
        var errorDescription: String? {
            switch self {
            case .http(let name): "Could not download \(name). Check your connection and try again."
            case .checksum(let name): "\(name) did not match its expected checksum and was discarded. Try again."
            }
        }
    }

    /// Reports bytes received through the task's Progress, leaving the downloaded file to the async API.
    /// `@unchecked Sendable`: the observation is set once, from URLSession's delegate queue, and only read by deinit.
    private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let onProgress: (Int64) -> Void
        private let lock = NSLock()
        private var observation: NSKeyValueObservation?
        init(_ onProgress: @escaping (Int64) -> Void) { self.onProgress = onProgress }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            var reported: Int64 = 0
            let observation = task.progress.observe(\.completedUnitCount) { [onProgress] progress, _ in
                // Throttle to about one UI update per megabyte.
                guard progress.completedUnitCount - reported >= 1_048_576 else { return }
                reported = progress.completedUnitCount
                onProgress(reported)
            }
            lock.withLock { self.observation = observation }
        }
    }
}
