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
    /// The search match that opened this note, shown at the top with a way to play from that moment.
    var match: NoteSearch.Hit? = nil
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = AudioPlayer()
    @State private var draft: VoiceNote?
    @State private var transcript = ""
    @State private var topics = ""
    @State private var deleting = false
    @State private var aiProblem: String?
    @State private var replying = false
    @FocusState private var editing: Bool

    var body: some View {
        Group {
            if let note = library.notes.first(where: { $0.id == id }) {
                List {
                    headerSection(note)
                    if let match { matchSection(note, match) }
                    answeringSection(note)
                    if note.insight?.needsSupport == true || Companion.mentionsCrisis(note.transcript) { supportSection }
                    if note.status == .failed { failureSection(note) }
                    reflectionSection(note)
                    followUpSection(note)
                    moodSection(note)
                    transcriptSection(note)
                    Section("Topics") {
                        TextField("Separate topics with commas", text: $topics).focused($editing)
                    }
                    detailsSection(note)
                    Section {
                        Button("Delete Recording", role: .destructive) { deleting = true }
                            .frame(maxWidth: .infinity).disabled(library.processing)
                    }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(.compact)
                .scrollDismissesKeyboard(.interactively)
                .disabled(note.status == .processing)
                .navigationTitle(note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year()))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        if hasChanges(note) {
                            Button("Save") { save(note) }.fontWeight(.semibold)
                        } else {
                            ShareLink(item: library.audioURL(note)) { Image(systemName: "square.and.arrow.up") }
                                .accessibilityLabel("Share recording")
                        }
                    }
                    ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = false } }
                }
                .onAppear { draft = note; transcript = note.transcript; topics = note.topics.joined(separator: ", ") }
                .fullScreenCover(isPresented: $replying) {
                    RecorderView(prompt: note.insight?.question, replyTo: note.id)
                }
                .confirmationDialog("Delete this recording?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete Recording", role: .destructive) { player.stop(); library.delete(id); dismiss() }
                } message: { Text("The audio, transcript and reflection are removed from Afterword.") }
            } else {
                ContentUnavailableView("Note Unavailable", systemImage: "waveform")
            }
        }
        .onDisappear { player.stop() }
    }

    // MARK: Sections

    /// For a follow-up: the question it answers and a way back to the note it continues.
    @ViewBuilder private func answeringSection(_ note: VoiceNote) -> some View {
        let parent = note.replyTo.flatMap { id in library.notes.first { $0.id == id } }
        if parent != nil || !(note.prompt ?? "").isEmpty {
            Section {
                if let prompt = note.prompt, !prompt.isEmpty {
                    Label { Text(prompt).italic() } icon: { Image(systemName: "bubble.left").foregroundStyle(.tint) }
                        .font(.subheadline)
                }
                if let parent {
                    NavigationLink(value: parent.id) {
                        Label { Text(parent.title).lineLimit(1) } icon: { Image(systemName: "arrow.turn.up.left") }
                            .font(.subheadline)
                    }
                }
            } header: {
                Text(parent != nil ? "Follow-up to" : "Answering")
            }
        }
    }

    /// Spoken answers to this note's question, each with Afterword's reply.
    @ViewBuilder private func followUpSection(_ note: VoiceNote) -> some View {
        let replies = library.replies(to: note.id)
        if !replies.isEmpty {
            Section("Follow-ups") {
                ForEach(replies) { reply in
                    NavigationLink(value: reply.id) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("You").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer()
                                Text(reply.recordedAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(reply.transcript.isEmpty ? "Transcribing…" : reply.transcript)
                                .font(.subheadline).lineLimit(3)
                            if library.reflecting.contains(reply.id) {
                                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Afterword is replying…") }
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if let answer = reply.insight, answer.isDeep {
                                Label {
                                    Text(answer.observation.isEmpty ? answer.summary : answer.observation)
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                                } icon: { Image(systemName: "sparkles").foregroundStyle(.tint) }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func headerSection(_ note: VoiceNote) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Title", text: binding(\.title, fallback: note.title), axis: .vertical)
                    .font(.title2.weight(.bold)).focused($editing)
                HStack(spacing: 14) {
                    Button { player.toggle(library.audioURL(note)) } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3).foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .background(Color.accentColor, in: Circle())
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play recording")
                    VStack(spacing: 6) {
                        ProgressView(value: player.progress)
                        HStack {
                            Text((note.duration * player.progress).clock)
                            Spacer()
                            Text("-" + (note.duration * (1 - player.progress)).clock)
                        }
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if let error = player.error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .padding(.vertical, 6)
            DatePicker("Recorded", selection: binding(\.recordedAt, fallback: note.recordedAt),
                       displayedComponents: [.date, .hourAndMinute])
        }
    }

    private func matchSection(_ note: VoiceNote, _ match: NoteSearch.Hit) -> some View {
        Section {
            HighlightedText(text: match.snippet, highlights: match.highlights).font(.subheadline)
            if let time = match.time {
                Button { player.play(library.audioURL(note), at: max(0, time - 1)) } label: {
                    Label("Play from \(time.clock)", systemImage: "play.circle")
                }
            }
        } header: {
            Text(match.source.label.map { "Found in \($0.lowercased())" } ?? "Found in what you said")
        }
    }

    private var supportSection: some View {
        Section {
            Label {
                Text(Companion.supportMessage).font(.subheadline)
            } icon: {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
            }
            Link(destination: URL(string: "tel:988")!) { Label("Call 988", systemImage: "phone.fill") }
            Link(destination: URL(string: "sms:988")!) { Label("Text 988", systemImage: "message.fill") }
        } header: {
            Text("You're not alone")
        }
    }

    private func failureSection(_ note: VoiceNote) -> some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Couldn't transcribe").font(.subheadline.weight(.semibold))
                    Text(note.error ?? "Try again, or paste a transcript below.").font(.footnote).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Button("Try Again") { library.retry(id); Task { await library.processQueue() } }
        }
    }

    @ViewBuilder private func reflectionSection(_ note: VoiceNote) -> some View {
        let isReflecting = library.reflecting.contains(id)
        Section {
            if isReflecting {
                HStack(spacing: 10) { ProgressView(); Text("Reflecting…").foregroundStyle(.secondary) }
            } else if let insight = note.insight {
                VStack(alignment: .leading, spacing: 10) {
                    Text(insight.summary)
                    if !insight.feelings.isEmpty {
                        Text("Feeling " + insight.feelings.map { $0.lowercased() }.formatted(.list(type: .and)))
                            .font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                    }
                    if !insight.observation.isEmpty {
                        Text(insight.observation).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let heard = insight.heard {
                        Label { Text(heard).font(.subheadline) } icon: { Image(systemName: "waveform").foregroundStyle(.tint) }
                            .accessibilityLabel("How you sounded: \(heard)")
                    }
                }
                .padding(.vertical, 4)
                if !insight.question.isEmpty {
                    Label {
                        Text(insight.question).font(.subheadline).italic()
                    } icon: {
                        Image(systemName: "bubble.left").foregroundStyle(.tint)
                    }
                    if insight.isDeep, !library.processing {
                        Button { player.stop(); replying = true } label: {
                            Label("Answer Out Loud", systemImage: "mic.fill")
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
                if let suggestion = insight.suggestedMood, suggestion != note.mood {
                    HStack {
                        Text("Sounds like")
                        MoodBadge(mood: suggestion)
                        Spacer()
                        Button("Use Mood") {
                            library.acceptSuggestedMood(id)
                            draft?.mood = suggestion
                        }
                        .buttonStyle(.bordered).controlSize(.small).buttonBorderShape(.capsule)
                    }
                    .font(.subheadline)
                }
            } else if note.transcript.isEmpty {
                Text(note.status == .queued || note.status == .processing
                     ? "Afterword will reflect once this note is transcribed."
                     : "Add a transcript and Afterword can reflect on it.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Button { Task { await library.reflect(id) } } label: { Label("Reflect on This Note", systemImage: "sparkles") }
            }
        } header: {
            HStack {
                Label("Reflection", systemImage: "sparkles")
                Spacer()
                if let reason = note.insight?.fallbackReason, !isReflecting {
                    Button { aiProblem = reason } label: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .accessibilityLabel("AI reflection didn't work")
                }
                if note.insight != nil, !note.transcript.isEmpty, !isReflecting, !library.processing {
                    Button { Task { await library.reflect(id) } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Reflect again")
                }
            }
        } footer: {
            if let insight = note.insight {
                VStack(alignment: .leading, spacing: 6) {
                    if let learned = insight.learned, !learned.isEmpty, library.learningEnabled {
                        Text("Afterword will remember: " + learned.joined(separator: "; ") + ".")
                    }
                    switch insight.source {
                    case .onDeviceAI: Text("Written on this iPhone by Apple Intelligence. \(Companion.disclaimer)")
                    case .cloudAI: Text("Written by \(insight.model ?? "your AI model"). \(Companion.disclaimer)")
                    case .basic:
                        Text("Based on word choice only.")
                    }
                }
            }
        }
        .alert("AI Reflection Didn't Work", isPresented: Binding(get: { aiProblem != nil }, set: { if !$0 { aiProblem = nil } })) {
            Button("Try Again") { Task { await library.reflect(id) } }
            Button("OK", role: .cancel) {}
        } message: { Text(aiProblem ?? "") }
    }

    private func moodSection(_ note: VoiceNote) -> some View {
        Section("How did you feel?") {
            MoodPicker(selection: Binding(
                get: { draft?.mood ?? note.mood },
                set: { mood in
                    draft?.mood = mood
                    // Moods save right away; they're quick, deliberate taps.
                    var updated = note; updated.mood = mood; library.update(updated)
                }), suggestion: note.insight?.suggestedMood)
            TextField("Add your own thoughts…", text: binding(\.reflection, fallback: note.reflection), axis: .vertical)
                .lineLimit(2...8).focused($editing)
        }
    }

    private func transcriptSection(_ note: VoiceNote) -> some View {
        Section {
            TextField("Paste or type a transcript", text: $transcript, axis: .vertical)
                .lineLimit(4...)
                .focused($editing)
            if note.segments.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(note.segments.enumerated()).filter { $0.offset % 10 == 0 }.map(\.element)) { segment in
                            Button(segment.start.clock) { player.play(library.audioURL(note), at: segment.start) }
                                .font(.caption.monospacedDigit())
                                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                                .accessibilityLabel("Play from \(segment.text)")
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("Transcript")
                Spacer()
                if !note.transcript.isEmpty {
                    ShareLink(item: note.transcript) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share transcript")
                }
            }
        }
    }

    private func detailsSection(_ note: VoiceNote) -> some View {
        Section {
            DisclosureGroup("Audio Details") {
                if let sentiment = note.sentiment {
                    LabeledContent("Wording", value: sentiment > 0.2 ? "More positive" : sentiment < -0.2 ? "More negative" : "Mixed or neutral")
                }
                if let features = note.features {
                    LabeledContent("Overall pace", value: "\(Int(features.wordsPerMinute)) wpm")
                    LabeledContent("Time in pauses", value: "\(Int(features.pauseFraction * 100))%")
                    LabeledContent("Average level", value: String(format: "%.1f dBFS", features.rmsDB))
                    if let pitch = features.pitchHz { LabeledContent("Pitch", value: "\(Int(pitch.rounded())) Hz") }
                    if let range = features.pitchRange { LabeledContent("Pitch movement", value: String(format: "%.1f semitones", range)) }
                    if let rate = features.articulationRate { LabeledContent("Rate while talking", value: "\(Int(rate)) wpm") }
                    if let perMinute = features.pausesPerMinute, let mean = features.meanPause {
                        LabeledContent("Pauses", value: String(format: "%.0f/min · %.1f s avg", perMinute, mean))
                    }
                    if let longest = features.longestPause, longest > 0 { LabeledContent("Longest pause", value: String(format: "%.1f s", longest)) }
                    if let variation = features.loudnessVariation { LabeledContent("Loudness variation", value: String(format: "%.1f dB", variation)) }
                    if let clarity = features.clarityDB { LabeledContent("Voice clarity", value: String(format: "%.1f dB", clarity)) }
                    if let shift = features.pitchShift { LabeledContent("Pitch, start → end", value: String(format: "%+.1f semitones", shift)) }
                    if let shift = features.loudnessShift { LabeledContent("Loudness, start → end", value: String(format: "%+.1f dB", shift)) }
                }
                LabeledContent("Length", value: note.duration.clock)
                LabeledContent("Status", value: note.status.rawValue.capitalized)
            }
        } footer: {
            Text("Wording and audio measurements are rough signals affected by your microphone and surroundings, not a reading of how you feel.")
        }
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
            // Queued either way: with a transcript, the queue skips speech recognition and only measures
            // the audio (pace, pauses, pitch) and reflects, so a pasted transcript gets the same analysis.
            value.status = .queued
            value.error = nil
            value.insight = nil // stale once the words change; reflect again from the note
            if topics == current.topics.joined(separator: ", ") { topics = TextAnalysis.topics(transcript).joined(separator: ", ") }
        }
        value.topics = topics.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        library.update(value); draft = value
        editing = false
        if transcript != current.transcript, !transcript.isEmpty { Task { await library.processQueue() } }
    }
}
