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
    @State private var showAI = false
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
            List {
                statusSection
                if query.isEmpty && moodFilter == nil { checkInSection }
                if filtered.isEmpty {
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
            .navigationTitle(moodFilter.map { "\($0.label) notes" } ?? "Afterword")
            .searchable(text: $query, prompt: "Search thoughts, topics, feelings")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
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
            .fullScreenCover(isPresented: $recording) { RecorderView() }
            .sheet(isPresented: $checkingIn) { CheckInView() }
            .sheet(item: $editingCheckIn) { CheckInView(editing: $0) }
            .onChange(of: reminder.recordRequested, initial: true) { _, requested in
                guard requested else { return }
                reminder.recordRequested = false
                // Close anything open so the recorder can appear on top.
                checkingIn = false; showHistory = false; showInsights = false; showAI = false; help = false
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
                Button { showInsights = true } label: { Label("Patterns", systemImage: "chart.bar.xaxis") }
                Button { showAI = true } label: { Label("AI Model & Memory", systemImage: "sparkles") }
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
        if let today = CheckIns.today(library.checkIns) {
            Section("Today's check-in") {
                Button { editingCheckIn = today } label: { CheckInSummary(checkIn: today, showDate: false) }
                    .buttonStyle(.plain)
            }
        } else {
            Section {
                Button { checkingIn = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2).foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("How are you today?").font(.headline).foregroundStyle(.primary)
                            Text(checkInPrompt).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Check in. How are you today?")
            }
        }
    }

    private var checkInPrompt: String {
        let streak = CheckIns.streak(library.checkIns)
        return streak > 0 ? "Check in to keep your \(streak)-day streak going." : "A 30-second check-in. No recording needed."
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
            Image(systemName: "mic.fill").font(.body.weight(.semibold))
        }
        .prominentGlass()
        .tint(.red)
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
        case .failed: return "Couldn't transcribe. Open to retry or paste a transcript."
        case .ready: return "No speech found"
        }
    }
    private var dateText: String {
        Calendar.current.isDateInToday(note.recordedAt) || Calendar.current.isDateInYesterday(note.recordedAt)
            ? note.recordedAt.formatted(date: .omitted, time: .shortened)
            : note.recordedAt.formatted(.dateTime.month(.abbreviated).day())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(note.title).font(.body.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 8)
                Text(dateText).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(preview)
                .font(.subheadline)
                .foregroundStyle(note.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .lineLimit(2)
            HStack(spacing: 10) {
                if note.mood != .unassigned { MoodBadge(mood: note.mood) }
                else if let suggestion = note.insight?.suggestedMood { MoodBadge(mood: suggestion, suggested: true) }
                if note.status == .processing { ProgressView().controlSize(.mini) }
                Spacer(minLength: 0)
                AIStatusIcon(note: note)
                Text(note.duration.clock).font(.footnote.monospacedDigit()).foregroundStyle(.tertiary)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 3)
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
    let note: VoiceNote
    var body: some View {
        if let insight = note.insight {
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
    var body: some View {
        NavigationStack {
            List {
                Section("Import your recordings") {
                    Text("In Voice Memos, share one recording (••• → Share) or several (Edit, select, Share), then tap Afterword. They import as soon as you switch back to Afterword, keeping their Voice Memos names and recording dates. If Afterword isn't in the share sheet, tap More and turn it on.")
                    Text("Recordings saved in Files: Open With → Afterword imports straight away, or use the + button to pick several.")
                    Text("For large libraries, import in batches and keep Afterword open while processing. The queue resumes when you return; failed recordings can be retried.")
                }
                Section("Check-ins") {
                    Text("A daily check-in takes 30 seconds: pick a mood and rate your energy, sleep, stress and connection from 1 to 5. History shows how they change, and Afterword's reflections take them into account. You can turn on a daily reminder in History.")
                }
                Section("Afterword's reflections") {
                    Text("After a note is transcribed, Afterword suggests a mood, names the feelings it hears, and offers a gentle observation and a question to reflect on. On iPhones with Apple Intelligence this uses Apple's on-device model, so your words never leave your phone. On other iPhones Afterword AI writes them, or a model you choose in AI Model & Memory. Without one, suggestions come from word choice alone.")
                    Text("Afterword can remember lasting things you share, like the people in your life and what helps you, so later reflections understand you better. You can see, edit, or delete every memory, or turn learning off, in AI Model & Memory.")
                    Text(Companion.disclaimer)
                    Text("If you're struggling or thinking about harming yourself, please reach out to someone you trust, or call or text 988 in the US, or your local emergency number.")
                }
                Section("Existing Apple transcripts") {
                    Text("When a shared recording already has a Voice Memos transcript, Afterword uses it instead of transcribing again. If one doesn't come through, copy the transcript from Voice Memos and paste it into the note.")
                }
                Section("Your data") {
                    Text("Audio, transcripts, and tags are stored in the app on this device. Speech recognition runs on-device and there is no analytics SDK. Nothing is sent anywhere unless you add an AI model in AI Model & Memory: then each note's transcript, what Afterword remembers about you, and short summaries of related notes go to the provider you chose. Audio never leaves your phone. System device backups may include app data.")
                    Text("English (US) transcription is currently supported. Playback, manual transcripts, and mood labels work even if on-device speech support is unavailable.")
                }
                Section("Understanding the signals") {
                    Text("Topics are frequent nouns from the transcript. Sentiment describes wording, not your mental state. Pace, volume, and quiet audio are rough acoustic measurements affected by your microphone and surroundings. Pitch is measured on your iPhone from the recording's audio. The AI sees these measurements, compared with your usual, only as faint hints, and never reads emotion from your voice alone. The sparkles on a note mean the AI has reflected on it; faint sparkles mean it has only a simple suggestion so far, and an orange warning means the AI couldn't be reached. Mood labels are yours to choose.")
                    Text("The date initially comes from the imported file, which may be the export date. You can correct it in the note.")
                }
            }.navigationTitle("About Afterword").toolbar { Button("Done") { dismiss() } }
        }
    }
}

