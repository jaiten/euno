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
    /// The pauses in this recording, for skipping.
    private var quiet: [ClosedRange<Double>] = []
    private var measuring: Task<Void, Never>?
    /// The quote being played on its own, for lists of them, and where in the recording it ends.
    @Published private(set) var clip: String?
    private var clipEnd: Double?
    /// Recordings play without sound while the app is being tested in the simulator.
    private func hushIfTesting() {
        #if targetEnvironment(simulator)
        let run = ProcessInfo.processInfo.environment
        if run["AFTERWORD_SILENT"] != nil || run["XCTestConfigurationFilePath"] != nil { player?.volume = 0 }
        #endif
    }

    /// Plays just one quote, then stops. The little extra at the end keeps the last word whole.
    func play(clip id: String, of url: URL, from start: Double, to end: Double?) {
        error = nil
        play(url, at: start)
        clip = id
        clipEnd = end.map { $0 + 0.3 }
    }

    /// Plays the moment someone's name is said. Inside a long phrase, its pauses are measured first, so it starts on the right words.
    func play(_ moment: SpokenMoment, id: String, of url: URL) {
        let estimated = max(moment.from.length, moment.to.length) > 4
        guard estimated else { let clip = moment.clip(); return play(clip: id, of: url, from: clip.start, to: clip.end) }
        pause()
        clip = id; error = nil
        let from = moment.from.start, to = moment.to.end
        Task {
            let quiet = await Task.detached(priority: .userInitiated) { Silences.find(in: url, from: from, to: to) }.value
            guard clip == id, !isPlaying else { return }
            let clip = moment.clip(quiet: quiet)
            play(clip: id, of: url, from: clip.start, to: clip.end)
        }
    }

    func play(_ url: URL, at time: Double = 0) {
        clip = nil; clipEnd = nil
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            if player?.url != url {
                player = try AVAudioPlayer(contentsOf: url); player?.delegate = self; hushIfTesting()
                player?.enableRate = true
                player?.prepareToPlay()
            }
            player?.rate = Float(rate)
            player?.currentTime = time
            currentTime = time
            player?.play()
            isPlaying = true
            quiet = []
            measuring?.cancel()
            if Playback.skipSilence {
                measuring = Task { [weak self] in
                    let found = await Silences.shared.all(in: url)
                    if !Task.isCancelled { self?.quiet = found }
                }
            }
            ticker?.invalidate()
            let ticker = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let player = self.player, player.duration > 0 else { return }
                    if player.isPlaying { self.skipIfQuiet(player) }
                    self.progress = player.currentTime / player.duration
                    self.currentTime = player.currentTime
                    if let end = self.clipEnd, player.currentTime >= end { self.pause() }
                }
            }
            // Keeps going while a page is being scrolled, or quotes would run on and pauses wouldn't be skipped.
            RunLoop.main.add(ticker, forMode: .common)
            self.ticker = ticker
        } catch { self.error = "Couldn't play this recording: \(error.localizedDescription)" }
    }
    /// Skip silences: on reaching a pause, straight to where the talking starts again.
    private func skipIfQuiet(_ player: AVAudioPlayer) {
        let now = player.currentTime
        guard let pause = quiet.first(where: { $0.contains(now) }), pause.upperBound - now > 0.25 else { return }
        player.currentTime = min(pause.upperBound, player.duration - 0.05)
    }
    /// The next speed: 1×, 1.25×, 1.5×, 2×, then 0.75×. Remembered for every note.
    func cycleRate() {
        let speeds = Playback.speeds
        let next = speeds[((speeds.firstIndex(of: rate) ?? 0) + 1) % speeds.count]
        rate = next; Playback.rate = next
        player?.rate = Float(next)
    }
    /// Moves to a point without starting or stopping playback.
    func seek(_ url: URL, to time: Double) {
        do {
            if player?.url != url {
                player = try AVAudioPlayer(contentsOf: url); player?.delegate = self; hushIfTesting()
                player?.enableRate = true
                player?.prepareToPlay()
            }
            guard let player else { return }
            // Just short of the end, so letting go there doesn't jump back to the start.
            player.currentTime = min(max(0, time), max(0, player.duration - 0.2))
            currentTime = player.currentTime
            progress = player.duration > 0 ? player.currentTime / player.duration : 0
        } catch { self.error = "Couldn't play this recording: \(error.localizedDescription)" }
    }
    /// Whether this recording is the one playing, for lists with a play button on every row.
    func isPlaying(_ url: URL) -> Bool { isPlaying && player?.url == url }
    func toggle(_ url: URL) {
        if isPlaying, player?.url == url { pause() } else { play(url, at: (player?.url == url ? player?.currentTime : nil) ?? 0) }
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
    @Environment(LibraryStore.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = AudioPlayer()
    @State private var draft: VoiceNote?
    /// The note as it was last saved. Only fields that differ from it are yours to save; everything
    /// else (a new title from Afterword AI, details, smaller audio) keeps arriving underneath.
    @State private var original: VoiceNote?
    @State private var topics = ""
    /// The note before this run of edits, while Undo is on offer.
    @State private var beforeEdits: VoiceNote?
    @State private var deleting = false
    @State private var aiProblem: String?
    @State private var replying = false
    @State private var editingFeelings = false
    @State private var editingDate = false
    @State private var typing = false
    @State private var showTranscript = false
    @State private var showRetelling = false
    @State private var openTopics: Set<String> = []
    @FocusState private var editing: Bool

    var body: some View {
        Group {
            if let note = library.notes.first(where: { $0.id == id }) {
                page(note)
            } else {
                ContentUnavailableView("Note unavailable", systemImage: "waveform")
            }
        }
        // The transcript shares this player, so going there doesn't stop it.
        .onDisappear { if !showTranscript { player.stop() }; keepEdits() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { keepEdits() } }
    }

    private func page(_ note: VoiceNote) -> some View {
        sheets(saving(chrome(sections(note), note), note), note)
    }

    private func sections(_ note: VoiceNote) -> some View {
        CardList(top: 0) {
            headerSection(note)
            if let match { matchSection(note, match) }
            answeringSection(note)
            if note.insight?.needsSupport == true || Companion.mentionsCrisis(note.transcript) { supportSection }
            if note.status == .failed { failureSection(note) }
            else if note.isQuiet && note.reflection.isEmpty { quietSection(note) }
            else {
                gistSection(note)
                detailSections(note)
                noticeSection(note)
            }
            followUpSection(note)
            yourWordsSection(note)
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
    }

    private func chrome(_ content: some View, _ note: VoiceNote) -> some View {
        content
        .edgeFades()
        .scrollDismissesKeyboard(.interactively)
        .disabled(note.status == .processing)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !editing, note.hasAudio || note.hasWords {
                NotePlayer(note: note, url: library.audioURL(note), player: player) {
                    showTranscript = true
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showTranscript) { TranscriptView(id: id, player: player) }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if beforeEdits != nil {
                    Button("Undo", systemImage: "arrow.uturn.backward") { undo() }.labelStyle(.titleAndIcon)
                }
                if note.hasAudio {
                    ShareLink(item: library.audioURL(note)) { Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.ink) }
                        .tint(Theme.ink)
                        .accessibilityLabel("Share recording")
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                if beforeEdits != nil { Text("Saved").font(.subheadline).foregroundStyle(Theme.ink2) }
                Spacer()
                Button("Done") { editing = false; keepEdits() }
            }
        }
    }

    private func saving(_ content: some View, _ note: VoiceNote) -> some View {
        content
        .onAppear {
            // Coming back from the transcript keeps anything you were in the middle of typing.
            guard draft == nil else { return }
            draft = note; original = note
            topics = shownTopics(note)
            if Playback.autoplay, note.hasAudio, note.status != .processing { player.play(library.audioURL(note)) }
        }
        // Saves itself a moment after you stop typing.
        .task(id: editKey) {
            guard hasChanges(note), (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
            keepEdits()
        }
        .onChange(of: editing) { _, now in
            guard !now else { return }
            keepEdits()
            if draft?.title.trimmingCharacters(in: .whitespaces).isEmpty == true { draft?.title = original?.title ?? note.title }
        }
        .task(id: note.insight?.generatedAt) { await Pacer.$urgent.withValue(true) { await library.addDetails(id) } }
    }

    private func sheets(_ content: some View, _ note: VoiceNote) -> some View {
        content
        .fullScreenCover(isPresented: $replying) {
            RecorderView(prompt: note.insight?.questionToAnswer, lead: note.insight?.notice, replyTo: note.id)
        }
        .sheet(isPresented: $typing) { TranscriptEditor(id: id, initial: note.transcript) }
        .sheet(isPresented: $editingFeelings) {
            FeelingEditor(initial: note.insight?.feelings ?? []) { words in setFeelings(words, on: note) }
                .presentationDetents([.large])
        }
        .confirmationDialog("Delete this recording?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete recording", role: .destructive) { player.stop(); if library.delete(id) { dismiss() } }
        } message: { Text("It moves to Recently deleted for 30 days, then it's gone for good.") }
        .alert("AI reflection didn't work", isPresented: Binding(get: { aiProblem != nil }, set: { if !$0 { aiProblem = nil } })) {
            Button("Try again") { Task { await library.reflect(id) } }
            Button("OK", role: .cancel) {}
        } message: { Text(aiProblem ?? "") }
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
                        Label { Text(parent.title).oneLine() } icon: { Image(systemName: "arrow.turn.up.left").foregroundStyle(Theme.ink2) }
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
            VStack(alignment: .leading, spacing: 6) {
                Text(note.recordedAt.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year().hour().minute()))
                    .font(.footnote).foregroundStyle(.secondary)
                TextField("Title", text: Binding(
                    get: { draft?.title != original?.title ? (draft?.title ?? note.title) : note.title },
                    set: { draft?.title = $0 }), axis: .vertical)
                    .font(Theme.Fonts.noteTitle).foregroundStyle(Theme.ink).lineLimit(1...6).focused($editing)
                // How it felt, tappable to change: the same words the check-in uses.
                Button { editingFeelings = true } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if !feelings.isEmpty, let mix = note.insight?.mix {
                                FeelingWords(mix: mix).font(.subheadline.weight(.semibold))
                            } else if mood != .unassigned {
                                Text(mood.label.lowercased()).font(.subheadline.weight(.semibold)).foregroundStyle(mood.textColor)
                            } else if !note.isQuiet, note.status != .failed {
                                Text("How did this feel?").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            }
                            if (!note.isQuiet && note.status != .failed) || !feelings.isEmpty {
                                Image(systemName: "pencil").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                            }
                        }
                        // The same mix as the bar on the home screen, laid flat.
                        if !feelings.isEmpty, let mix = note.insight?.mix { FeelingStrip(mix: mix) }
                    }
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Feelings: \(feelings.isEmpty ? "none yet" : feelings.joined(separator: ", ")). Edit")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Clear of the row's rounded corners, which clip anything at their edges.
            .padding(.top, 14).padding(.bottom, 14).padding(.horizontal, 2)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        }
    }

    private func matchSection(_ note: VoiceNote, _ match: NoteSearch.Hit) -> some View {
        Section {
            HighlightedText(text: match.snippet, highlights: match.highlights).font(.subheadline)
            if let time = match.time, note.hasAudio {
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

    /// Something went wrong hearing it: what happened, and the one thing most likely to fix it.
    private func failureSection(_ note: VoiceNote) -> some View {
        let denied = SpeechService.isDenied
        return TroubleCard(symbol: denied ? "mic.fill" : "waveform.badge.exclamationmark",
                           title: denied ? "Speech recognition is off" : "Couldn't make out this one",
                           text: denied ? "Your recording is safe. Turn it on and Afterword will write it out."
                                        : (note.error ?? "Your recording is safe. Try again, or type what you said.")) {
            NoteActions(main: denied ? ("Open Settings", openSettings)
                                     : ("Try again", { library.retry(id); Task { await library.processQueue() } }),
                        onType: { typing = true }, onDelete: { deleting = true })
        }
    }

    /// No words in it (a pocket tap, a second of silence). Nothing's wrong; it just has nothing to reflect on.
    private func quietSection(_ note: VoiceNote) -> some View {
        TroubleCard(symbol: "speaker.slash", title: note.isTooShortToHear ? "Too short to hear anything" : "No words in this one",
                    text: note.isTooShortToHear ? "Probably a stray tap." : "If someone was talking, type what was said.") {
            NoteActions(onType: { typing = true }, onDelete: { deleting = true })
        }
    }

    /// The note in a sentence or two, with the longer account a tap away.
    @ViewBuilder private func gistSection(_ note: VoiceNote) -> some View {
        let isReflecting = library.reflecting.contains(id)
        Section {
            if isReflecting {
                HStack(spacing: 10) { ProgressView(); Text("Reflecting…").foregroundStyle(.secondary) }
            } else if let insight = note.insight, !insight.summary.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text(insight.summary).font(.system(.title3, design: .serif, weight: .regular))
                        .fixedSize(horizontal: false, vertical: true)
                    if let story = insight.story {
                        Unfold(open: showRetelling) {
                            Text(story).font(.body).foregroundStyle(Theme.ink2)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 10)
                        }
                    }
                    if insight.story != nil || insight.fallbackReason != nil {
                        HStack {
                            if insight.story != nil {
                                Button { withAnimation(.snappy) { showRetelling.toggle() } } label: {
                                    Text(showRetelling ? "Less" : "More").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                                        .padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                            } else { Spacer() }
                            if let reason = insight.fallbackReason {
                                Button { aiProblem = reason } label: {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning).padding(.top, 10)
                                }
                                .accessibilityLabel("AI reflection didn't work")
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 6)
            } else if !note.hasWords {
                Text(note.status == .queued || note.status == .processing ? "Waiting to be transcribed." : "Add a transcript and Afterword AI can reflect on it.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Button { Task { await library.reflect(id) } } label: { Label("Reflect on this note", systemImage: "sparkles") }
            }
        }
    }

    /// Your own thoughts, saved as you type.
    private func yourWordsSection(_ note: VoiceNote) -> some View {
        Section {
            TextField("Add your own thoughts…", text: binding(\.reflection, fallback: note.reflection), axis: .vertical)
                .lineLimit(2...12).focused($editing)
        } header: { SectionLabel("Your thoughts") }
    }

    /// The topics, which open up into everything said about each. Notes read before topics existed keep their points and quotes.
    @ViewBuilder private func detailSections(_ note: VoiceNote) -> some View {
        if let insight = note.insight, insight.isDeep, !library.reflecting.contains(id) {
            if insight.hasDetails {
                let threads = insight.threads ?? []
                let placed = NoteThread.place(insight.intentions ?? [], in: threads)
                if !threads.isEmpty {
                    Section {
                        ForEach(threads, id: \.topic) { thread in topicRow(thread, intentions: placed.byTopic[thread.topic] ?? [], note: note) }
                    } header: {
                        HStack {
                            SectionLabel("Topics")
                            Spacer()
                            if library.detailing.contains(id) { ProgressView().controlSize(.mini) }
                        }
                    }
                } else {
                    if let points = insight.keyPoints, !points.isEmpty {
                        Section {
                            VStack(alignment: .leading, spacing: 14) { ForEach(points, id: \.self) { bullet($0) } }
                                .padding(.vertical, 6)
                        } header: { SectionLabel("What you said") }
                    }
                    if let quotes = insight.quotes, !quotes.isEmpty {
                        Section { ForEach(quotes, id: \.self) { quoteButton($0, note: note, showTime: true).padding(.vertical, 4) } } header: { SectionLabel("In your words") }
                    }
                }
                if !placed.left.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 12) { ForEach(placed.left, id: \.self) { intentionLine($0) } }.padding(.vertical, 6)
                    } header: { SectionLabel("You said you\u{2019}d") }
                }
            } else if library.detailing.contains(id) {
                Section { HStack(spacing: 10) { ProgressView(); Text("Finding the topics…").foregroundStyle(.secondary) } }
            }
        }
    }

    private func intentionLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrow.turn.down.right").font(.footnote.weight(.semibold))
            Text(text).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.accent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You said you'd: \(text)")
    }

    private func quoteButton(_ quote: String, note: VoiceNote, showTime: Bool) -> some View {
        let time = QuoteFinder.time(of: quote, in: note.segments)
        return Button { player.play(library.audioURL(note), at: max(0, (time ?? 0) - 0.5)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if note.hasAudio { Image(systemName: "play.fill").font(.caption).foregroundStyle(Theme.accent) }
                Text("\u{201C}\(quote)\u{201D}").font(.system(.callout, design: .serif, weight: .regular)).italic().uncutItalics().foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if showTime, let time, note.segments.count > 1 {
                    Spacer(minLength: 4)
                    Text(time.clock).font(.caption.monospacedDigit()).foregroundStyle(Theme.ink2)
                }
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!note.hasAudio)
        .accessibilityHint(note.hasAudio ? "Plays the recording from this moment" : "")
    }

    /// A subject and its gist; tapping opens the specifics, your own words, and what you said you'd do about it.
    private func topicRow(_ thread: NoteThread, intentions: [String], note: VoiceNote) -> some View {
        let open = openTopics.contains(thread.topic)
        let time = thread.quote.flatMap { QuoteFinder.time(of: $0, in: note.segments) }
        let canOpen = !thread.more.isEmpty || thread.quote != nil || !intentions.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy) { if open { openTopics.remove(thread.topic) } else { openTopics.insert(thread.topic) } }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(thread.topic).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.ink)
                        Text(thread.gist).font(.subheadline).foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let feeling = thread.feeling {
                            Text(feeling).font(.footnote.weight(.semibold)).foregroundStyle(FeelingColor.textColor(for: feeling))
                        }
                    }
                    Spacer(minLength: 0)
                    if let time, note.segments.count > 1 { Text(time.clock).font(.caption.monospacedDigit()).foregroundStyle(Theme.ink2) }
                    if canOpen {
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                }
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canOpen)
            .accessibilityHint(canOpen ? (open ? "Closes the details" : "Opens the details") : "")
            if canOpen {
                Unfold(open: open) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(thread.more, id: \.self) { bullet($0) }
                        if let quote = thread.quote { quoteButton(quote, note: note, showTime: false) }
                        ForEach(intentions, id: \.self) { intentionLine($0) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(Theme.ink3).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
            Text(text).font(.subheadline).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One thing worth noticing: a mirror, not advice. The question under it is there to answer out loud.
    @ViewBuilder private func noticeSection(_ note: VoiceNote) -> some View {
        if let insight = note.insight, insight.isDeep, !library.reflecting.contains(id),
           let notice = insight.notice {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text(notice)
                        .font(.system(.body, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) { Capsule().fill(Theme.ember).frame(width: 3) }
                    if !library.processing {
                        Button { player.stop(); replying = true } label: {
                            HStack(spacing: 6) { Image(systemName: "mic.fill"); Text("Answer out loud") }.font(.subheadline.weight(.semibold))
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
                    Text(date.formatted(.dateTime.month(.abbreviated).day().year().hour().minute()))
                        .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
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
            if let name = note.originalName, !name.isEmpty, name != note.title { LabeledContent("Original name", value: name).labeledContentStyle(QuietValue()) }
            VStack(alignment: .leading, spacing: 4) {
                Text("Tags")
                TextField("Separate with commas", text: $topics, axis: .vertical).foregroundStyle(.secondary).focused($editing)
            }
            .padding(.vertical, 2)
            if let learned = note.insight?.learned, !learned.isEmpty, library.learningEnabled {
                DisclosureGroup("Saved to memory") {
                    ForEach(learned, id: \.self) { Text($0).font(.subheadline).foregroundStyle(.secondary) }
                }
                .tint(Theme.ink3)
            }
            DisclosureGroup("How you sounded") {
                if let heard = note.insight?.heard { Text(heard).font(.subheadline).foregroundStyle(.secondary) }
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
            }
            .labeledContentStyle(QuietValue())
            if note.insight != nil, note.hasWords, !library.reflecting.contains(id), !library.processing {
                Button("Reflect again") { Task { await library.reflect(id) } }.foregroundStyle(Theme.accent)
            }
        } header: { SectionLabel("Details") }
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
    private func shownTopics(_ note: VoiceNote) -> String { note.topics.filter(TextAnalysis.isUseful).joined(separator: ", ") }
    private var typedTopics: [String] { topics.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    /// Changes with every keystroke, so saving waits for a pause.
    private var editKey: String { [draft?.title ?? "", draft?.reflection ?? "", topics, "\(draft?.recordedAt.timeIntervalSince1970 ?? 0)"].joined(separator: "\u{1}") }

    private func hasChanges(_ current: VoiceNote) -> Bool {
        guard let draft, let original else { return false }
        return (draft.title != original.title && !draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
            || draft.recordedAt != original.recordedAt || draft.reflection != original.reflection
            || typedTopics != original.topics.filter(TextAnalysis.isUseful)
    }

    /// Writes only what you changed onto the note as it is now. Called as you type, and when you leave.
    private func keepEdits() {
        guard let current = library.notes.first(where: { $0.id == id }), current.status != .processing,
              hasChanges(current), let draft, let original else { return }
        var value = current
        let blankTitle = draft.title.trimmingCharacters(in: .whitespaces).isEmpty
        if draft.title != original.title, !blankTitle { value.title = draft.title }
        if draft.recordedAt != original.recordedAt { value.recordedAt = draft.recordedAt }
        if draft.reflection != original.reflection { value.reflection = draft.reflection }
        if typedTopics != original.topics.filter(TextAnalysis.isUseful) {
            // The filler topics the page hides stay on the note.
            value.topics = typedTopics + current.topics.filter { !TextAnalysis.isUseful($0) }
        }
        library.update(value)
        if beforeEdits == nil { withAnimation(.snappy) { beforeEdits = current } }
        self.original = value
        var next = value
        if blankTitle { next.title = draft.title }   // still retyping it
        self.draft = next
    }

    /// Puts back what you'd typed over since opening the note.
    private func undo() {
        guard let before = beforeEdits, var value = library.notes.first(where: { $0.id == id }) else { return }
        editing = false
        value.title = before.title; value.recordedAt = before.recordedAt
        value.reflection = before.reflection; value.topics = before.topics
        library.update(value)
        draft = value; original = value; topics = shownTopics(value)
        withAnimation(.snappy) { beforeEdits = nil }
    }
}

/// Something's in the way of reading a note: an icon, what happened, and what to do about it.
struct TroubleCard<Actions: View>: View {
    let symbol: String, title: String, text: String
    @ViewBuilder var actions: Actions
    var body: some View {
        Section {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title).foregroundStyle(Theme.warning).padding(.bottom, 4)
                    .accessibilityHidden(true)
                Text(title).font(.title3.weight(.semibold))
                Text(text).font(.subheadline).foregroundStyle(.secondary)
                actions.padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
    }
}

/// The ways forward for a note Afterword couldn't hear, in one line: the likely fix, type it, or let it go.
struct NoteActions: View {
    var main: (title: String, action: () -> Void)?
    var onType: () -> Void
    var onDelete: () -> Void
    var body: some View {
        // One line at ordinary sizes; stacked only when the text is too large for that.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { pills }
            VStack(spacing: 8) { pills }
        }
    }
    @ViewBuilder private var pills: some View {
        if let main { pill(main.title, filled: true, action: main.action) }
        pill("Type it", filled: main == nil, action: onType)
        pill("Delete", filled: false, action: onDelete)
    }
    private func pill(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold)).foregroundStyle(filled ? Theme.onFill : Theme.ink)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 44)
                .background(filled ? Theme.accentFill : Theme.well, in: Capsule())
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
    /// Start playing as soon as a note is opened.
    static var autoplay: Bool {
        get { UserDefaults.standard.bool(forKey: "autoplayNotes") }
        set { UserDefaults.standard.set(newValue, forKey: "autoplayNotes") }
    }
    static func label(_ rate: Double) -> String {
        (rate == rate.rounded() ? String(Int(rate)) : String(format: "%g", rate)) + "×"
    }
}

/// Tap to change speed.
struct SpeedButton: View {
    @ObservedObject var player: AudioPlayer
    var body: some View {
        Button { Haptics.select(); player.cycleRate() } label: {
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
