import AVFoundation
import SwiftUI

@MainActor
final class AudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var ticker: Timer?
    @Published var error: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var progress: Double = 0
    func play(_ url: URL, at time: Double = 0) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            if player?.url != url { player = try AVAudioPlayer(contentsOf: url); player?.delegate = self }
            player?.currentTime = time
            player?.play()
            isPlaying = true
            ticker?.invalidate()
            ticker = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let player = self.player, player.duration > 0 else { return }
                    self.progress = player.currentTime / player.duration
                }
            }
        } catch { self.error = "Couldn't play this recording: \(error.localizedDescription)" }
    }
    func toggle(_ url: URL) {
        if isPlaying { pause() } else { play(url, at: (player?.url == url ? player?.currentTime : nil) ?? 0) }
    }
    func pause() { player?.pause(); isPlaying = false; ticker?.invalidate() }
    func stop() { player?.stop(); isPlaying = false; ticker?.invalidate(); progress = 0 }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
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
    @State private var showDetails = false
    @FocusState private var editing: Bool

    var body: some View {
        Group {
            if let note = library.notes.first(where: { $0.id == id }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerCard(note)
                        if note.status == .failed, let error = note.error { failureCard(error) }
                        if note.insight?.needsSupport == true || Companion.mentionsCrisis(note.transcript) { supportCard }
                        companionCard(note)
                        moodCard(note)
                        transcriptCard(note)
                        detailsCard(note)
                        Button(role: .destructive) { deleting = true } label: {
                            Label("Delete recording", systemImage: "trash").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered).tint(.red).disabled(library.processing)
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 18).padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(CalmBackground())
                .disabled(note.status == .processing)
                .navigationTitle(note.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save(note) }.fontWeight(.semibold).disabled(note.status == .processing || !hasChanges(note))
                    }
                    ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = false } }
                }
                .onAppear { draft = note; transcript = note.transcript; topics = note.topics.joined(separator: ", ") }
                .confirmationDialog("Delete this audio and its transcript from Euno?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { player.stop(); library.delete(id); dismiss() }
                }
            } else {
                ContentUnavailableView("Note unavailable", systemImage: "waveform")
            }
        }
        .onDisappear { player.stop() }
    }

    // MARK: Cards

    private func headerCard(_ note: VoiceNote) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Title", text: binding(\.title, fallback: note.title), axis: .vertical)
                .font(.title2.weight(.bold)).focused($editing)
            HStack(spacing: 14) {
                Button { player.toggle(library.audioURL(note)) } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3).foregroundStyle(.white)
                        .frame(width: 50, height: 50).background(Theme.sage.gradient, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play recording")
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: player.progress).tint(Theme.sage)
                    HStack {
                        Text(Duration.seconds(note.duration * player.progress).formatted(.time(pattern: .minuteSecond)))
                        Spacer()
                        Text(Duration.seconds(note.duration).formatted(.time(pattern: .minuteSecond)))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            DatePicker("Recorded", selection: binding(\.recordedAt, fallback: note.recordedAt), displayedComponents: [.date, .hourAndMinute])
                .font(.subheadline).foregroundStyle(.secondary)
            if let error = player.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .card()
    }

    private func failureCard(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Couldn't transcribe", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
            Text(error).font(.subheadline).foregroundStyle(.secondary)
            Text("You can paste a transcript below, or try again.").font(.subheadline)
            Button("Try again") { library.retry(id); Task { await library.processQueue() } }.buttonStyle(.bordered)
        }
        .card()
    }

    private var supportCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("You're not alone", systemImage: "heart.fill").font(.headline).foregroundStyle(.pink)
            Text(Companion.supportMessage).font(.subheadline)
            HStack {
                Link(destination: URL(string: "tel:988")!) { Label("Call 988", systemImage: "phone.fill") }
                    .buttonStyle(.borderedProminent).tint(.pink)
                Link(destination: URL(string: "sms:988")!) { Label("Text 988", systemImage: "message.fill") }
                    .buttonStyle(.bordered).tint(.pink)
            }
        }
        .card()
    }

    @ViewBuilder private func companionCard(_ note: VoiceNote) -> some View {
        let isReflecting = library.reflecting.contains(id)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel("Euno's reflection", systemImage: "sparkles")
                Spacer()
                if note.insight != nil, !note.transcript.isEmpty {
                    Button { Task { await library.reflect(id) } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(isReflecting).accessibilityLabel("Reflect again")
                }
            }
            if isReflecting {
                HStack(spacing: 10) { ProgressView(); Text("Reflecting…").foregroundStyle(.secondary) }
            } else if let insight = note.insight {
                Text(insight.summary).font(.body)
                if !insight.feelings.isEmpty {
                    FlowLayout {
                        ForEach(insight.feelings, id: \.self) { feeling in
                            Text(feeling).font(.caption.weight(.medium))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Theme.lilac.opacity(0.8), in: Capsule())
                                .foregroundStyle(Theme.ink)
                        }
                    }
                }
                if !insight.observation.isEmpty { Text(insight.observation).font(.subheadline).foregroundStyle(.secondary) }
                if !insight.question.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "quote.opening").foregroundStyle(Theme.sage)
                        Text(insight.question).font(.subheadline.italic())
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.sage.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                if let suggestion = insight.suggestedMood, suggestion != note.mood {
                    HStack {
                        Text("Sounds like you might feel").font(.subheadline).foregroundStyle(.secondary)
                        MoodChip(mood: suggestion, suggested: true)
                        Spacer()
                        Button("Use") {
                            library.acceptSuggestedMood(id)
                            draft?.mood = suggestion
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
                Text(insight.source == .onDeviceAI ? "Generated on this iPhone. \(Companion.disclaimer)"
                     : "Based on word choice only. \(Companion.unavailableReason ?? "")")
                    .font(.caption2).foregroundStyle(.tertiary)
            } else if note.transcript.isEmpty {
                Text(note.status == .queued || note.status == .processing
                     ? "Euno will reflect once this note is transcribed."
                     : "Add a transcript and Euno can reflect on it.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("Get a gentle reflection and a mood suggestion for this note.").font(.subheadline).foregroundStyle(.secondary)
                Button { Task { await library.reflect(id) } } label: { Label("Reflect", systemImage: "sparkles") }
                    .buttonStyle(.borderedProminent)
            }
        }
        .card()
        .background(
            LinearGradient(colors: [Theme.lilac.opacity(0.5), Theme.sageLight.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        )
    }

    private func moodCard(_ note: VoiceNote) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("How did you feel?", systemImage: "heart")
            MoodPicker(selection: Binding(
                get: { draft?.mood ?? note.mood },
                set: { mood in
                    draft?.mood = mood
                    // Moods save right away; they're quick, deliberate taps.
                    var updated = note; updated.mood = mood; library.update(updated)
                }), suggestion: note.insight?.suggestedMood)
            TextField("Add your own reflection…", text: binding(\.reflection, fallback: note.reflection), axis: .vertical)
                .lineLimit(2...8).focused($editing)
                .padding(12).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .card()
    }

    private func transcriptCard(_ note: VoiceNote) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel("Transcript", systemImage: "text.quote")
                Spacer()
                ShareLink(item: note.transcript) { Image(systemName: "square.and.arrow.up") }
                    .disabled(note.transcript.isEmpty).accessibilityLabel("Export transcript")
            }
            TextEditor(text: $transcript)
                .focused($editing)
                .frame(minHeight: 160)
                .scrollContentBackground(.hidden)
                .padding(8).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if transcript.isEmpty {
                        Text("Paste or type a transcript to skip speech recognition.")
                            .foregroundStyle(.tertiary).padding(16).allowsHitTesting(false)
                    }
                }
            if note.segments.count > 1 {
                SectionLabel("Jump to")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(note.segments.enumerated()).filter { $0.offset % 10 == 0 }.map(\.element)) { segment in
                            Button {
                                player.play(library.audioURL(note), at: segment.start)
                            } label: {
                                Text("\(Int(segment.start / 60)):\(String(format: "%02d", Int(segment.start) % 60))")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Theme.sage.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play from \(segment.text)")
                        }
                    }
                }
            }
        }
        .card()
    }

    private func detailsCard(_ note: VoiceNote) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("Topics", systemImage: "tag")
            TextField("Separate topics with commas", text: $topics).focused($editing)
                .padding(12).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            DisclosureGroup("Details", isExpanded: $showDetails) {
                VStack(alignment: .leading, spacing: 8) {
                    if let sentiment = note.sentiment {
                        LabeledContent("Wording", value: sentiment > 0.2 ? "More positive" : sentiment < -0.2 ? "More negative" : "Mixed or neutral")
                    }
                    if let features = note.features {
                        LabeledContent("Speaking pace", value: "\(Int(features.wordsPerMinute)) words/min")
                        LabeledContent("Quiet audio", value: "\(Int(features.pauseFraction * 100))%")
                        LabeledContent("Average level", value: String(format: "%.1f dBFS", features.rmsDB))
                    }
                    LabeledContent("Status", value: note.status.rawValue.capitalized)
                    ShareLink(item: library.audioURL(note)) { Label("Export audio", systemImage: "square.and.arrow.up") }
                    Text("Wording and audio measurements are rough signals affected by your microphone and surroundings, not a reading of how you feel.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .font(.subheadline).padding(.top, 8)
            }
            .font(.subheadline.weight(.medium)).tint(Theme.sage)
        }
        .card()
    }

    // MARK: Editing

    private func binding<T>(_ keyPath: WritableKeyPath<VoiceNote, T>, fallback: T) -> Binding<T> {
        Binding(get: { draft?[keyPath: keyPath] ?? fallback }, set: { draft?[keyPath: keyPath] = $0 })
    }
    private func hasChanges(_ current: VoiceNote) -> Bool {
        guard let draft else { return false }
        return draft.title != current.title || draft.recordedAt != current.recordedAt || draft.reflection != current.reflection
            || transcript != current.transcript || topics != current.topics.joined(separator: ", ")
    }
    private func save(_ current: VoiceNote) {
        guard var value = draft else { return }
        value.mood = current.mood
        if transcript != current.transcript {
            value.segments = transcript.isEmpty ? [] : [TranscriptSegment(start: 0, text: transcript)]
            value.sentiment = TextAnalysis.sentiment(transcript)
            value.features = nil
            value.status = transcript.isEmpty ? .queued : .ready
            value.error = nil
            value.insight = nil // stale once the words change; reflect again from the note
            if topics == current.topics.joined(separator: ", ") { topics = TextAnalysis.topics(transcript).joined(separator: ", ") }
        }
        value.topics = topics.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        library.update(value); draft = value
        editing = false
        library.message = "Saved \(value.title)."
        if transcript != current.transcript, !transcript.isEmpty { Task { await library.reflect(id) } }
    }
}
