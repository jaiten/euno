import AVFoundation
import SwiftUI

@MainActor
final class AudioPlayer: ObservableObject {
    private var player: AVAudioPlayer?
    @Published var error: String?
    func play(_ url: URL, at time: Double = 0) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(contentsOf: url)
            player?.currentTime = time
            player?.play()
        } catch { self.error = error.localizedDescription }
    }
    func stop() { player?.stop() }
}

struct NoteDetailView: View {
    let id: UUID
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = AudioPlayer()
    @State private var draft: VoiceNote?
    @State private var transcript = ""
    @State private var topics = ""
    @State private var deleting = false
    var body: some View {
        Group {
            if let note = library.notes.first(where: { $0.id == id }) {
                Form {
                    Section("Recording") {
                        TextField("Title", text: binding(\.title, fallback: note.title))
                        DatePicker("Recorded", selection: binding(\.recordedAt, fallback: note.recordedAt), displayedComponents: [.date, .hourAndMinute])
                        HStack {
                            Button("Play", systemImage: "play.fill") { player.play(library.audioURL(note)) }
                            Spacer()
                            Button("Stop", systemImage: "stop.fill") { player.stop() }
                        }.buttonStyle(.borderless)
                        ShareLink(item: library.audioURL(note)) { Label("Export audio", systemImage: "square.and.arrow.up") }
                        Text("Status: \(note.status.rawValue)").font(.caption)
                        if let error = note.error {
                            Text(error).foregroundStyle(.red)
                            Button("Queue retry") { library.retry(id) }
                        }
                        if let error = player.error { Text(error).foregroundStyle(.red) }
                    }
                    Section("How did you feel?") {
                        Picker("My mood", selection: binding(\.mood, fallback: note.mood)) {
                            ForEach(Mood.allCases) { Text($0.rawValue.capitalized).tag($0) }
                        }
                        TextField("Add your reflection", text: binding(\.reflection, fallback: note.reflection), axis: .vertical)
                        Text("Your mood is self-reported. Text sentiment and voice measurements cannot determine your feelings.").font(.caption).foregroundStyle(.secondary)
                    }
                    Section("Topics") { TextField("Separate topics with commas", text: $topics) }
                    Section("Transcript") {
                        TextEditor(text: $transcript).frame(minHeight: 220)
                        Text("Paste an existing transcript to skip speech recognition. Editing text removes word-level playback timestamps.").font(.caption).foregroundStyle(.secondary)
                        ShareLink(item: note.transcript) { Label("Export transcript", systemImage: "square.and.arrow.up") }
                    }
                    if let features = note.features {
                        Section("Voice measurements") {
                            LabeledContent("Speaking pace", value: "\(Int(features.wordsPerMinute)) words/min")
                            LabeledContent("Quiet audio", value: "\(Int(features.pauseFraction * 100))%")
                            LabeledContent("Average level", value: String(format: "%.1f dBFS", features.rmsDB))
                            Text("Quiet audio uses a fixed −40 dBFS threshold. Background noise and recording gain affect these values.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let sentiment = note.sentiment {
                        Section("Wording sentiment") {
                            Text(sentiment > 0.2 ? "More positive wording" : sentiment < -0.2 ? "More negative wording" : "Mixed or neutral wording")
                            Text("Apple Natural Language score: \(sentiment, specifier: "%.2f") (−1 to +1). This is not a mood diagnosis.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !note.segments.isEmpty {
                        Section("Jump to words") {
                            ForEach(Array(note.segments.enumerated()).filter { $0.offset % 20 == 0 }.map(\.element)) { segment in
                                Button("\(Int(segment.start / 60)):\(String(format: "%02d", Int(segment.start) % 60)) · \(segment.text)") {
                                    player.play(library.audioURL(note), at: segment.start)
                                }
                            }
                        }
                    }
                    Section { Button("Delete recording", role: .destructive) { deleting = true }.disabled(library.processing) }
                }
                .disabled(note.status == .processing)
                .navigationTitle(note.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Save") { save(note) }.disabled(note.status == .processing) }
                .onAppear { draft = note; transcript = note.transcript; topics = note.topics.joined(separator: ", ") }
                .confirmationDialog("Delete this audio and its transcript from Euno?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { player.stop(); library.delete(id); dismiss() }
                }
            } else { ContentUnavailableView("Note unavailable", systemImage: "waveform") }
        }.onDisappear { player.stop() }
    }
    private func binding<T>(_ keyPath: WritableKeyPath<VoiceNote, T>, fallback: T) -> Binding<T> {
        Binding(get: { draft?[keyPath: keyPath] ?? fallback }, set: { draft?[keyPath: keyPath] = $0 })
    }
    private func save(_ current: VoiceNote) {
        guard var value = draft else { return }
        if transcript != current.transcript {
            value.segments = transcript.isEmpty ? [] : [TranscriptSegment(start: 0, text: transcript)]
            value.sentiment = TextAnalysis.sentiment(transcript)
            value.features = nil
            value.status = transcript.isEmpty ? .queued : .ready
            value.error = nil
            if topics == current.topics.joined(separator: ", ") { topics = TextAnalysis.topics(transcript).joined(separator: ", ") }
        }
        value.topics = topics.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        library.update(value); draft = value
        library.message = "Saved \(value.title)."
    }
}

