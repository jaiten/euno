import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var query = ""
    @State private var importer = false
    @State private var help = false
    @State private var showSettings = false
    private var filtered: [VoiceNote] {
        library.notes.filter { $0.matches(query) }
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
                        HStack {
                            if let correction = library.lastCorrection {
                                Button("Undo") { library.undoCorrection(correction); library.lastCorrection = nil }
                            }
                            Spacer()
                            Button("Dismiss") { library.message = nil; library.lastCorrection = nil }
                        }
                        .buttonStyle(.borderless)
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
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                    Button { importer = true } label: { Image(systemName: "plus") }.disabled(library.importing).accessibilityLabel("Import audio")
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
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Import your recordings") {
                    Text("In Voice Memos, tap Edit, select recordings, then Share → Save to Euno. Open Euno to finish importing. You can also save recordings to Files and select multiple audio files with the + button.")
                    Text("For large libraries, import in batches and keep Euno open while processing. The queue resumes when you return; failed recordings can be retried.")
                }
                Section("Existing Apple transcripts") {
                    Text("Euno cannot read the private Voice Memos library or fetch its transcripts automatically. Copy a transcript from Voice Memos and paste it into a note to skip transcription.")
                }
                Section("Not a therapist") {
                    Text("Euno helps you notice patterns in your own words. It is not therapy, diagnosis or medical care and can't respond to emergencies. If you mention self-harm, Euno shows crisis lines (call or text 988 in Canada and the US) and your safety plan.")
                }
                Section("Recording other people") {
                    Text("Therapy sessions and meetings involve other people. Only record with everyone's permission and where the law allows. Euno asks you to confirm consent before it analyzes those recordings, and never sends them to a hosted model.")
                }
                Section("Your data") {
                    Text("Audio, transcripts, and tags are stored in the app on this device. By default speech is recognized on device by Apple Speech or the optional Whisper model; there is no automatic cloud fallback or analytics SDK. System device backups may include app data.")
                    Text("A hosted Whisper API can be chosen in Settings. Only then, and only after you allow it, are speech segments uploaded to the service you enter.")
                    Text("English transcription is currently supported. Playback, manual transcripts, and mood labels work even if speech recognition is unavailable.")
                }
                Section("Understanding the signals") {
                    Text("Your 1–5 check-ins are what Euno uses for mood. Pace, pauses, loudness and pitch are acoustic measurements affected by your microphone and surroundings; they are shown only as supporting detail, and Euno never infers feelings from your voice alone.")
                    Text("Topics, people, events, feelings and commitments are found in each transcript by the model you choose in Settings: built-in rules or Apple's on-device model by default, or Claude only if you turn it on. Every quote is checked against your transcript before it is kept.")
                    Text("The date initially comes from the imported file, which may be the export date. You can correct it in the note.")
                }
            }.navigationTitle("About Euno").toolbar { Button("Done") { dismiss() } }
        }
    }
}

