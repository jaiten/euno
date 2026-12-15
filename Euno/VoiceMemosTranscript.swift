import Foundation

/// Reads the transcript Apple's Voice Memos app stores inside a recording's .m4a.
///
/// Voice Memos (iOS 18+) keeps its transcript in a `tsrp` box in the file's metadata as JSON:
/// `{"attributedString": {"runs": ["Hello", 0, " world", 1, …], "attributeTable": [{"timeRange": [0, 0.4]}, …]}}`,
/// where each text run is followed by the index of its attributes (the time range it was spoken).
/// The format is undocumented, so anything unexpected returns nil and the app transcribes instead.
enum VoiceMemosTranscript {
    static func segments(in url: URL) -> [TranscriptSegment]? {
        guard let payload = tsrpPayload(in: url) else { return nil }
        return segments(fromJSON: payload)
    }

    /// Turns the tsrp JSON into segments, merging word-level runs into sentence-sized ones.
    static func segments(fromJSON data: Data) -> [TranscriptSegment]? {
        // Some files put a few bytes before the JSON; start at the first brace.
        guard let brace = data.firstIndex(of: UInt8(ascii: "{")),
              let object = try? JSONSerialization.jsonObject(with: data[brace...]) as? [String: Any],
              case let attributed = (object["attributedString"] as? [String: Any]) ?? object,
              let runs = attributed["runs"] as? [Any] else { return nil }
        let table = attributed["attributeTable"] as? [[String: Any]] ?? []
        var words: [(text: String, start: Double?)] = []
        var index = 0
        while index < runs.count {
            guard let text = runs[index] as? String else { index += 1; continue }
            var start: Double?
            if index + 1 < runs.count, let attribute = runs[index + 1] as? Int {
                if attribute >= 0, attribute < table.count, let range = table[attribute]["timeRange"] as? [Double], let first = range.first {
                    start = first
                }
                index += 2
            } else {
                index += 1
            }
            words.append((text, start))
        }
        let text = words.map(\.text).joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        // Group words into segments that end at sentence punctuation, so playback jump points stay useful.
        var segments: [TranscriptSegment] = []
        var current = "", currentStart: Double?
        var lastStart = 0.0
        for word in words {
            if current.isEmpty { currentStart = word.start ?? lastStart }
            if let start = word.start { lastStart = start }
            current += word.text
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if let last = trimmed.last, ".?!".contains(last), trimmed.count > 1 {
                segments.append(TranscriptSegment(start: currentStart ?? 0, text: trimmed))
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { segments.append(TranscriptSegment(start: currentStart ?? lastStart, text: rest)) }
        return segments
    }

    // MARK: MP4 box walking

    private static let containers: Set<String> = ["moov", "trak", "udta", "mdia", "minf", "meta", "ilst"]

    /// Finds the `tsrp` box anywhere in the metadata tree without reading the audio data.
    static func tsrpPayload(in url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        return find(in: handle, from: 0, to: size, depth: 0)
    }

    private static func find(in handle: FileHandle, from start: UInt64, to end: UInt64, depth: Int) -> Data? {
        guard depth < 8 else { return nil }
        var offset = start
        while offset + 8 <= end {
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let header = try? handle.read(upToCount: 16), header.count >= 8 else { return nil }
            var boxSize = UInt64(header[0]) << 24 | UInt64(header[1]) << 16 | UInt64(header[2]) << 8 | UInt64(header[3])
            let type = String(decoding: header[4..<8], as: UTF8.self)
            var headerLength: UInt64 = 8
            if boxSize == 1 {
                guard header.count >= 16 else { return nil }
                boxSize = header[8..<16].reduce(0) { $0 << 8 | UInt64($1) }
                headerLength = 16
            } else if boxSize == 0 {
                boxSize = end - offset
            }
            guard boxSize >= headerLength, offset + boxSize <= end else { return nil }
            let bodyStart = offset + headerLength, bodyEnd = offset + boxSize
            if type == "tsrp" {
                guard bodyEnd - bodyStart < 50_000_000, (try? handle.seek(toOffset: bodyStart)) != nil else { return nil }
                return try? handle.read(upToCount: Int(bodyEnd - bodyStart))
            }
            if containers.contains(type) {
                // ISO `meta` boxes carry 4 bytes of version/flags before their children; QuickTime ones don't.
                if let found = find(in: handle, from: bodyStart, to: bodyEnd, depth: depth + 1) { return found }
                if type == "meta", let found = find(in: handle, from: bodyStart + 4, to: bodyEnd, depth: depth + 1) { return found }
            }
            offset = bodyEnd
        }
        return nil
    }
}
