import AVFoundation
import SwiftUI

private extension View {
    /// A long chat opens at its latest message and keeps up with an answer being written; a short one starts at the top.
    @ViewBuilder func opensAtTheEnd() -> some View {
        if #available(iOS 18, *) {
            defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .sizeChanges).defaultScrollAnchor(.top, for: .alignment)
        } else { self }
    }
}

/// Talk to Afterword about anything. It knows your notes, check-ins and memories.
/// Your chats are in a sidebar: swipe right anywhere, or tap the button at the top left.
struct ChatView: View {
    @StateObject private var store = ChatStore.app
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var nav: Navigator
    @Environment(\.scenePhase) private var phase
    @StateObject private var voice = SpokenMessage()
    @State private var draft = ""
    @AppStorage(AnswerLength.key) private var length = AnswerLength.medium
    @State private var sidebar = false
    @State private var path = NavigationPath()
    @FocusState private var typing: Bool
    /// The message being said differently, if one is.
    @State private var rewording: UUID?
    /// Held, not watched: only the quotes redraw while one plays.
    @State private var player = AudioPlayer()

    var body: some View {
        SideDrawer(isOpen: $sidebar, canSwipe: nav.tab == .chat && path.isEmpty, page: page,
                   drawer: ChatSidebar(store: store, isOpen: sidebar) { setSidebar(false) })
        .background(Theme.canvas)
        .foregroundStyle(Theme.ink, Theme.ink2, Theme.ink3)
        .onChange(of: nav.tab) { _, tab in if tab != .chat { typing = false; sidebar = false; player.stop(); keepSpoken() } }
        .onChange(of: nav.closeAll) { typing = false; sidebar = false; keepSpoken() }
        .onChange(of: phase) { _, now in if now == .background { keepSpoken() } }
        .onChange(of: nav.draft, initial: true) { _, text in if let text { draft = text; nav.draft = nil; path = NavigationPath() } }
        .onChange(of: sidebar) { _, open in if open { typing = false } }
        .onChange(of: path.count) { player.stop() }
        .onChange(of: store.current) { player.stop(); stopRewording() }
        .onDisappear { voice.cancel(); player.stop() }
    }

    private func stopRewording() { if rewording != nil { rewording = nil; draft = "" } }

    private func send(_ text: String) {
        if let message = rewording, let id = store.current { rewording = nil; store.resend(message, as: text, in: id) } else { store.send(text) }
    }

    private func setSidebar(_ on: Bool) {
        if on != sidebar { Haptics.tap() }
        withAnimation(.snappy(duration: 0.28)) { sidebar = on }
    }

    private func newChat() {
        Haptics.tap()
        store.current = nil; draft = ""; path = NavigationPath(); typing = true
    }

    private var page: some View {
        NavigationStack(path: $path) {
            let chat = store.chat(store.current)
            Group {
                if let chat { conversation(chat) } else { welcome }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomRow.background { BlurFade() }
            }
            .navigationTitle(chat?.shownTitle ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { setSidebar(!sidebar) } label: { Image(systemName: "line.3.horizontal") }
                        .accessibilityLabel("Your chats")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if chat != nil {
                        Button { newChat() } label: { Image(systemName: "square.and.pencil") }.accessibilityLabel("New chat")
                    }
                    Menu {
                        Picker("Answers", selection: $length) { ForEach(AnswerLength.allCases) { Text($0.label).tag($0) } }.pickerStyle(.inline)
                    } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Answer length, \(length.label)")
                }
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
        }
    }

    // MARK: A new chat

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("What\u{2019}s on your mind?").font(Theme.Fonts.display)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(starters, id: \.self) { text in
                        Button { Haptics.tap(); store.send(text) } label: {
                            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                                .multilineTextAlignment(.leading)
                                .padding(.horizontal, 16).padding(.vertical, 12)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }
                        .buttonStyle(PressStyle())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Space.margin).padding(.top, 40)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var starters: [String] {
        library.notes.contains(where: \.hasWords)
            ? ["How have I been lately?", "What keeps coming up in my notes?"]
                + (library.people.first.map { ["When did I last talk about \($0.name)?"] } ?? []) + ["Help me think something through"]
            : ["Help me think something through", "Ask me about my day"]
    }

    // MARK: A conversation

    private func conversation(_ chat: Chat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(chat.messages) { message in
                        MessageView(message: message, chat: chat.id, last: message.id == chat.messages.last?.id, store: store, player: player) { reword(message) }
                    }
                    if let text = store.writing[chat.id] {
                        if text.isEmpty {
                            Thinking(text: store.doing[chat.id] ?? "Thinking")
                                .transition(.opacity)
                        } else {
                            AnswerText(text: text, arriving: true)
                        }
                    }
                    if let problem = store.problems[chat.id] {
                        VStack(alignment: .leading, spacing: 10) {
                            WarningLine(text: problem)
                            Button("Try again") { store.retry(chat.id) }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, Theme.Space.margin).padding(.top, 12).padding(.bottom, 8)
            }
            .opensAtTheEnd()
            .scrollDismissesKeyboard(.interactively)
            // To your message as you send it and to the answer when it's done; while it's being written, your scrolling is yours.
            .onAppear { if #unavailable(iOS 18) { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: chat.messages.count) { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: typing) { _, now in
                guard now else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
        .id(chat.id)
    }

    private func reword(_ message: Chat.Message) {
        rewording = message.id; draft = message.text; typing = true
    }

    // MARK: Writing

    /// Your message above the tabs. While you type or speak, just the message.
    private var bottomRow: some View {
        VStack(spacing: 2) {
            composer.padding(.horizontal, typing ? 12 : 20).padding(.top, 8).padding(.bottom, typing || voice.stage != .off ? 8 : 0)
            if voice.stage == .off {
                TabBar(home: .chat, slides: !sidebar && path.isEmpty).opacity(nav.turning ? 0 : 1).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: typing)
        .animation(.snappy(duration: 0.25), value: voice.stage)
    }

    @ViewBuilder private var composer: some View {
        Group {
            if voice.stage == .off { written } else { spoken }
        }
        .floatingGlass(cornerRadius: 26)
        .animation(.snappy(duration: 0.25), value: voice.stage)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .alert(voice.needsSettings ? "Afterword can\u{2019}t listen yet" : "Couldn\u{2019}t hear you", isPresented: Binding(get: { voice.problem != nil }, set: { if !$0 { voice.problem = nil } })) {
            if voice.needsSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { UIApplication.shared.open(url) }
            }
            Button("OK", role: .cancel) {}
        } message: { Text(voice.problem ?? "") }
    }

    private var written: some View {
        let answering = store.isAnswering(store.current)
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            if rewording != nil {
                HStack {
                    Text("Editing your message").font(.footnote.weight(.medium)).foregroundStyle(Theme.ink2)
                    Spacer()
                    Button { stopRewording(); typing = false } label: {
                        Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Theme.ink2).frame(width: 40, height: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Stop editing")
                }
                .padding(.leading, 18).padding(.top, 8)
            }
            writing(answering: answering, empty: empty)
        }
        .animation(.snappy(duration: 0.2), value: answering || !empty)
        .animation(.snappy(duration: 0.2), value: rewording)
    }

    private func writing(answering: Bool, empty: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...6).focused($typing)
                .padding(.leading, 18).padding(.vertical, 15)
            Button { typing = false; Haptics.tap(); Task { await voice.start() } } label: {
                Image(systemName: "mic").font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                    .frame(width: 44, height: 52).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Speak your message")
            if answering || !empty {
                round(answering ? "stop.fill" : "arrow.up", filled: true) {
                    Haptics.tap()
                    if answering { if let id = store.current { store.stop(id) } } else { let text = draft; draft = ""; send(text) }
                }
                .accessibilityLabel(answering ? "Stop" : "Send")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.trailing, 6)
    }

    /// While you speak: throw it away, see it hear you, put it in the message, or send it straight off.
    private var spoken: some View {
        let writing = voice.stage == .writing
        return HStack(spacing: 4) {
            round("xmark", filled: false) { Haptics.tap(); voice.cancel() }.accessibilityLabel("Cancel")
            if writing {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Writing it out…").font(.subheadline).foregroundStyle(Theme.ink2) }
                    .frame(maxWidth: .infinity)
            } else {
                SpokenWave(recorder: voice.recorder).frame(maxWidth: .infinity).padding(.horizontal, 4)
                round("checkmark", filled: false) { finishSpeaking(send: false) }.accessibilityLabel("Put it in the message")
                if !store.isAnswering(store.current) {
                    round("arrow.up", filled: true) { finishSpeaking(send: true) }.accessibilityLabel("Send")
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 52)
    }

    private func round(_ symbol: String, filled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.subheadline.weight(.bold)).foregroundStyle(filled ? Theme.onFill : Theme.ink)
                .frame(width: 36, height: 36)
                .background(filled ? Theme.accentFill : Theme.well, in: Circle())
                .frame(width: 42, height: 52).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private func finishSpeaking(send: Bool) {
        Haptics.tap()
        Task {
            guard let words = await voice.finish() else { return }
            let text = draft.isEmpty ? words : draft.trimmingCharacters(in: .whitespacesAndNewlines) + " " + words
            if send, nav.tab == .chat, !store.isAnswering(store.current) { draft = ""; self.send(text) } else { draft = text }
        }
    }
    /// Leaving mid-sentence: what you said waits in the message field.
    private func keepSpoken() { if voice.stage == .listening { finishSpeaking(send: false) } }
}

/// Speaking a message: recorded, written out on this iPhone, and the recording thrown away.
@MainActor
final class SpokenMessage: ObservableObject {
    enum Stage { case off, listening, writing }
    @Published private(set) var stage = Stage.off
    @Published var problem: String?
    /// Whether only iOS Settings can fix it.
    private(set) var needsSettings = false
    let recorder = VoiceRecorder(onLockScreen: false)
    private let speech = SpeechService()
    /// Changes when a message is cancelled, so a transcript that arrives late is ignored.
    private var turn = 0

    func start() async {
        guard stage == .off else { return }
        // Before you say anything, not after.
        if !SpeechService.modernAvailable {
            do { try await speech.authorize() } catch { needsSettings = true; problem = "Turn on Speech Recognition for Afterword in Settings to speak your messages."; return }
            guard stage == .off else { return }
        }
        turn += 1
        let mine = turn
        stage = .listening
        await recorder.start()
        if turn != mine { return }
        if recorder.state != .recording {
            needsSettings = AVAudioApplication.shared.recordPermission == .denied
            problem = recorder.error ?? "The microphone couldn\u{2019}t start."; recorder.discard(); stage = .off }
    }

    func cancel() {
        guard stage != .off else { return }
        turn += 1
        recorder.discard(); stage = .off
    }

    /// What you said, or nil if there was nothing to hear.
    func finish() async -> String? {
        guard stage == .listening else { return nil }
        let mine = turn
        guard let file = recorder.finish() else { cancel(); return nil }
        stage = .writing
        // Leaving the app just after: iOS gives it a moment to finish.
        let time = UIApplication.shared.beginBackgroundTask(withName: "Spoken message")
        defer { UIApplication.shared.endBackgroundTask(time); try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        do {
            let words = try await speech.transcribe(file: file) { _ in }.map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard turn == mine else { return nil }
            recorder.discard(); stage = .off
            needsSettings = false
            if words.isEmpty { problem = "Nothing came through. Try again a little closer to the phone." }
            return words.isEmpty ? nil : words
        } catch {
            guard turn == mine else { return nil }
            recorder.discard(); stage = .off
            needsSettings = false
            problem = error.localizedDescription
            return nil
        }
    }
}

private struct SpokenWave: View {
    @ObservedObject var recorder: VoiceRecorder
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2.5) {
                ForEach(Array(recorder.levels.suffix(24).enumerated()), id: \.offset) { _, level in
                    Capsule().fill(Theme.ink).frame(width: 2.5, height: 3 + CGFloat(level) * 22)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing).frame(height: 28).clipped()
            Text(recorder.elapsed.clock).font(.footnote.monospacedDigit()).foregroundStyle(Theme.ink2)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Listening")
    }
}

/// Yours in a grey bubble on the right; Afterword's straight on the page, with one small line under it for the notes it used and what it remembered.
private struct MessageView: View {
    let message: Chat.Message
    let chat: UUID
    let last: Bool
    /// Not observed: an answer being written must not redraw every message above it.
    let store: ChatStore
    let player: AudioPlayer
    let reword: () -> Void
    @EnvironmentObject private var library: LibraryStore
    /// Whether the notes are laid out; nil until you choose, when they are only if you asked to see them.
    @State private var opened: Bool?
    private var open: Bool { opened ?? (message.showNotes == true) }

    var body: some View {
        switch message.role {
        case .you:
            VStack(alignment: .trailing, spacing: 14) {
                Text(message.text).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .contextMenu {
                        copy
                        if !store.isAnswering(chat) { Button(action: reword) { Label("Edit", systemImage: "pencil") } }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 48)
                if Companion.mentionsCrisis(message.text) { support }
            }
        case .afterword:
            VStack(alignment: .leading, spacing: 4) {
                AnswerText(text: message.text).textSelection(.enabled).contextMenu {
                    copy
                    ShareLink(item: message.text)
                    if last, !store.isAnswering(chat) { Button { store.again(chat) } label: { Label("Answer again", systemImage: "arrow.clockwise") } }
                }
                ForEach(message.quotes ?? [], id: \.self) { quote in
                    if let note = library.notes.first(where: { $0.id == quote.note }) {
                        SaidQuote(id: "\(message.id) \(quote.text)", quote: quote.text, note: note, url: library.audioURL(note), player: player)
                    }
                }
                let used = message.notes.compactMap { id in library.notes.first { $0.id == id } }
                if !used.isEmpty || !message.saved.isEmpty || message.read != nil {
                    extras(notes: used.count, memories: message.saved.count)
                    if open {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(used) { note in NavigationLink(value: note.id) { source(note) }.buttonStyle(.plain) }
                            ForEach(message.saved) { memory in remembered(memory) }
                        }
                        .transition(.opacity)
                    }
                }
                if last, let next = message.next, !store.isAnswering(chat) {
                    WrapLayout(spacing: 8) {
                        ForEach(next, id: \.self) { text in
                            Button { Haptics.tap(); store.send(text) } label: {
                                Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .padding(.top, 8)
                }
            }
        }
    }

    /// "3 notes · 1 memory", closed until you ask, so the answer has the page.
    private func extras(notes: Int, memories: Int) -> some View {
        let parts = [message.read.map { "Read \($0) \($0 == 1 ? "note" : "notes")" }, notes > 0 ? "\(notes) \(message.read != nil ? "used" : notes == 1 ? "note" : "notes")" : nil,
                     memories > 0 ? "\(memories) \(memories == 1 ? "memory" : "memories") saved" : nil].compactMap { $0 }
        return Button { Haptics.tap(); withAnimation(.snappy(duration: 0.25)) { opened = !open } } label: {
            HStack(spacing: 5) {
                Text(parts.joined(separator: " \u{00B7} "))
                if notes + memories > 0 { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 180 : 0)) }
            }
            .font(.footnote).foregroundStyle(Theme.ink2)
            .frame(minHeight: 32).padding(.trailing, 16)
            .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain).allowsHitTesting(notes + memories > 0)
        .accessibilityValue(open ? "Open" : "Closed")
    }

    private func remembered(_ memory: Chat.Message.Saved) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "brain").font(.caption2).foregroundStyle(Theme.ink3).accessibilityHidden(true)
            Text(memory.text).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Undo") { withAnimation { store.unsave(memory.id, in: message.id, chat: chat) } }
                .fontWeight(.semibold).foregroundStyle(Theme.accent).buttonStyle(.plain)
                .contentShape(Rectangle().inset(by: -8))
        }
        .font(.footnote).padding(.vertical, 7)
    }

    private var copy: some View {
        Button { UIPasteboard.general.string = message.text; Haptics.done() } label: { Label("Copy", systemImage: "doc.on.doc") }
    }

    private func source(_ note: VoiceNote) -> some View {
        HStack(spacing: 10) {
            FeelingBar(mix: note.insight?.mix ?? [], fallback: Theme.line).frame(height: 14)
            Text(note.title).font(.footnote.weight(.medium)).foregroundStyle(Theme.ink).oneLine()
            Spacer(minLength: 8)
            Text(note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year())).font(.caption).foregroundStyle(Theme.ink2)
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.ink3)
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private var support: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Companion.supportMessage).font(.subheadline)
            HStack(spacing: 20) {
                Link(destination: URL(string: "tel:988")!) { Label("Call 988", systemImage: "phone") }
                Link(destination: URL(string: "sms:988")!) { Label("Text 988", systemImage: "message") }
            }
            .font(.subheadline.weight(.semibold)).tint(Theme.accent)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Something you once said, to hear again. The date opens its note.
private struct SaidQuote: View {
    let id: String
    let quote: String
    let note: VoiceNote
    let url: URL
    @ObservedObject var player: AudioPlayer

    var body: some View {
        let playing = player.isPlaying && player.clip == id
        HStack(alignment: .top, spacing: 12) {
            Button { Haptics.tap(); play(playing) } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill").font(.footnote.weight(.semibold)).foregroundStyle(Theme.onFill)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 34, height: 34).background(Theme.accentFill, in: Circle()).contentShape(Circle().inset(by: -6))
            }
            .buttonStyle(PressStyle()).opacity(note.hasAudio ? 1 : 0.3).disabled(!note.hasAudio)
            .accessibilityLabel(playing ? "Stop" : "Hear yourself say this")
            VStack(alignment: .leading, spacing: 5) {
                Text("\u{201C}\(quote)\u{201D}").font(.system(.body, design: .serif).italic()).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                NavigationLink(value: note.id) {
                    HStack(spacing: 4) {
                        Text(note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year()))
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                    .font(.footnote).foregroundStyle(Theme.ink2).contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain).accessibilityLabel("Open note, \(note.title)")
                if player.clip == id, player.error != nil { Text("Couldn\u{2019}t play this recording").font(.caption).foregroundStyle(Theme.warning) }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.top, 8)
    }

    private func play(_ playing: Bool) {
        if playing { player.pause() }
        else if let moment = SpokenMoment.find(quote: quote, in: note.segments, duration: note.duration) { player.play(moment, id: id, of: url) }
    }
}

/// Before the first words: a spark that breathes and turns, and a light passing over what it's doing.
private struct Thinking: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            // One slow breath every two seconds; the light takes the same time to cross.
            let breath = still ? 0.5 : (1 - cos(time * .pi)) / 2
            let sweep = still ? 0.5 : time.truncatingRemainder(dividingBy: 2) / 2 * 1.8 - 0.4
            HStack(spacing: 10) {
                Image(systemName: "sparkle").font(.title3.weight(.medium)).foregroundStyle(Theme.ember)
                    .scaleEffect(0.78 + 0.3 * breath)
                    .rotationEffect(.degrees(still ? 0 : time.truncatingRemainder(dividingBy: 8) * 45))
                    .opacity(0.65 + 0.35 * breath)
                    .frame(width: 26, height: 26)
                Text(text).font(.subheadline.weight(.medium)).contentTransition(.opacity)
                    .foregroundStyle(LinearGradient(stops: [.init(color: Theme.ink3, location: sweep - 0.25), .init(color: Theme.ink, location: sweep),
                                                            .init(color: Theme.ink3, location: sweep + 0.25)], startPoint: .leading, endPoint: .trailing))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: text)
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

/// An answer with its bold and lists drawn. Everything else is plain words.
struct AnswerText: View {
    let text: String
    /// Still being written: the newest letters are faint and fill in as more follow.
    var arriving = false
    var body: some View {
        Text(arriving ? Self.fadingIn(text) : Self.styled(text)).foregroundStyle(Theme.ink).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func fadingIn(_ text: String) -> AttributedString {
        // Bold that hasn't been closed yet is drawn as bold, not as two stars.
        let bolds = text.components(separatedBy: "**").count - 1
        var styled = styled(bolds % 2 == 1 ? (text.hasSuffix("**") ? String(text.dropLast(2)) : text + "**") : text)
        let faint = min(16, styled.characters.count)
        var end = styled.endIndex
        for step in 0..<faint {
            let start = styled.characters.index(before: end)
            styled[start..<end].foregroundColor = Theme.ink.opacity(0.1 + 0.9 * Double(step) / Double(faint))
            end = start
        }
        return styled
    }

    static func styled(_ text: String) -> AttributedString {
        let lines = text.components(separatedBy: "\n").map { line -> String in
            let bare = line.trimmingCharacters(in: .whitespaces)
            if let marker = ["- ", "* ", "+ "].first(where: { bare.hasPrefix($0) }) { return "\u{2022}  " + bare.dropFirst(marker.count) }
            if bare.hasPrefix("#") {
                let heading = bare.drop { $0 == "#" }.trimmingCharacters(in: CharacterSet(charactersIn: " *"))
                return heading.isEmpty ? "" : "**\(heading)**"
            }
            return line
        }
        let joined = lines.joined(separator: "\n")
        return (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(joined)
    }
}

/// Every chat, latest first, behind the chat page. Hold one to rename or delete it.
private struct ChatSidebar: View {
    @ObservedObject var store: ChatStore
    let isOpen: Bool
    let close: () -> Void
    @State private var query = ""
    @State private var deleting: Chat?
    @State private var renaming: Chat?
    @State private var title = ""
    @FocusState private var searching: Bool

    private var shown: [Chat] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return store.sorted }
        return store.sorted.filter { chat in
            chat.shownTitle.localizedCaseInsensitiveContains(text) || chat.messages.contains { $0.text.localizedCaseInsensitiveContains(text) }
        }
    }

    var body: some View {
        let shown = self.shown
        VStack(alignment: .leading, spacing: 0) {
            Text("Chats").font(Theme.Fonts.display).padding(.horizontal, 20).padding(.top, 14).accessibilityAddTraits(.isHeader)
            if !store.chats.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink2)
                    TextField("Search", text: $query).focused($searching).submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3) }
                            .buttonStyle(.plain).accessibilityLabel("Clear")
                    }
                }
                .padding(.horizontal, 14).frame(minHeight: 42)
                .background(Theme.card, in: Capsule())
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { row($0) }
                    if shown.isEmpty {
                        Text(store.chats.isEmpty ? "Your chats will be here." : "Nothing matches that.")
                            .font(.subheadline).foregroundStyle(Theme.ink2).padding(.horizontal, 20).padding(.top, 14)
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollDismissesKeyboard(.immediately)
            // At the bottom, where a thumb reaches.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button { Haptics.tap(); store.current = nil; close() } label: {
                    Label("New chat", systemImage: "square.and.pencil").font(.body.weight(.semibold)).foregroundStyle(Theme.onFill)
                        .padding(.horizontal, 22).frame(minHeight: 52)
                        .background(Theme.accentFill, in: Capsule())
                }
                .buttonStyle(PressStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16).padding(.top, 10).padding(.bottom, 4)
                .background { BlurFade() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.canvas)
        .onChange(of: isOpen) { _, now in if !now { searching = false; query = "" } }
        .confirmationDialog("Delete \u{201C}\(deleting?.shownTitle ?? "")\u{201D}?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete chat", role: .destructive) { if let chat = deleting { withAnimation { store.delete(chat.id) } } }
        } message: { Text("It\u{2019}s gone for good. Anything it added to memory stays.") }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $title)
            Button("Save") { if let chat = renaming { store.rename(chat.id, to: title) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func row(_ chat: Chat) -> some View {
        let on = chat.id == store.current
        return Button { store.current = chat.id; close() } label: {
            HStack(spacing: 10) {
                Text(chat.shownTitle).font(on ? .body.weight(.semibold) : .body).foregroundStyle(Theme.ink).oneLine()
                Spacer(minLength: 4)
                if store.isAnswering(chat.id) { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 12).frame(minHeight: 46)
            .background(on ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { title = chat.shownTitle; renaming = chat } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { deleting = chat } label: { Label("Delete", systemImage: "trash") }
        }
        .padding(.horizontal, 8)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
