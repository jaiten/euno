import SwiftUI

/// What Afterword's AI remembers, and whether it keeps learning. The model is chosen automatically:
/// Apple Intelligence on iPhones that have it, Afterword AI (Gemini, through Afterword's server) otherwise.
struct AISettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Learn from my notes", isOn: $library.learningEnabled)
                    NavigationLink {
                        MemoryView()
                    } label: {
                        LabeledContent("What Afterword Remembers", value: "\(library.memories.count)")
                    }
                } footer: {
                    Text("Afterword notes lasting things you share, like the people in your life and what helps, so later reflections understand you better.")
                }
                if Companion.aiAvailable, !library.notesWithSimpleReflections.isEmpty {
                    Section {
                        Button {
                            Task { await library.deepenReflections() }
                            dismiss()
                        } label: {
                            let count = library.notesWithSimpleReflections.count
                            Label("Reflect on \(count) Earlier \(count == 1 ? "Note" : "Notes")", systemImage: "sparkles")
                        }
                        .disabled(library.processing)
                    } footer: {
                        Text("Gives notes that only have a simple suggestion a full reflection.")
                    }
                }
                Section {
                    Toggle(isOn: $library.hearVoice) {
                        Label("Let the AI hear my voice", systemImage: "waveform")
                    }
                } footer: {
                    Text("Sends each recording, made small, with its transcript so the AI can hear your tone: sighs, laughter, a tired or tense voice. Recordings go to Google's Gemini through Afterword's server for that one reflection and aren't kept. Off means only the words leave your iPhone.")
                }
                Section {
                    LabeledContent("Reflections by", value: library.hearVoice && AfterwordAI.isConfigured ? "Afterword AI" : Companion.engineName)
                } footer: {
                    Text(library.hearVoice ? "Your transcripts and recordings are sent to Afterword AI to write reflections."
                         : Companion.appleAvailable ? "Runs on this iPhone. Your words don't leave it."
                         : "Your transcripts are sent to Afterword AI to write reflections. Audio never leaves your iPhone.")
                }
            }
            .navigationTitle("Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
    }
}

/// Every memory the companion keeps, editable, with where it came from.
struct MemoryView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var newMemory = ""
    @State private var confirmForget = false
    @FocusState private var adding: Bool

    var body: some View {
        CardList {
            Section {
                TextField("Tell Afterword something about you…", text: $newMemory, axis: .vertical)
                    .focused($adding)
                    .submitLabel(.done)
                    .onSubmit(add)
                if !newMemory.isEmpty { Button("Add", action: add) }
            } footer: {
                Text("For example: \"I'm training for a half marathon in March\" or \"Maya is my sister\".")
            }
            if library.memories.isEmpty {
                ContentUnavailableView("Nothing Yet", systemImage: "brain",
                                       description: Text("As you record notes, lasting things you share appear here."))
            } else {
                let situations = library.memories.filter(\.isSituation).sorted { $0.date > $1.date }
                let lasting = library.memories.filter { !$0.isSituation }.sorted { $0.date > $1.date }
                if !situations.isEmpty {
                    Section {
                        ForEach(situations) { memory in
                            MemoryRow(memory: memory, source: memory.sourceNote.flatMap { id in library.notes.first { $0.id == id } })
                        }
                        .onDelete { offsets in offsets.map { situations[$0].id }.forEach(library.forgetMemory) }
                    } header: {
                        Text("Lately")
                    } footer: {
                        Text("Things true for a while, like a trip or a job search. After about six weeks without coming up again, Afterword stops assuming they still hold.")
                    }
                }
                Section(lasting.count == 1 ? "1 lasting memory" : "\(lasting.count) lasting memories") {
                    ForEach(lasting) { memory in
                        MemoryRow(memory: memory, source: memory.sourceNote.flatMap { id in library.notes.first { $0.id == id } })
                    }
                    .onDelete { offsets in offsets.map { lasting[$0].id }.forEach(library.forgetMemory) }
                }
                Section {
                    Button("Forget Everything", role: .destructive) { confirmForget = true }
                }
            }
        }
        .navigationTitle("What Afterword Remembers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !library.memories.isEmpty { EditButton() } }
        .confirmationDialog("Forget all \(library.memories.count) memories?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget Everything", role: .destructive) { library.forgetEverything() }
        } message: { Text("Your notes stay. Afterword will start learning again from new reflections.") }
    }

    private func add() {
        library.addMemory(newMemory)
        newMemory = ""; adding = false
    }
}

private struct MemoryRow: View {
    @EnvironmentObject private var library: LibraryStore
    let memory: Memory
    let source: VoiceNote?
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Memory", text: $text, axis: .vertical)
                .onSubmit { library.editMemory(memory.id, text: text) }
                .onChange(of: text) { _, value in if value.hasSuffix("\n") { library.editMemory(memory.id, text: value) } }
            HStack(spacing: 6) {
                if memory.isStale() {
                    Text("Probably over").font(.caption.weight(.medium)).foregroundStyle(.orange)
                }
                Text(memory.addedByYou ? "Added by you" : source.map { "From \"\($0.title)\" · \($0.recordedAt.formatted(.dateTime.month(.abbreviated).day().year()))" }
                     ?? "Learned \(memory.date.formatted(.dateTime.month(.abbreviated).day().year()))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { text = memory.text }
        .onDisappear { if text != memory.text { library.editMemory(memory.id, text: text) } }
    }
}
