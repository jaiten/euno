import SwiftUI

/// What Afterword's AI remembers, and whether it keeps learning. The model is chosen automatically:
/// Apple Intelligence on iPhones that have it, Afterword AI (Gemini, through Afterword's server) otherwise.
struct AISettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    Toggle(isOn: $library.learningEnabled) { Label("Learn from my notes", systemImage: "brain") }
                    NavigationLink {
                        MemoryView()
                    } label: {
                        LabeledContent { Text("\(library.memories.count)") } label: { Label("Memories", systemImage: "bookmark") }
                    }
                } header: { SectionLabel("What Afterword knows") } footer: {
                    Text("Afterword notes lasting things you share, like the people in your life and what helps, so later reflections understand you better.")
                        .foregroundStyle(.secondary)
                }
                if Companion.aiAvailable, !library.notesWithSimpleReflections.isEmpty {
                    Section {
                        Button {
                            Task { await library.deepenReflections() }
                            dismiss()
                        } label: {
                            let count = library.notesWithSimpleReflections.count
                            Label("Reflect on \(count) earlier \(count == 1 ? "note" : "notes")", systemImage: "sparkles")
                        }
                        .disabled(library.processing)
                    } footer: {
                        Text("Gives notes that only have a simple suggestion a full reflection.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle(isOn: $library.hearVoice) {
                        Label("Let Afterword AI hear my voice", systemImage: "waveform")
                    }
                    DisclosureGroup("How this works") {
                        Text("Each recording is sent, made small, with its transcript, so Afterword AI can hear your tone: sighs, laughter, a tired or tense voice. It goes to Google's Gemini through Afterword's server for that one reflection and isn't kept. Off means only the words leave your iPhone.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .tint(Theme.ink3)
                } header: { SectionLabel("Your voice") }
                Section {
                    LabeledContent { Text(library.hearVoice && AfterwordAI.isConfigured ? "Afterword AI, online" : Companion.appleAvailable ? "Afterword AI, on this iPhone" : Companion.engineName) }
                        label: { Label("Reflections by", systemImage: "sparkles") }
                } footer: {
                    Text(library.hearVoice ? "Your transcripts and recordings are sent to Afterword AI to write reflections."
                         : Companion.appleAvailable ? "Runs on this iPhone. Your words don't leave it."
                         : "Your transcripts are sent to Afterword AI to write reflections. Audio never leaves your iPhone.")
                        .foregroundStyle(.secondary)
                }
            }
            .edgeFades(top: false)
            .navigationTitle("Memory")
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
                Text("For example: \"I'm training for a half marathon in March\" or \"Maya is my sister\".").foregroundStyle(.secondary)
            }
            if library.memories.isEmpty {
                ContentUnavailableView("Nothing yet", systemImage: "brain",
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
                        SectionLabel("Lately")
                    } footer: {
                        Text("Things true for a while, like a trip or a job search. After about six weeks without coming up again, Afterword stops assuming they still hold.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(lasting) { memory in
                        MemoryRow(memory: memory, source: memory.sourceNote.flatMap { id in library.notes.first { $0.id == id } })
                    }
                    .onDelete { offsets in offsets.map { lasting[$0].id }.forEach(library.forgetMemory) }
                } header: { SectionLabel(lasting.count == 1 ? "1 lasting memory" : "\(lasting.count) lasting memories") }
                Section {
                    Button(role: .destructive) { confirmForget = true } label: { Text("Forget everything").foregroundStyle(Theme.destructive) }
                }
            }
        }
        .edgeFades()
        .navigationTitle("Memories")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !library.memories.isEmpty { EditButton() } }
        .confirmationDialog("Forget all \(library.memories.count) memories?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget everything", role: .destructive) { library.forgetEverything() }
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
                .onSubmit { library.editMemory(memory.id, text: text); if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = memory.text } }
                .onChange(of: text) { _, value in if value.hasSuffix("\n") { library.editMemory(memory.id, text: value) } }
            HStack(spacing: 6) {
                if memory.isStale() {
                    Text("Probably over").font(.caption.weight(.medium)).foregroundStyle(Theme.warning)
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
