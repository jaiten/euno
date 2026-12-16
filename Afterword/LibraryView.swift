import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var query = ""
    @State private var moodFilter: Mood?
    @State private var importer = false
    @State private var help = false
    @State private var showInsights = false
    @State private var showHistory = false
    @State private var recording = false
    @State private var recordingPrompt: String?
    @State private var showAI = false
    @State private var showPeople = false
    @State private var pendingDelete: VoiceNote?
    @State private var checkingIn = false
    @State private var editingCheckIn: CheckIn?
    @State private var showAIProblem = false
    @ObservedObject private var reminder = CheckInReminder.shared

    private var filtered: [VoiceNote] {
        library.notes.filter { $0.matches(query) && (moodFilter == nil || $0.mood == moodFilter) }
            .sorted { $0.recordedAt > $1.recordedAt }
    }
    private var queued: Int { library.notes.filter { $0.status == .queued }.count }

    var body: some View {
        NavigationStack {
            CardList {
                statusSection
                if query.isEmpty && moodFilter == nil {
                    Section { GreetingHeader(subtitle: headerLine) }
                    if library.weekOverview != nil || library.overviewLoading {
                        WeekOverviewCard(overview: library.weekOverview, loading: library.overviewLoading, tint: Theme.ember,
                                         onQuestion: { recordingPrompt = $0; recording = true },
                                         onRefresh: { Task { await library.refreshWeekOverview(force: true) } })
                    }
                    checkInSection
                }
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    searchResults
                } else if filtered.isEmpty {
                    emptyState.listRowBackground(Color.clear)
                } else {
                    ForEach(LibraryGroup.make(filtered)) { group in
                        Section(group.title) {
                            ForEach(group.notes) { note in
                                NavigationLink(value: note.id) { NoteRow(note: note) }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) { pendingDelete = note } label: { Label("Delete", systemImage: "trash") }
                                    }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .animation(.default, value: library.notes.map(\.id))
            .navigationTitle(moodFilter.map { "\($0.label) notes" } ?? (query.isEmpty ? "" : "Afterword"))
            .navigationBarTitleDisplayMode(moodFilter == nil ? .inline : .large)
            .searchable(text: $query, prompt: "Search thoughts, topics, feelings")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .navigationDestination(for: NoteRoute.self) { NoteDetailView(id: $0.id, match: $0.match) }
            .toolbar { toolbar }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await library.importFiles(urls) }
                case .failure(let error): library.message = error.localizedDescription
                }
            }
            .confirmationDialog("Delete \(pendingDelete?.title ?? "this note")?", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Delete Recording", role: .destructive) { if let note = pendingDelete { library.delete(note.id) } }
            } message: { Text("The audio, transcript and reflection are removed from Afterword.") }
            .modifier(AIProblemAlert(isPresented: $showAIProblem))
            .sheet(isPresented: $help) { HelpView() }
            .sheet(isPresented: $showInsights) { InsightsView() }
            .sheet(isPresented: $showHistory) { HistoryView() }
            .sheet(isPresented: $showAI) { AISettingsView() }
            .sheet(isPresented: $showPeople) { PeopleView() }
            .fullScreenCover(isPresented: $recording, onDismiss: { recordingPrompt = nil }) { RecorderView(prompt: recordingPrompt) }
            .task(id: "\(library.weekFingerprint)|\(library.processing)") { await library.refreshWeekOverview(); await library.nameNotesIfNeeded() }
            .sheet(isPresented: $checkingIn) { CheckInView() }
            .sheet(item: $editingCheckIn) { CheckInView(editing: $0) }
            .onChange(of: reminder.recordRequested, initial: true) { _, requested in
                guard requested else { return }
                reminder.recordRequested = false
                // Close anything open so the recorder can appear on top.
                checkingIn = false; showHistory = false; showInsights = false; showAI = false; showPeople = false; help = false
                recording = true
            }
            .onChange(of: reminder.openRequested, initial: true) { _, requested in
                guard requested else { return }
                reminder.openRequested = false
                if CheckIns.today(library.checkIns) == nil { checkingIn = true }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button { checkingIn = true } label: { Label("Check In", systemImage: "checkmark.circle") }
                Button { showHistory = true } label: { Label("History", systemImage: "calendar") }
                Button { showPeople = true } label: { Label("People", systemImage: "person.2") }
                Button { showInsights = true } label: { Label("Patterns", systemImage: "chart.bar.xaxis") }
                Button { showAI = true } label: { Label("Memory", systemImage: "brain.head.profile") }
                Divider()
                Button { help = true } label: { Label("Help & Privacy", systemImage: "questionmark.circle") }
            } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("More")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if library.aiProblem != nil {
                Button { showAIProblem = true } label: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .accessibilityLabel("AI reflection didn't work")
            }
            Menu {
                Picker("Mood", selection: $moodFilter) {
                    Label("All Notes", systemImage: "tray.full").tag(Mood?.none)
                    ForEach(Mood.labeled) { mood in Label(mood.label, systemImage: mood.symbol).tag(Mood?.some(mood)) }
                }
            } label: {
                Image(systemName: moodFilter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
            }
            .accessibilityLabel("Filter by mood")
            Button { importer = true } label: { Image(systemName: "plus") }
                .disabled(library.importing).accessibilityLabel("Import audio")
        }
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            // iOS 26: search and Record share the bottom toolbar, like Notes and Mail.
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarSpacer(.fixed, placement: .bottomBar)
        }
        #endif
        ToolbarItem(placement: .bottomBar) { recordButton }
    }

    /// Search results with the matching words in context, best first.
    @ViewBuilder private var searchResults: some View {
        let pool = library.notes.filter { moodFilter == nil || $0.mood == moodFilter }
        let hits = NoteSearch.search(query, in: pool)
        let byID = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0) })
        if hits.isEmpty {
            ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(hits) { hit in
                    if let note = byID[hit.noteID] {
                        NavigationLink(value: NoteRoute(id: note.id, match: hit)) { SearchResultRow(note: note, hit: hit) }
                    }
                }
            } header: {
                Text("\(hits.count) \(hits.count == 1 ? "note" : "notes")")
            }
        }
    }

    @ViewBuilder private var statusSection: some View {
        if library.importing || library.processing || queued > 0 || library.message != nil {
            Section {
                if library.importing || library.processing {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(library.progress.isEmpty ? "Getting ready…" : library.progress)
                            .font(.subheadline).lineLimit(2)
                        Spacer(minLength: 0)
                        if library.processing {
                            Button(library.paused ? "Pausing…" : "Pause") { library.paused = true }
                                .font(.subheadline).disabled(library.paused)
                        }
                    }
                } else if queued > 0 {
                    Button { Task { await library.processQueue() } } label: {
                        HStack {
                            Label("\(queued) waiting to be analysed", systemImage: "waveform.badge.magnifyingglass")
                            Spacer()
                            Text("Analyse").fontWeight(.semibold)
                        }
                    }
                }
                if let message = library.message {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "info.circle.fill").foregroundStyle(.tint)
                        Text(message).font(.subheadline)
                        Spacer(minLength: 0)
                        Button { withAnimation { library.message = nil } } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss")
                    }
                }
            }
        }
    }

    @ViewBuilder private var checkInSection: some View {
        let today = CheckIns.today(library.checkIns)
        Section {
            CheckInCard(today: today, streak: CheckIns.streak(library.checkIns)) {
                if let today { editingCheckIn = today } else { checkingIn = true }
            }
        }
    }

    /// The main mood of the last seven days, used to tint the week card.

    private var headerLine: String {
        let calendar = Calendar.current
        let thisWeek = library.notes.filter { $0.recordedAt >= Date().addingTimeInterval(-7 * 86_400) }.count
        if library.notes.isEmpty { return "Say what's on your mind. Afterword listens." }
        if library.notes.contains(where: { calendar.isDateInToday($0.recordedAt) }) { return "\(thisWeek) \(thisWeek == 1 ? "note" : "notes") this week. Nice to hear from you." }
        return thisWeek == 0 ? "It's been a little while. How are things?" : "\(thisWeek) \(thisWeek == 1 ? "note" : "notes") this week. What's on your mind today?"
    }

    private var emptyState: some View {
        Group {
            if library.notes.isEmpty {
                ContentUnavailableView {
                    Label("No Recordings", systemImage: "waveform")
                } description: {
                    Text("Record a thought, or share recordings from Voice Memos to Afterword.")
                } actions: {
                    Button("Import from Files") { importer = true }
                }
            } else if !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ContentUnavailableView("No \(moodFilter?.label ?? "") Notes", systemImage: moodFilter?.symbol ?? "waveform",
                                       description: Text("Notes you mark with this mood appear here."))
            }
        }
        .padding(.top, 40)
    }

    private var recordButton: some View {
        Button { recording = true } label: {
            Image(systemName: "mic.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.cream)
        }
        .prominentGlass()
        .tint(Theme.oxblood)
        .accessibilityLabel("Record a voice note")
    }
}

/// Notes bucketed the way Notes and Voice Memos do: Today, Yesterday, Previous 7 Days, then by month.
struct LibraryGroup: Identifiable {
    let title: String
    let notes: [VoiceNote]
    var id: String { title }

    static func make(_ notes: [VoiceNote], now: Date = Date(), calendar: Calendar = .current) -> [LibraryGroup] {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        var order: [String] = []
        var buckets: [String: [VoiceNote]] = [:]
        for note in notes.sorted(by: { $0.recordedAt > $1.recordedAt }) {
            let title: String
            if note.recordedAt >= today { title = "Today" }
            else if note.recordedAt >= yesterday { title = "Yesterday" }
            else if note.recordedAt >= weekAgo { title = "Previous 7 Days" }
            else if calendar.isDate(note.recordedAt, equalTo: now, toGranularity: .year) {
                title = note.recordedAt.formatted(.dateTime.month(.wide))
            } else {
                title = note.recordedAt.formatted(.dateTime.month(.wide).year())
            }
            if buckets[title] == nil { order.append(title) }
            buckets[title, default: []].append(note)
        }
        return order.map { LibraryGroup(title: $0, notes: buckets[$0] ?? []) }
    }
}

struct NoteRow: View {
    let note: VoiceNote
    private var preview: String {
        if let insight = note.insight, insight.isDeep, !insight.summary.isEmpty { return insight.summary }
        if !note.transcript.isEmpty { return note.transcript }
        switch note.status {
        case .queued: return "Waiting to be analysed"
        case .processing: return "Transcribing…"
        case .failed: return "Couldn't hear this one yet. Tap to try again."
        case .ready: return "No speech found"
        }
    }
    private var dateText: String {
        Calendar.current.isDateInToday(note.recordedAt) || Calendar.current.isDateInYesterday(note.recordedAt)
            ? note.recordedAt.formatted(date: .omitted, time: .shortened)
            : note.recordedAt.formatted(.dateTime.month(.abbreviated).day())
    }
    /// What the note felt like, in the AI's own words ("tired · nervous · relieved") rather than a mood bucket,
    /// unless the person picked a mood themselves.
    private var feelingLine: String? {
        if note.mood != .unassigned, note.mood != .mixed { return note.mood.label }
        if let feelings = note.insight?.feelings, !feelings.isEmpty { return feelings.prefix(3).joined(separator: " · ") }
        if let mood = note.insight?.suggestedMood, mood != .mixed { return mood.label }
        return nil
    }
    var body: some View {
        let mood = note.mood != .unassigned ? note.mood : (note.insight?.suggestedMood ?? .unassigned)
        HStack(alignment: .top, spacing: 12) {
            FeelingBar(mix: note.insight?.mix ?? [], fallback: mood == .unassigned ? Color(.tertiarySystemFill) : mood.color)
                .padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if note.replyTo != nil {
                        Image(systemName: "arrow.turn.down.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(note.title).font(.system(.body, design: .serif, weight: .semibold)).lineLimit(1)
                        .contentTransition(.opacity)
                    Spacer(minLength: 8)
                    Text(dateText).font(.footnote).foregroundStyle(.secondary)
                }
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(note.status == .failed ? AnyShapeStyle(Theme.ember) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let mix = note.insight?.mix, !mix.isEmpty, note.mood == .unassigned || note.mood == .mixed {
                        FeelingWords(mix: Array(mix.prefix(3))).font(.footnote.weight(.medium)).lineLimit(1)
                    } else if let feelingLine {
                        Text(feelingLine).font(.footnote.weight(.medium))
                            .foregroundStyle(mood == .unassigned || mood == .mixed ? AnyShapeStyle(.primary) : AnyShapeStyle(mood.color))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    AIStatusIcon(note: note).font(.caption2)
                    Text(note.duration.clock).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Explains why the AI couldn't reflect, behind the small warning icon in the toolbar.
struct AIProblemAlert: ViewModifier {
    @EnvironmentObject private var library: LibraryStore
    @Binding var isPresented: Bool
    func body(content: Content) -> some View {
        content.alert("AI Reflection Didn't Work", isPresented: $isPresented) {
            if library.deepReflectionAvailable {
                Button("Try Again") { library.aiProblem = nil; Task { await library.deepenReflections() } }
            }
            Button("OK", role: .cancel) { library.aiProblem = nil }
        } message: { Text(library.aiProblem ?? "") }
    }
}

/// Whether the AI has reflected on a note: lit sparkles when it has, an orange warning when it tried and
/// failed, and faint sparkles when the note only has a simple word-choice suggestion so far.
struct AIStatusIcon: View {
    @EnvironmentObject private var library: LibraryStore
    let note: VoiceNote
    var body: some View {
        if note.status == .processing || library.reflecting.contains(note.id) {
            ProgressView().controlSize(.mini).accessibilityLabel("Working on this note")
        } else if let insight = note.insight {
            if insight.isDeep {
                Image(systemName: "sparkles").foregroundStyle(.tint)
                    .accessibilityLabel("Reflected on by AI")
            } else if insight.fallbackReason != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .accessibilityLabel("AI reflection didn't work")
            } else {
                Image(systemName: "sparkles").foregroundStyle(.quaternary)
                    .accessibilityLabel("Not yet reflected on by AI")
            }
        } else if note.status == .ready, !note.transcript.isEmpty {
            Image(systemName: "sparkles").foregroundStyle(.quaternary)
                .accessibilityLabel("Not yet reflected on by AI")
        }
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
    var body: some View {
        NavigationStack {
            CardList {
                Section("Getting started") {
                    HelpRow("mic.fill", Theme.Palette.brick, "Record", "Tap the red button. It starts listening right away.")
                    HelpRow("square.and.arrow.down", Theme.Palette.dusk, "Import from Voice Memos",
                            "Share recordings to Afterword. Names, dates and transcripts come along.")
                    HelpRow("checkmark.circle.fill", Theme.Palette.sage, "Check in", "A 30-second mood and energy check. Reminders are in History.")
                }
                Section("Icons on your notes") {
                    HelpRow("sparkles", .accentColor, "Reflected on", "The AI has read this note.")
                    HelpRow("sparkles", .secondary, "Not yet", "Only a simple word-based guess so far.")
                    HelpRow("progress", .secondary, "Working", "Being transcribed or reflected on now.")
                    HelpRow("exclamationmark.triangle.fill", Theme.Palette.apricot, "Couldn't reach the AI", "Tap the warning to try again.")
                }
                Section("How the AI works") {
                    HelpRow("text.bubble", Theme.Palette.plum, "Reads your words", "It suggests a mood, names feelings and asks a question.")
                    HelpRow("waveform", Theme.Palette.sage, "Hears your pace and pitch",
                            "Measured on your iPhone and compared with your usual. Only ever a faint hint.")
                    HelpRow("brain.head.profile", Theme.Palette.rose, "Remembers what matters",
                            "People, routines, what helps. Edit or turn off in Memory.")
                }
                Section("Privacy") {
                    HelpRow("lock.fill", Theme.Palette.taupe, "Audio stays on your iPhone", "Transcription happens on it. Recordings leave it only if you turn on Let the AI hear my voice in Memory.")
                    HelpRow("icloud.slash", Theme.Palette.taupe, "Text goes to the AI only",
                            "On iPhones without Apple Intelligence, transcripts go to Afterword AI. No ads, no tracking.")
                }
                Section {
                    Text(Companion.disclaimer).font(.footnote).foregroundStyle(.secondary)
                    Link(destination: URL(string: "tel:988")!) { Label("Struggling? Call or text 988", systemImage: "heart.fill") }
                }
                Section {
                    LabeledContent("Version", value: Self.version)
                }
            }
            .navigationTitle("About Afterword")
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
    }
}

/// One short line of help: an icon, a title and a sentence.
private struct HelpRow: View {
    let symbol: String, color: Color, title: String, detail: String
    init(_ symbol: String, _ color: Color, _ title: String, _ detail: String) {
        self.symbol = symbol; self.color = color; self.title = title; self.detail = detail
    }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if symbol == "progress" { ProgressView().controlSize(.small) }
                else { Image(systemName: symbol).foregroundStyle(color) }
            }
            .frame(width: 26).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

