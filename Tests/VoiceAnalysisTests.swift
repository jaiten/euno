import AVFoundation
import XCTest
@testable import Afterword

final class VoiceAnalysisTests: XCTestCase {
    /// Loudness frames (50 ms): speech at -20 dB, silence at -60 dB, laid out from (isSpeech, seconds) pairs.
    private func frames(_ layout: [(Bool, Double)], speech: Double = -20) -> [Double] {
        layout.flatMap { loud, seconds in Array(repeating: loud ? speech : -60, count: Int((seconds / 0.05).rounded())) }
    }

    func testPausesAreFoundBetweenWordsNotAtTheEdges() throws {
        // 1 s of silence, then talk with two real pauses (0.5 s and 2 s) and one tiny gap (0.1 s), then silence.
        let layout: [(Bool, Double)] = [(false, 1), (true, 3), (false, 0.5), (true, 2), (false, 0.1), (true, 2), (false, 2), (true, 3), (false, 1.5)]
        let r = try XCTUnwrap(VoiceAnalysis.analyse(frames: frames(layout), pitches: [], clarity: [], summary: nil))
        XCTAssertEqual(r.longestPause, 2, accuracy: 0.01)
        XCTAssertEqual(r.meanPause, 1.25, accuracy: 0.01)
        XCTAssertEqual(r.speakingSeconds, 10.1, accuracy: 0.06, "the tiny gap counts as speech")
        XCTAssertEqual(r.pauseFraction, 2.5 / 12.6, accuracy: 0.01, "leading and trailing silence aren't pauses")
        XCTAssertEqual(r.pausesPerMinute, 2 / (12.6 / 60), accuracy: 0.2)
        XCTAssertEqual(r.speechDB, -20, accuracy: 0.01)
        XCTAssertEqual(r.loudnessVariation, 0, accuracy: 0.01)
    }

    func testStartToEndChangesAndClarity() throws {
        var loud = frames([(true, 3)], speech: -18) + frames([(true, 3)], speech: -22) + frames([(true, 3)], speech: -26)
        loud = frames([(false, 0.5)]) + loud + frames([(false, 0.5)])
        let pitches = Array(repeating: 200.0, count: 30) + Array(repeating: 180.0, count: 30) + Array(repeating: 160.0, count: 30)
        let r = try XCTUnwrap(VoiceAnalysis.analyse(frames: loud, pitches: pitches, clarity: Array(repeating: 0.9, count: 90),
                                                    summary: (180, 4)))
        XCTAssertEqual(try XCTUnwrap(r.loudnessShift), -8, accuracy: 0.5, "got quieter toward the end")
        XCTAssertEqual(try XCTUnwrap(r.pitchShift), 12 * log2(160.0 / 200), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(r.clarityDB), 10 * log10(0.9 / 0.1), accuracy: 0.01)
        XCTAssertGreaterThan(r.loudnessVariation, 2)

        var features = VoiceFeatures(rmsDB: -30, pauseFraction: 0.3, wordsPerMinute: 120)
        VoiceAnalysis.apply(r, to: &features, words: 45)
        XCTAssertEqual(try XCTUnwrap(features.articulationRate), 45 / (9 / 60), accuracy: 1)
        XCTAssertEqual(features.analysisVersion, VoiceAnalysis.version)
        let lines = VoiceSignals.lines(features, baseline: nil).joined(separator: "\n")
        XCTAssertTrue(lines.contains("Speaking rate while talking: 300 words per minute"), lines)
        XCTAssertTrue(lines.contains("pitch fell about 4 semitones and they got quieter"), lines)
    }

    func testNoiseWithoutSpeechIsNotMeasured() {
        XCTAssertNil(VoiceAnalysis.analyse(frames: Array(repeating: -40, count: 200), pitches: [], clarity: [], summary: nil))
        XCTAssertNil(VoiceAnalysis.analyse(frames: [-20, -60], pitches: [], clarity: [], summary: nil))
    }

    func testComparedWithTheirUsual() {
        var features = VoiceFeatures(rmsDB: -30, pauseFraction: 0.2, wordsPerMinute: 120)
        features.articulationRate = 150; features.pausesPerMinute = 10; features.meanPause = 1.6
        features.speechDB = -20; features.loudnessVariation = 2; features.clarityDB = 6
        let usual = VoiceSignals.Baseline(wordsPerMinute: 140, pauseFraction: 0.15, rmsDB: -30, pitchHz: nil, pitchRange: nil,
                                          articulationRate: 190, pausesPerMinute: 6, meanPause: 0.8,
                                          speechDB: -20, loudnessVariation: 4, clarityDB: 10)
        let lines = VoiceSignals.lines(features, baseline: usual).joined(separator: "\n")
        XCTAssertTrue(lines.contains("slower than usual for them, usually about 190"), lines)
        XCTAssertTrue(lines.contains("longer than usual for them, more often than usual"), lines)
        XCTAssertTrue(lines.contains("Loudness: about their usual"), lines)
        XCTAssertTrue(lines.contains("more even, less expressive"), lines)
        XCTAssertTrue(lines.contains("breathier or rougher"), lines)
    }

    func testRecordingsBecomeSmallWAVClips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tone.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 3)!
        buffer.frameLength = 44_100 * 3
        for c in 0..<2 { for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][i] = 0.3 * sin(Float(i) * 0.05) } }
        try file.write(from: buffer)

        let clip = try AudioClip.wav(from: url, maxSeconds: 2)
        XCTAssertEqual(clip.seconds, 2, accuracy: 0.01)
        XCTAssertTrue(clip.partial)
        XCTAssertEqual(String(data: clip.data.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(clip.data.count, 44 + 16_000 * 2, "8 kHz mono 16-bit")
        let whole = try AudioClip.wav(from: url)
        XCTAssertEqual(whole.seconds, 3, accuracy: 0.05)
        XCTAssertFalse(whole.partial)
    }

    func testAReflectionCanCarryTheRecordingAndWhatWasHeard() async throws {
        MockURLProtocol.reset()
        MockURLProtocol.handler = { _, _ in
            let content = #"{"summary":"You talked about work.","mood":"calm","heard":"You sounded tired but steady."}"#
            return (200, [:], try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]]))
        }
        let config = CloudAI.Configuration(provider: .custom, baseURL: URL(string: "https://ai.example.test/v1")!, model: "m",
                                           apiKey: "k", preferOverApple: true)
        let insight = await Companion.insight(title: "Work", transcript: "Long day at work.", sentiment: 0, cloud: config,
                                              session: MockURLProtocol.session(),
                                              audio: AudioClipInput(wav: Data("RIFF".utf8), seconds: 1, partial: false))
        XCTAssertEqual(insight.heard, "You sounded tired but steady.")
        let messages = try XCTUnwrap(MockURLProtocol.sent.first?.body?["messages"] as? [[String: Any]])
        let parts = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(parts.last?["type"] as? String, "input_audio")
        XCTAssertTrue((messages.first?["content"] as? String)?.contains("You can also hear the recording") == true)
    }
}

final class WeekOverviewFitTests: XCTestCase {
    func testLongOverviewsAreCutCleanlyToTheCard() {
        let short = "You felt calm this week."
        XCTAssertEqual(WeekOverview.fit(short), short)
        let long = "You felt proud and hopeful this week, especially working with coworkers. Earlier you were tired and nervous about the presentation, and calling your sister helped."
        let cut = WeekOverview.fit(long)
        XCTAssertLessThanOrEqual(cut.count, WeekOverview.maxLength)
        XCTAssertTrue(cut.hasPrefix("You felt proud and hopeful this week, especially working with coworkers."), cut)
        XCTAssertTrue(cut.hasSuffix("."), cut)
        let run = "You felt proud and hopeful with a sense of energy and ease while working with coworkers even though earlier you mentioned feeling tired and nervous and relieved about the presentation"
        let fitted = WeekOverview.fit(run)
        XCTAssertLessThanOrEqual(fitted.count, WeekOverview.maxLength)
        XCTAssertTrue(fitted.hasSuffix("."), fitted)
        XCTAssertFalse(fitted.contains("…"))
    }

    func testDefaultTitlesAreReplacedAndAITitlesTidied() {
        var note = VoiceNote(title: "Recording Dec 16 at 1.10 AM", filename: "a.m4a", digest: "a", recordedAt: Date(), duration: 10)
        XCTAssertTrue(note.hasDefaultTitle)
        note.title = "Evening walk"
        XCTAssertFalse(note.hasDefaultTitle)
        note.title = "New Recording 12"
        XCTAssertTrue(note.hasDefaultTitle)
        note.title = "Recording ideas for the band"
        XCTAssertFalse(note.hasDefaultTitle, "a title someone typed is theirs")
        XCTAssertEqual(Companion.cleanTitle("  \"nerves before the call.\" "), "Nerves before the call")
    }
}
