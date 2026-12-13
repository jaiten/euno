import Foundation

/// Loudness (ITU-R BS.1770 K-weighted) and pitch (YIN) measurements.
enum Prosody {
    // MARK: Loudness

    /// K-weighted signal: a +4 dB high shelf near 1.5 kHz followed by a 38 Hz high-pass,
    /// with coefficients derived for the given sample rate.
    static func kWeighted(_ samples: [Float], sampleRate: Int) -> [Float] {
        let fs = Double(sampleRate)
        var shelf: Biquad
        do {
            let gain = 4.0, q = 1 / 2.0.squareRoot(), fc = 1500.0
            let a = pow(10, gain / 40), w0 = 2 * Double.pi * fc / fs
            let alpha = sin(w0) / (2 * q), c = cos(w0), sa = 2 * a.squareRoot() * alpha
            shelf = Biquad(b0: a * ((a + 1) + (a - 1) * c + sa), b1: -2 * a * ((a - 1) + (a + 1) * c),
                           b2: a * ((a + 1) + (a - 1) * c - sa), a0: (a + 1) - (a - 1) * c + sa,
                           a1: 2 * ((a - 1) - (a + 1) * c), a2: (a + 1) - (a - 1) * c - sa)
        }
        var highPass: Biquad
        do {
            let q = 0.5, fc = 38.0, w0 = 2 * Double.pi * fc / fs
            let alpha = sin(w0) / (2 * q), c = cos(w0)
            highPass = Biquad(b0: (1 + c) / 2, b1: -(1 + c), b2: (1 + c) / 2, a0: 1 + alpha, a1: -2 * c, a2: 1 - alpha)
        }
        return samples.map { Float(highPass.process(shelf.process(Double($0)))) }
    }

    /// Gated loudness of a K-weighted span: 400 ms blocks with 75% overlap, −70 LUFS absolute
    /// gate and −10 LU relative gate. Spans shorter than one block are measured as a single block.
    static func gatedLoudness(_ weighted: ArraySlice<Float>, sampleRate: Int) -> Double? {
        guard !weighted.isEmpty else { return nil }
        let block = Int(0.4 * Double(sampleRate)), step = block / 4
        var powers: [Double] = []
        if weighted.count <= block {
            powers.append(meanSquare(weighted))
        } else {
            var start = weighted.startIndex
            while start + block <= weighted.endIndex {
                powers.append(meanSquare(weighted[start..<(start + block)]))
                start += step
            }
        }
        func lufs(_ power: Double) -> Double { -0.691 + 10 * log10(max(power, 1e-20)) }
        let absolute = powers.filter { lufs($0) > -70 }
        guard !absolute.isEmpty else { return nil }
        let threshold = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let relative = absolute.filter { lufs($0) > threshold }
        return lufs(relative.reduce(0, +) / Double(relative.count))
    }

    static func level(_ samples: ArraySlice<Float>) -> (rmsDbfs: Double, peakDbfs: Double) {
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        return (10 * log10(max(meanSquare(samples), 1e-12)), 20 * log10(max(Double(peak), 1e-6)))
    }

    private static func meanSquare(_ samples: ArraySlice<Float>) -> Double {
        var sum: Double = 0
        for s in samples { sum += Double(s) * Double(s) }
        return sum / Double(max(samples.count, 1))
    }

    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        init(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
            self.b0 = b0 / a0; self.b1 = b1 / a0; self.b2 = b2 / a0; self.a1 = a1 / a0; self.a2 = a2 / a0
        }
        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    // MARK: Pitch

    struct PitchSettings {
        var minimumHz = 60.0
        var maximumHz = 400.0
        var windowSeconds = 0.04
        var hopSeconds = 0.02
        /// YIN cumulative-mean-normalized difference threshold.
        var threshold = 0.15
        /// Frames whose best normalized difference stays above this are treated as unvoiced.
        var maximumAperiodicity = 0.35
        /// Pitch is tracked on audio decimated to this rate (enough for a 400 Hz ceiling, and 4× cheaper).
        var analysisRate = 8000
    }

    /// Audio prepared once per recording for pitch tracking.
    struct PitchTrack {
        let samples: [Float]
        let sampleRate: Int
    }

    static func pitchTrack(_ samples: [Float], sampleRate: Int, settings: PitchSettings = .init()) -> PitchTrack {
        let factor = max(1, sampleRate / settings.analysisRate)
        guard factor > 1 else { return PitchTrack(samples: samples, sampleRate: sampleRate) }
        // Windowed-sinc low-pass at 0.45 of the new Nyquist, then keep every `factor`-th sample.
        let taps = 8 * factor + 1, center = taps / 2
        let cutoff = 0.45 / Double(factor)
        var kernel = (0..<taps).map { i -> Double in
            let n = Double(i - center)
            let sinc = n == 0 ? 2 * cutoff : sin(2 * Double.pi * cutoff * n) / (Double.pi * n)
            return sinc * (0.54 - 0.46 * cos(2 * Double.pi * Double(i) / Double(taps - 1)))
        }
        let sum = kernel.reduce(0, +)
        kernel = kernel.map { $0 / sum }
        let outCount = samples.count / factor
        var out = [Float](repeating: 0, count: outCount)
        samples.withUnsafeBufferPointer { x in
            for o in 0..<outCount {
                let c = o * factor
                var acc = 0.0
                for k in 0..<taps {
                    let i = c + k - center
                    if i >= 0 && i < x.count { acc += kernel[k] * Double(x[i]) }
                }
                out[o] = Float(acc)
            }
        }
        return PitchTrack(samples: out, sampleRate: sampleRate / factor)
    }

    /// Fundamental-frequency estimates (Hz) for frames inside `regions`; nil marks an unvoiced frame.
    static func pitches(_ track: PitchTrack, regions: [TimeSpan], settings: PitchSettings = .init()) -> [Double?] {
        let fs = Double(track.sampleRate)
        let window = Int(settings.windowSeconds * fs), hop = Int(settings.hopSeconds * fs)
        let minLag = max(2, Int(fs / settings.maximumHz)), maxLag = min(window - 1, Int(fs / settings.minimumHz))
        guard window > 0, hop > 0, maxLag > minLag else { return [] }
        var results: [Double?] = []
        var difference = [Double](repeating: 0, count: maxLag + 2)
        track.samples.withUnsafeBufferPointer { x in
            for region in regions {
                var start = Int(region.start * fs)
                let end = min(Int(region.end * fs), x.count)
                // The lag search reads up to maxLag + 1 samples past the window.
                while start + window <= end && start + window + maxLag + 1 <= x.count {
                    results.append(yin(x, start: start, window: window, minLag: minLag, maxLag: maxLag,
                                       settings: settings, sampleRate: fs, difference: &difference))
                    start += hop
                }
            }
        }
        return results
    }

    private static func yin(_ x: UnsafeBufferPointer<Float>, start: Int, window: Int, minLag: Int, maxLag: Int,
                            settings: PitchSettings, sampleRate fs: Double, difference d: inout [Double]) -> Double? {
        var energy: Float = 0
        for i in start..<(start + window) { energy += x[i] * x[i] }
        guard energy / Float(window) > 1e-7 else { return nil }
        for lag in 1...maxLag + 1 {
            var sum: Float = 0
            for i in start..<(start + window) {
                let delta = x[i] - x[i + lag]
                sum += delta * delta
            }
            d[lag] = Double(sum)
        }
        // Cumulative mean normalized difference, in place.
        var running = 0.0
        for lag in 1...maxLag + 1 {
            running += d[lag]
            d[lag] = running > 0 ? d[lag] * Double(lag) / running : 1
        }
        var chosen: Int?
        var lag = minLag
        while lag <= maxLag {
            if d[lag] < settings.threshold {
                while lag + 1 <= maxLag && d[lag + 1] < d[lag] { lag += 1 }
                chosen = lag
                break
            }
            lag += 1
        }
        if chosen == nil {
            let best = (minLag...maxLag).min { d[$0] < d[$1] }!
            guard d[best] < settings.maximumAperiodicity else { return nil }
            chosen = best
        }
        let tau = chosen!
        // Parabolic interpolation around the minimum.
        let s0 = d[tau - 1], s1 = d[tau], s2 = d[tau + 1]
        let denominator = s0 - 2 * s1 + s2
        let refined = Double(tau) + (abs(denominator) > 1e-12 ? 0.5 * (s0 - s2) / denominator : 0)
        let hz = fs / refined
        return hz >= settings.minimumHz && hz <= settings.maximumHz ? hz : nil
    }

    static func pitchStats(_ estimates: [Double?]) -> VoiceAnalysisReport.Pitch? {
        let voiced = estimates.compactMap { $0 }.sorted()
        guard voiced.count >= 5 else { return nil }
        let p10 = SpeechActivity.percentile(voiced, 0.1), p90 = SpeechActivity.percentile(voiced, 0.9)
        return .init(medianHz: SpeechActivity.percentile(voiced, 0.5), p10Hz: p10, p90Hz: p90,
                     rangeSemitones: 12 * log2(p90 / p10), voicedShare: Double(voiced.count) / Double(estimates.count))
    }
}
