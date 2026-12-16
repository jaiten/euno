import AVFoundation
import Foundation

/// The finer voice measurements: when someone is actually talking, how they pause, how their loudness
/// moves, how clear their voice is, and how pitch and loudness change across the note. All on this iPhone.
enum VoiceAnalysis {
    static let version = 2
    /// Loudness is measured in 50 ms frames.
    static let frameSeconds = 0.05

    struct Result: Equatable {
        var speakingSeconds: Double
        var pausesPerMinute: Double
        var meanPause: Double
        var longestPause: Double
        /// Share of the time between the first and last words that was pauses.
        var pauseFraction: Double
        var speechDB: Double
        var loudnessVariation: Double
        var loudnessShift: Double?
        var pitchHz: Double?
        var pitchRange: Double?
        var pitchShift: Double?
        var clarityDB: Double?
    }

    /// Reads a recording once and measures everything.
    static func measure(_ url: URL) throws -> Result? {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { return nil }
        var tracker = PitchTracker(sampleRate: format.sampleRate)
        let frameLength = max(1, Int(format.sampleRate * frameSeconds))
        var frames: [Double] = [], sum = 0.0, count = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(8192, file.length - file.framePosition)))
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            tracker.add(buffer)
            let channelCount = Int(format.channelCount)
            for i in 0..<Int(buffer.frameLength) {
                var v: Float = 0
                for c in 0..<channelCount { v += channels[c][i] }
                v /= Float(channelCount)
                sum += Double(v * v); count += 1
                if count == frameLength { frames.append(10 * log10(max(sum / Double(count), 1e-12))); sum = 0; count = 0 }
            }
        }
        return analyse(frames: frames, pitches: tracker.pitches, clarity: tracker.clarity, summary: tracker.summary)
    }

    /// The measurements from frame loudness (dB) and the pitch tracker's output, in time order.
    static func analyse(frames: [Double], pitches: [Double], clarity: [Double],
                        summary: (median: Double, rangeSemitones: Double)?) -> Result? {
        guard frames.count >= 20 else { return nil }
        let sorted = frames.sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * q))] }
        let floor = at(0.1), peak = at(0.95)
        // Too little difference between quiet and loud: noise, or no clear speech.
        guard peak - floor >= 8 else { return nil }
        let threshold = floor + max(6, (peak - floor) * 0.3)
        let loud = frames.map { $0 > threshold }
        guard let first = loud.firstIndex(of: true), let last = loud.lastIndex(of: true), last > first else { return nil }

        // Gaps under 0.3 s are part of speech (between syllables and words); longer ones are pauses.
        let minPause = Int((0.3 / frameSeconds).rounded())
        var pauses: [Int] = [], run = 0
        for i in first...last {
            if loud[i] { if run >= minPause { pauses.append(run) }; run = 0 } else { run += 1 }
        }
        let span = Double(last - first + 1) * frameSeconds
        let pauseFrames = pauses.reduce(0, +)
        let speakingSeconds = span - Double(pauseFrames) * frameSeconds

        let speech = (first...last).filter { loud[$0] }.map { frames[$0] }
        let speechMean = speech.reduce(0, +) / Double(speech.count)
        let variation = sqrt(speech.map { ($0 - speechMean) * ($0 - speechMean) }.reduce(0, +) / Double(speech.count))

        // First third of the talking against the last third.
        let third = (last - first + 1) / 3
        var loudnessShift: Double?
        if third > 0 {
            let start = (first..<(first + third)).filter { loud[$0] }.map { frames[$0] }
            let end = ((last - third + 1)...last).filter { loud[$0] }.map { frames[$0] }
            if start.count >= 10, end.count >= 10 {
                loudnessShift = end.reduce(0, +) / Double(end.count) - start.reduce(0, +) / Double(start.count)
            }
        }
        var pitchShift: Double?
        if pitches.count >= 24 {
            let part = pitches.count / 3
            func median(_ v: ArraySlice<Double>) -> Double { let s = v.sorted(); return s[s.count / 2] }
            pitchShift = 12 * log2(median(pitches.suffix(part)) / median(pitches.prefix(part)))
        }
        var clarityDB: Double?
        if clarity.count >= 15 {
            let r = min(0.995, max(0.5, clarity.reduce(0, +) / Double(clarity.count)))
            clarityDB = 10 * log10(r / (1 - r))
        }
        return Result(speakingSeconds: speakingSeconds,
                      pausesPerMinute: Double(pauses.count) / max(span / 60, 1.0 / 6),
                      meanPause: pauses.isEmpty ? 0 : Double(pauseFrames) / Double(pauses.count) * frameSeconds,
                      longestPause: Double(pauses.max() ?? 0) * frameSeconds,
                      pauseFraction: Double(pauseFrames) * frameSeconds / span,
                      speechDB: speechMean, loudnessVariation: variation, loudnessShift: loudnessShift,
                      pitchHz: summary?.median, pitchRange: summary?.rangeSemitones, pitchShift: pitchShift, clarityDB: clarityDB)
    }

    /// Writes a result into a note's features. `words` gives the speaking rate while talking.
    static func apply(_ r: Result?, to features: inout VoiceFeatures, words: Int) {
        features.analysisVersion = version
        features.pitchChecked = true
        guard let r else { return }
        features.articulationRate = r.speakingSeconds > 3 && words > 5 ? Double(words) / (r.speakingSeconds / 60) : nil
        features.pausesPerMinute = r.pausesPerMinute
        features.meanPause = r.meanPause
        features.longestPause = r.longestPause
        features.pauseFraction = r.pauseFraction
        features.speechDB = r.speechDB
        features.loudnessVariation = r.loudnessVariation
        features.loudnessShift = r.loudnessShift
        features.pitchHz = r.pitchHz
        features.pitchRange = r.pitchRange
        features.pitchShift = r.pitchShift
        features.clarityDB = r.clarityDB
    }
}

/// A recording made small enough to send to Afterword AI: 8 kHz mono 16-bit WAV (telephone quality, which
/// keeps tone, sighs and laughter), at most `maxSeconds` long.
enum AudioClip {
    static let rate = 8_000.0
    static let maxSeconds = 170.0

    static func wav(from url: URL, maxSeconds: Double = maxSeconds) throws -> (data: Data, seconds: Double, partial: Bool) {
        let file = try AVAudioFile(forReading: url)
        let input = file.processingFormat
        guard let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output),
              let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 8192) else { throw CocoaError(.fileReadCorruptFile) }
        let limit = Int(rate * maxSeconds)
        var samples = Data()
        samples.reserveCapacity(min(limit, Int(Double(file.length) / input.sampleRate * rate) + 1) * 2)
        var finished = false
        while !finished, samples.count / 2 < limit {
            guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 4096) else { break }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                do {
                    if file.framePosition >= file.length { inputStatus.pointee = .endOfStream; return nil }
                    try file.read(into: source, frameCount: AVAudioFrameCount(min(8192, file.length - file.framePosition)))
                    inputStatus.pointee = source.frameLength > 0 ? .haveData : .endOfStream
                    return source.frameLength > 0 ? source : nil
                } catch { inputStatus.pointee = .endOfStream; return nil }
            }
            if let error { throw error }
            if let channel = out.int16ChannelData, out.frameLength > 0 {
                let count = min(Int(out.frameLength), limit - samples.count / 2)
                samples.append(Data(bytes: channel[0], count: count * 2))
            }
            if status == .endOfStream || status == .error || out.frameLength == 0 { finished = true }
        }
        let seconds = Double(samples.count / 2) / rate
        let total = Double(file.length) / input.sampleRate
        return (header(dataBytes: samples.count) + samples, seconds, total > seconds + 0.5)
    }

    private static func header(dataBytes: Int) -> Data {
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + dataBytes))
        data.append(contentsOf: Array("WAVE".utf8)); data.append(contentsOf: Array("fmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(UInt32(dataBytes))
        return data
    }
}
