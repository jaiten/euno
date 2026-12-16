import AVFoundation
import CryptoKit
import Foundation

struct ImportedAudio {
    let filename: String; let digest: String; let date: Date; let duration: Double
    /// The transcript Voice Memos embedded in the file, if any.
    var transcript: [TranscriptSegment]? = nil
}
struct PreparedAudio {
    let chunks: [URL]; let rmsDB: Double; let pauseFraction: Double
    var pitch: (median: Double, rangeSemitones: Double)? = nil
}

actor AudioWorker {
    static let shared = AudioWorker()
    // Uses no actor state, so several imports can run at once.
    nonisolated func importFile(_ source: URL, into directory: URL) async throws -> ImportedAudio {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let audio = try AVAudioFile(forReading: source)
        guard audio.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        // Prefer the date written into the recording (Voice Memos stores it); the file's own
        // creation date is usually when it was shared or exported, not when it was recorded.
        let recorded = await Self.recordingDate(of: source)
        let date = recorded ?? (try? source.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        let filename = "\(digest).\(source.pathExtension.lowercased())"
        let destination = directory.appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(at: source, to: destination)
        }
        return ImportedAudio(filename: filename, digest: digest, date: date,
                             duration: Double(audio.length) / audio.processingFormat.sampleRate,
                             transcript: VoiceMemosTranscript.segments(in: source))
    }

    /// The title stored in the audio file's metadata (Voice Memos writes the memo's name there).
    static func metadataTitle(of url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata) else { return nil }
        for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierTitle) {
            if let title = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
        }
        return nil
    }

    /// The creation date stored in the audio file's metadata, if it has one.
    static func recordingDate(of url: URL) async -> Date? {
        let asset = AVURLAsset(url: url)
        guard let item = try? await asset.load(.creationDate) else { return nil }
        if let date = try? await item.load(.dateValue) { return date }
        guard let text = try? await item.load(.stringValue) else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withFullDate]
        return iso.date(from: String(text.prefix(10)))
    }

    /// Re-encodes a recording at voice quality: mono AAC, 24 kHz, about 40 kbps (roughly 18 MB an hour).
    /// Speech stays clear and the voice measurements keep working; the file is a fraction of the original.
    nonisolated static func compact(_ source: URL, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: compactRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input.processingFormat, to: mono),
              let readBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try? FileManager.default.removeItem(at: destination)
        let output = try AVAudioFile(forWriting: destination, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: compactRate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: compactBitRate,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let capacity = AVAudioFrameCount(Double(readBuffer.frameCapacity) * compactRate / input.processingFormat.sampleRate) + 1024
        var finished = false
        while !finished {
            guard let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: capacity) else { throw CocoaError(.fileReadCorruptFile) }
            var conversionError: NSError?
            let status = converter.convert(to: out, error: &conversionError) { _, inputStatus in
                do {
                    try input.read(into: readBuffer)
                } catch { inputStatus.pointee = .endOfStream; return nil }
                if readBuffer.frameLength == 0 { inputStatus.pointee = .endOfStream; return nil }
                inputStatus.pointee = .haveData
                return readBuffer
            }
            if let conversionError { throw conversionError }
            if out.frameLength > 0 { try output.write(from: out) }
            if status == .endOfStream || status == .error { finished = true }
        }
    }
    static let compactRate = 24_000.0
    static let compactBitRate = 40_000

    func prepare(_ url: URL, temporary: URL) throws -> PreparedAudio {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        var chunks: [URL] = []
        var pitch = PitchTracker(sampleRate: format.sampleRate)
        var squares = 0.0, samples = 0.0, quietFrames = 0.0, totalFrames = 0.0
        let chunkLength = AVAudioFramePosition(format.sampleRate * 45)
        while file.framePosition < file.length {
            let end = min(file.length, file.framePosition + chunkLength)
            let target = temporary.appendingPathComponent("\(chunks.count).caf")
            // Scope closes the output before speech recognition consumes it.
            do {
                let output = try AVAudioFile(forWriting: target, settings: format.settings)
                while file.framePosition < end {
                    try file.read(into: buffer, frameCount: AVAudioFrameCount(min(8192, end - file.framePosition)))
                    guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
                    try output.write(from: buffer)
                    pitch.add(buffer)
                    var energy = 0.0
                    for c in 0..<Int(format.channelCount) {
                        for i in 0..<Int(buffer.frameLength) { let v = Double(channels[c][i]); energy += v * v }
                    }
                    let count = Double(buffer.frameLength) * Double(format.channelCount)
                    squares += energy; samples += count
                    totalFrames += Double(buffer.frameLength)
                    if sqrt(energy / count) < 0.01 { quietFrames += Double(buffer.frameLength) }
                }
            }
            chunks.append(target)
        }
        return PreparedAudio(chunks: chunks, rmsDB: 20 * log10(max(sqrt(squares / max(samples, 1)), 0.000001)),
                             pauseFraction: quietFrames / max(totalFrames, 1), pitch: pitch.summary)
    }
}

