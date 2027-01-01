import Accelerate
import AVFoundation

/// The words a person goes by, out loud.
struct SpokenNames: Hashable {
    /// Names, full and first alone.
    var names: [String]
    /// "My sister", when no name was said.
    var roles: [String] = []
    var all: [String] { names + roles }
}

/// The moment a note says someone's name: the words around it, and where in the recording they are.
struct SpokenMoment: Equatable {
    /// A place in the recording: this far (0 to 1, by letters) through a phrase that runs from `start` to `end`.
    struct Place: Equatable {
        var start: Double, end: Double, share: Double
        var length: Double { end - start }

        /// The time, counting only the parts of the phrase where someone is talking.
        func time(quiet: [ClosedRange<Double>] = []) -> Double {
            let pauses = quiet.compactMap { span -> ClosedRange<Double>? in
                let from = max(start, span.lowerBound), to = min(end, span.upperBound)
                return to > from ? from...to : nil
            }
            var left = share * max(0, length - pauses.reduce(0) { $0 + $1.upperBound - $1.lowerBound })
            var now = start
            for pause in pauses {
                if now + left <= pause.lowerBound { break }
                left -= pause.lowerBound - now
                now = pause.upperBound
            }
            return min(end, now + max(0, left))
        }
    }

    /// What's shown, and what's heard: the two always match.
    var quote: String
    /// The name as it was written down, which may be spelled another way.
    var heard: String
    var from: Place
    var to: Place

    /// Where to play from and to, with a little room that grows when the phrase is long and its words can only be estimated.
    func clip(quiet: [ClosedRange<Double>] = []) -> (start: Double, end: Double) {
        func room(_ place: Place) -> Double { min(1.5, 0.3 + place.length * 0.05) }
        return (max(0, from.time(quiet: quiet) - room(from)), to.time(quiet: quiet) + room(to) + 0.2)
    }

    /// A transcript as one text, with when each phrase of it was said.
    private struct Spoken {
        let text = NSMutableString()
        var places: [(offset: Int, length: Int, time: Double)] = []
        let duration: Double

        init(_ segments: [TranscriptSegment], duration: Double) {
            self.duration = duration
            for segment in segments where !segment.text.isEmpty {
                if text.length > 0 { text.append(" ") }
                places.append((text.length, (segment.text as NSString).length, segment.start))
                text.append(segment.text)
            }
        }

        func place(_ offset: Int) -> Place {
            let i = places.lastIndex { $0.offset <= offset } ?? 0
            let phrase = places[i]
            let next = i + 1 < places.count ? places[i + 1].time : max(duration, phrase.time)
            // Nobody talks slower than about eight letters a second, so a longer phrase ends in a pause.
            let end = min(next, phrase.time + Double(phrase.length) / 8 + 0.5)
            return Place(start: phrase.time, end: max(phrase.time, end), share: min(1, Double(offset - phrase.offset) / Double(max(1, phrase.length))))
        }
    }

    /// The first time any of the names is said: by name, then by role, then by a name that sounds the same but was written down differently.
    static func find(_ who: SpokenNames, in segments: [TranscriptSegment], duration: Double, before: Int = 7, after: Int = 12) -> SpokenMoment? {
        let spoken = Spoken(segments, duration: duration), text = spoken.text
        guard !spoken.places.isEmpty, let hit = match(who.names, in: text) ?? match(who.roles, in: text) ?? soundalike(who.names, in: text) else { return nil }
        let range = window(around: hit, in: text, before: before, after: after)
        var quote = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = self.sentence(around: hit, in: text)
        if range.location > sentence.location || quote.first?.isLowercase == true { quote = "…" + quote }
        if NSMaxRange(range) < NSMaxRange(sentence), let last = quote.last, !".?!".contains(last) { quote += "…" }
        return SpokenMoment(quote: quote, heard: text.substring(with: hit), from: spoken.place(range.location), to: spoken.place(NSMaxRange(range)))
    }

    /// Something they said, word for word, whatever the capitals and punctuation. Nil if they never said it.
    static func find(quote: String, in segments: [TranscriptSegment], duration: Double) -> SpokenMoment? {
        let words = quote.replacingOccurrences(of: "\u{2019}", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        guard words.count >= 3 else { return nil }
        let pattern = words.map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "'", with: "['\u{2019}]?") }.joined(separator: #"[^\p{L}\p{N}]+"#)
        let spoken = Spoken(segments, duration: duration)
        let hit = spoken.text.range(of: #"\b"# + pattern + #"\b[.?!]?"#, options: [.regularExpression, .caseInsensitive])
        guard hit.location != NSNotFound else { return nil }
        let said = spoken.text.substring(with: hit)
        return SpokenMoment(quote: said, heard: said, from: spoken.place(hit.location), to: spoken.place(NSMaxRange(hit)))
    }

    private static func match(_ words: [String], in text: NSString) -> NSRange? {
        guard !words.isEmpty else { return nil }
        let found = text.range(of: PersonMentions.pattern(words), options: [.regularExpression, .caseInsensitive])
        return found.location == NSNotFound ? nil : found
    }

    /// "Kaitlyn" where the transcript has "Caitlin". Only capitalised words: those are the ones taken for names.
    private static func soundalike(_ names: [String], in text: NSString) -> NSRange? {
        let firsts = names.compactMap { $0.lowercased().split(separator: " ").first.map(String.init) }.filter { $0.count >= 3 && $0.allSatisfy(\.isLetter) }
        guard !firsts.isEmpty, let regex = try? NSRegularExpression(pattern: #"\b\p{Lu}\p{Ll}{2,}\b"#) else { return nil }
        var found: NSRange?
        regex.enumerateMatches(in: text as String, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            guard let match else { return }
            let word = text.substring(with: match.range).lowercased()
            if firsts.contains(where: { LikelyDoubles.saidTheSame($0, word) }) { found = match.range; stop.pointee = true }
        }
        return found
    }

    private static func sentence(around hit: NSRange, in text: NSString) -> NSRange {
        let near = NSRange(location: max(0, hit.location - 500), length: min(text.length, NSMaxRange(hit) + 500) - max(0, hit.location - 500))
        var found = near
        text.enumerateSubstrings(in: near, options: [.bySentences, .substringNotRequired]) { _, range, _, stop in
            if NSLocationInRange(hit.location, range) { found = range; stop.pointee = true }
        }
        return found
    }

    /// A few words either side, kept to the sentence unless that would leave only a name.
    private static func window(around hit: NSRange, in text: NSString, before: Int, after: Int) -> NSRange {
        let sentence = sentence(around: hit, in: text)
        func words(_ range: NSRange) -> Int { text.substring(with: range).split(separator: " ").count }
        let limits = words(sentence) < 5 ? NSRange(location: 0, length: text.length) : sentence
        func isSpace(_ i: Int) -> Bool { text.character(at: i) == 32 || text.character(at: i) == 10 }
        var start = hit.location, left = before
        while start > limits.location {
            if isSpace(start - 1) { if left == 0 { break }; left -= 1 }
            start -= 1
        }
        var end = NSMaxRange(hit), right = after
        while end < NSMaxRange(limits) {
            if isSpace(end) { if right == 0 { break }; right -= 1 }
            end += 1
        }
        return NSRange(location: start, length: end - start)
    }

    // MARK: Kept, so scrolling a list doesn't search the same words again

    private final class Box { let moment: SpokenMoment?; init(_ moment: SpokenMoment?) { self.moment = moment } }
    private static let kept: NSCache<NSString, Box> = { let cache = NSCache<NSString, Box>(); cache.countLimit = 2_000; return cache }()

    static func of(_ who: SpokenNames, in note: VoiceNote) -> SpokenMoment? {
        let key = "\(note.id) \(note.transcriptLength) \(note.segments.count) \(who.all.joined(separator: "|"))" as NSString
        if let box = kept.object(forKey: key) { return box.moment }
        let moment = find(who, in: note.segments, duration: note.duration)
        kept.setObject(Box(moment), forKey: key)
        return moment
    }
}

/// Where a recording goes quiet, judged against how loud that recording is, so soft speech isn't taken for silence.
actor Silences {
    static let shared = Silences()
    private var known: [String: [ClosedRange<Double>]] = [:]

    /// Every pause in a recording. Measured once.
    func all(in url: URL) -> [ClosedRange<Double>] {
        let key = url.lastPathComponent
        if let found = known[key] { return found }
        let found = Self.find(in: url)
        known[key] = found
        return found
    }

    static let frame = 0.05
    /// Shorter pauses are just how people talk.
    static let shortest = 0.7

    static func find(in url: URL, from: Double = 0, to: Double = .infinity) -> [ClosedRange<Double>] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return [] }
        let format = file.processingFormat, rate = format.sampleRate
        let size = max(1, Int(rate * frame)), batch = size * 200
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(batch)) else { return [] }
        let first = min(AVAudioFramePosition(max(0, from) * rate), file.length)
        let last = to.isFinite ? min(AVAudioFramePosition(to * rate), file.length) : file.length
        file.framePosition = first
        var levels: [Float] = []
        levels.reserveCapacity(Int(last - first) / size + 1)
        while file.framePosition < last {
            guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(batch), last - file.framePosition)))) != nil,
                  buffer.frameLength > 0, let data = buffer.floatChannelData?[0] else { break }
            var i = 0
            while i < Int(buffer.frameLength) {
                let count = min(size, Int(buffer.frameLength) - i)
                var power: Float = 0
                vDSP_measqv(data + i, 1, &power, vDSP_Length(count))
                levels.append(10 * log10(max(power, 1e-12)))
                i += count
            }
        }
        return spans(levels, offset: Double(first) / rate)
    }

    /// Quiet stretches from loudness (dB) every `frame` seconds, with a little left at each end so no word is clipped.
    static func spans(_ levels: [Float], offset: Double = 0) -> [ClosedRange<Double>] {
        func cutoff(_ part: ArraySlice<Float>) -> Float? {
            let sorted = part.sorted()
            guard sorted.count >= 20 else { return nil }
            let loud = sorted[Int(Double(sorted.count - 1) * 0.95)]
            // Digital silence would put the floor so low that breathing counts as talking.
            let floor = max(sorted[Int(Double(sorted.count - 1) * 0.1)], loud - 45)
            return loud - floor >= 8 ? floor + max(5, (loud - floor) * 0.28) : nil
        }
        guard let overall = cutoff(levels[...]) else { return [] }
        // Judged half a minute at a time as well: someone who drops their voice partway through is still talking.
        let block = Int(30 / frame)
        var quiet: [Bool] = []
        quiet.reserveCapacity(levels.count)
        for start in stride(from: 0, to: levels.count, by: block) {
            let part = levels[start..<min(levels.count, start + block)]
            let line = min(overall, cutoff(part) ?? overall)
            quiet += part.map { $0 < line }
        }
        var found: [ClosedRange<Double>] = [], run: Int?
        for i in 0...quiet.count {
            if i < quiet.count, quiet[i] { if run == nil { run = i }; continue }
            if let start = run, Double(i - start) * frame >= shortest {
                let from = offset + Double(start) * frame + 0.2, to = offset + Double(i) * frame - 0.15
                if to > from { found.append(from...to) }
            }
            run = nil
        }
        return found
    }
}
