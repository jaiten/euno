import AVFoundation
import SwiftUI

@MainActor
final class AudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var ticker: Timer?
    @Published var error: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var rate = Playback.rate
    private var quietTicks = 0
    func play(_ url: URL, at time: Double = 0) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            if player?.url != url {
                player = try AVAudioPlayer(contentsOf: url); player?.delegate = self
                player?.enableRate = true
                player?.prepareToPlay()
            }
            player?.rate = Float(rate)
            player?.isMeteringEnabled = Playback.skipSilence
            player?.currentTime = time
            currentTime = time
            player?.play()
            isPlaying = true
            quietTicks = 0
            ticker?.invalidate()
            ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let player = self.player, player.duration > 0 else { return }
                    if player.isMeteringEnabled, player.isPlaying { self.skipIfQuiet(player) }
                    self.progress = player.currentTime / player.duration
                    self.currentTime = player.currentTime
                }
            }
        } catch { self.error = "Couldn't play this recording: \(error.localizedDescription)" }
    }
    /// Skip silences: after 0.3 s of near-silence, jump ahead in half-second steps until someone's talking again.
    private func skipIfQuiet(_ player: AVAudioPlayer) {
        player.updateMeters()
        if player.averagePower(forChannel: 0) < -42 {
            quietTicks += 1
            if quietTicks >= 3, player.currentTime + 0.6 < player.duration { player.currentTime += 0.5 }
        } else { quietTicks = 0 }
    }
    /// The next speed: 1×, 1.25×, 1.5×, 2×, then 0.75×. Remembered for every note.
    func cycleRate() {
        let speeds = Playback.speeds
        let next = speeds[((speeds.firstIndex(of: rate) ?? 0) + 1) % speeds.count]
        rate = next; Playback.rate = next
        player?.rate = Float(next)
    }
    func toggle(_ url: URL) {
        if isPlaying { pause() } else { play(url, at: (player?.url == url ? player?.currentTime : nil) ?? 0) }
    }
    func pause() { player?.pause(); isPlaying = false; ticker?.invalidate() }
    func stop() { player?.stop(); isPlaying = false; ticker?.invalidate(); progress = 0; currentTime = 0 }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

struct NoteDetailView: View {
    let id: UUID
    /// The search match that opened this note, shown at the top with a way to play from that moment.
    var match: NoteSearch.Hit? = nil
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = AudioPlayer()
    @State private var draft: VoiceNote?
    /// The note as it was when editing began. Only fields that differ from it are yours to save; everything
    /// else (a new title from Afterword AI, details, smaller audio) keeps arriving underneath.
    @State private var original: VoiceNote?
    @State private var topics = ""
    @State private var deleting = false
    @State private var aiProblem: String?
    @State private var replying = false
    @State private var editingFeelings = false
    @State private var editingDate = false
    @State private var typing = false
    @State private var showRetelling = false
    @State private var openTopics: Set<String> = []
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
                    if note.isQuiet && note.reflection.isEmpty { quietSection(note) } else {
                        reflectionSection(note)
                        detailSections(note)
                        noticeSection(note)
                        yourWordsSection(note)
                    }
                    followUpSection(note)
                    transcriptSection(note)
                    detailsSection(note)
                    Section {
                        Button(role: .destructive) { deleting = true } label: {
                            Text("Delete recording").foregroundStyle(Theme.destructive)
                        }
                        .disabled(library.processing)
                    }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(20)
                .edgeFades()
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
                    ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = false; keepEdits() } }
                }
                .onAppear {
                    // Coming back from the transcript keeps anything you were in the middle of typing.
                    guard draft == nil else { return }
                    draft = note; original = note
                    topics = note.topics.filter(TextAnalysis.isUseful).joined(separator: ", ")
                }
                .task(id: note.insight?.generatedAt) { await Pacer.$urgent.withValue(true) { await library.addDetails(id) } }
                .fullScreenCover(isPresented: $replying) {
                    RecorderView(prompt: note.insight?.notice, replyTo: note.id)
                }
                .sheet(isPresented: $typing) { TranscriptEditor(id: id, initial: note.transcript) }
                .sheet(isPresented: $editingFeelings) {
                    FeelingEditor(initial: note.insight?.feelings ?? []) { words in setFeelings(words, on: note) }
                        .presentationDetents([.large])
                }
                .confirmationDialog("Delete this recording?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete recording", role: .destructive) { player.stop(); if library.delete(id) { dismiss() } }
                } message: { Text("It moves to Recently deleted for 30 days, then it's gone for good.") }
            } else {
                ContentUnavailableView("Note unavailable", systemImage: "waveform")
            }
        }
        .onDisappear { player.stop(); keepEdits() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { keepEdits() } }
    }

    /// Going back, leaving the app or closing the keyboard keeps whatever you typed.
    private func keepEdits() {
        guard let note = library.notes.first(where: { $0.id == id }), hasChanges(note) else { return }
        save(note)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    // MARK: Sections

    /// For a follow-up: the question it answers and a way back to the note it continues.
    @ViewBuilder private func answeringSection(_ note: VoiceNote) -> some View {
        let parent = note.replyTo.flatMap { id in library.notes.first { $0.id == id } }
        if parent != nil || !(note.prompt ?? "").isEmpty {
            Section {
                if let prompt = note.prompt, !prompt.isEmpty {
                    Text(prompt.prefix(1).uppercased() + prompt.dropFirst())
                        .font(.system(.title3, design: .serif, weight: .regular)).italic()
                        .padding(.vertical, 4)
                }
                if let parent {
                    NavigationLink(value: parent.id) {
                        Label { Text(parent.title).lineLimit(1) } icon: { Image(systemName: "arrow.turn.up.left").foregroundStyle(Theme.accent) }
                            .font(.subheadline)
                    }
                }
            } header: {
                SectionLabel(parent != nil ? "Follow-up to" : "Answering")
            }
        }
    }

    /// Spoken answers to this note's question, each with Afterword's reply.
    @ViewBuilder private func followUpSection(_ note: VoiceNote) -> some View {
        let replies = library.replies(to: note.id)
        if !replies.isEmpty {
            Section {
                ForEach(replies) { reply in
                    NavigationLink(value: reply.id) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("You").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer()
                                Text(reply.recordedAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.tertiary)
                            }
                            Text(!reply.hasWords ? "Transcribing…" : reply.transcript)
                                .font(.subheadline).lineLimit(3)
                            if library.reflecting.contains(reply.id) {
                                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Afterword is replying…") }
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if let answer = reply.insight, answer.isDeep {
                                Label {
                                    Text(answer.observation.isEmpty ? answer.summary : answer.observation)
                                        .font(.system(.callout, design: .serif, weight: .regular)).foregroundStyle(.secondary).lineLimit(4)
                                } icon: { Image(systemName: "sparkles").foregroundStyle(Theme.ember) }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: { SectionLabel("Follow-ups") }
        }
    }

    /// The note's heading, on the page itself like a journal entry: when, the title, and how it felt.
    private func headerSection(_ note: VoiceNote) -> some View {
        let mood = note.mood != .unassigned ? note.mood : (note.insight?.suggestedMood ?? .unassigned)
        let feelings = note.insight?.feelings ?? []
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(note.recordedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute()))
                TextField("Title", text: Binding(
                    get: { draft?.title != original?.title ? (draft?.title ?? note.title) : note.title },
                    set: { draft?.title = $0.isEmpty ? note.title : $0 }), axis: .vertical)
                    .font(Theme.Fonts.display).foregroundStyle(Theme.ink).lineLimit(1...4).focused($editing)
                if let original = note.originalName, !original.isEmpty, original != note.title {
                    Text("Imported as \u{201C}\(original)\u{201D}").font(.footnote).foregroundStyle(.secondary)
                }
                // How it felt, tappable to change: the same words the check-in uses.
                Button { editingFeelings = true } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if !feelings.isEmpty, let mix = note.insight?.mix {
                                FeelingWords(mix: mix, separator: ",  ", showPercent: note.insight?.feelingMix != nil)
                                    .font(.system(.title3, design: .serif, weight: .regular)).italic()
                            } else if mood != .unassigned {
                                Text(mood.label.lowercased()).font(.system(.title3, design: .serif, weight: .regular)).italic().foregroundStyle(mood.textColor)
                            } else if !note.isQuiet {
                                Text("How did this feel?").font(.system(.title3, design: .serif, weight: .regular)).italic().foregroundStyle(.secondary)
                            }
                            if !note.isQuiet || !feelings.isEmpty {
                                Image(systemName: "pencil").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                            }
                        }
                        // The same mix as the bar on the home screen, laid flat.
                        if !feelings.isEmpty, let mix = note.insight?.mix { FeelingStrip(mix: mix).padding(.top, 2) }
                        if let arc = note.insight?.arc {
                            Text(arc).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink2)
                                .accessibilityLabel("How it moved: \(arc.replacingOccurrences(of: "→", with: "then"))")
                        }
                        if let heard = note.insight?.heard {
                            Label { Text(heard).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                                icon: { Image(systemName: "waveform").font(.footnote).foregroundStyle(Theme.ember) }
                                .accessibilityLabel("How you sounded: \(heard)")
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Feelings. Edit")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Clear of the row's rounded corners, which clip anything at their edges.
            .padding(.top, 22).padding(.bottom, 16).padding(.horizontal, 2)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        }
    }

    /// One slim row: play, progress, time left.
    private func playerSection(_ note: VoiceNote) -> some View {
        Section {
            HStack(spacing: 14) {
                Button { player.toggle(library.audioURL(note)) } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.body.weight(.semibold)).foregroundStyle(Theme.onFill)
                        .frame(width: 40, height: 40)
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
                }
                .frame(height: 4)
                .accessibilityHidden(true)
                Text(player.progress > 0 ? "-" + (note.duration * (1 - player.progress)).clock : note.duration.clock)
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(minWidth: 40, alignment: .trailing)
                SpeedButton(player: player)
            }
            .padding(.vertical, 2)
            if let error = player.error { WarningLine(text: error) }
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
            SectionLabel(match.source.label.map { "Found in \($0.lowercased())" } ?? "Found in what you said")
        }
    }

    private var supportSection: some View {
        Section {
            Label {
                Text(Companion.supportMessage).font(.subheadline)
            } icon: {
                Image(systemName: "heart.fill").foregroundStyle(Theme.accent)
            }
            Link(destination: URL(string: "tel:988")!) { Label("Call 988", systemImage: "phone") }
            Link(destination: URL(string: "sms:988")!) { Label("Text 988", systemImage: "message") }
        } header: {
            SectionLabel("You're not alone")
        }
    }

    /// Something went wrong hearing it: say so once, then the three ways forward.
    private func failureSection(_ note: VoiceNote) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                WarningLine(text: "Couldn't make out this one")
                if SpeechService.isDenied {
                    Text("Speech recognition is off for Afterword. Turn it on in Settings, or type what you said.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text(note.error.map { $0 + " " } ?? "").font(.footnote).foregroundStyle(.secondary)
                    + Text("Try again, or type what you said.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            NoteActions(onSettings: SpeechService.isDenied ? { openSettings() } : nil,
                        onRetry: SpeechService.isDenied ? nil : { library.retry(id); Task { await library.processQueue() } },
                        onType: { typing = true }, onDelete: { deleting = true })
        }
    }

    /// No words in it (a pocket tap, a second of silence). Nothing's wrong; it just has nothing to reflect on.
    private func quietSection(_ note: VoiceNote) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(note.isTooShortToHear ? "Too short to hear anything" : "No words in this one")
                    .font(.system(.title3, design: .serif, weight: .regular))
                Text(note.isTooShortToHear ? "Probably a stray tap. You can delete it, or keep it if it matters."
                                           : "Afterword didn't hear anyone talking. If there was, type what was said.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            NoteActions(onRetry: nil, onType: { typing = true }, onDelete: { deleting = true })
        }
    }

    @ViewBuilder private func reflectionSection(_ note: VoiceNote) -> some View {
        let isReflecting = library.reflecting.contains(id)
        Section {
            if isReflecting {
                HStack(spacing: 10) { ProgressView(); Text("Reflecting…").foregroundStyle(.secondary) }
            } else if let insight = note.insight {
                VStack(alignment: .leading, spacing: 12) {
                    Text(insight.summary).font(.system(.title3, design: .serif, weight: .regular))
                        .fixedSize(horizontal: false, vertical: true)
                    // The whole account, in order, with the specifics.
                    if let story = insight.story, insight.threads?.isEmpty ?? true || showRetelling {
                        Text(story).font(.body).foregroundStyle(Theme.ink2)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 6)
                // With topics below, the long version waits until it's asked for.
                if insight.story != nil, !(insight.threads ?? []).isEmpty {
                    Button { withAnimation(.snappy) { showRetelling.toggle() } } label: {
                        Text(showRetelling ? "Show less" : "Read the full account")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
                if let learned = insight.learned, !learned.isEmpty, library.learningEnabled {
                    DisclosureGroup {
                        ForEach(learned, id: \.self) { Text($0).font(.subheadline).foregroundStyle(.secondary) }
                    } label: {
                        Text("Saved to memory (\(learned.count))").font(.subheadline)
                    }
                    .tint(Theme.ink3)
                }
            } else if !note.hasWords {
                Text(note.status == .queued || note.status == .processing
                     ? "Afterword AI will reflect once this note is transcribed."
                     : "Add a transcript and Afterword AI can reflect on it.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Button { Task { await library.reflect(id) } } label: { Label("Reflect on this note", systemImage: "sparkles") }
            }
        } header: {
            HStack {
                SectionLabel("What it's about", ai: true)
                Spacer()
                if let reason = note.insight?.fallbackReason, !isReflecting {
                    Button { aiProblem = reason } label: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    }
                    .accessibilityLabel("AI reflection didn't work")
                }
                if note.insight != nil, note.hasWords, !isReflecting, !library.processing {
                    Button { Task { await library.reflect(id) } } label: { Image(systemName: "arrow.clockwise").foregroundStyle(Theme.accent) }
                        .accessibilityLabel("Reflect again")
                }
            }
        } footer: {
            if let insight = note.insight {
                Group {
                    switch insight.source {
                    case .onDeviceAI: Text("Written by Afterword AI, on this iPhone. It can be wrong; your words come first.")
                    case .cloudAI: Text("Written by Afterword AI. It can be wrong; your words come first.")
                    case .basic: Text("Based on word choice only.")
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
        .alert("AI reflection didn't work", isPresented: Binding(get: { aiProblem != nil }, set: { if !$0 { aiProblem = nil } })) {
            Button("Try again") { Task { await library.reflect(id) } }
            Button("OK", role: .cancel) {}
        } message: { Text(aiProblem ?? "") }
    }

    /// Your own thoughts, right under Afterword AI's question.
    private func yourWordsSection(_ note: VoiceNote) -> some View {
        Section {
            TextField("Add your own thoughts…", text: binding(\.reflection, fallback: note.reflection), axis: .vertical)
                .lineLimit(2...8).focused($editing)
        } header: { SectionLabel("Your thoughts") }
    }

    private func transcriptSection(_ note: VoiceNote) -> some View {
        Section {
            HStack(spacing: 14) {
                NavigationLink {
                    TranscriptView(id: id, player: player)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(!note.hasWords ? "Add a transcript" : "Transcript").font(.body.weight(.medium))
                        if note.hasWords {
                            let words = note.transcript.split(whereSeparator: \.isWhitespace).count
                            Text("\(words) words · tap a paragraph to hear it").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if note.hasWords {
                    ShareLink(item: note.transcript) {
                        Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Share transcript")
                }
            }
            .padding(.vertical, 2)
        }
    }

    /// The longer read: what the note covered and the lines that mattered, each playable from its moment.
    @ViewBuilder private func detailSections(_ note: VoiceNote) -> some View {
        if let insight = note.insight, insight.isDeep, !library.reflecting.contains(id) {
            if insight.hasDetails {
                let threads = insight.threads ?? []
                let points = threads.isEmpty ? (insight.keyPoints ?? []) : [], intentions = insight.intentions ?? []
                if !threads.isEmpty {
                    Section {
                        ForEach(threads, id: \.topic) { thread in topicRow(thread, note: note) }
                    } header: {
                        HStack {
                            SectionLabel("Topics")
                            Spacer()
                            if library.detailing.contains(id) { ProgressView().controlSize(.mini) }
                            else if threads.count > 1, threads.contains(where: { !$0.more.isEmpty }) {
                                let all = openTopics.count == threads.count
                                Button(all ? "Close all" : "Open all") {
                                    withAnimation(.snappy) { openTopics = all ? [] : Set(threads.map(\.topic)) }
                                }
                                .font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent).textCase(nil)
                            }
                        }
                    }
                }
                if !points.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 14) { ForEach(points, id: \.self) { bullet($0) } }
                            .padding(.vertical, 6)
                    } header: { SectionLabel("What you said") }
                }
                // Things you said you'd do, set apart so they're easy to find again.
                if !intentions.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(intentions, id: \.self) { intention in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "arrow.turn.down.right").font(.footnote.weight(.semibold))
                                        .foregroundStyle(Theme.accent).padding(.top, 3)
                                    Text(intention).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    } header: { SectionLabel("You said you\u{2019}d") }
                }
                if let quotes = insight.quotes, !quotes.isEmpty {
                    Section {
                        ForEach(quotes, id: \.self) { quote in
                            let time = QuoteFinder.time(of: quote, in: note.segments)
                            Button {
                                player.play(library.audioURL(note), at: max(0, (time ?? 0) - 0.5))
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text("\u{201C}\(quote)\u{201D}")
                                        .font(.system(.headline, design: .serif, weight: .regular)).italic()
                                        .foregroundStyle(Theme.ink)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    if let time, note.segments.count > 1 {
                                        Label(time.clock, systemImage: "play.fill")
                                            .font(.caption.monospacedDigit().weight(.semibold))
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Plays the recording from this moment")
                        }
                    } header: { SectionLabel("In your words") }
                }
            } else if library.detailing.contains(id) {
                Section {
                    HStack(spacing: 10) { ProgressView(); Text("Pulling out the details…").foregroundStyle(.secondary) }
                }
            }
        }
    }

    /// A subject and its gist; tapping opens the specifics and the moment you talked about it.
    private func topicRow(_ thread: NoteThread, note: VoiceNote) -> some View {
        let open = openTopics.contains(thread.topic)
        let time = thread.quote.flatMap { QuoteFinder.time(of: $0, in: note.segments) }
        let canOpen = !thread.more.isEmpty || thread.quote != nil
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy) { if open { openTopics.remove(thread.topic) } else { openTopics.insert(thread.topic) } }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(thread.topic).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.ink)
                            if let feeling = thread.feeling {
                                Text(feeling).font(.footnote.weight(.medium)).foregroundStyle(FeelingColor.textColor(for: feeling))
                            }
                        }
                        Text(thread.gist).font(.subheadline).foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if canOpen {
                        Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink3)
                            .rotationEffect(.degrees(open ? 180 : 0)).padding(.top, 5)
                    }
                }
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canOpen)
            .accessibilityHint(canOpen ? (open ? "Closes the details" : "Opens the details") : "")
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(thread.more, id: \.self) { bullet($0) }
                    if let quote = thread.quote {
                        Button { player.play(library.audioURL(note), at: max(0, (time ?? 0) - 0.5)) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "play.fill").font(.caption).foregroundStyle(Theme.accent)
                                Text("\u{201C}\(quote)\u{201D}").font(.system(.callout, design: .serif, weight: .regular)).italic().foregroundStyle(Theme.ink)
                                if let time, note.segments.count > 1 {
                                    Text(time.clock).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.accent)
                                }
                            }
                            .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Plays the recording from this moment")
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.vertical, 4)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(Theme.ink3).frame(width: 5, height: 5).padding(.top, 8)
            Text(text).font(.subheadline).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One thing worth noticing: a mirror, not advice. Older reflections, written with a question, lead with their takeaway.
    @ViewBuilder private func noticeSection(_ note: VoiceNote) -> some View {
        if let insight = note.insight, insight.isDeep, !library.reflecting.contains(id),
           let notice = insight.notice {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text(notice)
                        .font(.system(.title3, design: .serif, weight: .regular).weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) { Capsule().fill(Theme.ember).frame(width: 3) }
                    if !library.processing {
                        Button { player.stop(); replying = true } label: {
                            Label("Answer out loud", systemImage: "mic.fill").font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 8)
            } header: { SectionLabel("Worth noticing", ai: true) }
        }
    }

    private func detailsSection(_ note: VoiceNote) -> some View {
        let date = draft?.recordedAt ?? note.recordedAt
        return Section {
            Button { withAnimation(.snappy) { editingDate.toggle() } } label: {
                HStack {
                    Text("Recorded")
                    Spacer()
                    Text(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                        .foregroundStyle(.secondary)
                    Text(editingDate ? "Done" : "Edit").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).padding(.leading, 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if editingDate {
                DatePicker("Recorded", selection: binding(\.recordedAt, fallback: note.recordedAt),
                           displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                    .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Topics")
                TextField("Separate with commas", text: $topics).foregroundStyle(.secondary).focused($editing)
            }
            .padding(.vertical, 2)
            DisclosureGroup("Audio details") {
                if let sentiment = note.sentiment {
                    LabeledContent("Wording", value: sentiment > 0.2 ? "More positive" : sentiment < -0.2 ? "More negative" : "Even")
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
            .tint(Theme.ink3)
        } header: { SectionLabel("Details") } footer: {
            Text("Wording and audio measurements are rough signals affected by your microphone and surroundings, not a reading of how you feel.")
                .foregroundStyle(.secondary)
        }
    }

    /// Your own choice of feelings replaces the AI's, shared evenly, and sets the note's mood for filters.
    private func setFeelings(_ words: [String], on note: VoiceNote) {
        var updated = library.notes.first(where: { $0.id == note.id }) ?? note
        let mix = words.map { FeelingShare(feeling: $0, share: 1 / Double(max(words.count, 1))) }
        if updated.insight == nil {
            updated.insight = NoteInsight(summary: "", suggestedMood: nil, feelings: words, observation: "", question: "",
                                          needsSupport: false, source: .basic)
        }
        updated.insight?.feelings = words
        updated.insight?.feelingMix = words.isEmpty ? nil : mix
        if let first = words.first, let area = FeelingColor.area(of: first) { updated.mood = area.mood(for: first) }
        else if words.isEmpty { updated.mood = .unassigned }
        library.update(updated)
        draft?.mood = updated.mood
    }

    // MARK: Editing

    private func binding<T>(_ keyPath: WritableKeyPath<VoiceNote, T>, fallback: T) -> Binding<T> {
        Binding(get: { draft?[keyPath: keyPath] ?? fallback }, set: { draft?[keyPath: keyPath] = $0 })
    }
    private func hasChanges(_ current: VoiceNote) -> Bool {
        guard let draft, let original else { return false }
        return draft.title != original.title || draft.recordedAt != original.recordedAt || draft.reflection != original.reflection
            || topics != original.topics.filter(TextAnalysis.isUseful).joined(separator: ", ")
    }
    /// Writes only what you changed onto the note as it is now.
    private func save(_ current: VoiceNote) {
        guard let draft, let original else { return }
        var value = current
        if draft.title != original.title, !draft.title.trimmingCharacters(in: .whitespaces).isEmpty { value.title = draft.title }
        if draft.recordedAt != original.recordedAt { value.recordedAt = draft.recordedAt }
        if draft.reflection != original.reflection { value.reflection = draft.reflection }
        if topics != original.topics.filter(TextAnalysis.isUseful).joined(separator: ", ") {
            // The filler topics the page hides stay on the note.
            value.topics = topics.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                + current.topics.filter { !TextAnalysis.isUseful($0) }
        }
        library.update(value)
        self.draft = value; self.original = value
        topics = value.topics.filter(TextAnalysis.isUseful).joined(separator: ", ")
    }
}

/// The ways forward for a note Afterword couldn't hear: try again, type it, or let it go.
struct NoteActions: View {
    var onSettings: (() -> Void)? = nil
    var onRetry: (() -> Void)?
    var onType: () -> Void
    var onDelete: () -> Void
    var body: some View {
        // Side by side when they fit, stacked when the text is large.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { pills }
            VStack(alignment: .leading, spacing: 8) { pills }
        }
        .padding(.vertical, 2)
    }
    @ViewBuilder private var pills: some View {
            if let onSettings { pill("Open Settings", "gear", action: onSettings) }
            if let onRetry { pill("Try again", "arrow.clockwise", action: onRetry) }
            pill("Type it", "keyboard", action: onType)
            pill("Delete", "trash", action: onDelete)
    }
    private func pill(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Not a Label: list rows line up a Label's icon and squeeze its words out.
            HStack(spacing: 6) { Image(systemName: symbol); Text(title) }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.accent.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.borderless)
    }
}

/// Playback settings, remembered across launches.
enum Playback {
    static let speeds: [Double] = [1, 1.25, 1.5, 2, 0.75]
    static var rate: Double {
        get { let r = UserDefaults.standard.double(forKey: "playbackRate"); return r > 0 ? r : 1 }
        set { UserDefaults.standard.set(newValue, forKey: "playbackRate") }
    }
    static var skipSilence: Bool {
        get { UserDefaults.standard.bool(forKey: "skipSilence") }
        set { UserDefaults.standard.set(newValue, forKey: "skipSilence") }
    }
    static func label(_ rate: Double) -> String {
        (rate == rate.rounded() ? String(Int(rate)) : String(format: "%g", rate)) + "×"
    }
}

/// Tap to change speed.
struct SpeedButton: View {
    @ObservedObject var player: AudioPlayer
    var body: some View {
        Button { player.cycleRate() } label: {
            Text(Playback.label(player.rate))
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(player.rate == 1 ? Theme.ink2 : Theme.accent)
                .frame(minWidth: 34).padding(.vertical, 5)
                .background(player.rate == 1 ? Theme.well : Theme.accent.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Playback speed \(Playback.label(player.rate))")
    }
}
