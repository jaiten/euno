import AVFoundation
import XCTest
@testable import Afterword

final class AudioCompactionTests: XCTestCase {
    /// A 6-second 44.1 kHz stereo WAV with a voice-like 180 Hz tone, standing in for an imported recording.
    private func makeRecording(at url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(44_100 * 6)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for c in 0..<2 {
            for i in 0..<Int(frames) {
                let t = Double(i) / 44_100
                buffer.floatChannelData![c][i] = Float(0.3 * sin(2 * .pi * 180 * t) + 0.15 * sin(2 * .pi * 360 * t))
            }
        }
        try file.write(from: buffer)
    }

    func testCompactedCopyIsSmallerMonoAndSameLength() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("original.wav")
        let output = folder.appendingPathComponent("small.m4a")
        try makeRecording(at: source)

        try AudioWorker.compact(source, to: output)

        let before = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let after = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        XCTAssertLessThan(after, before / 10)
        let small = try AVAudioFile(forReading: output)
        XCTAssertEqual(small.fileFormat.channelCount, 1)
        XCTAssertEqual(small.fileFormat.sampleRate, AudioWorker.compactRate)
        XCTAssertEqual(Double(small.length) / small.fileFormat.sampleRate, 6, accuracy: 0.2)
        // Still sounds like the voice: the pitch tracker finds the tone around 180 Hz.
        let pitch = try XCTUnwrap(PitchTracker.measure(output))
        XCTAssertEqual(pitch.median, 180, accuracy: 30)
    }
}
