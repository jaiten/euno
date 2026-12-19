import AVFoundation
import Foundation

/// What a recording sounds like, for telling whether two files hold the same one.
///
/// A file's digest covers everything in it, so Voice Memos exporting a memo again after it was renamed or transcribed
/// gives a different digest for the same sound. This compares the sound instead: how loud the opening half minute is,
/// moment by moment, overall and in its higher tones. That survives renaming and re-encoding; two different
/// recordings, even of the same length and voice, differ almost everywhere.
struct SoundPrint: Sendable {
    /// Loudness in decibels every 20 ms: the whole sound, and its higher tones.
    let level: [Float]
    let bright: [Float]

    static let seconds = 30.0
    private static let rate = 8_000.0, hop = 160
    /// Quieter than this is background, which re-encoding changes freely, so it isn't compared.
    private static let quiet: Float = -50
    /// Recordings whose lengths differ by more than this aren't the same one.
    static let lengthTolerance = 0.3

    init?(url: URL) {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: mono),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192),
              let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 8_192) else { return nil }
        var samples: [Float] = []
        let wanted = Int(Self.seconds * Self.rate)
        while samples.count < wanted {
            var problem: NSError?
            let status = converter.convert(to: output, error: &problem) { _, state in
                guard (try? file.read(into: input)) != nil, input.frameLength > 0 else { state.pointee = .endOfStream; return nil }
                state.pointee = .haveData
                return input
            }
            guard problem == nil, status != .error, let data = output.floatChannelData else { return nil }
            samples += UnsafeBufferPointer(start: data[0], count: Int(output.frameLength))
            if status == .endOfStream { break }
        }
        self.init(samples: samples.prefix(wanted))
    }

    private init?(samples: ArraySlice<Float>) {
        var whole: [Float] = [], high: [Float] = []
        var previous: Float = 0, index = samples.startIndex
        while index + Self.hop <= samples.endIndex {
            var a: Float = 0, b: Float = 0
            for sample in samples[index..<index + Self.hop] {
                a += sample * sample
                b += (sample - previous) * (sample - previous)
                previous = sample
            }
            whole.append(a / Float(Self.hop)); high.append(b / Float(Self.hop))
            index += Self.hop
        }
        guard whole.count >= 10 else { return nil }
        level = Self.smoothed(whole); bright = Self.smoothed(high)
    }

    /// Averages over 100 ms, so a copy that starts a few milliseconds later still lines up.
    private static func smoothed(_ energy: [Float]) -> [Float] {
        energy.indices.map { i in
            let near = energy[max(0, i - 2)...min(energy.count - 1, i + 2)]
            return 10 * log10(max(near.reduce(0, +) / Float(near.count), 1e-10))
        }
    }

    /// Whether both sound the same. With too little sound to tell, they count as different: a spare copy is better than a lost note.
    func matches(_ other: SoundPrint) -> Bool {
        // Encoders add a little silence at the start, so try small shifts either way (up to 120 ms).
        for shift in -6...6 {
            var levels: [Float] = [], brights: [Float] = []
            for i in level.indices {
                let j = i + shift
                guard other.level.indices.contains(j), max(level[i], other.level[j]) > Self.quiet else { continue }
                levels.append(abs(level[i] - other.level[j])); brights.append(abs(bright[i] - other.bright[j]))
            }
            guard levels.count >= 15 else { continue }
            if Self.middle(levels) < 1, Self.middle(brights) < 1.5 { return true }
        }
        return false
    }

    private static func middle(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }
}

/// Remembers sound prints while the app is open, so checking many recordings reads each file once.
actor SoundPrints {
    private var known: [String: SoundPrint] = [:]

    struct Recording: Sendable { var url: URL; var duration: Double; var key: String }

    private func print(_ recording: Recording) -> SoundPrint? {
        if let found = known[recording.key] { return found }
        let made = SoundPrint(url: recording.url)
        known[recording.key] = made
        return made
    }

    func same(_ a: Recording, _ b: Recording) -> Bool {
        guard abs(a.duration - b.duration) <= SoundPrint.lengthTolerance, let first = print(a), let second = print(b) else { return false }
        return first.matches(second)
    }

    /// The first of `others` that holds the same recording.
    func match(for recording: Recording, in others: [Recording]) -> Int? {
        others.firstIndex { same(recording, $0) }
    }
}
