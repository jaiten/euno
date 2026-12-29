import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    var openChat: () -> Void = {}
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
    /// The feeling chips, opened by the filter button.
    @State private var filtering = false
    @State private var bringingIn = false
    @State private var recapOpen = false
    @State private var showInsights = false
    @State private var showHistory = false
    @State private var recording = false
    @State private var recordingPrompt: String?
    @State private var showAI = false
    @State private var showPeople = false
    @State private var showSettings = false
    @State private var pendingDelete: VoiceNote?
    @State private var checkingIn = false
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
            CardList(top: 0) {
                statusSection
                if query.isEmpty && filtering {
                    Section {
                        FeelingFilter(selection: $moodFilter, count: filtered.count)
                            .onAppear { onScreen.header = true }
                            .onDisappear { onScreen.header = false }
                    }
                } else if query.isEmpty {
                    Section { GreetingHeader(subtitle: headerLine) }
                    if !library.notes.isEmpty || !library.checkIns.isEmpty {
                        WeekCarousel { openWeek = $0 }
                            // The last of Home's top cards: while it's on screen, the date scrubber stays out of the way.
                            .onAppear { onScreen.header = true }
                            .onDisappear { onScreen.header = false }
                    }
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
            .listSectionSpacing(Theme.Space.section - 14)
            .edgeFades()
            .overlay(alignment: .trailing) {
                if scrubbable {
                    DateScrubber(notes: filtered, onScreen: onScreen)
                    .padding(.top, 8).padding(.bottom, 64).padding(.trailing, 10)
                }
            }
            .scrollIndicators(scrubbable ? .hidden : .automatic)
            .animation(.default, value: library.notes.map(\.id))
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search or ask")
            .task(id: "\(query)|\(moodFilter?.rawValue ?? "")|\(library.notes.count)") {
                let text = query.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { hits = []; searchedFor = ""; return }
                if !searchedFor.isEmpty { try? await Task.sleep(for: .milliseconds(180)) }
                guard !Task.isCancelled else { return }
                let pool = library.notes.filter { moodFilter == nil || FeelingArea.of($0) == moodFilter }
                if SmartSearch.isQuestion(text) {
                    let result = await Task.detached(priority: .userInitiated) { SmartSearch.find(text, in: pool) }.value
                    guard !Task.isCancelled else { return }
                    if smart?.notes.map(\.id) != result.notes.map(\.id) { recap = nil; recapOpen = false }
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
            .sheet(isPresented: $bringingIn) {
                // The file picker waits for this sheet to close.
                ImportSheet { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { importer = true } }
            }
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
            .onChange(of: reminder.recordRequested, initial: true) { _, requested in
                guard requested else { return }
                reminder.recordRequested = false
                // Close anything open so the recorder can appear on top.
                checkingIn = false; showHistory = false; showInsights = false; showAI = false; showPeople = false; showSettings = false; bringingIn = false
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
                Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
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
            Button {
                withAnimation(.snappy) { filtering.toggle(); if !filtering { moodFilter = nil } }
            } label: {
                Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
            }
            .accessibilityLabel(filtering ? "Close the feeling filter" : "Filter by feeling")
            Button { bringingIn = true } label: { Image(systemName: "plus") }
                .disabled(library.importing).accessibilityLabel("Bring in recordings")
        }
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            // iOS 26: chat, search and Record share the bottom toolbar, like Notes and Mail.
            ToolbarItem(placement: .bottomBar) { chatButton }
            ToolbarSpacer(.fixed, placement: .bottomBar)
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarSpacer(.fixed, placement: .bottomBar)
        } else {
            ToolbarItem(placement: .bottomBar) { chatButton }
            ToolbarItem(placement: .bottomBar) { Spacer() }
        }
        #else
        ToolbarItem(placement: .bottomBar) { chatButton }
        ToolbarItem(placement: .bottomBar) { Spacer() }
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

    /// A question's answer: the question itself, a recap that keeps its size, then each note with the line it matched on.
    @ViewBuilder private func smartResults(_ result: SmartSearch.Result) -> some View {
        let count = result.notes.count
        Section {
            Text(SmartSearch.asked(searchedFor)).font(Font.system(.title2, design: .serif).italic()).uncutItalics()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 14).padding(.bottom, 14).padding(.leading, 2)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
        }
        Section {
            if count == 0 {
                Text(result.question.rangeLabel == nil && result.question.topics.isEmpty
                     ? "Try naming a time or a topic, like \u{201C}how was I feeling about work in October\u{201D}."
                     : "Nothing you recorded matches that. Try a wider time or a different word.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("From \(count) \(count == 1 ? "note" : "notes")", ai: true)
                    ZStack(alignment: .topLeading) {
                        // Holds four lines of space, so the page doesn't jump when the answer arrives.
                        Text("\n\n\n").font(Font.system(.headline, design: .serif, weight: .regular)).hidden()
                        if let recap {
                            Text(recap).font(Font.system(.headline, design: .serif, weight: .regular)).lineSpacing(3)
                                .lineLimit(recapOpen ? nil : 4)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if recapping {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking back…").foregroundStyle(.secondary) }
                        } else if !result.mix.isEmpty {
                            (Text("Mostly ") + FeelingWords.text(FeelingArea.leading(result.mix), separator: ", "))
                                .font(Font.system(.headline, design: .serif, weight: .regular))
                        }
                    }
                    if !result.mix.isEmpty { AreaStrip(shares: FeelingArea.shares(of: result.mix), height: 6) }
                    if let recap, recap.count > 130 {
                        Button(recapOpen ? "Show less" : "More") { withAnimation(.snappy) { recapOpen.toggle() } }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        if count > 0 {
            Section {
                ForEach(result.notes.reversed()) { note in
                    NavigationLink(value: note.id) { EvidenceRow(note: note, hit: SmartSearch.evidence(in: note, for: result.question)) }
                }
            } header: { SectionLabel("Where it comes from") }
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

    private var headerLine: String {
        let calendar = Calendar.current
        let week = Calendar.weeks.dateInterval(of: .weekOfYear, for: Date())
        let thisWeek = library.notes.filter { week?.contains($0.recordedAt) == true }.count
        if library.notes.isEmpty { return "Say what's on your mind. Afterword listens." }
        if library.notes.contains(where: { calendar.isDateInToday($0.recordedAt) }) { return "\(thisWeek) \(thisWeek == 1 ? "note" : "notes") this week" }
        return "What's on your mind?"
    }

    private var emptyState: some View {
        Group {
            if library.notes.isEmpty {
                ContentUnavailableView {
                    Label("No recordings yet", systemImage: "waveform")
                } description: {
                    Text("Record a thought, or share recordings from Voice Memos to Afterword.")
                } actions: {
                    Button("Bring in recordings") { bringingIn = true }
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

    private var chatButton: some View {
        Button(action: openChat) { Image(systemName: "bubble.left") }
            .accessibilityLabel("Chat with Afterword")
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
    @Environment(\.dynamicTypeSize) private var size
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
    static let failedText = "Couldn't make out this one"
    private var timeText: String {
        Calendar.current.isDateInToday(note.recordedAt) || Calendar.current.isDateInYesterday(note.recordedAt)
            ? note.recordedAt.formatted(date: .omitted, time: .shortened)
            : note.recordedAt.formatted(.dateTime.month(.abbreviated).day())
    }
    /// The feelings in their colours: "tired · nervous · relieved". Nil when there are none to show.
    private var feelings: Text? {
        if let mix = note.insight?.mix, !mix.isEmpty, note.mood == .unassigned || note.mood == .mixed {
            return FeelingWords.text(Array(mix.prefix(3)))
        }
        guard note.mood != .unassigned, note.mood != .mixed else { return nil }
        return Text(note.mood.label.lowercased()).foregroundColor(note.mood.textColor)
    }
    private var when: some View {
        Text("\(timeText) · \(note.duration.clock)").monospacedDigit().foregroundStyle(Theme.ink2)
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
                    NoteTitle(note: note).oneLine().contentTransition(.opacity)
                }
                if note.status == .failed {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.warning)
                        Text(NoteRow.failedText).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                } else {
                    Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(size.isAccessibilitySize ? 4 : 2)
                }
                // Feelings on the left, when and how long on the right, so titles keep the whole first line.
                if size.isAccessibilitySize, let feelings { feelings.font(.footnote.weight(.medium)).oneLine() }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !size.isAccessibilitySize, let feelings {
                        feelings.font(.footnote.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    when.font(.footnote).lineLimit(1).fixedSize()
                    if feelings == nil || size.isAccessibilitySize { Spacer(minLength: 0) }
                    AIStatusIcon(note: note).font(.caption)
                }
            }
        }
        .padding(.vertical, 4)
        // Every divider starts under the title, whatever the row above it holds.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 20 }
        .accessibilityElement(children: .combine)
    }
}

/// A note's title in a list. Automatic names ("New Recording 12") show as they are, so recordings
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
        HStack(alignment: .firstTextBaseline, spacing: 6) { Image(systemName: "exclamationmark.circle.fill"); Text(text) }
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
                Image(systemName: "sparkles").foregroundStyle(Theme.ink3)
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
