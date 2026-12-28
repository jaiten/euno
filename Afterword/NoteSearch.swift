import Foundation

/// Search across notes that says *why* each one matched: a snippet of what you said with the words
/// highlighted (and the moment in the recording), or the part of Afterword's analysis that matched.
enum NoteSearch {
    enum Source: Hashable {
        case transcript, title, summary, feelings, topics, thoughts, mood

        /// A short label for matches that aren't in your own words; nil for the transcript.
        var label: String? {
            switch self {
            case .transcript: nil
            case .title: "Title"
            case .summary: "Reflection"
            case .feelings: "Feelings"
            case .topics: "Topics"
            case .thoughts: "Your thoughts"
            case .mood: "Mood"
            }
        }
    }

    struct Hit: Identifiable, Hashable {
        let noteID: UUID
        let source: Source
        /// The text to show, already trimmed around the match.
        let snippet: String
        /// Where in `snippet` the search words are, to highlight them.
        let highlights: [Range<String.Index>]
        /// Seconds into the recording where the match was said, for transcript matches.
        let time: Double?
        var id: UUID { noteID }
    }

    static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
    }

    /// One hit per matching note, best first: notes where you said the words, then ones that only match
    /// Afterword's analysis, each group newest first. A note matches when every word appears somewhere in it.
    static func search(_ query: String, in notes: [VoiceNote]) -> [Hit] {
        let terms = terms(query)
        guard !terms.isEmpty else { return [] }
        let hits = notes.filter { $0.matches(query) }.compactMap { hit(for: $0, terms: terms) }
        let order = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0.recordedAt) })
        return hits.sorted { a, b in
            let ra = rank(a.source), rb = rank(b.source)
            return ra != rb ? ra < rb : (order[a.noteID] ?? .distantPast) > (order[b.noteID] ?? .distantPast)
        }
    }

    private static func rank(_ source: Source) -> Int {
        switch source {
        case .transcript, .title: 0
        case .thoughts: 1
        default: 2
        }
    }

    /// The most telling place a note matched: where you said the first word, else its title, your own
    /// thoughts, or the analysis.
    static func hit(for note: VoiceNote, terms: [String]) -> Hit? {
        let transcript = note.transcript
        if let range = firstMatch(of: terms, in: transcript) {
            let (snippet, highlights) = excerpt(transcript, around: range, terms: terms)
            return Hit(noteID: note.id, source: .transcript, snippet: snippet, highlights: highlights,
                       time: time(of: range.lowerBound, in: note))
        }
        let candidates: [(Source, String)] = [
            (.title, note.title + ((note.originalName ?? "").isEmpty || note.originalName == note.title ? "" : " · " + note.originalName!)), (.thoughts, note.reflection), (.summary, note.insight?.summary ?? ""),
            (.feelings, note.insight?.feelings.joined(separator: ", ") ?? ""),
            (.topics, note.topics.joined(separator: ", ")), (.mood, note.mood == .unassigned ? "" : note.mood.label),
        ]
        for (source, text) in candidates where !text.isEmpty {
            if let range = firstMatch(of: terms, in: text) {
                let (snippet, highlights) = excerpt(text, around: range, terms: terms)
                return Hit(noteID: note.id, source: source, snippet: snippet, highlights: highlights, time: nil)
            }
        }
        // Every word matched, but spread over several fields: show the start of what was said.
        let fallback = transcript.isEmpty ? note.title : transcript
        let (snippet, highlights) = excerpt(fallback, around: fallback.startIndex..<fallback.startIndex, terms: terms)
        return Hit(noteID: note.id, source: transcript.isEmpty ? .title : .transcript, snippet: snippet, highlights: highlights,
                   time: nil)
    }

    /// The whole phrase if it appears, otherwise the earliest of the words.
    static func firstMatch(of terms: [String], in text: String) -> Range<String.Index>? {
        let phrase = terms.joined(separator: " ")
        if terms.count > 1, let range = text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) { return range }
        return terms.compactMap { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
            .min { $0.lowerBound < $1.lowerBound }
    }

    /// About `radius` characters either side of `range`, cut at word boundaries, with every word highlighted.
    static func excerpt(_ text: String, around range: Range<String.Index>, terms: [String], radius: Int = 70)
        -> (String, [Range<String.Index>]) {
        var start = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        if start > text.startIndex, let space = text[start..<range.lowerBound].firstIndex(where: \.isWhitespace) {
            start = text.index(after: space)
        }
        if end < text.endIndex, let space = text[range.upperBound..<end].lastIndex(where: \.isWhitespace) { end = space }
        let body = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = (start > text.startIndex ? "…" : "") + body + (end < text.endIndex ? "…" : "")
        var highlights: [Range<String.Index>] = []
        for term in terms {
            var from = snippet.startIndex
            while from < snippet.endIndex,
                  let found = snippet.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: from..<snippet.endIndex) {
                highlights.append(found)
                from = found.upperBound
            }
        }
        return (snippet, highlights.sorted { $0.lowerBound < $1.lowerBound })
    }

    /// When the transcript character at `index` was said, from the segment that contains it.
    /// `VoiceNote.transcript` joins segments with single spaces, so offsets line up.
    static func time(of index: String.Index, in note: VoiceNote) -> Double? {
        let transcript = note.transcript
        let offset = transcript.distance(from: transcript.startIndex, to: index)
        var position = 0
        for segment in note.segments {
            let length = segment.text.count
            if offset < position + length + 1 { return segment.start }
            position += length + 1
        }
        return note.segments.last?.start
    }
}

/// Opens a note, optionally at the place a search matched.
struct NoteRoute: Hashable {
    let id: UUID
    var match: NoteSearch.Hit? = nil
}

import SwiftUI

/// A search snippet with the matched words in bold and tinted.
struct HighlightedText: View {
    let text: String
    let highlights: [Range<String.Index>]
    var body: some View {
        var attributed = AttributedString(text)
        for range in highlights {
            if let r = Range(range, in: attributed) {
                attributed[r].foregroundColor = Theme.ink
                attributed[r].backgroundColor = Theme.accent.opacity(0.18)
            }
        }
        return Text(attributed)
    }
}

/// A note behind an answer: its title, the line that matched in quotes, how it felt and when.
struct EvidenceRow: View {
    let note: VoiceNote
    let hit: NoteSearch.Hit?
    var body: some View {
        let mix = note.insight?.mix ?? []
        HStack(alignment: .top, spacing: 14) {
            FeelingBar(mix: mix, fallback: note.mood == .unassigned ? Theme.line : note.mood.color).padding(.vertical, 3)
            VStack(alignment: .leading, spacing: 4) {
                NoteTitle(note: note).oneLine()
                Group {
                    if let hit { HighlightedText(text: hit.snippet, highlights: hit.highlights) }
                    else { Text(note.insight?.summary ?? note.transcript) }
                }
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                (FeelingWords.text(Array(mix.prefix(2))) + Text((mix.isEmpty ? "" : "  ·  ") + note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year())).foregroundColor(Theme.ink3))
                    .font(.footnote.weight(.medium)).oneLine()
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// One search result: the note, when it was recorded, and why it matched.
struct SearchResultRow: View {
    let note: VoiceNote
    let hit: NoteSearch.Hit
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                NoteTitle(note: note).oneLine()
                Spacer(minLength: 8)
                Text(note.recordedAt.formatted(.dateTime.month(.abbreviated).day())).font(.subheadline).foregroundStyle(.secondary)
            }
            HighlightedText(text: hit.snippet, highlights: hit.highlights)
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            HStack(spacing: 8) {
                if let label = hit.source.label {
                    Label(label, systemImage: hit.source == .title || hit.source == .thoughts ? "text.alignleft" : "sparkles")
                        .font(.caption.weight(.medium)).foregroundStyle(.tint)
                }
                if let time = hit.time {
                    Label(time.clock, systemImage: "waveform").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}
