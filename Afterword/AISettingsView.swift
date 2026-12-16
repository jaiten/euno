import SwiftUI

/// Choose the model behind Afterword's reflections and see what it remembers.
struct AISettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var settings = AISettings()
    @State private var key = ""
    @State private var revealKey = false
    @State private var models: [String] = []
    @State private var loadingModels = false
    @State private var modelError: String?
    @State private var testing = false
    @State private var testResult: TestResult?

    enum TestResult: Equatable { case success(String, TimeInterval), failure(String) }

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                providerSection
                if settings.provider == .afterword { afterwordSection } else if settings.provider != .off { connectionSection }
                if settings.provider != .off { testSection }
                memorySection
                if Companion.aiAvailable, !library.notesWithSimpleReflections.isEmpty { catchUpSection }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("AI Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .onAppear { key = settings.apiKey(for: settings.provider) }
            .onChange(of: settings.provider) { _, provider in
                key = settings.apiKey(for: provider); models = []; modelError = nil; testResult = nil
            }
        }
    }

    // MARK: Sections

    private var statusSection: some View {
        Section {
            LabeledContent("Apple Intelligence") {
                Text(Companion.appleAvailable ? "Available" : "Not on this iPhone").foregroundStyle(.secondary)
            }
            LabeledContent("Reflections by") {
                Text(activeModel).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
        } footer: {
            Text(Companion.appleAvailable
                 ? "Apple's on-device model is used first; a model below is used if it's unavailable, or always if you prefer it."
                 : AfterwordAI.isConfigured ? "Afterword AI writes your reflections. You can also use your own model below."
                 : "Pick a model below for deeper reflections. Gemini and Groq have free API keys; Ollama runs free on your Mac.")
        }
    }

    private var activeModel: String {
        if Companion.appleAvailable, settings.configuration?.preferOverApple != true { return "Apple Intelligence" }
        guard let configuration = settings.configuration else { return "Simple suggestions" }
        return configuration.provider == .afterword ? "Afterword AI" : configuration.model
    }

    private var providerSection: some View {
        Section {
            Picker("Model provider", selection: $settings.provider) {
                ForEach(AIProvider.available) { Text($0.name).tag($0) }
            }
            .pickerStyle(.navigationLink)
        } footer: {
            Text(settings.provider.tagline)
        }
    }

    @ViewBuilder private var connectionSection: some View {
        let provider = settings.provider
        Section {
            if provider.needsKey || provider.keyOptional {
                HStack {
                    Group {
                        if revealKey { TextField("API key", text: $key) } else { SecureField("API key", text: $key) }
                    }
                    .textInputAutocapitalization(.never).autocorrectionDisabled().font(.body.monospaced())
                    .onSubmit { saveKey() }
                    Button { revealKey.toggle() } label: { Image(systemName: revealKey ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless).accessibilityLabel(revealKey ? "Hide key" : "Show key")
                }
                .onChange(of: key) { _, _ in saveKey() }
                if let url = provider.keyURL {
                    Link(destination: url) { Label("Get a free \(provider.name) key", systemImage: "key") }
                }
            }
            if provider == .ollama || provider == .custom {
                TextField(provider.addressHint, text: $settings.baseURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            }
            HStack {
                TextField("Model", text: $settings.model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if loadingModels { ProgressView() } else {
                    Menu {
                        ForEach(models, id: \.self) { model in
                            Button { settings.model = model } label: {
                                if model == settings.model { Label(model, systemImage: "checkmark") } else { Text(model) }
                            }
                        }
                        Divider()
                        Button { Task { await loadModels() } } label: {
                            Label(models.isEmpty ? "Load Available Models" : "Reload Models", systemImage: "arrow.clockwise")
                        }
                    } label: { Image(systemName: "chevron.up.chevron.down") }
                    .accessibilityLabel("Choose model")
                }
            }
            if let modelError { Text(modelError).font(.footnote).foregroundStyle(.red) }
            if Companion.appleAvailable {
                Toggle("Use instead of Apple Intelligence", isOn: $settings.preferOverApple)
            }
        } header: {
            Text("Connection")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if provider == .gemini { Text("\"gemini-flash-latest\" always points to Google's current Flash model.") }
                if provider == .ollama {
                    Text("On your Mac: install Ollama, run `ollama pull \(AIProvider.ollama.defaultModel)`, then start it with `OLLAMA_HOST=0.0.0.0 ollama serve`. Use your Mac's name from System Settings → General → Sharing, e.g. http://jaitens-macbook.local:11434/v1")
                }
                Text(provider.privacyNote)
            }
        }
    }

    private var afterwordSection: some View {
        Section {
            Label("Ready to use, no account or key needed.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            if Companion.appleAvailable {
                Toggle("Use instead of Apple Intelligence", isOn: $settings.preferOverApple)
            }
        } footer: {
            Text(AIProvider.afterword.privacyNote)
        }
    }

    private var testSection: some View {
        Section {
            Button {
                Task { await runTest() }
            } label: {
                HStack {
                    Label("Test with a Sample Note", systemImage: "checkmark.seal")
                    Spacer()
                    if testing { ProgressView() }
                }
            }
            .disabled(testing || settings.configuration == nil)
            .onChange(of: settings.model) { _, _ in testResult = nil }
            switch testResult {
            case .success(let text, let seconds):
                VStack(alignment: .leading, spacing: 6) {
                    Label("Working · \(String(format: "%.1f", seconds)) s", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(text).font(.footnote).foregroundStyle(.secondary)
                }
            case .failure(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.footnote)
            case nil:
                EmptyView()
            }
        } footer: {
            if settings.configuration == nil, settings.provider != .afterword { Text(settings.provider.needsKey ? "Add an API key to test." : "Add a server address and model to test.") }
        }
    }

    private var memorySection: some View {
        Section {
            Toggle("Learn from my notes", isOn: $library.learningEnabled)
            NavigationLink {
                MemoryView()
            } label: {
                LabeledContent("What Afterword Remembers", value: "\(library.memories.count)")
            }
        } header: {
            Text("Getting to know you")
        } footer: {
            Text("After each reflection Afterword notes lasting things you've shared, like the people in your life and what helps you, and uses them to understand future notes. Memories stay on this iPhone; they're included with reflection requests to the model above.")
        }
    }

    private var catchUpSection: some View {
        Section {
            Button {
                Task { await library.deepenReflections() }
                dismiss()
            } label: {
                Label("Reflect on \(library.notesWithSimpleReflections.count) Earlier \(library.notesWithSimpleReflections.count == 1 ? "Note" : "Notes")",
                      systemImage: "sparkles")
            }
            .disabled(library.processing)
        } footer: {
            Text("Gives notes that only have simple suggestions a full reflection, oldest first, so Afterword gets to know you along the way. On a free tier this is paced to stay within the limits.")
        }
    }

    // MARK: Actions

    private func saveKey() { settings.setAPIKey(key, for: settings.provider) }

    private func loadModels() async {
        saveKey()
        guard let connection = CloudAI.Configuration.connection() else {
            modelError = settings.provider.needsKey && key.isEmpty ? "Add your API key first." : "Add a server address starting with http:// or https://."
            return
        }
        loadingModels = true; modelError = nil
        defer { loadingModels = false }
        do {
            models = try await CloudAI(configuration: connection).models()
            if models.isEmpty { modelError = "No chat models were listed. Type a model name instead." }
            else if settings.model.isEmpty || !models.contains(settings.model) && settings.provider != .gemini {
                settings.model = models[0]
            }
        } catch {
            modelError = error.localizedDescription
        }
    }

    private func runTest() async {
        saveKey()
        guard let configuration = settings.configuration else { return }
        testing = true; testResult = nil
        defer { testing = false }
        let started = Date()
        let sample = "Long day. The presentation went better than I expected, but I couldn't stop worrying about it all morning. Had dinner with Sam afterwards, which helped."
        do {
            let insight = try await Companion.cloudInsight(title: "Sample", transcript: sample, recordedAt: Date(),
                                                           context: CompanionContext(), client: CloudAI(configuration: configuration))
            let mood = insight.suggestedMood.map { " Suggested mood: \($0.label)." } ?? ""
            testResult = .success(insight.summary + mood, Date().timeIntervalSince(started))
        } catch {
            testResult = .failure(error.localizedDescription)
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
        List {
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
                Section(library.memories.count == 1 ? "1 memory" : "\(library.memories.count) memories") {
                    ForEach(library.memories.sorted { $0.createdAt > $1.createdAt }) { memory in
                        MemoryRow(memory: memory, source: memory.sourceNote.flatMap { id in library.notes.first { $0.id == id } })
                    }
                    .onDelete { offsets in
                        let sorted = library.memories.sorted { $0.createdAt > $1.createdAt }
                        offsets.map { sorted[$0].id }.forEach(library.forgetMemory)
                    }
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
            Text(memory.addedByYou ? "Added by you" : source.map { "From \"\($0.title)\" · \($0.recordedAt.formatted(.dateTime.month(.abbreviated).day()))" }
                 ?? "Learned \(memory.createdAt.formatted(.dateTime.month(.abbreviated).day()))")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { text = memory.text }
        .onDisappear { if text != memory.text { library.editMemory(memory.id, text: text) } }
    }
}
