import SwiftUI

struct MoreView: View {
    @EnvironmentObject private var library: LibraryStore
    @AppStorage(ReminderSettings.enabledKey) private var reminder = false
    @AppStorage(ReminderSettings.hourKey) private var hour = 20
    @AppStorage(ReminderSettings.minuteKey) private var minute = 30
    @State private var exportURL: URL?
    @State private var confirmDelete = false
    @State private var deleteModel = false
    @State private var showSettings = false
    @State private var showAbout = false
    @State private var counts = (people: 0, open: 0, corrections: 0)

    private var reminderTime: Binding<Date> {
        Binding(get: { Calendar.current.date(from: DateComponents(hour: hour, minute: minute)) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); hour = c.hour ?? 20; minute = c.minute ?? 30 })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { PeopleView() } label: { row("People", "person.2.fill", .blue, counts.people) }
                    NavigationLink { CommitmentsView() } label: { row("Commitments", "checklist", .green, counts.open) }
                    NavigationLink { CorrectionsView() } label: { row("Corrections", "character.cursor.ibeam", .purple, counts.corrections) }
                    NavigationLink { SafetyPlanView() } label: { row("Safety plan", "heart.text.square.fill", .pink, nil) }
                }
                Section {
                    Toggle(isOn: $reminder) { row("Daily check-in reminder", "bell.fill", .orange, nil) }
                    if reminder { DatePicker("Time", selection: reminderTime, displayedComponents: .hourAndMinute) }
                } footer: {
                    Text("A local notification. Nothing is sent to a server.")
                }
                Section {
                    Button { showSettings = true } label: { row("Transcription and AI", "gearshape.fill", .gray, nil) }
                    Button { showAbout = true } label: { row("About and privacy", "lock.shield.fill", .teal, nil) }
                }
                .tint(.primary)
                Section {
                    if let exportURL {
                        ShareLink(item: exportURL) { row("Share export file", "square.and.arrow.up", .blue, nil) }
                    } else {
                        Button { exportURL = try? library.exportJournal() } label: { row("Export my journal (JSON)", "square.and.arrow.down", .blue, nil) }
                            .tint(.primary)
                    }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete everything", systemImage: "trash")
                    }
                } header: {
                    Text("Your data")
                } footer: {
                    Text("Everything lives in Euno on this phone. Delete everything removes recordings, transcripts, reports, your journal, check-ins, corrections, saved keys and reminders. It cannot be undone.")
                }
                Section {
                    Text("Euno helps you notice patterns in your own words. It is not therapy or medical care, and it can't respond to emergencies. If you're struggling, please reach out to someone you trust or a professional; in Canada and the US you can call or text 988.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("More")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showAbout) { HelpView() }
            .task(id: library.journalRevision) { reloadCounts() }
            .onChange(of: reminder) { _, on in schedule(on) }
            .onChange(of: hour) { _, _ in schedule(reminder) }
            .onChange(of: minute) { _, _ in schedule(reminder) }
            .confirmationDialog("Delete everything in Euno?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) { library.deleteEverything(includingModel: false); exportURL = nil }
                Button("Delete everything and the Whisper model", role: .destructive) { library.deleteEverything(includingModel: true); exportURL = nil }
            } message: {
                Text("Recordings, transcripts, your journal, check-ins and corrections will be permanently removed from this phone.")
            }
        }
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, _ count: Int?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color))
            Text(title).foregroundStyle(.primary)
            Spacer()
            if let count, count > 0 { Text("\(count)").foregroundStyle(.secondary) }
        }
    }

    private func schedule(_ on: Bool) {
        Task {
            if on {
                if !(await ReminderSettings.schedule(hour: hour, minute: minute)) {
                    reminder = false
                    library.message = "Allow notifications for Euno in Settings to get reminders."
                }
            } else {
                ReminderSettings.cancel()
            }
        }
    }

    private func reloadCounts() {
        guard let journal = library.journal else { return }
        counts = ((try? journal.people().count) ?? 0, (try? journal.commitments(status: .open).count) ?? 0,
                  (try? journal.corrections().count) ?? 0)
    }
}

// MARK: People

struct PeopleView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var people: [Person] = []
    @State private var correcting: Person?

    var body: some View {
        List {
            if people.isEmpty {
                ContentUnavailableView("No people yet", systemImage: "person.2",
                                       description: Text("Names you mention in notes appear here. Fix any that were misheard."))
            }
            ForEach(people) { person in
                NavigationLink { PersonView(person: person) } label: {
                    HStack {
                        Text(initials(person.name))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(Circle().fill(Color.accentColor.opacity(0.8)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.name).font(.body)
                            if let suggestion = NameMatcher.suggestion(for: person, among: people) {
                                Text("Maybe \(suggestion.name)?").font(.caption).foregroundStyle(.orange)
                            } else if let relationship = person.relationship {
                                Text(relationship.capitalized).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text("\(person.mentions)").foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Fix name") { correcting = person }.tint(.purple)
                }
            }
        }
        .navigationTitle("People")
        .sheet(item: $correcting) { person in
            CorrectionSheet(kind: .name, wrong: person.name,
                            right: NameMatcher.suggestion(for: person, among: people)?.name ?? "")
        }
        .task(id: library.journalRevision) { people = (try? library.journal?.people()) ?? [] }
    }

    private func initials(_ name: String) -> String {
        String(name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
    }
}

struct PersonView: View {
    @EnvironmentObject private var library: LibraryStore
    @State var person: Person
    @State private var relationship = ""
    @State private var aliases: [String] = []
    @State private var entries: [SearchHit] = []
    @State private var fixing = false

    var body: some View {
        List {
            Section {
                Button { fixing = true } label: { Label("Fix name or spelling", systemImage: "character.cursor.ibeam") }
                TextField("Relationship (friend, sister, manager…)", text: $relationship)
                    .onSubmit {
                        try? library.journal?.updatePerson(person.id, relationship: relationship.isEmpty ? nil : relationship.lowercased())
                        library.journalRevision += 1
                    }
            } footer: {
                if !aliases.isEmpty { Text("Also written as: \(aliases.joined(separator: ", ")). New notes use “\(person.name)”.") }
            }
            Section("\(entries.count) \(entries.count == 1 ? "note" : "notes")") {
                ForEach(entries) { hit in NavigationLink(value: hit.entry.id) { HitRow(hit: hit) } }
            }
        }
        .navigationTitle(person.name)
        .sheet(isPresented: $fixing) { CorrectionSheet(kind: .name, wrong: person.name) }
        .task(id: library.journalRevision) { reload() }
    }

    private func reload() {
        guard let journal = library.journal else { return }
        if let current = try? journal.people().first(where: { $0.id == person.id }) { person = current }
        relationship = person.relationship ?? ""
        aliases = (try? journal.aliases(of: person.id)) ?? []
        entries = (try? journal.search(SearchQuery(personIDs: [person.id]))) ?? []
    }
}

// MARK: Commitments

struct CommitmentsView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var status: Commitment.Status = .open
    @State private var items: [Commitment] = []

    var body: some View {
        List {
            Picker("Status", selection: $status) {
                Text("Open").tag(Commitment.Status.open)
                Text("Done").tag(Commitment.Status.done)
                Text("Let go").tag(Commitment.Status.dropped)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if items.isEmpty {
                Text(status == .open ? "Things you say you'll do (“I'm going to…”) appear here." : "Nothing here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 12) {
                    Button { set(item, status == .done ? .open : .done) } label: {
                        Image(systemName: status == .done ? "checkmark.circle.fill" : "circle").font(.title3)
                    }
                    .buttonStyle(.borderless)
                    NavigationLink(value: item.entryID) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.text)
                            HStack(spacing: 4) {
                                Text("Said \(DayKey.display(item.day, style: .dateTime.day().month(.abbreviated)))")
                                if let due = item.dueOn { Text("· due \(DayKey.display(due, style: .dateTime.day().month(.abbreviated)))") }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .swipeActions {
                    if status != .dropped { Button("Let go") { set(item, .dropped) }.tint(.gray) }
                    if status != .open { Button("Reopen") { set(item, .open) }.tint(.blue) }
                }
            }
        }
        .navigationTitle("Commitments")
        .task(id: "\(status.rawValue)-\(library.journalRevision)") { items = (try? library.journal?.commitments(status: status)) ?? [] }
    }

    private func set(_ item: Commitment, _ status: Commitment.Status) {
        try? library.journal?.setCommitment(item.id, status: status)
        library.journalRevision += 1
    }
}

// MARK: Corrections

struct CorrectionsView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var items: [CorrectionRecord] = []
    @State private var fixingWord = false

    var body: some View {
        List {
            Section {
                Button { fixingWord = true } label: { Label("Fix a word everywhere", systemImage: "text.badge.checkmark") }
            } footer: {
                Text("Corrections marked “auto” are applied to new transcripts as they come in.")
            }
            Section {
                if items.isEmpty { Text("No corrections yet.").foregroundStyle(.secondary) }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.wrong).strikethrough().foregroundStyle(.secondary)
                            Image(systemName: "arrow.right").imageScale(.small).foregroundStyle(.secondary)
                            Text(item.right).fontWeight(.semibold)
                            Spacer()
                            if item.remember { Text("auto").font(.caption2.weight(.semibold)).foregroundStyle(.purple) }
                        }
                        Text("\(item.kind == .name ? "Name" : "Word") · \(item.replacements) changed · \(item.scopeEntryID == nil ? "everywhere" : "one note") · \(item.createdAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Undo", role: .destructive) { library.undoCorrection(item.id) }
                        if item.remember {
                            Button("Stop auto") {
                                try? library.journal?.forgetCorrection(item.id)
                                library.journalRevision += 1
                            }.tint(.gray)
                        }
                    }
                }
            } header: {
                Text("History")
            } footer: {
                if !items.isEmpty { Text("Swipe to undo a correction or stop applying it to new notes.") }
            }
        }
        .navigationTitle("Corrections")
        .sheet(isPresented: $fixingWord) { CorrectionSheet(kind: .word) }
        .task(id: library.journalRevision) { items = (try? library.journal?.corrections()) ?? [] }
    }
}
