import SwiftUI

/// A transcript split into readable paragraphs, each starting at the moment it was said.
struct TranscriptParagraph: Identifiable, Equatable {
    var id: Int
    var start: Double
    var text: String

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
        var current = "", start = 0.0
        for piece in pieces where !piece.text.isEmpty {
            if current.isEmpty { start = piece.start }
            current += (current.isEmpty ? "" : " ") + piece.text
            let endsSentence = current.last.map { ".!?".contains($0) } ?? false
            if (current.count >= 280 && endsSentence) || current.count >= 520 {
                result.append(TranscriptParagraph(id: result.count, start: start, text: current)); current = ""
            }
        }
        if !current.isEmpty { result.append(TranscriptParagraph(id: result.count, start: start, text: current)) }
        return result
    }
}

/// The whole transcript on its own page: paragraphs with their times, the lines Afterword picked out
/// highlighted, tap a paragraph to play from there. The player sits below the text, never over it.
struct TranscriptView: View {
    let id: UUID
    @ObservedObject var player: AudioPlayer
    /// Where to start, e.g. from a quote tapped on the note page.
    var focus: Double? = nil
    @EnvironmentObject private var library: LibraryStore
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        if let note = library.notes.first(where: { $0.id == id }) {
            let paragraphs = TranscriptParagraph.make(from: note.segments)
            let timed = paragraphs.contains { $0.start > 0 }
            let active = player.isPlaying || player.currentTime > 0
                ? paragraphs.last(where: { $0.start <= player.currentTime + 0.25 })?.id : nil
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        Text(note.title).font(Theme.Fonts.title).padding(.bottom, 2)
                        Text(note.recordedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute()) + " · " + note.duration.clock)
                            .font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 14)
                        if paragraphs.isEmpty {
                            Text("No transcript yet. Tap Edit to paste or type one.").foregroundStyle(.secondary)
                        }
                        ForEach(paragraphs) { paragraph in
                            paragraphView(paragraph, note: note, timed: timed, active: paragraph.id == active)
                                .id(paragraph.id)
                        }
                        if let quotes = note.insight?.quotes, !quotes.isEmpty {
                            Label("Highlighted: what Afterword picked out as most important", systemImage: "highlighter")
                                .font(.footnote).foregroundStyle(.secondary).padding(.top, 12)
                        }
                    }
                    .padding(.horizontal, Theme.Space.margin)
                    .padding(.vertical, 12)
                }
                .onChange(of: active) { _, now in
                    guard player.isPlaying, let now else { return }
                    withAnimation(.easeInOut) { proxy.scrollTo(now, anchor: .top) }
                }
                .onAppear {
                    if let focus, let target = paragraphs.last(where: { $0.start <= focus + 0.25 }) {
                        DispatchQueue.main.async { proxy.scrollTo(target.id, anchor: .top) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { playerBar(note) }
            .background(Theme.canvas)
            .afterwordStyle()
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !note.transcript.isEmpty {
                        ShareLink(item: note.transcript) { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("Share transcript")
                    }
                    Button("Edit") { draft = note.transcript; editing = true }
                        .disabled(library.processing)
                }
            }
            .sheet(isPresented: $editing) { editor(note) }
        } else {
            ContentUnavailableView("Note unavailable", systemImage: "waveform")
        }
    }

    private func paragraphView(_ paragraph: TranscriptParagraph, note: VoiceNote, timed: Bool, active: Bool) -> some View {
        Button { player.play(library.audioURL(note), at: max(0, paragraph.start - 0.3)) } label: {
            VStack(alignment: .leading, spacing: 6) {
                if timed {
                    HStack(spacing: 6) {
                        Image(systemName: active && player.isPlaying ? "speaker.wave.2.fill" : "play.fill").font(.caption2)
                        Text(paragraph.start.clock).font(.caption.monospacedDigit().weight(.semibold))
                    }
                    .foregroundStyle(Theme.accent)
                }
                Text(highlighted(paragraph.text, quotes: note.insight?.quotes ?? []))
                    .font(.system(size: 17))
                    .lineSpacing(4)
                    .foregroundStyle(active || !player.isPlaying ? Theme.ink : Theme.ink2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10).padding(.horizontal, 12)
            .background(active ? Theme.well : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -12)
        .accessibilityHint(timed ? "Plays from \(paragraph.start.clock)" : "Plays the recording")
    }

    /// The paragraph with any picked-out quotes marked, found ignoring case.
    private func highlighted(_ text: String, quotes: [String]) -> AttributedString {
        var result = AttributedString(text)
        for quote in quotes {
            let trimmed = quote.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            guard trimmed.count >= 8 else { continue }
            if let range = result.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
                result[range].backgroundColor = Theme.ember.opacity(0.18)
                result[range].foregroundColor = Theme.ink
            }
        }
        return result
    }

    private func playerBar(_ note: VoiceNote) -> some View {
        HStack(spacing: 14) {
            Button { player.toggle(library.audioURL(note)) } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.body.weight(.semibold)).foregroundStyle(Theme.onFill)
                    .frame(width: 44, height: 44)
                    .background(Theme.accentFill, in: Circle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play recording")
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(Theme.accent).frame(width: max(4, geo.size.width * player.progress))
                }
                .frame(height: 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                    let fraction = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                    player.play(library.audioURL(note), at: fraction * note.duration)
                })
            }
            .frame(height: 28)
            .accessibilityHidden(true)
            Text(player.currentTime > 0 ? player.currentTime.clock + " / " + note.duration.clock : note.duration.clock)
                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            SpeedButton(player: player)
        }
        .padding(.horizontal, Theme.Space.margin)
        .padding(.top, 12).padding(.bottom, 8)
        .background(.bar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 0.5) }
    }

    private func editor(_ note: VoiceNote) -> some View {
        TranscriptEditor(id: id, initial: note.transcript)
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
