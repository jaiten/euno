import Accelerate
import AVFoundation
import Foundation

/// Estimates the speaking pitch of a recording on this iPhone, from audio fed to it in buffers.
/// Uses normalised autocorrelation on short frames of 8 kHz mono audio, which is plenty for the
/// 60–400 Hz range of speaking voices. Only frames loud and periodic enough to be voiced speech count.
struct PitchTracker {
    static let rate = 8_000.0
    private static let frame = 320            // 40 ms
    private static let hop = 800              // analyse 40 ms of every 100 ms

    private let step: Int
    /// The rate after averaging down, which is only roughly 8 kHz (44.1 kHz / 6 = 7,350 Hz).
    private let rate: Double
    private var pending: [Float] = []
    private var carry: (sum: Float, count: Int) = (0, 0)
    private(set) var pitches: [Double] = []
    /// How periodic each voiced frame was (normalised autocorrelation peak, 0–1). Higher is a clearer, less breathy voice.
    private(set) var clarity: [Double] = []

    init(sampleRate: Double) {
        step = max(1, Int((sampleRate / Self.rate).rounded()))
        rate = sampleRate / Double(step)
    }

    /// Feeds one buffer of audio (any channel count; mixed to mono and averaged down to ~8 kHz).
    mutating func add(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let count = Int(buffer.frameLength), channelCount = Int(buffer.format.channelCount)
        for i in 0..<count {
            var value: Float = 0
            for c in 0..<channelCount { value += channels[c][i] }
            carry.sum += value / Float(channelCount); carry.count += 1
            if carry.count == step { pending.append(carry.sum / Float(step)); carry = (0, 0) }
        }
        while pending.count >= Self.hop {
            if let found = Self.analyse(Array(pending[0..<Self.frame]), sampleRate: rate) {
                pitches.append(found.pitch); clarity.append(found.strength)
            }
            pending.removeFirst(Self.hop)
        }
    }

    /// The pitch of one frame in Hz, or nil when it is quiet or not clearly voiced.
    static func pitch(of samples: [Float], sampleRate: Double = rate) -> Double? { analyse(samples, sampleRate: sampleRate)?.pitch }

    /// The pitch of one frame and how strongly periodic it was, or nil when quiet or unvoiced.
    static func analyse(_ samples: [Float], sampleRate: Double = rate) -> (pitch: Double, strength: Double)? {
        let n = samples.count
        var mean: Float = 0
        vDSP_meanv(samples, 1, &mean, vDSP_Length(n))
        let x = samples.map { $0 - mean }
        var power: Float = 0
        vDSP_measqv(x, 1, &power, vDSP_Length(n))
        guard sqrt(power) > 0.01 else { return nil }
        let lo = Int(sampleRate / 400), hi = min(Int(sampleRate / 60), n / 2)
        guard hi > lo + 2 else { return nil }
        var scores = [Float](repeating: 0, count: hi + 2)
        x.withUnsafeBufferPointer { p in
            for lag in lo...(hi + 1) {
                let length = vDSP_Length(n - lag)
                var cross: Float = 0, a: Float = 0, b: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &cross, length)
                vDSP_svesq(p.baseAddress!, 1, &a, length)
                vDSP_svesq(p.baseAddress! + lag, 1, &b, length)
                scores[lag] = a > 0 && b > 0 ? cross / sqrt(a * b) : 0
            }
        }
        guard let best = scores[lo...hi].max(), best > 0.55 else { return nil }
        // The shortest lag that is nearly as strong as the best one, so a note isn't read an octave low.
        guard let lag = (lo...hi).first(where: { l in
            scores[l] >= best * 0.88 && scores[l] >= scores[max(l - 1, lo)] && scores[l] >= scores[l + 1]
        }) else { return nil }
        // Parabolic interpolation around the peak for a finer estimate.
        let left = Double(scores[max(lag - 1, 0)]), mid = Double(scores[lag]), right = Double(scores[lag + 1])
        let curve = left - 2 * mid + right
        let offset = curve < 0 ? max(-0.5, min(0.5, 0.5 * (left - right) / curve)) : 0
        return (sampleRate / (Double(lag) + offset), Double(best))
    }

    /// Median pitch and how much it moved (10th to 90th percentile, in semitones), or nil with too little voiced speech.
    var summary: (median: Double, rangeSemitones: Double)? {
        guard pitches.count >= 15 else { return nil }
        let sorted = pitches.sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * q))] }
        let median = at(0.5)
        return (median, 12 * log2(at(0.9) / at(0.1)))
    }

    /// Measures the pitch of a whole file, for notes analysed before pitch was measured.
    static func measure(_ url: URL) throws -> (median: Double, rangeSemitones: Double)? {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else { return nil }
        var tracker = PitchTracker(sampleRate: file.processingFormat.sampleRate)
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(8192, file.length - file.framePosition)))
            guard buffer.frameLength > 0 else { break }
            tracker.add(buffer)
        }
        return tracker.summary
    }
}

/// How a note sounded, in words the companion can use: each measurement next to the person's own usual,
/// since "slower than usual for you" means far more than a fixed cutoff.
enum VoiceSignals {
    /// Earlier notes needed before comparing with someone's usual.
    static let baselineMinimum = 3

    struct Baseline: Equatable {
        var wordsPerMinute: Double
        var pauseFraction: Double
        var rmsDB: Double
        var pitchHz: Double?
        var pitchRange: Double?
        var articulationRate: Double? = nil
        var pausesPerMinute: Double? = nil
        var meanPause: Double? = nil
        var speechDB: Double? = nil
        var loudnessVariation: Double? = nil
        var clarityDB: Double? = nil
    }

    /// The person's typical voice, the median of their other notes, or nil with too few.
    static func baseline(excluding id: UUID, in notes: [VoiceNote], limit: Int = 40) -> Baseline? {
        let others = notes.filter { $0.id != id && $0.status == .ready }.sorted { $0.recordedAt > $1.recordedAt }
            .compactMap(\.features).filter { $0.wordsPerMinute > 20 }.prefix(limit)
        guard others.count >= baselineMinimum else { return nil }
        func median(_ values: [Double]) -> Double? {
            guard values.count >= baselineMinimum else { return nil }
            let s = values.sorted(); return s.count.isMultiple(of: 2) ? (s[s.count / 2 - 1] + s[s.count / 2]) / 2 : s[s.count / 2]
        }
        return Baseline(wordsPerMinute: median(others.map(\.wordsPerMinute))!,
                        pauseFraction: median(others.map(\.pauseFraction))!,
                        rmsDB: median(others.map(\.rmsDB))!,
                        pitchHz: median(others.compactMap(\.pitchHz)),
                        pitchRange: median(others.compactMap(\.pitchRange)),
                        articulationRate: median(others.compactMap(\.articulationRate)),
                        pausesPerMinute: median(others.compactMap(\.pausesPerMinute)),
                        meanPause: median(others.compactMap(\.meanPause)),
                        speechDB: median(others.compactMap(\.speechDB)),
                        loudnessVariation: median(others.compactMap(\.loudnessVariation)),
                        clarityDB: median(others.compactMap(\.clarityDB)))
    }

    /// Each measurement in words, next to the person's usual where there is one.
    static func lines(_ f: VoiceFeatures, baseline b: Baseline?) -> [String] {
        var lines: [String] = []
        func usual(_ value: Double, _ base: Double?, up: Double, down: Double, more: String, less: String, show: (Double) -> String) -> String {
            guard let base, base > 0 else { return "" }
            let ratio = value / base
            return ratio > up ? " (\(more) than usual for them, usually about \(show(base)))"
                : ratio < down ? " (\(less) than usual for them, usually about \(show(base)))" : " (about their usual)"
        }
        let wpm = { (v: Double) in "\(Int(v.rounded()))" }
        if let rate = f.articulationRate {
            lines.append("Speaking rate while talking: \(wpm(rate)) words per minute"
                         + usual(rate, b?.articulationRate, up: 1.12, down: 0.88, more: "faster", less: "slower", show: wpm))
        } else {
            var pace = "Pace: \(wpm(f.wordsPerMinute)) words per minute"
            if let b, b.wordsPerMinute > 0 {
                pace += usual(f.wordsPerMinute, b.wordsPerMinute, up: 1.15, down: 0.85, more: "faster", less: "slower", show: wpm)
            } else {
                pace += f.wordsPerMinute < 110 ? " (on the slow side)" : f.wordsPerMinute > 170 ? " (on the fast side)" : " (a moderate pace)"
            }
            lines.append(pace)
        }

        if let perMinute = f.pausesPerMinute, let mean = f.meanPause {
            var line = "Pauses: \(Int(perMinute.rounded())) a minute, about \(String(format: "%.1f", mean)) s each"
            if let longest = f.longestPause, longest >= 2 { line += ", longest \(String(format: "%.1f", longest)) s" }
            var notes: [String] = []
            if let base = b?.meanPause, base > 0 {
                if mean / base > 1.35 { notes.append("longer than usual for them") } else if mean / base < 0.7 { notes.append("shorter than usual for them") }
            }
            if let base = b?.pausesPerMinute, base > 0 {
                if perMinute / base > 1.35 { notes.append("more often than usual") } else if perMinute / base < 0.65 { notes.append("less often than usual") }
            }
            if b?.meanPause != nil { line += notes.isEmpty ? " (about their usual)" : " (\(notes.joined(separator: ", ")))" }
            lines.append(line)
        } else {
            var pauses = "Pauses and silence: \(Int((f.pauseFraction * 100).rounded()))% of the recording"
            if let b {
                let change = f.pauseFraction - b.pauseFraction
                pauses += change > 0.1 ? " (more than usual for them, usually about \(Int((b.pauseFraction * 100).rounded()))%)"
                    : change < -0.1 ? " (less than usual for them, usually about \(Int((b.pauseFraction * 100).rounded()))%)" : " (about their usual)"
            }
            lines.append(pauses)
        }

        if let speech = f.speechDB, let base = b?.speechDB {
            let change = speech - base
            lines.append(change > 4 ? "Loudness: louder than usual for them" : change < -4 ? "Loudness: quieter than usual for them" : "Loudness: about their usual")
        } else if let b, f.speechDB == nil {
            let change = f.rmsDB - b.rmsDB
            lines.append(change > 4 ? "Loudness: louder than usual for them" : change < -4 ? "Loudness: quieter than usual for them" : "Loudness: about their usual")
        }
        if let variation = f.loudnessVariation, let base = b?.loudnessVariation, base > 0 {
            if variation / base < 0.75 { lines.append("Loudness was more even, less expressive than usual for them") }
            else if variation / base > 1.3 { lines.append("Loudness rose and fell more than usual for them") }
        }

        if let pitch = f.pitchHz {
            var line = "Pitch: around \(Int(pitch.rounded())) Hz"
            if let usual = b?.pitchHz {
                let semitones = 12 * log2(pitch / usual)
                line += semitones > 1.5 ? " (higher than usual for them)" : semitones < -1.5 ? " (lower than usual for them)" : " (about their usual)"
            }
            lines.append(line)
        }
        if let range = f.pitchRange {
            var line = "Pitch movement: about \(Int(range.rounded())) semitones"
            if let usual = b?.pitchRange, usual > 0 {
                line += range < usual * 0.75 ? " (flatter, more monotone than usual for them)"
                    : range > usual * 1.3 ? " (more animated, more varied than usual for them)" : " (about their usual)"
            } else {
                line += range < 3 ? " (fairly flat)" : range > 8 ? " (quite animated)" : " (moderately varied)"
            }
            lines.append(line)
        }
        if let clarity = f.clarityDB, let base = b?.clarityDB {
            let change = clarity - base
            if change < -2 { lines.append("Voice quality: breathier or rougher than usual for them") }
            else if change > 2 { lines.append("Voice quality: clearer, steadier than usual for them") }
        }
        var arc: [String] = []
        if let shift = f.pitchShift, abs(shift) >= 1.5 { arc.append("pitch \(shift > 0 ? "rose" : "fell") about \(Int(abs(shift).rounded())) semitones") }
        if let shift = f.loudnessShift, abs(shift) >= 3 { arc.append(shift > 0 ? "they got louder" : "they got quieter") }
        if !arc.isEmpty { lines.append("From the start of the note to the end: " + arc.joined(separator: " and ")) }
        return lines
    }

    /// The whole voice section of the prompt, or "" when there is nothing measured.
    static func prompt(_ lines: [String]) -> String {
        guard !lines.isEmpty else { return "" }
        return "How I sounded (rough on-device measurements of the recording):\n" + lines.map { "- \($0)" }.joined(separator: "\n") + "\n"
    }

    /// How to use voice measurements, shared by every model.
    static let guide = """
        You may also get rough measurements of how the person sounded: speaking rate, pauses, loudness, pitch, \
        voice quality and how these changed from the start of the note to the end, often \
        compared with their own usual. Treat these as faint hints only. Microphones, rooms, reading aloud and \
        background noise all change them, so never infer a feeling from the voice alone, never let it override \
        what they actually said, and never speculate about what a measurement means or what it did to them. \
        Mention the voice only when something is clearly different from their usual and it fits their words, \
        in at most one short, tentative clause, for example "you spoke a little slower than usual". \
        Otherwise don't mention the voice at all.
        """
}
