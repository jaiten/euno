import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @EnvironmentObject private var nav: Navigator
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
    @FocusState private var searching: Bool
    @State private var path = NavigationPath()
    @State private var pendingDelete: VoiceNote?
    @State private var showAIProblem = false
    @State private var openWeek: Period?
    @State private var showActivity = false
    @State private var showProgress = false

    private var filtered: [VoiceNote] { visibleNotes }
    private var visibleNotes: [VoiceNote] {
        // Search has its own results list, so Home's list only needs the feeling filter.
        library.notes.filter { moodFilter == nil || FeelingArea.of($0) == moodFilter }
            .sorted { $0.recordedAt > $1.recordedAt }
    }

    /// Notes on screen, for the date scrubber. Only the scrubber reads it, so scrolling doesn't redraw Home.
    @State private var onScreen = OnScreen()
    private var scrubbable: Bool { query.isEmpty && filtered.count >= 12 }

    // In pieces, each quick to compile: as one expression it took seconds, and older versions of Xcode give up.
    var body: some View {
        NavigationStack(path: $path) { upkeep(sheets(searching(list))) }
    }

    private var list: some View {
        // Sorted and grouped once per redraw; with hundreds of notes this used to happen several times over.
        let filtered = self.filtered
        let scrubbable = query.isEmpty && filtered.count >= 12
        return CardList(top: 0) {
            statusSection
            homeTop(filtered.count)
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                searchResults
            } else if filtered.isEmpty {
                // A blank moment while the library loads, not a flash of "nothing here yet".
                if library.loaded { emptyState.listRowBackground(Color.clear) }
                else { HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 40).listRowBackground(Color.clear) }
            } else {
                noteRows(filtered)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(Theme.Space.section - 14)
        .edgeFades(bottom: false)
        .overlay(alignment: .trailing) {
            if scrubbable {
                DateScrubber(notes: filtered, onScreen: onScreen)
                .padding(.top, 8).padding(.bottom, 16).padding(.trailing, 10)
            }
        }
        .scrollIndicators(scrubbable ? .hidden : .automatic)
        .animation(.default, value: library.notes.map(\.id))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Above the notes: the greeting and the weeks, or the feelings to filter by.
    @ViewBuilder private func homeTop(_ count: Int) -> some View {
        if query.isEmpty && filtering {
            Section {
                FeelingFilter(selection: $moodFilter, count: count)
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
    }

    private func noteRows(_ filtered: [VoiceNote]) -> some View {
        ForEach(LibraryGroup.make(filtered)) { group in
            Section {
                ForEach(group.notes) { note in
                    NavigationLink(value: note.id) { NoteRow(note: note) }
                        .background(ScrollViewFinder(onScreen: onScreen))
                        .onAppear { onScreen.ids.insert(note.id) }
                        .onDisappear { onScreen.ids.remove(note.id) }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { pendingDelete = note } label: { Label("Delete", systemImage: "trash").foregroundStyle(.white) }
                        }
                }
            } header: { SectionLabel(group.title) }
        }
    }

    private func searching(_ content: some View) -> some View {
        content
            .scrollDismissesKeyboard(.immediately)
            .safeAreaInset(edge: .top, spacing: 0) {
                // Out while you're using it, or when there's nothing to scroll.
                PutAwayBar(onScreen: onScreen, stays: searching || !query.isEmpty || filtering || (library.loaded && library.notes.isEmpty)) { searchBar }
            }
            .onChange(of: searching) { _, now in if now { onScreen.showSearch(true) } }
            .onChange(of: nav.tab) { _, tab in if tab != .notes { onScreen.showSearch(false) } }
            // The search bar is the top of this page. Pages opened from it have their own bar.
            .toolbar(.hidden, for: .navigationBar)
            .tabBar(.notes)
            .task(id: "\(query)|\(moodFilter?.rawValue ?? "")|\(library.notes.count)") { await find() }
    }

    private func find() async {
        recapping = false
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { hits = []; searchedFor = ""; return }
        // Always waits at least a moment, then reads the field afresh: when two letters land in one frame,
        // SwiftUI starts this for the first and never says there was a second.
        try? await Task.sleep(for: .milliseconds(searchedFor.isEmpty ? 50 : 180))
        guard !Task.isCancelled else { return }
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { hits = []; searchedFor = ""; return }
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

    private func sheets(_ content: some View) -> some View {
        content
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .navigationDestination(for: NoteRoute.self) { NoteDetailView(id: $0.id, match: $0.match) }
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
                PeriodDetailView(period: week) { question in nav.recordAfterClosing(question) }
            }
    }

    /// What Home keeps going while it's open, and what the tab bar asks of it.
    private func upkeep(_ content: some View) -> some View {
        content
            .modifier(HomeUpkeep())
            .sheet(isPresented: $showProgress) { ProgressDetailView() }
            .onChange(of: nav.closeAll) { bringingIn = false; openWeek = nil; showProgress = false; importer = false; showActivity = false }
            // Tapping Notes again: back from a note, then to the top, then into search, all from the bottom of the screen.
            .onChange(of: nav.again) {
                guard nav.tab == .notes else { return }
                if !path.isEmpty { path = NavigationPath() }
                else if onScreen.metrics.offset > onScreen.metrics.minOffset + 80 { onScreen.scrollToTop() }
                else {
                    onScreen.showSearch(true)
                    DispatchQueue.main.async { searching = true }
                }
            }
    }

    /// Search, with what you can do to the list at its right end. While you search, those make way for a clear button.
    private var searchBar: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).padding(.trailing, 8).accessibilityHidden(true)
            TextField("Search or ask", text: $query)
                .focused($searching).submitLabel(.search).autocorrectionDisabled()
                .frame(maxWidth: .infinity, minHeight: 44).accessibilityAddTraits(.isSearchField)
            if searching || !query.isEmpty {
                barButton("xmark.circle.fill", "Close search") { query = ""; searching = false }.foregroundStyle(.secondary)
            } else {
                barButtons
            }
        }
        .padding(.leading, 14).padding(.trailing, 4)
        .background(Theme.card, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { searching = true }
        .animation(.snappy(duration: 0.2), value: searching || !query.isEmpty)
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8) // In line with the cards
    }

    @ViewBuilder private var barButtons: some View {
        ActivityButton(showActivity: $showActivity, showProgress: $showProgress)
        if library.aiProblem != nil {
            barButton("exclamationmark.triangle.fill", "AI reflection didn't work") { showAIProblem = true }.foregroundStyle(Theme.warning)
        }
        barButton(filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease",
                  filtering ? "Close the feeling filter" : "Filter by feeling") {
            withAnimation(.snappy) { filtering.toggle(); if !filtering { moodFilter = nil } }
        }
        barButton("plus", "Bring in recordings") { bringingIn = true }.disabled(library.importing)
    }

    private func barButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 40, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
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
}

/// The search bar's place at the top, closed up until you scroll up. On its own, so opening it doesn't redraw Home.
private struct PutAwayBar<Bar: View>: View {
    let onScreen: OnScreen
    let stays: Bool
    @ViewBuilder let bar: Bar
    /// Nothing to discover by scrolling when you can't see it: with VoiceOver it's always there.
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken

    var body: some View {
        let out = stays || spoken || onScreen.searchShown
        bar
            .frame(height: out ? nil : 0, alignment: .bottom)
            .opacity(out ? 1 : 0)
            .allowsHitTesting(out).accessibilityHidden(!out)
            .frame(maxWidth: .infinity)
            .background {
                // Notes fade out just under the top instead of being cut off.
                VStack(spacing: 0) {
                    Theme.canvas
                    LinearGradient(colors: [Theme.canvas, Theme.canvas.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 14)
                }
                .padding(.bottom, -14).ignoresSafeArea(edges: .top).allowsHitTesting(false).accessibilityHidden(true)
            }
            .animation(.snappy(duration: 0.28), value: out)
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

/// What Home keeps going while it's open. Apart from the page itself, because these watch the work in progress: every step
/// of it would otherwise have the whole list of notes worked out again.
private struct HomeUpkeep: ViewModifier {
    @Environment(LibraryStore.self) private var library
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content
            .task(id: library.message) {
                // Notices clear themselves; nothing at the top of the list waits to be dismissed.
                guard library.message != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { withAnimation { library.message = nil } }
            }
            .task(id: "\(library.weekFingerprint)|\(library.processing)") {
                // In its own task: this re-runs whenever analysis starts or stops, and that must not cancel
                // work already under way (it used to, turning AI readings into simple ones). Each step guards
                // against running twice.
                await Task {
                    library.purge(); await library.refreshWeekOverview(); await library.deepenIfNeeded(); await library.nameNotesIfNeeded()
                    await library.addDetailsIfNeeded(); await library.fillWeekSummaries(); await library.findPatternsIfNeeded()
                }.value
            }
            // On its own, not behind the AI's backlog: tidying up and shrinking recordings needs no AI.
            .task(id: "\(library.shrinkable)|\(library.reflecting.count)") { await Task { await library.compactAudioIfNeeded() }.value }
            // Last in line: only while the app is open with nothing else going on.
            .task(id: "\(library.untimed > 0)|\(library.processing)|\(library.importing)|\(phase == .active)") {
                guard phase == .active, library.untimed > 0, !library.processing, Retiming.available else { return }
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                await Task { await library.retimeNotes() }.value
            }
    }
}

/// The spinner in the search bar while something is going on, or the sign that notes are waiting.
private struct ActivityButton: View {
    @Environment(LibraryStore.self) private var library
    @Binding var showActivity: Bool
    @Binding var showProgress: Bool
    private var queued: Int { library.notes.filter { $0.status == .queued }.count }
    private var busy: Bool { library.importing || library.processing || library.overviewLoading || !library.reflecting.isEmpty || !library.detailing.isEmpty }
    var body: some View {
        if busy || queued > 0 {
            Button { showActivity = true } label: {
                Group {
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: "waveform.badge.magnifyingglass") }
                }
                .frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(busy ? "Working: show what's in progress" : "\(queued) waiting to be analyzed")
            .popover(isPresented: $showActivity) {
                ActivityView { showActivity = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showProgress = true } }
                    .presentationCompactAdaptation(.popover)
            }
        }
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
    @Environment(LibraryStore.self) private var library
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
    @Environment(LibraryStore.self) private var library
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
    @Environment(LibraryStore.self) private var library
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
