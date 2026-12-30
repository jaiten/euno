import Foundation

/// Finds the person's own words inside a transcript, ignoring case and punctuation,
/// so a quote can be checked, highlighted and played from the moment it was said.
enum QuoteFinder {
    /// Lowercased letters and digits, with everything else as single spaces.
    static func normalize(_ text: String) -> String {
        var out = ""
        var space = true
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber { out.append(ch); space = false }
            else if ch == "'" || ch == "’" { continue }
            else if !space { out.append(" "); space = true }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func contains(_ quote: String, in transcript: String) -> Bool {
        let q = normalize(quote)
        return q.count >= 8 && normalize(transcript).contains(q)
    }

    /// When the quote was said: the start of the segment it begins in.
    static func time(of quote: String, in segments: [TranscriptSegment]) -> Double? {
        span(of: quote, in: segments)?.start
    }

    /// The stretch of the recording that holds the quote: from the segment it begins in to the start of the one
    /// after it ends. No end means it runs to the end of the recording.
    static func span(of quote: String, in segments: [TranscriptSegment]) -> (start: Double, end: Double?)? {
        let q = normalize(quote)
        guard !q.isEmpty else { return nil }
        var joined = ""
        var starts: [(offset: Int, time: Double)] = []
        for segment in segments {
            let part = normalize(segment.text)
            guard !part.isEmpty else { continue }
            if !joined.isEmpty { joined.append(" ") }
            starts.append((joined.count, segment.start))
            joined.append(part)
        }
        guard let range = joined.range(of: q) else { return nil }
        let first = joined.distance(from: joined.startIndex, to: range.lowerBound)
        let last = joined.distance(from: joined.startIndex, to: range.upperBound)
        guard let start = starts.last(where: { $0.offset <= first })?.time else { return nil }
        return (start, starts.first { $0.offset >= last && $0.time > start }?.time)
    }
}
