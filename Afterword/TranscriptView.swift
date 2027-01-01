import SwiftUI

/// One sentence and the moment it was said.
struct TranscriptSentence: Equatable {
    var start: Double
    var text: String
}

/// A transcript split into readable paragraphs, each starting at the moment it was said.
struct TranscriptParagraph: Identifiable, Equatable {
    var id: Int
    var start: Double
    var text: String
    var sentences: [TranscriptSentence] = []

    /// Groups segments (words or phrases) into paragraphs of a few sentences. A pasted transcript,
    /// with no timings, is split on sentences alone.
    static func make(from segments: [TranscriptSegment]) -> [TranscriptParagraph] {
        let pieces: [(start: Double, text: String)]
        if segments.count == 1, let only = segments.first {
            var sentences: [(Double, String)] = []
            only.text.enumerateSubstrings(in: only.text.startIndex..., options: .bySentences) { sub, _, _, _ in
                if let sub { sentences.append((only.start, sub.trimmingCharacters(in: .whitespacesAndNewlines))) }
            }
            pieces = sentences.isEmpty ? [(only.start, only.text)] : sentences
        } else {
            pieces = segments.map { ($0.start, $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        var result: [TranscriptParagraph] = []
        var current = "", starts: [(offset: Int, time: Double)] = []
        func close() {
            result.append(TranscriptParagraph(id: result.count, start: starts.first?.time ?? 0, text: current,
                                              sentences: split(current, starts: starts)))
            current = ""; starts = []
        }
        for piece in pieces where !piece.text.isEmpty {
            if !current.isEmpty { current += " " }
            starts.append((current.count, piece.start))
            current += piece.text
            let endsSentence = current.last.map { ".!?".contains($0) } ?? false
            if (current.count >= 280 && endsSentence) || current.count >= 520 { close() }
        }
        if !current.isEmpty { close() }
        return result
    }

    /// The sentences of a paragraph, each timed by the word or phrase it begins in.
    private static func split(_ text: String, starts: [(offset: Int, time: Double)]) -> [TranscriptSentence] {
        var sentences: [TranscriptSentence] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sub, range, _, _ in
            guard let sub, !sub.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let offset = text.distance(from: text.startIndex, to: range.lowerBound)
            sentences.append(TranscriptSentence(start: starts.last { $0.offset <= offset }?.time ?? 0, text: sub))
        }
        return sentences.isEmpty ? [TranscriptSentence(start: starts.first?.time ?? 0, text: text)] : sentences
    }
}

/// The whole transcript on its own page. The sentence being spoken stands out and stays in view; tap any
/// sentence to hear it. The player sits below the text, never over it.
struct TranscriptView: View {
    let id: UUID
    @ObservedObject var player: AudioPlayer
    @EnvironmentObject private var library: LibraryStore
    @State private var editing = false
    @State private var paragraphs: [TranscriptParagraph] = []

    var body: some View {
        if let note = library.notes.first(where: { $0.id == id }) {
            let sentences = paragraphs.flatMap(\.sentences)
            let timed = note.hasAudio && sentences.contains { $0.start > 0 }
            let here = timed && (player.isPlaying || player.currentTime > 0)
                ? sentences.last(where: { $0.start <= player.currentTime + 0.25 })?.start : nil
            let active = here.flatMap { start in paragraphs.last { $0.start <= start }?.id }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.title).font(Theme.Fonts.noteTitle)
                            Text(note.recordedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().year().hour().minute()))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if !note.hasWords {
                            Text("No transcript yet. Tap Edit to paste or type one.").foregroundStyle(.secondary)
                        }
                        ForEach(paragraphs) { paragraph in
                            paragraphView(paragraph, note: note, timed: timed, here: paragraph.id == active ? here : nil).id(paragraph.id)
                        }
                    }
                    .padding(.horizontal, Theme.Space.margin)
                    .padding(.vertical, 12)
                }
                .onChange(of: active) { _, now in
                    guard player.isPlaying, let now else { return }
                    withAnimation(.easeInOut) { proxy.scrollTo(now, anchor: .center) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { TranscriptPlayerBar(note: note, url: library.audioURL(note), player: player) }
            .background(Theme.canvas)
            .afterwordStyle()
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Edit") { editing = true }.disabled(library.processing) }
            }
            .onAppear { paragraphs = TranscriptParagraph.make(from: note.segments) }
            .onChange(of: note.transcriptLength) { paragraphs = TranscriptParagraph.make(from: note.segments) }
            .sheet(isPresented: $editing) { TranscriptEditor(id: id, initial: note.transcript) }
        } else {
            ContentUnavailableView("Note unavailable", systemImage: "waveform")
        }
    }

    private func paragraphView(_ paragraph: TranscriptParagraph, note: VoiceNote, timed: Bool, here: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if timed {
                Button { play(note, from: paragraph.start) } label: {
                    Text(paragraph.start.clock).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play from \(paragraph.start.clock)")
            }
            Text(styled(paragraph, quotes: note.insight?.quotes ?? [], timed: timed, here: here))
                .font(.system(.title3, design: .serif))
                .lineSpacing(5)
                // Sentences are links so each can be tapped; links take the tint, so this is the text's colour.
                .tint(here != nil || !player.isPlaying ? Theme.ink : Theme.ink2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.openURL, OpenURLAction { url in
                    if let time = Double(url.lastPathComponent) { play(note, from: time) }
                    return .handled
                })
        }
    }

    private func play(_ note: VoiceNote, from time: Double) { player.play(library.audioURL(note), at: max(0, time - 0.2)) }

    /// The sentence being spoken in a soft red, and the lines Afterword picked out in a fainter ember.
    private func styled(_ paragraph: TranscriptParagraph, quotes: [String], timed: Bool, here: Double?) -> AttributedString {
        var result = AttributedString(paragraph.text)
        for quote in quotes {
            let trimmed = quote.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            guard trimmed.count >= 8 else { continue }
            if let range = result.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
                result[range].backgroundColor = Theme.ember.opacity(0.12)
            }
        }
        guard timed else { return result }
        var from = result.startIndex
        for sentence in paragraph.sentences {
            let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range = result[from...].range(of: text) else { continue }
            result[range].link = URL(string: "afterword://moment/\(sentence.start)")
            if sentence.start == here { result[range].backgroundColor = Theme.accent.opacity(0.2) }
            from = range.upperBound
        }
        return result
    }
}

/// Type or fix what was said. Saving analyses the note again.
struct TranscriptEditor: View {
    let id: UUID
    let initial: String
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $draft)
                .font(.body)
                .focused($focused)
                .padding(.horizontal, 14)
                .scrollContentBackground(.hidden)
                .background(Theme.canvas)
                .navigationTitle(initial.isEmpty ? "Type what you said" : "Edit transcript")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            library.setTranscript(id, draft); dismiss()
                            Task { await library.processQueue() }
                        }
                        .fontWeight(.semibold)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || draft.trimmingCharacters(in: .whitespacesAndNewlines) == initial)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    Text(initial.isEmpty ? "Afterword AI reflects on it once you save."
                                         : "Saving a new transcript analyses the note again and replaces its reflection. Timings are lost.")
                        .font(.footnote).foregroundStyle(.secondary).padding()
                }
        }
        .tint(Theme.accent)
        .onAppear { draft = initial; if initial.isEmpty { focused = true } }
    }
}
