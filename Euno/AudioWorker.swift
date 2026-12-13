import AVFoundation
import CryptoKit
import Foundation

struct ImportedAudio { let filename: String; let digest: String; let date: Date; let duration: Double }

actor AudioWorker {
    static let shared = AudioWorker()
    func importFile(_ source: URL, into directory: URL) throws -> ImportedAudio {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let audio = try AVAudioFile(forReading: source)
        guard audio.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let date = (try? source.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        let filename = "\(digest).\(source.pathExtension.lowercased())"
        let destination = directory.appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(at: source, to: destination)
        }
        return ImportedAudio(filename: filename, digest: digest, date: date,
                             duration: Double(audio.length) / audio.processingFormat.sampleRate)
    }

    /// Decodes any AVFoundation-readable file to 16 kHz mono Float samples and runs the acoustic analysis
    /// (silence trim, pause segmentation, loudness, pitch) off the main actor.
    func analyze(_ url: URL, settings: SpeechActivitySettings = .init()) throws -> (samples: [Float], analysis: AcousticAnalysis) {
        let samples = try decode(url, sampleRate: 16000)
        return (samples, VoiceAnalyzer.analyze(samples, sampleRate: 16000, settings: settings))
    }

    func decode(_ url: URL, sampleRate: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let input = file.processingFormat
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output),
              let inBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 16384),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(16384 * sampleRate / input.sampleRate) + 1024)
        else { throw CocoaError(.fileReadCorruptFile) }
        // Stereo and multichannel sources are mixed down to one channel.
        converter.downmix = true
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * sampleRate / input.sampleRate) + 1024)
        var finished = false
        var readError: Error?
        while true {
            outBuffer.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: outBuffer, error: &conversionError) { _, inputStatus in
                if finished || file.framePosition >= file.length { finished = true; inputStatus.pointee = .endOfStream; return nil }
                do {
                    try file.read(into: inBuffer, frameCount: inBuffer.frameCapacity)
                } catch { readError = error; finished = true; inputStatus.pointee = .endOfStream; return nil }
                if inBuffer.frameLength == 0 { finished = true; inputStatus.pointee = .endOfStream; return nil }
                inputStatus.pointee = .haveData
                return inBuffer
            }
            if let error = conversionError ?? readError { throw error }
            if outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
            }
            if status == .endOfStream || status == .error || (finished && outBuffer.frameLength == 0) { break }
        }
        guard !samples.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return samples
    }
}
