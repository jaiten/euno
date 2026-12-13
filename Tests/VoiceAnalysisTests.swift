import XCTest
@testable import Euno

final class VoiceAnalysisTests: XCTestCase {
    let rate = 16000

    /// A voiced "vowel": fundamental plus two harmonics.
    func tone(_ seconds: Double, hz: Double = 180, amplitude: Float = 0.25) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { i in
            let t = Double(i) / Double(rate)
            let v = sin(2 * .pi * hz * t) + 0.5 * sin(4 * .pi * hz * t) + 0.25 * sin(6 * .pi * hz * t)
            return Float(v / 1.75) * amplitude
        }
    }

    /// Low background noise so the detector sees a realistic floor.
    func silence(_ seconds: Double, seed: UInt64 = 1) -> [Float] {
        var state = seed
        return (0..<Int(seconds * Double(rate))).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.002
        }
    }

    final class FakeTranscriber: SegmentTranscriber {
        let name = "fake"
        var texts: [String]
        var calls: [Int] = []
        init(_ texts: [String]) { self.texts = texts }
        func transcribe(_ samples: [Float], sampleRate: Int) async throws -> String {
            calls.append(samples.count)
            return texts.isEmpty ? "" : texts.removeFirst()
        }
    }

    func testTrimsSilenceAndSplitsAtLongPausesOnly() {
        // 1 s silence, 2 s speech, 0.3 s gap, 1 s speech, 1.5 s pause, 2 s speech, 2 s silence.
        let audio = silence(1) + tone(2) + silence(0.3, seed: 2) + tone(1) + silence(1.5, seed: 3) + tone(2) + silence(2, seed: 4)
        let analysis = VoiceAnalyzer.analyze(audio, sampleRate: rate)
        XCTAssertEqual(analysis.segments.count, 2)
        let first = analysis.segments[0].plan, second = analysis.segments[1].plan
        XCTAssertEqual(first.speech.start, 1.0, accuracy: 0.05)
        XCTAssertEqual(first.speech.end, 4.3, accuracy: 0.05)
        XCTAssertEqual(first.internalPauses.count, 1)
        XCTAssertEqual(first.internalPauses[0], 0.3, accuracy: 0.05)
        XCTAssertEqual(second.speech.start, 5.8, accuracy: 0.05)
        XCTAssertEqual(second.speech.end, 7.8, accuracy: 0.05)
        // Recognizer audio is padded but never runs into the neighbouring segment.
        XCTAssertLessThan(first.audio.end, second.audio.start)
        XCTAssertEqual(first.audio.start, 0.85, accuracy: 0.05)

        let report = VoiceAnalyzer.report(analysis, texts: ["one two three four five six", "seven eight"], filename: "a.m4a", transcriber: "fake")
        XCTAssertEqual(report.trim.leadingSilence, 1.0, accuracy: 0.05)
        XCTAssertEqual(report.trim.trailingSilence, 2.0, accuracy: 0.05)
        XCTAssertEqual(report.segments[1].pauseBefore ?? 0, 1.5, accuracy: 0.05)
        XCTAssertNil(report.segments[0].pauseBefore)
        // 6 words over 3.3 s of span, 3.0 s of speech.
        XCTAssertEqual(report.segments[0].wordsPerMinute ?? 0, 6 / 3.3 * 60, accuracy: 3)
        XCTAssertEqual(report.segments[0].articulationWordsPerMinute ?? 0, 6 / 3.0 * 60, accuracy: 4)
        XCTAssertEqual(report.segments[0].speakingShare, 3.0 / 3.3, accuracy: 0.03)
        XCTAssertEqual(report.summary.totalWords, 8)
        XCTAssertEqual(report.summary.speechSpan, 6.8, accuracy: 0.08)
        XCTAssertEqual(report.summary.speakingShare, 5.0 / 6.8, accuracy: 0.03)
        XCTAssertEqual(report.summary.pausesBetweenSegments.count, 1)
    }

    func testDigitalSilenceDoesNotHideRoomNoisePauses() {
        // Exact zeros around the note (as from an editor) must not drag the threshold down to the room noise.
        let roomNoise = silence(0.4, seed: 9).map { $0 * 15 } // about −50 dBFS
        let audio = [Float](repeating: 0, count: rate) + tone(2) + roomNoise + tone(2) + [Float](repeating: 0, count: rate)
        let segments = VoiceAnalyzer.analyze(audio, sampleRate: rate).segments
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].plan.internalPauses.count, 1)
        XCTAssertEqual(segments[0].plan.internalPauses.first ?? 0, 0.4, accuracy: 0.05)
    }

    func testPitchAndLoudnessMeasurements() throws {
        let audio = silence(0.5) + tone(2, hz: 150) + silence(1) + tone(2, hz: 240) + silence(0.5)
        let analysis = VoiceAnalyzer.analyze(audio, sampleRate: rate)
        XCTAssertEqual(analysis.segments.count, 2)
        let low = try XCTUnwrap(analysis.segments[0].pitch), high = try XCTUnwrap(analysis.segments[1].pitch)
        XCTAssertEqual(low.medianHz, 150, accuracy: 3)
        XCTAssertEqual(high.medianHz, 240, accuracy: 4)
        XCTAssertLessThan(low.rangeSemitones, 0.5)
        XCTAssertGreaterThan(low.voicedShare, 0.9)
        XCTAssertNotNil(analysis.segments[0].loudness.lufs)
        XCTAssertLessThan(analysis.segments[0].loudness.peakDbfs, -11)
    }

    func testKWeightedLoudnessMatchesReferenceSine() throws {
        // BS.1770: a 0 dBFS 997 Hz sine reads about −3 LUFS (single channel).
        let sine = (0..<(rate * 3)).map { Float(sin(2 * Double.pi * 997 * Double($0) / 16000)) }
        let lufs = try XCTUnwrap(Prosody.gatedLoudness(Prosody.kWeighted(sine, sampleRate: rate)[...], sampleRate: rate))
        XCTAssertEqual(lufs, -3.0, accuracy: 0.4)
        let quieter = sine.map { $0 * 0.1 }
        let quietLufs = try XCTUnwrap(Prosody.gatedLoudness(Prosody.kWeighted(quieter, sampleRate: rate)[...], sampleRate: rate))
        XCTAssertEqual(lufs - quietLufs, 20, accuracy: 0.1)
    }

    func testLongSpeechIsCappedForWhisperWindow() {
        // 40 s with short 0.4 s breaths every 8 s: no pause long enough to split, but over the 28 s cap.
        var audio = silence(0.5)
        for i in 0..<5 { audio += tone(8) + silence(i == 2 ? 0.5 : 0.4, seed: UInt64(i + 5)) }
        let segments = VoiceAnalyzer.analyze(audio, sampleRate: rate).segments
        XCTAssertGreaterThan(segments.count, 1)
        for segment in segments { XCTAssertLessThanOrEqual(segment.plan.speech.duration, 28.01) }
        // Split lands on the longest breath (the 0.5 s one after the third burst).
        XCTAssertEqual(segments[0].plan.speech.end, 0.5 + 3 * 8 + 0.8, accuracy: 0.1)

        // One unbroken 61 s region is cut evenly.
        let monologue = VoiceAnalyzer.analyze(silence(0.5) + tone(61) + silence(0.5), sampleRate: rate).segments
        XCTAssertEqual(monologue.count, 3)
        for segment in monologue { XCTAssertLessThanOrEqual(segment.plan.speech.duration, 28.01) }
    }

    func testSilentRecordingProducesEmptyReport() async throws {
        let transcriber = FakeTranscriber([])
        let report = try await VoiceAnalyzer.run(silence(3), sampleRate: rate, filename: "quiet.wav", transcriber: transcriber)
        XCTAssertTrue(report.segments.isEmpty)
        XCTAssertTrue(transcriber.calls.isEmpty)
        XCTAssertNil(report.trim.speechStart)
        XCTAssertEqual(report.summary.paceTrend, .insufficientData)
        XCTAssertNil(report.summary.wordsPerMinute)
    }

    func testRunSendsPaddedSegmentsAndBuildsPaceTimeline() async throws {
        var audio = silence(0.5)
        for _ in 0..<12 { audio += tone(4) + silence(1) }
        // Speech speeds up: 6, 7, ..., 17 words per 4 s segment.
        let texts = (0..<12).map { n in Array(repeating: "word", count: 6 + n).joined(separator: " ") }
        let transcriber = FakeTranscriber(texts)
        let report = try await VoiceAnalyzer.run(audio, sampleRate: rate, filename: "talk.m4a", transcriber: transcriber)
        XCTAssertEqual(report.segments.count, 12)
        XCTAssertEqual(transcriber.calls.count, 12)
        XCTAssertEqual(Double(transcriber.calls[0]) / Double(rate), 4.3, accuracy: 0.06)
        XCTAssertEqual(report.summary.paceTrend, .speedingUp)
        XCTAssertGreaterThan(report.summary.paceTrendWordsPerMinutePerMinute ?? 0, 0)
        XCTAssertGreaterThan(report.summary.lastThirdWordsPerMinute ?? 0, report.summary.firstThirdWordsPerMinute ?? .infinity)
        XCTAssertEqual(report.summary.fastestSegment, 11)
        XCTAssertEqual(report.summary.slowestSegment, 0)
        XCTAssertEqual(report.summary.binSeconds, 15)
        XCTAssertEqual(report.summary.timeline.count, 4)
        let binnedWords = report.summary.timeline.reduce(0) { $0 + $1.words }
        XCTAssertEqual(binnedWords, Double(report.summary.totalWords), accuracy: 0.5)
        XCTAssertEqual(report.summary.timeline[0].start, report.segments[0].start, accuracy: 0.001)
    }

    func testReportJSONUsesSnakeCaseAndRoundTrips() throws {
        let audio = silence(0.5) + tone(2) + silence(1) + tone(2) + silence(0.5)
        let analysis = VoiceAnalyzer.analyze(audio, sampleRate: rate)
        let report = VoiceAnalyzer.report(analysis, texts: ["hello there", "and goodbye"], filename: "a.m4a",
                                          transcriber: "fake", generatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let data = try VoiceAnalysisReport.encoder.encode(report)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        for key in ["\"words_per_minute\"", "\"speaking_share\"", "\"pause_before\"", "\"rms_dbfs\"", "\"median_hz\"",
                    "\"loudness_lufs\"", "\"pace_trend\"", "\"schema_version\"", "\"split_pause_seconds\"", "\"minimum_snr_decibels\""] {
            XCTAssertTrue(json.contains(key), "missing \(key)")
        }
        XCTAssertTrue(json.contains("2023-11-14T22:13:20Z"))
        // Unmeasurable values are explicit nulls, so every report has the same keys.
        XCTAssertTrue(json.contains("\"pause_before\" : null"))
        XCTAssertEqual(try VoiceAnalysisReport.decoder.decode(VoiceAnalysisReport.self, from: data), report)

        let features = VoiceFeatures(report)
        XCTAssertEqual(features.wordsPerMinute, report.summary.wordsPerMinute ?? -1, accuracy: 0.001)
        XCTAssertEqual(features.pauseFraction, 1 - report.summary.speakingShare, accuracy: 0.001)
        XCTAssertEqual(features.rmsDB, report.segments[0].loudness.rmsDbfs, accuracy: 0.5)
    }

    func testWordCountIgnoresPunctuationTokens() {
        XCTAssertEqual(VoiceAnalyzer.wordCount("Well — I think, um... it's fine 2 go."), 8)
        XCTAssertEqual(VoiceAnalyzer.wordCount("  "), 0)
    }

    func testWAVHeader() {
        let data = WAV.encode([0, 1, -1], sampleRate: 16000)
        XCTAssertEqual(data.count, 50)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(data[40], 6)
    }

    #if canImport(SherpaOnnxC)
    /// Runs only when EUNO_WHISPER_MODEL_DIR points at an extracted sherpa-onnx Whisper model
    /// (and optionally EUNO_WHISPER_TEST_WAV at a 16 kHz mono 16-bit WAV).
    func testWhisperTranscribesSampleWhenModelAvailable() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["EUNO_WHISPER_MODEL_DIR"].map(URL.init(fileURLWithPath:)) else {
            throw XCTSkip("Set EUNO_WHISPER_MODEL_DIR to run the Whisper integration test")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        func file(_ suffix: String) throws -> URL { dir.appendingPathComponent(try XCTUnwrap(files.first { $0.hasSuffix(suffix) })) }
        let transcriber = try WhisperTranscriber(model: .init(encoder: try file("encoder.int8.onnx"), decoder: try file("decoder.int8.onnx"),
                                                              tokens: try file("tokens.txt")))
        let wav = try Data(contentsOf: URL(fileURLWithPath: env["EUNO_WHISPER_TEST_WAV"] ?? dir.appendingPathComponent("test_wavs/0.wav").path))
        let samples = stride(from: 44, to: wav.count - 1, by: 2).map { i in
            Float(Int16(bitPattern: UInt16(wav[i]) | UInt16(wav[i + 1]) << 8)) / 32768
        }
        let report = try await VoiceAnalyzer.run(samples, sampleRate: 16000, filename: "0.wav", transcriber: transcriber)
        let text = report.segments.map(\.text).joined(separator: " ").lowercased()
        XCTAssertTrue(text.contains("yellow lamps"), text)
        XCTAssertGreaterThan(report.summary.wordsPerMinute ?? 0, 60)
    }
    #endif
}
