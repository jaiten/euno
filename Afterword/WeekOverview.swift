import Foundation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Afterword's look back over the last 7 days, shown at the top of the home screen.
struct WeekOverview: Codable, Equatable {
    /// The card's space: about four lines of the serif text.
    static let maxLength = 150

    /// Keeps the overview to the card's space. Models overrun word limits, so cut at the last sentence,
    /// clause or word that fits, rather than letting the card grow or show an ellipsis.
    static func fit(_ text: String, limit: Int = maxLength) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return t }
        let head = String(t.prefix(limit))
        if let end = head.lastIndex(where: { ".!?".contains($0) }), head.distance(from: head.startIndex, to: end) > limit / 2 {
            return String(head[...end])
        }
        for mark in [";", "—", ",", " but ", " and "] {
            if let range = head.range(of: mark, options: .backwards), head.distance(from: head.startIndex, to: range.lowerBound) > limit / 2 {
                return String(head[..<range.lowerBound]).trimmingCharacters(in: .whitespaces) + "."
            }
        }
        let words = head.split(separator: " ").dropLast()
        return words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters) + "."
    }

    /// How the week seems to have felt, a few sentences to "you".
    var feeling: String
    /// Things that seemed to help.
    var helped: [String]
    /// What kept coming up or weighed on them.
    var weighing: [String]
    /// Open questions to reflect on (each can start a voice note).
    var questions: [String]
    /// A fuller look at the week for the details page: a short paragraph or two.
    var story: String? = nil
    var generatedAt = Date()
    /// Which notes and check-ins it was written from, so it is rewritten only when they change.
    var fingerprint: String = ""
    var model: String? = nil

    /// How long an overview stays fresh when nothing new has been added.
    static let freshFor: TimeInterval = 12 * 3_600

    /// Notes with a transcript and check-ins from the 7 days before `now`.
    static func window(notes: [VoiceNote], checkIns: [CheckIn], now: Date = Date()) -> (notes: [VoiceNote], checkIns: [CheckIn]) {
        let start = now.addingTimeInterval(-7 * 86_400)
        return (notes.filter { $0.recordedAt >= start && $0.recordedAt <= now && $0.hasWords }
                    .sorted { $0.recordedAt < $1.recordedAt },
                checkIns.filter { $0.date >= start && $0.date <= now }.sorted { $0.date < $1.date })
    }

    /// Changes whenever a note or check-in in the window is added, edited, re-reflected or removed.
    static func fingerprint(notes: [VoiceNote], checkIns: [CheckIn]) -> String {
        let parts = notes.map { "\($0.id)|\($0.mood.rawValue)|\($0.transcriptLength)|\($0.insight?.generatedAt.timeIntervalSince1970 ?? 0)" }
            + checkIns.map { "\($0.id)|\($0.mood.rawValue)|\($0.ratings.count)|\($0.note.count)" }
        // FNV-1a: the same in every launch. Swift's hashValue isn't, which rewrote every week's summary each time the app opened.
        let hash = parts.joined(separator: ";").utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return "v4-" + String(hash, radix: 36) + "-\(parts.count)"
    }

    /// Whether `existing` should be rewritten for the current window.
    static func needsRefresh(_ existing: WeekOverview?, fingerprint: String, now: Date = Date()) -> Bool {
        guard let existing else { return true }
        return existing.fingerprint != fingerprint || now.timeIntervalSince(existing.generatedAt) > freshFor
    }

    // MARK: Writing it

    /// Asks Apple's on-device model, or the cloud model, for the overview. Nil if neither can.
    static func generate(notes: [VoiceNote], checkIns: [CheckIn], memories: [String], period: String = "the last 7 days",
                         cloud: CloudAI.Configuration?? = .none, session: URLSession = .shared, now: Date = Date()) async -> WeekOverview? {
        guard !notes.isEmpty || !checkIns.isEmpty else { return nil }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        let prompt = Self.prompt(notes: notes, checkIns: checkIns, memories: memories, brief: cloud == nil, now: now, period: period)
        let system = Self.system(period)
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true,
           let result = try? await LanguageModelSession(instructions: system).respond(to: prompt, generating: GeneratedWeek.self).content {
            return WeekOverview(feeling: WeekOverview.fit(result.feeling), helped: clean(result.helped), weighing: clean(result.weighing),
                                questions: clean(result.questions), story: tidyStory(result.story), model: "Apple Intelligence")
        }
        #endif
        guard let cloud,
              let reply = try? await CloudAI(configuration: cloud, session: session)
                .chat(system: system + "\n\n" + format, user: prompt, json: true, maxTokens: 2_500),
              let object = CloudAI.jsonObject(in: reply) else { return nil }
        return parse(object, model: cloud.displayName)
    }

    static func parse(_ object: [String: Any], model: String?) -> WeekOverview? {
        let feeling = (object["feeling"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !feeling.isEmpty else { return nil }
        func list(_ key: String) -> [String] { clean((object[key] as? [Any] ?? []).compactMap { $0 as? String }) }
        return WeekOverview(feeling: WeekOverview.fit(feeling), helped: list("helped"), weighing: list("weighing"), questions: list("questions"),
                            story: tidyStory(object["story"] as? String), model: model)
    }

    private static func tidyStory(_ text: String?) -> String? {
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    private static func clean(_ items: [String]) -> [String] {
        Array(items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*"))) }
            .filter { !$0.isEmpty }.prefix(4))
    }

    static func prompt(notes: [VoiceNote], checkIns: [CheckIn], memories: [String], brief: Bool, now: Date,
                       period: String = "the last 7 days") -> String {
        var text = CompanionContext(memories: Array(memories.suffix(brief ? 20 : 50))).prompt
        let long = notes.count > 0 && (notes.last!.recordedAt.timeIntervalSince(notes.first!.recordedAt) > 8 * 86_400)
        if !notes.isEmpty {
            text += "My voice notes from \(period), oldest first:\n"
            text += notes.suffix(brief ? 10 : 40).map { note in
                let day = note.recordedAt.formatted(long ? .dateTime.month(.abbreviated).day().weekday(.abbreviated) : .dateTime.weekday(.wide).hour())
                let mood = note.mood != .unassigned ? note.mood.rawValue
                    : (note.insight?.suggestedMood?.rawValue).map { "maybe \($0)" } ?? "no mood"
                let feelings = note.insight?.feelings.isEmpty == false ? " (feelings: \(note.insight!.feelings.joined(separator: ", ")))" : ""
                let gist = note.insight?.isDeep == true ? note.insight!.summary : String(note.transcript.prefix(brief ? 300 : long ? 600 : 1_200))
                return "- \(day), \(mood)\(feelings): \(gist)"
            }.joined(separator: "\n") + "\n\n"
        }
        if !checkIns.isEmpty {
            text += "My daily check-ins (ratings out of 5; for stress, higher is harder):\n"
            text += checkIns.suffix(long ? 31 : 14).map { "- " + $0.line(relativeTo: now) }.joined(separator: "\n") + "\n"
        }
        return text
    }

    private static func system(_ period: String) -> String { """
        You are Afterword, a warm, calm reflection companion inside a private voice journal. You are looking \
        back over the person's voice notes and daily check-ins from \(period) to give them a short overview. \
        Name what was going on as well as how it felt. \
        You are not a therapist: never diagnose or give medical advice, and never claim certainty about their \
        feelings. Stay close to what they actually said; don't invent events or feelings. Speak to them as "you", \
        in plain, kind, everyday words. Be brief.
        """ }

    private static let format = """
        Reply with only a JSON object using exactly these keys:
        {
          "feeling": "one sentence, at most 22 words, on what was going on and how it felt, starting with \\"You\\". Name the actual feelings; never say \\"mixed feelings\\"",
          "story": "a fuller look at the week in 3 to 6 sentences, to \\"you\\": what happened, how it changed over the days, what seemed to matter most, and any pattern worth noticing. Be specific and grounded in what they said",
          "helped": ["up to 4 things that seemed to help, most important first, 1 to 3 words each, e.g. \\"Evening walks\\""],
          "weighing": ["up to 4 things that weighed on them, most important first, 1 to 3 words each"],
          "questions": ["2 or 3 short, open, kind questions (under 12 words each) grounded in what they said"]
        }
        Leave a list empty rather than guessing.
        """
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
struct GeneratedWeek {
    @Guide(description: "One sentence, at most 22 words, on what was going on and how it felt, starting with \"You\". Name the actual feelings; never say \"mixed feelings\".")
    var feeling: String
    @Guide(description: "A fuller look at the week in three to six sentences, to \"you\": what happened, how it changed over the days, what mattered most, any pattern worth noticing.")
    var story: String
    @Guide(description: "Up to four things that seemed to help, most important first, 1 to 3 words each, e.g. \"Evening walks\". Empty if none are clear.", .maximumCount(4))
    var helped: [String]
    @Guide(description: "Up to four things that weighed on them, most important first, 1 to 3 words each. Empty if none.", .maximumCount(4))
    var weighing: [String]
    @Guide(description: "Two or three short, open, kind questions, under 12 words each, grounded in what they said.", .maximumCount(3))
    var questions: [String]
}
#endif

/// The top of Home: one card per week, swipe back through earlier weeks. Each card is the same
/// summary History shows for that week; tapping it opens the week in detail.
struct WeekCarousel: View {
    @EnvironmentObject private var library: LibraryStore
    var onOpen: (Period) -> Void
    @State private var selection: String = ""

    var body: some View {
        let weeks = library.recentWeeks
        Section {
            TabView(selection: Binding(get: { selection.isEmpty ? (weeks.last?.id ?? "") : selection }, set: { selection = $0 })) {
                ForEach(weeks) { week in
                    WeekCard(period: week) { onOpen(week) }
                        .frame(height: WeekCard.height)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .tag(week.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: weeks.count > 1 ? .always : .never))
            .indexViewStyle(.page(backgroundDisplayMode: .never))
            // Rebuilt when it goes from one week to several (as the library finishes loading), so the dots appear.
            .id(weeks.count > 1)
            // Room under the card for the page dots, so they sit clear of it.
            .frame(height: WeekCard.height + (weeks.count > 1 ? 40 : 0))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }
}

/// One week on Home: its dates, the story in a sentence, and the way into the details.
struct WeekCard: View {
    /// Every week's card is this tall, however much it says: four lines of the reflection fit.
    static let height: CGFloat = 220
    let period: Period
    var open: () -> Void
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let overview = library.periodOverviews[period.id]
        let loading = library.periodsLoading.contains(period.id)
        let found = library.entries(in: period)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(period.isCurrent ? "This week" : "Week of \(period.title)", ai: true)
                Spacer()
                if loading && overview == nil { ProgressView().controlSize(.small) }
            }
            if let overview {
                Text(WeekOverview.fit(overview.feeling))
                    .font(Theme.Fonts.reflection)
                    .lineLimit(4)
                    .minimumScaleFactor(0.8)
            } else if loading {
                Text("Looking back over this week…").font(Theme.Fonts.reflection).foregroundStyle(.secondary)
            } else if found.notes.isEmpty && found.checkIns.isEmpty {
                Text("Nothing yet this week. Record a thought or check in.").font(Theme.Fonts.reflection).foregroundStyle(.secondary)
            } else {
                Text("Afterword AI will look back once this week's notes are analysed.").font(.body).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if overview != nil {
                HStack(spacing: 4) {
                    Text(period.isCurrent ? "Your week in detail" : "That week in detail").font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .foregroundStyle(Theme.accent)
            }
        }
        // The card keeps one size, so its text stops growing where four lines would no longer fit.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
            shape.fill(LinearGradient(colors: [Theme.heroTop, Theme.heroBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shape.strokeBorder(Theme.heroEdge, lineWidth: 1))
        }
        .padding(.horizontal, 1)
        .contentShape(Rectangle())
        .onTapGesture { if overview != nil { open() } }
        .accessibilityAddTraits(overview != nil ? .isButton : [])
        .task(id: "\(period.id)|\(library.periodsLoading.isEmpty)") { await library.refreshOverview(for: period) }
    }
}

/// A week or month in full: how it felt, Afterword AI's longer read, what helped or weighed,
/// questions to answer out loud, and everything recorded, day by day.
struct PeriodDetailView: View {
    let period: Period
    var onQuestion: (String) -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing: CheckIn?
    var embedded = false

    var body: some View {
        if embedded { content } else { NavigationStack { content.navigationDestination(for: UUID.self) { NoteDetailView(id: $0) } } }
    }

    private var content: some View {
        let found = library.entries(in: period)
        let mix = library.feelingMix(in: period)
        let overview = library.periodOverviews[period.id]
        let loading = library.periodsLoading.contains(period.id)
        let calendar = Calendar.current
        let days = Set(found.notes.map { calendar.startOfDay(for: $0.recordedAt) } + found.checkIns.map { calendar.startOfDay(for: $0.date) })
        return CardList {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(period.isCurrent ? (period.scope == .week ? "This week" : "This month") : (period.scope == .week ? "Week" : "Month"))
                    Text(period.title).font(Theme.Fonts.display)
                    Text(PeriodDetailView.counts(found)).font(.subheadline).foregroundStyle(.secondary)
                    if !mix.isEmpty {
                        FeelingStrip(mix: mix).padding(.top, 6)
                        FeelingWords(mix: mix, showPercent: true).font(.subheadline.weight(.medium))
                    }
                }
                .padding(.top, 12).padding(.bottom, 8).padding(.horizontal, 6)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    if let overview {
                        Text(overview.feeling).font(Theme.Fonts.reflection).fixedSize(horizontal: false, vertical: true)
                        if let story = overview.story {
                            Text(story).font(.system(.headline, design: .serif, weight: .regular)).foregroundStyle(Theme.ink2)
                                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }
                        if !overview.helped.isEmpty { TopicGroup(title: "Helped", kind: .helped, items: overview.helped) }
                        if !overview.weighing.isEmpty { TopicGroup(title: "Weighed on you", kind: .weighed, items: overview.weighing) }
                    } else if loading {
                        HStack(spacing: 10) { ProgressView(); Text("Looking back…").foregroundStyle(.secondary) }
                    } else if found.notes.isEmpty && found.checkIns.isEmpty {
                        Text("Nothing recorded then.").foregroundStyle(.secondary)
                    } else {
                        Button("Look back over this \(period.scope.rawValue)") { Task { await library.refreshOverview(for: period, force: true) } }
                    }
                    if overview != nil {
                        HStack {
                            Text("Written by Afterword AI.").font(.footnote).foregroundStyle(.secondary)
                            Spacer()
                            Button { Task { await library.refreshOverview(for: period, force: true) } } label: {
                                Label("Rewrite", systemImage: "arrow.clockwise").font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.borderless).tint(Theme.accent)
                            .disabled(loading)
                        }
                    }
                }
                .padding(.vertical, 8)
            } header: { SectionLabel("Afterword AI", ai: true) }
            if let questions = overview?.questions, !questions.isEmpty {
                Section {
                    ForEach(questions, id: \.self) { question in
                        Button { dismiss(); onQuestion(question) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(question).font(Theme.Fonts.question).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Image(systemName: "mic").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Starts a voice note answering this question")
                    }
                } header: { SectionLabel("Questions to sit with") } footer: {
                    Text("Tap one to answer it out loud.").foregroundStyle(.secondary)
                }
            }
            ForEach(days.sorted(by: >), id: \.self) { day in
                Section {
                    ForEach(found.checkIns.filter { calendar.isDate($0.date, inSameDayAs: day) }.reversed()) { checkIn in
                        Button { editing = checkIn } label: { CheckInSummary(checkIn: checkIn, showDate: false) }.buttonStyle(.plain)
                    }
                    ForEach(found.notes.filter { calendar.isDate($0.recordedAt, inSameDayAs: day) }.reversed()) { note in
                        NavigationLink(value: note.id) { NoteRow(note: note) }
                    }
                } header: { SectionLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day())) }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(24)
        .edgeFades()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embedded { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .sheet(item: $editing) { CheckInView(editing: $0) }
        .task(id: "\(period.id)|\(library.periodsLoading.isEmpty)") { await library.refreshOverview(for: period) }
    }

    static func counts(_ found: (notes: [VoiceNote], checkIns: [CheckIn])) -> String {
        var parts: [String] = []
        if !found.notes.isEmpty { parts.append("\(found.notes.count) \(found.notes.count == 1 ? "voice note" : "voice notes")") }
        if !found.checkIns.isEmpty { parts.append("\(found.checkIns.count) \(found.checkIns.count == 1 ? "check-in" : "check-ins")") }
        return parts.isEmpty ? "Nothing recorded" : parts.joined(separator: " · ")
    }
}

/// What helped (green) or what weighed on you (warm red): colour-coded chips, no symbols to mistake for buttons.
struct TopicGroup: View {
    enum Kind { case helped, weighed }
    let title: String
    let kind: Kind
    let items: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(title)
            WrapLayout(spacing: 8) {
                ForEach(items, id: \.self) { text in
                    Text(text.prefix(1).uppercased() + text.dropFirst())
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(kind == .helped ? Theme.Palette.sageText : Theme.Palette.brickText)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background((kind == .helped ? Theme.Palette.sage : Theme.Palette.brick).opacity(0.14), in: Capsule())
                        .fixedSize()
                }
            }
        }
    }
}

/// Lays children out left to right, starting a new row when one doesn't fit.
struct WrapLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
    private func arrange(_ subviews: Subviews, width: CGFloat) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if var last = rows.last, last.width + spacing + size.width <= width {
                last.indices.append(index); last.width += spacing + size.width; last.height = max(last.height, size.height)
                rows[rows.count - 1] = last
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
    }
}
