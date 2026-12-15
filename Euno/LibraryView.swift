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
    private var filtered: [VoiceNote] {
        library.notes.filter { $0.matches(query) && (moodFilter == nil || $0.mood == moodFilter) }
            .sorted { $0.recordedAt > $1.recordedAt }
    }
    private var thisWeek: Int {
        let start = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        return library.notes.filter { $0.recordedAt >= start }.count
    }
    private var queued: Int { library.notes.filter { $0.status == .queued }.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    recordCard
                    if library.importing || library.processing || queued > 0 { activityCard }
                    if let message = library.message { messageCard(message) }
                    if !library.notes.isEmpty { moodFilterRow }
                    notesSection
                }
                .padding(.horizontal, 18).padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(CalmBackground())
            .navigationTitle("Euno")
            .toolbarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search thoughts, topics, feelings")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { help = true } label: { Image(systemName: "questionmark.circle") }.accessibilityLabel("Help and privacy")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showHistory = true } label: { Image(systemName: "calendar") }.accessibilityLabel("History")
                    Button { showInsights = true } label: { Image(systemName: "chart.bar") }.accessibilityLabel("Reflections")
                    Button { importer = true } label: { Image(systemName: "plus") }.disabled(library.importing).accessibilityLabel("Import audio")
                }
            }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await library.importFiles(urls) }
                case .failure(let error): library.message = error.localizedDescription
                }
            }
            .sheet(isPresented: $help) { HelpView() }
            .sheet(isPresented: $showInsights) { InsightsView() }
            .sheet(isPresented: $showHistory) { HistoryView() }
            .fullScreenCover(isPresented: $recording) { RecorderView() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Theme.greeting()).font(.largeTitle.weight(.bold))
            Text(library.notes.isEmpty ? "Your thoughts, in your own voice."
                 : "\(library.notes.count) notes · \(thisWeek) this week")
                .foregroundStyle(.secondary)
        }
        .padding(.top, 6)
    }

    private var recordCard: some View {
        Button { recording = true } label: {
            HStack(spacing: 16) {
                Image(systemName: "mic.fill").font(.title2.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 58, height: 58).background(Theme.sage.gradient, in: Circle())
                    .shadow(color: Theme.sage.opacity(0.35), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Record a thought").font(.headline).foregroundStyle(.primary)
                    Text("Talk it through. Euno listens and reflects.").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .card()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Record a voice note")
    }

    private var activityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if library.importing || library.processing {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(library.progress.isEmpty ? "Getting ready…" : library.progress).font(.subheadline).lineLimit(2)
                }
                if library.processing {
                    Button(library.paused ? "Pausing after this part…" : "Pause") { library.paused = true }
                        .font(.subheadline.weight(.medium)).disabled(library.paused)
                }
            } else {
                HStack {
                    Label("\(queued) waiting to be analysed", systemImage: "sparkles").font(.subheadline)
                    Spacer()
                    Button("Analyse") { Task { await library.processQueue() } }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
        }
        .card(padding: 14)
    }

    private func messageCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(Theme.sage)
            Text(message).font(.subheadline)
            Spacer(minLength: 0)
            Button { withAnimation { library.message = nil } } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
        }
        .card(padding: 14)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var moodFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: "All", emoji: nil, color: Theme.sage, selected: moodFilter == nil) { moodFilter = nil }
                ForEach(Mood.labeled) { mood in
                    filterChip(title: mood.label, emoji: mood.emoji, color: mood.color, selected: moodFilter == mood) {
                        moodFilter = moodFilter == mood ? nil : mood
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }

    private func filterChip(title: String, emoji: String?, color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy) { action() } } label: {
            HStack(spacing: 4) {
                if let emoji { Text(emoji) }
                Text(title).font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(selected ? color.opacity(0.25) : Color.primary.opacity(0.05), in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? color : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var notesSection: some View {
        if filtered.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 40)).foregroundStyle(Theme.sage.opacity(0.7))
                Text(library.notes.isEmpty ? "Start with your voice" : "No matching notes").font(.headline)
                Text(library.notes.isEmpty ? "Record a thought, or share recordings from Voice Memos to Euno."
                     : "Try a different word, topic, or mood.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 30)
        } else {
            SectionLabel("Your notes", systemImage: "waveform")
            LazyVStack(spacing: 12) {
                ForEach(filtered) { note in
                    NavigationLink(value: note.id) { NoteCard(note: note) }.buttonStyle(.plain)
                }
            }
        }
    }
}

struct NoteCard: View {
    let note: VoiceNote
    private var preview: String {
        if let summary = note.insight?.summary, note.insight?.source == .onDeviceAI { return summary }
        if !note.transcript.isEmpty { return note.transcript }
        switch note.status {
        case .queued: return "Waiting to be analysed…"
        case .processing: return "Listening…"
        case .failed: return note.error ?? "Couldn't transcribe this one."
        case .ready: return "No words found."
        }
    }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(note.mood != .unassigned ? note.mood.color : (note.insight?.suggestedMood?.color ?? Color.secondary).opacity(0.35))
                .frame(width: 5)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(note.title).font(.headline).lineLimit(1)
                    Spacer()
                    Text(note.recordedAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                }
                Text(preview).font(.subheadline).foregroundStyle(note.status == .failed ? .red : .secondary).lineLimit(2)
                HStack(spacing: 6) {
                    if note.mood != .unassigned { MoodChip(mood: note.mood) }
                    else if let suggestion = note.insight?.suggestedMood { MoodChip(mood: suggestion, suggested: true) }
                    if let feeling = note.insight?.feelings.first {
                        Text(feeling).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(Duration.seconds(note.duration).formatted(.time(pattern: note.duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                        .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    if note.status != .ready {
                        Image(systemName: note.status == .failed ? "exclamationmark.circle" : "clock")
                            .font(.caption).foregroundStyle(note.status == .failed ? .red : .secondary)
                    }
                }
            }
        }
        .card(padding: 16)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Import your recordings") {
                    Text("In Voice Memos, share one recording (••• → Share) or several (Edit, select, Share), then tap Euno. They import as soon as you switch back to Euno, keeping their Voice Memos names and recording dates. If Euno isn't in the share sheet, tap More and turn it on.")
                    Text("Recordings saved in Files: Open With → Euno imports straight away, or use the + button to pick several.")
                    Text("For large libraries, import in batches and keep Euno open while processing. The queue resumes when you return; failed recordings can be retried.")
                }
                Section("Euno's reflections") {
                    Text("After a note is transcribed, Euno suggests a mood, names the feelings it hears, and offers a gentle observation and a question to reflect on. On iPhones with Apple Intelligence this uses Apple's on-device model, so your words never leave your phone. Elsewhere, suggestions come from word choice alone.")
                    Text(Companion.disclaimer)
                    Text("If you're struggling or thinking about harming yourself, please reach out to someone you trust, or call or text 988 in the US, or your local emergency number.")
                }
                Section("Existing Apple transcripts") {
                    Text("When a shared recording already has a Voice Memos transcript, Euno uses it instead of transcribing again. If one doesn't come through, copy the transcript from Voice Memos and paste it into the note.")
                }
                Section("Your data") {
                    Text("Audio, transcripts, and tags are stored in the app on this device. Speech requests require on-device support; there is no cloud fallback or analytics SDK. System device backups may include app data.")
                    Text("English (US) transcription is currently supported. Playback, manual transcripts, and mood labels work even if on-device speech support is unavailable.")
                }
                Section("Understanding the signals") {
                    Text("Topics are frequent nouns from the transcript. Sentiment describes wording, not your mental state. Pace, volume, and quiet audio are rough acoustic measurements affected by your microphone and surroundings. Euno does not infer emotional tone from voice. Mood labels are yours to choose.")
                    Text("The date initially comes from the imported file, which may be the export date. You can correct it in the note.")
                }
            }.navigationTitle("About Euno").toolbar { Button("Done") { dismiss() } }
        }
    }
}

