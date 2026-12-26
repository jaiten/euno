import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var query = ""
    /// Search results, worked out once you pause typing rather than on every key and every redraw.
    @State private var hits: [NoteSearch.Hit] = []
    /// A question in the search field: the notes that answer it and Afterword AI's short recap.
    @State private var smart: SmartSearch.Result?
    @State private var recap: String?
    @State private var recapping = false
    @State private var searchedFor = ""
    @State private var moodFilter: FeelingArea?
    @State private var importer = false
    @State private var help = false
    @State private var showInsights = false
    @State private var showHistory = false
    @State private var recording = false
    @State private var recordingPrompt: String?
    @State private var showAI = false
    @State private var showPeople = false
    @State private var showSettings = false
    @State private var pendingDelete: VoiceNote?
    @State private var checkingIn = false
    @State private var editingCheckIn: CheckIn?
    @State private var showAIProblem = false
    @State private var openWeek: Period?
    @State private var showActivity = false
    @State private var showProgress = false
    @ObservedObject private var reminder = CheckInReminder.shared

    private var filtered: [VoiceNote] { visibleNotes }
    private var visibleNotes: [VoiceNote] {
        // Search has its own results list, so Home's list only needs the feeling filter.
        library.notes.filter { moodFilter == nil || FeelingArea.of($0) == moodFilter }
            .sorted { $0.recordedAt > $1.recordedAt }
    }
    private var queued: Int { library.notes.filter { $0.status == .queued }.count }
    private var busy: Bool { library.importing || library.processing || library.overviewLoading || !library.reflecting.isEmpty || !library.detailing.isEmpty }

    /// Notes on screen, for the date scrubber. Only the scrubber reads it, so scrolling doesn't redraw Home.
    @State private var onScreen = OnScreen()
    private var scrubbable: Bool { query.isEmpty && filtered.count >= 12 }

    var body: some View {
        // Sorted and grouped once per redraw; with hundreds of notes this used to happen several times over.
        let filtered = self.filtered
        let scrubbable = query.isEmpty && filtered.count >= 12
        NavigationStack {
            CardList {
                statusSection
                if query.isEmpty && moodFilter == nil {
                    Section { GreetingHeader(subtitle: headerLine) }
                    if !library.notes.isEmpty || !library.checkIns.isEmpty {
                        WeekCarousel { openWeek = $0 }
                    }
                    if library.loaded { checkInSection }
                }
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    searchResults
                } else if filtered.isEmpty {
                    // A blank moment while the library loads, not a flash of "nothing here yet".
                    if library.loaded { emptyState.listRowBackground(Color.clear) }
                    else { HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 40).listRowBackground(Color.clear) }
                } else {
                    ForEach(LibraryGroup.make(filtered)) { group in
                        Section {
                            ForEach(group.notes) { note in
                                NavigationLink(value: note.id) { NoteRow(note: note) }
                                    .background(ScrollViewFinder(onScreen: onScreen))
                                    .onAppear { onScreen.ids.insert(note.id) }
                                    .onDisappear { onScreen.ids.remove(note.id) }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) { pendingDelete = note } label: { Label("Delete", systemImage: "trash") }
                                    }
                            }
                        } header: { SectionLabel(group.title) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(Theme.Space.section - 8)
            .contentMargins(.top, 0, for: .scrollContent)
            .edgeFades()
            .overlay(alignment: .trailing) {
                if scrubbable {
                    DateScrubber(notes: filtered, onScreen: onScreen)
                    .padding(.top, 8).padding(.bottom, 64).padding(.trailing, 10)
                }
            }
            .scrollIndicators(scrubbable ? .hidden : .automatic)
            .animation(.default, value: library.notes.map(\.id))
            .navigationTitle(moodFilter.map { "\($0.plainName) notes" } ?? (query.isEmpty ? "" : "Afterword"))
            .navigationBarTitleDisplayMode(moodFilter == nil ? .inline : .large)
            .searchable(text: $query, prompt: "Search thoughts, topics, feelings")
            .task(id: "\(query)|\(moodFilter?.rawValue ?? "")|\(library.notes.count)") {
                let text = query.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { hits = []; searchedFor = ""; return }
                if !searchedFor.isEmpty { try? await Task.sleep(for: .milliseconds(180)) }
                guard !Task.isCancelled else { return }
                let pool = library.notes.filter { moodFilter == nil || FeelingArea.of($0) == moodFilter }
                if SmartSearch.isQuestion(text) {
                    let result = await Task.detached(priority: .userInitiated) { SmartSearch.find(text, in: pool) }.value
                    guard !Task.isCancelled else { return }
                    if smart?.notes.map(\.id) != result.notes.map(\.id) { recap = nil }
                    smart = result; hits = []; searchedFor = text
                    // The recap waits until you've stopped typing for a moment.
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled, !result.notes.isEmpty, recap == nil else { return }
                    recapping = true
                    let answer = await Pacer.$urgent.withValue(true) { await SmartSearch.recap(text, result: result) }
                    guard !Task.isCancelled else { return }
                    recap = answer; recapping = false
                } else {
                    let found = await Task.detached(priority: .userInitiated) { NoteSearch.search(text, in: pool) }.value
                    guard !Task.isCancelled else { return }
                    smart = nil; recap = nil; hits = found; searchedFor = text
                }
            }
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .navigationDestination(for: NoteRoute.self) { NoteDetailView(id: $0.id, match: $0.match) }
            .toolbar { toolbar }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await library.importFiles(urls) }
                case .failure(let error): library.message = error.localizedDescription
                }
            }
            .confirmationDialog("Delete \(pendingDelete?.title ?? "this note")?", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Delete recording", role: .destructive) { if let note = pendingDelete { library.delete(note.id) } }
            } message: { Text("It moves to Recently deleted for 30 days, then it's gone for good.") }
            .modifier(AIProblemAlert(isPresented: $showAIProblem))
            .sheet(isPresented: $help) { HelpView() }
            .sheet(item: $openWeek) { week in
                PeriodDetailView(period: week) { question in answer(question) }
            }
            .task(id: library.message) {
                // Notices clear themselves; nothing at the top of the list waits to be dismissed.
                guard library.message != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { withAnimation { library.message = nil } }
            }
            .sheet(isPresented: $showInsights) { InsightsView() }
            .sheet(isPresented: $showHistory) { HistoryView { question in answer(question) } }
            .sheet(isPresented: $showAI) { AISettingsView() }
            .sheet(isPresented: $showPeople) { PeopleView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showProgress) { ProgressDetailView() }
            .fullScreenCover(isPresented: $recording, onDismiss: { recordingPrompt = nil }) { RecorderView(prompt: recordingPrompt) }
            .task(id: "\(library.weekFingerprint)|\(library.processing)") {
                // In its own task: this re-runs whenever analysis starts or stops, and that must not cancel
                // work already under way (it used to, turning AI readings into simple ones). Each step guards
                // against running twice.
                await Task {
                    library.purge(); await library.refreshWeekOverview(); await library.deepenIfNeeded(); await library.nameNotesIfNeeded()
                    await library.addDetailsIfNeeded(); await library.fillWeekSummaries()
                }.value
            }
            // On its own, not behind the AI's backlog: tidying up and shrinking recordings needs no AI.
            .task(id: "\(library.shrinkable)|\(library.reflecting.count)") { await Task { await library.compactAudioIfNeeded() }.value }
            .sheet(isPresented: $checkingIn) { CheckInView() }
            .sheet(item: $editingCheckIn) { CheckInView(editing: $0) }
            .onChange(of: reminder.recordRequested, initial: true) { _, requested in
                guard requested else { return }
                reminder.recordRequested = false
                // Close anything open so the recorder can appear on top.
                checkingIn = false; showHistory = false; showInsights = false; showAI = false; showPeople = false; showSettings = false; help = false
                recording = true
            }
            .onChange(of: reminder.openRequested, initial: true) { _, requested in
                guard requested else { return }
                reminder.openRequested = false
                // Opened from the reminder at launch: wait for the check-ins to load before deciding.
                Task { await library.untilLoaded(); if CheckIns.today(library.checkIns) == nil { checkingIn = true } }
            }
        }
    }

    /// Answer a question out loud, once the sheet it came from has finished closing.
    private func answer(_ question: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { recordingPrompt = question; recording = true }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button { checkingIn = true } label: { Label("Check in", systemImage: "checkmark.circle") }
                Button { showHistory = true } label: { Label("History", systemImage: "calendar") }
                Button { showPeople = true } label: { Label("People", systemImage: "person.2") }
                Button { showInsights = true } label: { Label("Patterns", systemImage: "chart.bar.xaxis") }
                Button { showAI = true } label: { Label("Memory", systemImage: "brain") }
                Divider()
                Button { showProgress = true } label: { Label("Analysis progress", systemImage: "chart.bar.doc.horizontal") }
                Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                Button { help = true } label: { Label("Help & privacy", systemImage: "questionmark.circle") }
            } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("More")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if busy || queued > 0 {
                Button { showActivity = true } label: {
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: "waveform.badge.magnifyingglass") }
                }
                .accessibilityLabel(busy ? "Working: show what's in progress" : "\(queued) waiting to be analyzed")
                .popover(isPresented: $showActivity) {
                    ActivityView { showActivity = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showProgress = true } }
                        .presentationCompactAdaptation(.popover)
                }
            }
            if library.aiProblem != nil {
                Button { showAIProblem = true } label: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                }
                .accessibilityLabel("AI reflection didn't work")
            }
            Menu {
                Picker("Feeling", selection: $moodFilter) {
                    Label("All notes", systemImage: "tray.full").tag(FeelingArea?.none)
                    ForEach([FeelingArea.highPleasant, .lowPleasant, .lowUnpleasant, .highUnpleasant]) { area in
                        Label { Text(area.plainName) } icon: { Image(uiImage: area.menuDot) }
                            .tag(FeelingArea?.some(area))
                    }
                }
            } label: {
                Image(systemName: moodFilter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
            }
            .accessibilityLabel("Filter by feeling")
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

    /// Search results with the matching words in context, best first.
    @ViewBuilder private var searchResults: some View {
        let byID = Dictionary(library.notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // While you type, the last results stay up rather than blinking to a spinner.
        if searchedFor != query.trimmingCharacters(in: .whitespaces) && smart == nil && hits.isEmpty {
            HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
        } else if let smart {
            smartResults(smart)
        } else if hits.isEmpty {
            ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(hits) { hit in
                    if let note = byID[hit.noteID] {
                        NavigationLink(value: NoteRoute(id: note.id, match: hit)) { SearchResultRow(note: note, hit: hit) }
                    }
                }
            } header: {
                SectionLabel("\(hits.count) \(hits.count == 1 ? "note" : "notes")")
            }
        }
    }

    /// A question's answer: what was found and how it felt, Afterword AI's recap, then the notes themselves.
    @ViewBuilder private func smartResults(_ result: SmartSearch.Result) -> some View {
        let count = result.notes.count
        let about = result.question.topics.map(\.[0]).joined(separator: " and ")
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text(count == 0 ? "No notes found" : "\(count) \(count == 1 ? "note" : "notes")"
                     + (about.isEmpty ? "" : " about \(about)")
                     + (result.question.rangeLabel.map { " from \($0)" } ?? ""))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink2)
                if !result.mix.isEmpty {
                    FeelingStrip(mix: result.mix).frame(height: 8)
                    FeelingWords(mix: result.mix, separator: "  ·  ", showPercent: true)
                        .font(.system(.headline, design: .serif, weight: .regular)).italic()
                }
                if let recap {
                    Text(recap).font(.system(.headline, design: .serif, weight: .regular))
                        .fixedSize(horizontal: false, vertical: true)
                } else if recapping {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking back…").foregroundStyle(.secondary) }
                } else if count == 0 {
                    Text(result.question.rangeLabel == nil && about.isEmpty
                         ? "Try naming a time or a topic, like \u{201C}how was I feeling about work in October\u{201D}."
                         : "Nothing you recorded matches that. Try a wider time or a different word.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        } header: { SectionLabel("Afterword AI", ai: true) }
        if count > 0 {
            Section {
                ForEach(result.notes.reversed()) { note in
                    NavigationLink(value: note.id) { NoteRow(note: note) }
                }
            } header: { SectionLabel("The notes") }
        }
    }

    @ViewBuilder private var statusSection: some View {
        if library.message != nil {
            Section {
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
        let today = CheckIns.today(library.checkIns)
        Section {
            CheckInCard(today: today, streak: CheckIns.streak(library.checkIns)) {
                if let today { editingCheckIn = today } else { checkingIn = true }
            }
            // The last of Home's top cards: while it's on screen, the date scrubber stays out of the way.
            .onAppear { onScreen.header = true }
            .onDisappear { onScreen.header = false }
        }
    }

    /// The main mood of the last seven days, used to tint the week card.

    private var headerLine: String {
        let calendar = Calendar.current
        let week = Calendar.weeks.dateInterval(of: .weekOfYear, for: Date())
        let thisWeek = library.notes.filter { week?.contains($0.recordedAt) == true }.count
        if library.notes.isEmpty { return "Say what's on your mind. Afterword listens." }
        if library.notes.contains(where: { calendar.isDateInToday($0.recordedAt) }) { return "\(thisWeek) \(thisWeek == 1 ? "note" : "notes") this week. Nice to hear from you." }
        return thisWeek == 0 ? "Nothing yet this week. How are things?" : "\(thisWeek) \(thisWeek == 1 ? "note" : "notes") this week. What's on your mind today?"
    }

    private var emptyState: some View {
        Group {
            if library.notes.isEmpty {
                ContentUnavailableView {
                    Label("No recordings yet", systemImage: "waveform")
                } description: {
                    Text("Record a thought, or share recordings from Voice Memos to Afterword.")
                } actions: {
                    Button("Import from Files") { importer = true }
                }
            } else if !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ContentUnavailableView("No \(moodFilter?.plainName.lowercased() ?? "") notes", systemImage: "waveform",
                                       description: Text("Notes that mostly felt \(moodFilter?.plainName.lowercased() ?? "this way") appear here."))
            }
        }
        .padding(.top, 40)
    }

    private var recordButton: some View {
        Button { recording = true } label: {
            Image(systemName: "mic.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.onFill)
        }
        .prominentGlass()
        .tint(Theme.accentFill)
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
        // Month names are formatted once per month, not once per note: Home redraws often.
        var monthTitles: [Int: String] = [:]
        let thisYear = calendar.component(.year, from: now)
        for note in notes.sorted(by: { $0.recordedAt > $1.recordedAt }) {
            let title: String
            if note.recordedAt >= today { title = "Today" }
            else if note.recordedAt >= yesterday { title = "Yesterday" }
            else if note.recordedAt >= weekAgo { title = "Previous 7 Days" }
            else {
                let parts = calendar.dateComponents([.year, .month], from: note.recordedAt)
                let key = (parts.year ?? 0) * 100 + (parts.month ?? 0)
                if let known = monthTitles[key] { title = known }
                else {
                    title = parts.year == thisYear ? note.recordedAt.formatted(.dateTime.month(.wide))
                                                   : note.recordedAt.formatted(.dateTime.month(.wide).year())
                    monthTitles[key] = title
                }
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
        if note.hasWords { return note.transcript }
        switch note.status {
        case .queued: return "Waiting to be analyzed"
        case .processing: return "Transcribing…"
        case .failed: return NoteRow.failedText
        case .ready: return note.isTooShortToHear ? "Too short to hear anything" : "No words in this one"
        }
    }
    static let failedText = "Couldn't make out this one. Tap for options."
    private var timeText: String {
        Calendar.current.isDateInToday(note.recordedAt) || Calendar.current.isDateInYesterday(note.recordedAt)
            ? note.recordedAt.formatted(date: .omitted, time: .shortened)
            : note.recordedAt.formatted(.dateTime.month(.abbreviated).day())
    }
    /// The feelings in their colours, then time and length: "tired · nervous · relieved  ·  1:15 AM  ·  0:16".
    private var meta: Text {
        let tail = Text("\(timeText) · \(note.duration.clock)").foregroundColor(Theme.ink3)
        if let mix = note.insight?.mix, !mix.isEmpty, note.mood == .unassigned || note.mood == .mixed {
            return FeelingWords.text(Array(mix.prefix(3))) + Text("  ·  ").foregroundColor(Theme.ink3) + tail
        }
        if note.mood != .unassigned, note.mood != .mixed {
            return Text(note.mood.label.lowercased()).foregroundColor(note.mood.textColor) + Text("  ·  ").foregroundColor(Theme.ink3) + tail
        }
        return tail
    }
    var body: some View {
        let mood = note.mood != .unassigned ? note.mood : (note.insight?.suggestedMood ?? .unassigned)
        HStack(alignment: .top, spacing: 14) {
            FeelingBar(mix: note.insight?.mix ?? [], fallback: mood == .unassigned || mood == .mixed ? Theme.line : mood.color)
                .padding(.vertical, 3)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if note.replyTo != nil {
                        Image(systemName: "arrow.turn.down.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                    }
                    NoteTitle(note: note).lineLimit(1).contentTransition(.opacity)
                }
                if note.status == .failed {
                    WarningLine(text: NoteRow.failedText)
                } else {
                    Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    meta.font(.footnote.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    AIStatusIcon(note: note).font(.caption)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// A note's title in the row serif. Automatic names ("New Recording 12") show as they are, so recordings
/// stay tellable apart, until the AI gives them a real heading.
struct NoteTitle: View {
    let note: VoiceNote
    var font: Font = Theme.Fonts.rowTitle
    var body: some View {
        Text(note.title).font(font)
    }
}

/// Something went wrong, in the warning colour on its own soft strip, so it never looks like a highlight.
struct WarningLine: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.circle.fill")
            .font(.subheadline)
            .foregroundStyle(Theme.warning)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.warningFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

extension Mood {
    /// The readable shade of the mood's family, for words.
    var textColor: Color {
        switch self {
        case .unassigned, .mixed: Theme.ink2
        case .happy, .excited: Theme.Palette.goldText
        case .calm: Theme.Palette.sageText
        case .sad: Theme.Palette.duskText
        case .anxious, .frustrated: Theme.Palette.brickText
        }
    }
}

/// Explains why the AI couldn't reflect, behind the small warning icon in the toolbar.
struct AIProblemAlert: ViewModifier {
    @EnvironmentObject private var library: LibraryStore
    @Binding var isPresented: Bool
    func body(content: Content) -> some View {
        content.alert("AI reflection didn’t work", isPresented: $isPresented) {
            if library.deepReflectionAvailable {
                Button("Try again") { library.aiProblem = nil; Task { await library.deepenReflections() } }
            }
            Button("OK", role: .cancel) { library.aiProblem = nil }
        } message: { Text(library.aiProblem ?? "") }
    }
}

/// Whether the AI has reflected on a note: lit sparkles when it has, an orange warning when it tried and
/// failed, and faint sparkles when the note only has a simple word-choice suggestion so far.
struct AIStatusIcon: View {
    @EnvironmentObject private var library: LibraryStore
    let note: VoiceNote
    var body: some View {
        if note.status == .processing || library.reflecting.contains(note.id) {
            ProgressView().controlSize(.mini).accessibilityLabel("Working on this note")
        } else if let insight = note.insight {
            if insight.isDeep {
                Image(systemName: "sparkles").foregroundStyle(Theme.ember)
                    .accessibilityLabel("Reflected on by Afterword AI")
            } else if insight.fallbackReason != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    .accessibilityLabel("AI reflection didn't work")
            } else {
                Image(systemName: "sparkles").foregroundStyle(Theme.line)
                    .accessibilityLabel("Not yet reflected on by Afterword AI")
            }
        } else if note.status == .ready, note.hasWords {
            Image(systemName: "sparkles").foregroundStyle(Theme.line)
                .accessibilityLabel("Not yet reflected on by Afterword AI")
        }
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    HelpRow("mic.fill", Theme.accent, "Record", "Tap the record button. It starts listening right away.")
                    HelpRow("square.and.arrow.down", Theme.accent, "Import from Voice Memos",
                            "Share recordings to Afterword. Names, dates and transcripts come along.")
                    HelpRow("checkmark.circle", Theme.accent, "Check in", "A 30-second mood and energy check. Reminders are in History.")
                } header: { SectionLabel("Getting started") }
                Section {
                    HelpRow("sparkles", Theme.ember, "Reflected on", "Afterword AI has read this note.")
                    HelpRow("sparkles", Theme.ink3, "Not yet", "Only a simple word-based guess so far.")
                    HelpRow("progress", Theme.ink3, "Working", "Being transcribed or reflected on now.")
                    HelpRow("exclamationmark.triangle.fill", Theme.warning, "Couldn't reach Afterword AI", "Tap the warning to try again.")
                } header: { SectionLabel("Icons on your notes") }
                Section {
                    HelpRow("text.bubble", Theme.accent, "Reads your words", "It names feelings and asks a question.")
                    HelpRow("waveform", Theme.accent, "Hears your pace and pitch",
                            "Measured on your iPhone and compared with your usual. Only ever a faint hint.")
                    HelpRow("brain", Theme.accent, "Remembers what matters",
                            "People, routines, what helps. Edit or turn off in Memory.")
                } header: { SectionLabel("How Afterword AI works") }
                Section {
                    HelpRow("lock", Theme.accent, "Audio stays on your iPhone", "Transcription happens on it. Once a note is analysed, Afterword keeps a smaller voice-quality copy to save space. Recordings leave your phone only if you turn on Let Afterword AI hear my voice in Memory.")
                    HelpRow("icloud.slash", Theme.accent, "Only text goes to Afterword AI",
                            "On iPhones without Apple Intelligence, transcripts go to Afterword AI. No ads, no tracking.")
                } header: { SectionLabel("Privacy") }
                Section {
                    Text(Companion.disclaimer).font(.footnote).foregroundStyle(.secondary)
                    Link(destination: URL(string: "tel:988")!) { Label("Struggling? Call or text 988", systemImage: "heart") }
                }
                Section {
                    LabeledContent("Version", value: Self.version)
                }
            }
            .edgeFades(top: false)
            .navigationTitle("Help & privacy")
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
    }
}

/// One short line of help: an icon, a title and a sentence.
private struct HelpRow: View {
    let symbol: String, color: Color, title: String, detail: String
    init(_ symbol: String, _ color: Color, _ title: String, _ detail: String) {
        self.symbol = symbol; self.color = color; self.title = title; self.detail = detail
    }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if symbol == "progress" { ProgressView().controlSize(.small) }
                else { Image(systemName: symbol).foregroundStyle(color) }
            }
            .frame(width: 26).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}


/// What Afterword is doing right now, behind the spinner in the top bar.
struct ActivityView: View {
    @EnvironmentObject private var library: LibraryStore
    var onMore: () -> Void = {}
    private var queued: Int { library.notes.filter { $0.status == .queued }.count }
    private func title(_ id: UUID) -> String { library.notes.first { $0.id == id }?.title ?? "A note" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow("In progress")
            if library.importing || library.processing {
                row(library.progress.isEmpty ? "Getting ready…" : library.progress, symbol: library.importing ? "square.and.arrow.down" : "waveform")
            }
            // While the queue runs, its own line above already names the note being reflected on.
            if !library.processing {
                ForEach(Array(library.reflecting), id: \.self) { id in row("Reflecting on \(title(id))", symbol: "sparkles") }
            }
            ForEach(Array(library.detailing), id: \.self) { id in row("Writing details for \(title(id))", symbol: "text.alignleft") }
            if library.overviewLoading { row("Looking back over your week", symbol: "calendar") }
            if queued > 0 {
                row("\(queued) \(queued == 1 ? "note" : "notes") waiting to be analyzed", symbol: "tray", spinning: false)
            }
            if !(library.importing || library.processing || library.overviewLoading || !library.reflecting.isEmpty || !library.detailing.isEmpty || queued > 0) {
                Text("All caught up.").foregroundStyle(.secondary)
            }
            HStack {
                if library.processing {
                    Button(library.paused ? "Pausing…" : "Pause") { library.paused = true; library.pausedByYou = true }.disabled(library.paused)
                } else if queued > 0, !library.importing {
                    Button("Analyze now") { library.pausedByYou = false; Task { await library.processQueue() } }.fontWeight(.semibold)
                }
                Spacer()
                Button { onMore() } label: { Label("More info", systemImage: "info.circle") }
            }
            .font(.subheadline)
        }
        .padding(18)
        .frame(width: 300, alignment: .leading)
        .afterwordStyle()
    }

    private func row(_ text: String, symbol: String, spinning: Bool = true) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Theme.ink3).frame(width: 18)
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if spinning { ProgressView().controlSize(.mini) }
        }
    }
}
