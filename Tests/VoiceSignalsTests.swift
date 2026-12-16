import AVFoundation
import XCTest
@testable import Afterword

final class VoiceSignalsTests: XCTestCase {
    /// A voiced-sounding frame: a fundamental with two weaker harmonics.
    private func tone(_ hz: Double, count: Int = 320, rate: Double = 8_000, amplitude: Float = 0.3) -> [Float] {
        (0..<count).map { i in
            let t = Double(i) / rate
            return amplitude * Float(sin(2 * .pi * hz * t) + 0.5 * sin(4 * .pi * hz * t) + 0.25 * sin(6 * .pi * hz * t))
        }
    }

    func testPitchFindsTheFundamental() {
        for hz in [90.0, 140, 210, 300] {
            let found = PitchTracker.pitch(of: tone(hz))
            XCTAssertNotNil(found, "\(hz) Hz")
            XCTAssertEqual(found ?? 0, hz, accuracy: hz * 0.04, "\(hz) Hz")
        }
    }

    func testSilenceAndNoiseHaveNoPitch() {
        XCTAssertNil(PitchTracker.pitch(of: [Float](repeating: 0, count: 320)))
        var generator = SystemRandomNumberGenerator()
        let noise = (0..<320).map { _ in Float.random(in: -0.3...0.3, using: &generator) }
        XCTAssertNil(PitchTracker.pitch(of: noise))
    }

    func testTrackerSummarisesAStreamOfBuffers() throws {
        let rate = 44_100.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        var tracker = PitchTracker(sampleRate: rate)
        // Three seconds gliding from 150 to 200 Hz, fed in 4096-frame buffers.
        let total = Int(rate * 3)
        var phase = 0.0, written = 0
        while written < total {
            let n = min(4096, total - written)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)))
            buffer.frameLength = AVAudioFrameCount(n)
            for i in 0..<n {
                let hz = 150 + 50 * Double(written + i) / Double(total)
                phase += 2 * .pi * hz / rate
                buffer.floatChannelData![0][i] = Float(0.3 * (sin(phase) + 0.4 * sin(2 * phase)))
            }
            tracker.add(buffer); written += n
        }
        let summary = try XCTUnwrap(tracker.summary)
        XCTAssertEqual(summary.median, 175, accuracy: 10)
        XCTAssertGreaterThan(summary.rangeSemitones, 2)
        XCTAssertLessThan(summary.rangeSemitones, 6)
    }

    private func note(_ wpm: Double, pause: Double = 0.2, db: Double = -30, pitch: Double? = 180, range: Double? = 6) -> VoiceNote {
        var note = VoiceNote(title: "n", filename: "f", digest: UUID().uuidString, recordedAt: Date(), duration: 60)
        note.status = .ready
        note.features = VoiceFeatures(rmsDB: db, pauseFraction: pause, wordsPerMinute: wpm, pitchHz: pitch, pitchRange: range, pitchChecked: true)
        return note
    }

    func testComparesWithThePersonsUsual() throws {
        let history = [note(150), note(160), note(155), note(145)]
        let current = note(110, pause: 0.45, db: -37, pitch: 150, range: 3)
        let baseline = try XCTUnwrap(VoiceSignals.baseline(excluding: current.id, in: history + [current]))
        XCTAssertEqual(baseline.wordsPerMinute, 152.5)
        let lines = VoiceSignals.lines(current.features!, baseline: baseline).joined(separator: "\n")
        XCTAssertTrue(lines.contains("slower than usual"), lines)
        XCTAssertTrue(lines.contains("more than usual"), lines)
        XCTAssertTrue(lines.contains("quieter than usual"), lines)
        XCTAssertTrue(lines.contains("lower than usual"), lines)
        XCTAssertTrue(lines.contains("flatter"), lines)
    }

    func testWithoutEnoughHistoryUsesPlainDescriptions() {
        let current = note(100, pitch: nil, range: nil)
        XCTAssertNil(VoiceSignals.baseline(excluding: current.id, in: [note(150), current]))
        let lines = VoiceSignals.lines(current.features!, baseline: nil)
        XCTAssertEqual(lines.count, 2, "pace and pauses only: no loudness without a baseline, no pitch when unmeasured")
        XCTAssertTrue(lines[0].contains("slow side"))
    }

    func testVoiceGoesIntoTheNotePrompt() {
        var context = CompanionContext()
        context.voice = ["Pace: 110 words per minute (slower than usual for them, usually about 150)"]
        let prompt = Companion.notePrompt(title: "Walk", transcript: "Long day.", recordedAt: nil, context: context, limit: 1_000)
        XCTAssertTrue(prompt.contains("How I sounded"))
        XCTAssertTrue(prompt.contains("slower than usual"))
        XCTAssertFalse(Companion.notePrompt(title: "Walk", transcript: "Long day.", recordedAt: nil, context: .init(), limit: 1_000)
            .contains("How I sounded"))
    }

    func testOldFeaturesStillDecode() throws {
        let json = #"{"rmsDB":-30,"pauseFraction":0.2,"wordsPerMinute":140}"#.data(using: .utf8)!
        let features = try JSONDecoder().decode(VoiceFeatures.self, from: json)
        XCTAssertNil(features.pitchHz)
        XCTAssertNil(features.pitchChecked)
    }
}
