import SwiftUI

/// "How are you feeling?" A 1–5 check-in with an optional line of context.
struct CheckInSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    var entryID: UUID?
    @State private var score: Int?
    @State private var note = ""

    private var title: String? {
        entryID.flatMap { id in library.notes.first { $0.id == id }?.title }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MoodPicker(score: $score).listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                } header: {
                    Text(title.map { "After “\($0)”" } ?? "Right now")
                } footer: {
                    Text("Your check-in is what Euno uses for mood. Voice measurements are only background.")
                }
                Section("Anything behind it? (optional)") {
                    TextField("A word or a sentence", text: $note, axis: .vertical).lineLimit(1...4)
                }
                if !SafetyScreen.matches(in: note).isEmpty {
                    Section { SupportCard(compact: true) }
                }
            }
            .navigationTitle("How are you feeling?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let score { library.checkIn(score: score, note: note, entryID: entryID) }
                        dismiss()
                    }.disabled(score == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Fix a misheard name or word: choose or type the right spelling, where it applies, and whether to remember it.
struct CorrectionSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let kind: CorrectionRecord.Kind
    @State var wrong: String
    @State var right = ""
    /// The note this was opened from; nil means everywhere.
    let entryID: UUID?
    @State private var everywhere = true
    @State private var remember = true
    @State private var people: [Person] = []

    init(kind: CorrectionRecord.Kind, wrong: String = "", right: String = "", entryID: UUID? = nil) {
        self.kind = kind
        _wrong = State(initialValue: wrong)
        _right = State(initialValue: right)
        self.entryID = entryID
    }

    private var scope: UUID? { everywhere ? nil : entryID }
    private var cleanWrong: String { wrong.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanRight: String { right.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var preview: CorrectionPreview? {
        guard !cleanWrong.isEmpty else { return nil }
        return try? library.journal?.previewCorrection(wrong: cleanWrong, scope: scope)
    }
    private var suggestions: [Person] {
        guard kind == .name, !cleanWrong.isEmpty else { return [] }
        return NameMatcher.candidates(for: cleanWrong, among: people.filter { $0.name.caseInsensitiveCompare(cleanWrong) != .orderedSame })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(kind == .name ? "Name as written" : "Word or phrase as written", text: $wrong)
                        .autocorrectionDisabled().textInputAutocapitalization(kind == .name ? .words : .never)
                    TextField(kind == .name ? "Correct name and spelling" : "Correct spelling", text: $right)
                        .autocorrectionDisabled().textInputAutocapitalization(kind == .name ? .words : .never)
                        .font(.body.weight(.semibold))
                } header: {
                    Text(kind == .name ? "Change the name" : "Change the word")
                }
                if !suggestions.isEmpty {
                    Section("Did you mean") {
                        ForEach(suggestions) { person in
                            Button { right = person.name } label: {
                                HStack {
                                    Image(systemName: right == person.name ? "checkmark.circle.fill" : "person.circle")
                                    Text(person.name).foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(person.mentions) mentions").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    if entryID != nil {
                        Picker("Apply to", selection: $everywhere) {
                            Text("Just this note").tag(false)
                            Text("Everywhere").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    Toggle("Fix automatically in new notes", isOn: $remember)
                } footer: {
                    if let preview {
                        Text(preview.occurrences == 0 && kind == .name
                             ? "No text matches; the person will be renamed or merged."
                             : "Changes \(preview.occurrences) \(preview.occurrences == 1 ? "place" : "places") in \(preview.entries) \(preview.entries == 1 ? "note" : "notes"). You can undo this in More → Corrections.")
                    }
                }
            }
            .navigationTitle(kind == .name ? "Fix name" : "Fix word")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        library.applyCorrection(kind: kind, wrong: cleanWrong, right: cleanRight, scope: scope, remember: remember)
                        dismiss()
                    }
                    .disabled(cleanWrong.isEmpty || cleanRight.isEmpty || cleanWrong == cleanRight)
                }
            }
            .onAppear {
                everywhere = entryID == nil
                people = (try? library.journal?.people()) ?? []
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The person's own plan for hard moments, kept in the journal database.
struct SafetyPlanView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var plan = SafetyPlan()
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                Text("Write this when you're feeling steady. Euno shows it whenever self-harm comes up in a note or question.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            field("Warning signs", "Thoughts, moods or situations that tell me a crisis may be coming", \.warningSigns)
            field("Things I can do on my own", "Walk, music, shower, breathing…", \.copingSteps)
            field("People I can reach out to", "Names and numbers", \.peopleToContact)
            field("Professionals", "Therapist, doctor, crisis line", \.professionals)
            field("Making my space safer", "Places and steps that keep me safe", \.safePlaces)
            Section("Crisis line") { TextField("Crisis line", text: $plan.crisisLine) }
            Section { SupportCard(compact: true) }
        }
        .navigationTitle("Safety plan")
        .toolbar {
            Button(saved ? "Saved" : "Save") {
                try? library.journal?.saveSafetyPlan(plan)
                saved = true
            }
        }
        .onAppear { plan = (try? library.journal?.safetyPlan()) ?? SafetyPlan() }
        .onChange(of: plan) { _, _ in saved = false }
    }

    private func field(_ title: String, _ prompt: String, _ keyPath: WritableKeyPath<SafetyPlan, String>) -> some View {
        Section(title) {
            TextField(prompt, text: Binding(get: { plan[keyPath: keyPath] }, set: { plan[keyPath: keyPath] = $0 }), axis: .vertical)
                .lineLimit(2...6)
        }
    }
}
