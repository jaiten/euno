import SwiftUI

/// The app's two places, switched by the icon at the bottom left. Both stay alive, so each is where you left it.
struct RootView: View {
    enum Place { case notes, chat }
    @State private var place = Place.notes
    /// Chat is built the first time you go there.
    @State private var opened = false
    @ObservedObject private var reminder = CheckInReminder.shared

    var body: some View {
        ZStack {
            LibraryView(openChat: { opened = true; go(.chat) }).shown(place == .notes)
            if opened { ChatView(openNotes: { go(.notes) }, active: place == .chat).shown(place == .chat) }
        }
        // A reminder's recorder and check-in open over the notes.
        .onChange(of: reminder.recordRequested) { _, now in if now { place = .notes } }
        .onChange(of: reminder.openRequested) { _, now in if now { place = .notes } }
    }
    private func go(_ next: Place) { withAnimation(.easeInOut(duration: 0.18)) { place = next } }
}

private extension View {
    /// A long chat opens at its latest message and keeps up with an answer being written; a short one starts at the top.
    @ViewBuilder func opensAtTheEnd() -> some View {
        if #available(iOS 18, *) {
            defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .sizeChanges).defaultScrollAnchor(.top, for: .alignment)
        } else { self }
    }
    func shown(_ on: Bool) -> some View { opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on) }
}

/// Talk to Afterword about anything. It knows your notes, check-ins and memories.
struct ChatView: View {
    let openNotes: () -> Void
    var active = true
    @StateObject private var store = ChatStore.app
    @EnvironmentObject private var library: LibraryStore
    @State private var draft = ""
    @State private var showChats = false
    @State private var path = NavigationPath()
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack(path: $path) {
            let chat = store.chat(store.current)
            Group {
                if let chat { conversation(chat) } else { welcome }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .navigationTitle(chat?.shownTitle ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { typing = false; showChats = true } label: { Image(systemName: "list.bullet").foregroundStyle(Theme.accent) }
                        .accessibilityLabel("Your chats")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { store.current = nil; draft = ""; typing = true } label: { Image(systemName: "square.and.pencil").foregroundStyle(chat == nil ? Theme.ink3 : Theme.accent) }
                        .disabled(chat == nil)
                        .accessibilityLabel("New chat")
                }
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .sheet(isPresented: $showChats) { ChatList(store: store).afterwordStyle().tint(Theme.accent) }
        }
        .afterwordStyle()
        .onChange(of: active) { _, now in if !now { typing = false; showChats = false } }
    }

    // MARK: A new chat

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("What\u{2019}s on your mind?").font(Theme.Fonts.display)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(starters, id: \.self) { text in
                        Button { store.send(text) } label: {
                            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                                .multilineTextAlignment(.leading)
                                .padding(.horizontal, 16).padding(.vertical, 12)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Space.margin).padding(.top, 48)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var starters: [String] {
        library.notes.contains(where: \.hasWords)
            ? ["How have I been lately?", "What keeps coming up in my notes?", "Help me think something through"]
            : ["Help me think something through", "Ask me about my day"]
    }

    // MARK: A conversation

    private func conversation(_ chat: Chat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(chat.messages) { message in
                        MessageView(message: message, chat: chat.id, store: store)
                    }
                    if let text = store.writing[chat.id] {
                        if text.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                if store.lookingUp.contains(chat.id) { Text("Looking through your notes…").font(.subheadline).foregroundStyle(Theme.ink2) }
                            }
                            .accessibilityElement(children: .combine).accessibilityLabel("Afterword is answering")
                        } else {
                            AnswerText(text: text)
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

    // MARK: Writing

    private var composer: some View {
        let answering = store.isAnswering(store.current)
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 10) {
            Button { typing = false; openNotes() } label: {
                Image(systemName: "waveform").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                    .frame(width: 48, height: 48).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .floatingGlass()
            .accessibilityLabel("Voice notes")
            HStack(alignment: .bottom, spacing: 4) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...6).focused($typing)
                    .padding(.leading, 18).padding(.vertical, 13)
                Button {
                    if answering { if let id = store.current { store.stop(id) } } else { let text = draft; draft = ""; store.send(text) }
                } label: {
                    Image(systemName: answering ? "stop.fill" : "arrow.up").font(.subheadline.weight(.bold))
                        .foregroundStyle(answering || !empty ? Theme.onFill : Theme.ink3)
                        .frame(width: 36, height: 36)
                        .background(answering || !empty ? Theme.accentFill : Theme.well, in: Circle())
                        .frame(width: 44, height: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!answering && empty)
                .padding(.trailing, 4)
                .accessibilityLabel(answering ? "Stop" : "Send")
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        // Lined up with the bar on the notes side, so the icon stays put when you switch.
        .padding(.horizontal, typing ? 14 : 27).padding(.top, 8).padding(.bottom, typing ? 8 : -5)
        .background(Theme.canvas)
        .animation(.snappy(duration: 0.25), value: typing)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// Yours in a grey bubble on the right; Afterword's straight on the page, with the notes it used under it.
private struct MessageView: View {
    let message: Chat.Message
    let chat: UUID
    @ObservedObject var store: ChatStore
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        switch message.role {
        case .you:
            VStack(alignment: .trailing, spacing: 14) {
                Text(message.text).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .contextMenu { copy }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 48)
                if Companion.mentionsCrisis(message.text) { support }
            }
        case .afterword:
            VStack(alignment: .leading, spacing: 12) {
                AnswerText(text: message.text).textSelection(.enabled).contextMenu { copy }
                let used = message.notes.compactMap { id in library.notes.first { $0.id == id } }
                if !used.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(used) { note in
                            if note.id != used.first?.id { Divider().overlay(Theme.line).padding(.leading, 34) }
                            NavigationLink(value: note.id) { source(note) }.buttonStyle(.plain)
                        }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                ForEach(message.saved) { memory in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "brain").foregroundStyle(Theme.ink3).accessibilityHidden(true)
                        Text("Remembered: \(memory.text)").foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Undo") { withAnimation { store.unsave(memory.id, in: message.id, chat: chat) } }
                            .fontWeight(.semibold).foregroundStyle(Theme.accent).buttonStyle(.plain)
                    }
                    .font(.footnote)
                }
            }
        }
    }

    private var copy: some View {
        Button { UIPasteboard.general.string = message.text } label: { Label("Copy", systemImage: "doc.on.doc") }
    }

    private func source(_ note: VoiceNote) -> some View {
        HStack(spacing: 10) {
            FeelingBar(mix: note.insight?.mix ?? [], fallback: Theme.line).frame(height: 18)
            Text(note.title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).oneLine()
            Spacer(minLength: 8)
            Text(note.recordedAt.formatted(.dateTime.month(.abbreviated).day())).font(.footnote).foregroundStyle(Theme.ink2)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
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

/// An answer with its bold and lists drawn. Everything else is plain words.
struct AnswerText: View {
    let text: String
    var body: some View {
        Text(Self.styled(text)).foregroundStyle(Theme.ink).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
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

/// Every chat, latest first. Swipe to delete, hold to rename.
private struct ChatList: View {
    @ObservedObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var deleting: Chat?
    @State private var renaming: Chat?
    @State private var title = ""

    private var shown: [Chat] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return store.sorted }
        return store.sorted.filter { chat in
            chat.shownTitle.localizedCaseInsensitiveContains(text) || chat.messages.contains { $0.text.localizedCaseInsensitiveContains(text) }
        }
    }

    var body: some View {
        NavigationStack {
            CardList {
                if store.chats.isEmpty {
                    Text("Your chats will be here.").foregroundStyle(.secondary)
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(shown) { chat in
                            Button { store.current = chat.id; dismiss() } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(chat.shownTitle).font(chat.id == store.current ? .body.weight(.semibold) : .body).foregroundStyle(Theme.ink).oneLine()
                                    Spacer(minLength: 8)
                                    if store.isAnswering(chat.id) { ProgressView().controlSize(.mini) }
                                    Text(when(chat.updatedAt)).font(.footnote).foregroundStyle(Theme.ink2)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { deleting = chat } label: { Label("Delete", systemImage: "trash") }
                            }
                            .contextMenu {
                                Button { title = chat.shownTitle; renaming = chat } label: { Label("Rename", systemImage: "pencil") }
                                Button(role: .destructive) { deleting = chat } label: { Label("Delete", systemImage: "trash") }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search chats")
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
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
    }

    private func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.month(.abbreviated).day())
    }
}
