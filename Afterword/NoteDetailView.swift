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
                CardList {
                    headerSection(note)
                    playerSection(note)
                    if let match { matchSection(note, match) }
                    answeringSection(note)
                    if note.insight?.needsSupport == true || Companion.mentionsCrisis(note.transcript) { supportSection }
                    if note.status == .failed { failureSection(note) }
                    reflectionSection(note)
                    followUpSection(note)
                    transcriptSection(note)
                    moodSection(note)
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
                .navigationTitle("")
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
                    Label { Text(prompt.prefix(1).uppercased() + prompt.dropFirst()).italic() } icon: { Image(systemName: "bubble.left").foregroundStyle(.tint) }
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

    /// The note's heading, on the page itself like a journal entry: when, the title, and how it felt.
    private func headerSection(_ note: VoiceNote) -> some View {
        let mood = note.mood != .unassigned ? note.mood : (note.insight?.suggestedMood ?? .unassigned)
        let feelings = note.insight?.feelings ?? []
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(note.recordedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute()).uppercased())
                    .font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
                TextField("Title", text: binding(\.title, fallback: note.title), axis: .vertical)
                    .font(.system(.largeTitle, design: .serif, weight: .semibold)).focused($editing)
                if !feelings.isEmpty, let mix = note.insight?.mix {
                    FeelingWords(mix: mix, separator: ", ").font(.system(.title3, design: .serif)).italic()
                    // The same mix as the bar on the home screen, laid flat.
                    FeelingStrip(mix: mix).padding(.top, 4)
                    if note.insight?.feelingMix != nil {
                        FeelingWords(mix: mix, separator: "   ", showPercent: true).font(.caption)
                    }
                } else if mood != .unassigned {
                    MoodBadge(mood: mood, suggested: note.mood == .unassigned)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Clear of the row's rounded corners, which clip anything at their edges.
            .padding(.vertical, 18)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        }
    }

    /// One slim row: play, progress, time left.
    private func playerSection(_ note: VoiceNote) -> some View {
        Section {
            HStack(spacing: 12) {
                Button { player.toggle(library.audioURL(note)) } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.body.weight(.semibold)).foregroundStyle(Theme.cream)
                        .frame(width: 38, height: 38)
                        .background(Theme.oxblood, in: Circle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play recording")
                ProgressView(value: player.progress).tint(Theme.accent)
                Text(player.progress > 0 ? "-" + (note.duration * (1 - player.progress)).clock : note.duration.clock)
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(minWidth: 40, alignment: .trailing)
            }
            if let error = player.error { Text(error).font(.footnote).foregroundStyle(Theme.ember) }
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
                    Text(insight.summary).font(.system(.body, design: .serif))
                    if !insight.observation.isEmpty {
                        Text(insight.observation.prefix(1).uppercased() + insight.observation.dropFirst())
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let heard = insight.heard {
                        Label { Text(heard).font(.subheadline) } icon: { Image(systemName: "waveform").foregroundStyle(.tint) }
                            .accessibilityLabel("How you sounded: \(heard)")
                    }
                }
                .padding(.vertical, 4)
                if !insight.question.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(insight.question.prefix(1).uppercased() + insight.question.dropFirst())
                            .font(.system(.title3, design: .serif)).italic()
                            .fixedSize(horizontal: false, vertical: true)
                        if insight.isDeep, !library.processing {
                            Button { player.stop(); replying = true } label: {
                                Label("Answer out loud", systemImage: "mic.fill").font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.cream)
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(Theme.oxblood, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .listRowBackground(LinearGradient(colors: [Theme.ember.opacity(0.16), Theme.card],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing))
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
                Label("Afterword", systemImage: "sparkles")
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
                    case .onDeviceAI: Text("Written on this iPhone by Apple Intelligence. It can be wrong; your own words come first.")
                    case .cloudAI: Text("Written by Afterword AI. It can be wrong; your own words come first.")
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
        Section("Your mood") {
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
            DatePicker("Recorded", selection: binding(\.recordedAt, fallback: note.recordedAt),
                       displayedComponents: [.date, .hourAndMinute])
            LabeledContent("Topics") {
                TextField("Separate with commas", text: $topics).multilineTextAlignment(.trailing).focused($editing)
            }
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
