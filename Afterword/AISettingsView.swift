import SwiftUI

/// What Afterword remembers about you, on one page: add a line, change one where it stands, swipe to forget it.
struct AISettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var newMemory = ""
    @State private var confirmForget = false
    @FocusState private var adding: Bool

    var body: some View {
        NavigationStack {
            let lately = library.memories.filter(\.isSituation).sorted { $0.date > $1.date }
            let lasting = library.memories.filter { !$0.isSituation }.sorted { $0.date > $1.date }
            CardList {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "plus").foregroundStyle(Theme.accent)
                        TextField("Tell Afterword something", text: $newMemory, axis: .vertical)
                            .focused($adding).submitLabel(.done)
                            .onChange(of: newMemory) { _, value in if value.contains("\n") { newMemory = value.replacingOccurrences(of: "\n", with: ""); add() } }
                        if !newMemory.isEmpty { Button("Add", action: add).fontWeight(.semibold).foregroundStyle(Theme.accent) }
                    }
                }
                if !lately.isEmpty { list(lately, "Lately", dated: true) }
                if !lasting.isEmpty { list(lasting, "Lasting", dated: false) }
                Section {
                    Toggle("Learn from my notes", isOn: $library.learningEnabled)
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Hear my voice", isOn: $library.hearVoice)
                        Text("Sends each recording to Google\u{2019}s Gemini for that one reflection, so it can hear your tone.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !library.memories.isEmpty {
                    Section {
                        Button(role: .destructive) { confirmForget = true } label: { Text("Forget everything").foregroundStyle(Theme.destructive) }
                    }
                }
            }
            .listSectionSpacing(18)
            .scrollDismissesKeyboard(.interactively)
            .edgeFades(top: false)
            .navigationTitle("Memory")
            .toolbar { Button("Done") { adding = false; dismiss() }.fontWeight(.semibold) }
            .confirmationDialog("Forget all \(library.memories.count) memories?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget everything", role: .destructive) { library.forgetEverything() }
            } message: { Text("Your notes stay. Afterword will start learning again from new reflections.") }
        }
    }

    private func list(_ memories: [Memory], _ title: String, dated: Bool) -> some View {
        Section {
            ForEach(memories) { memory in
                VStack(alignment: .leading, spacing: 3) {
                    EditableLine(text: memory.text, placeholder: "Memory") { library.editMemory(memory.id, text: $0) }
                    if dated {
                        HStack(spacing: 6) {
                            Text(memory.date.formatted(.dateTime.month(.abbreviated).day()))
                            if memory.isStale() { Text("probably over").foregroundStyle(Theme.warning) }
                        }
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in offsets.map { memories[$0].id }.forEach(library.forgetMemory) }
        } header: { SectionLabel(title) }
    }

    private func add() {
        library.addMemory(newMemory)
        newMemory = ""; adding = false
    }
}
