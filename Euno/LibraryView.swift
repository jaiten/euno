import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var query = ""
    @State private var mood: Mood = .unassigned
    @State private var filterMood = false
    @State private var importer = false
    @State private var help = false
    @State private var showInsights = false
    @State private var showHistory = false
    @State private var recording = false
    private var filtered: [VoiceNote] {
        library.notes.filter { $0.matches(query) && (!filterMood || $0.mood == mood) }
            .sorted { $0.recordedAt > $1.recordedAt }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("A little more understanding.").font(.title2.weight(.semibold))
                        Text("Your thoughts, in your own voice.").foregroundStyle(.secondary)
                        HStack {
                            Label("\(library.notes.count) notes", systemImage: "waveform")
                            Spacer()
                            Text("\(library.notes.filter { $0.status == .queued }.count) queued").foregroundStyle(.secondary)
                        }.font(.caption)
                    }.padding(.vertical, 12)
                }
                if library.importing || library.processing {
                    Section {
                        HStack { ProgressView(); Text(library.progress.isEmpty ? "Preparing…" : library.progress).font(.caption) }
                        if library.processing {
                            Button(library.paused ? "Pausing after this part…" : "Pause processing") { library.paused = true }
                        }
                    }
                }
                if let message = library.message {
                    Section {
                        Text(message).font(.callout)
                        Button("Dismiss") { library.message = nil }
                    }
                }
                Section {
                    Toggle("Filter by my mood", isOn: $filterMood)
                    if filterMood {
                        Picker("Mood", selection: $mood) {
                            ForEach(Mood.allCases) { Text($0.rawValue.capitalized).tag($0) }
                        }
                    }
                }
                Section("Your library") {
                    if filtered.isEmpty {
                        ContentUnavailableView(library.notes.isEmpty ? "Start with your voice" : "No matching notes",
                            systemImage: "waveform", description: Text(library.notes.isEmpty ?
                                "Import audio from Files, or share recordings from Voice Memos to Euno." : "Try a different topic, phrase, or mood."))
                    }
                    ForEach(filtered) { note in
                        NavigationLink(value: note.id) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(note.title).font(.headline)
                                Text(note.transcript.isEmpty ? note.status.rawValue.capitalized : note.transcript)
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                HStack {
                                    Text(note.recordedAt, style: .date)
                                    Text("· \(Int(note.duration / 60))m \(Int(note.duration) % 60)s")
                                    Spacer()
                                    if note.mood != .unassigned { Text(note.mood.rawValue.capitalized) }
                                    Image(systemName: note.status == .ready ? "checkmark.circle" : note.status == .failed ? "exclamationmark.circle" : "clock")
                                }.font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 6)
                        }
                    }
                }
            }
            .navigationTitle("Euno")
            .searchable(text: $query, prompt: "Search thoughts, topics, feelings")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { help = true } label: { Image(systemName: "questionmark.circle") }.accessibilityLabel("Import help and privacy") }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showHistory = true } label: { Image(systemName: "calendar") }.accessibilityLabel("History")
                    Button { showInsights = true } label: { Image(systemName: "chart.bar") }.accessibilityLabel("Reflections")
                    Button { importer = true } label: { Image(systemName: "plus") }.disabled(library.importing).accessibilityLabel("Import audio")
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { recording = true } label: { Label("Record", systemImage: "mic.fill") }
                        .accessibilityLabel("Record a voice note")
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { Task { await library.processQueue() } } label: { Label("Process queued notes", systemImage: "sparkles") }
                        .disabled(library.processing || library.importing || !library.notes.contains { $0.status == .queued })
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

