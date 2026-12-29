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
    static func generate(notes: [VoiceNote], checkIns: [CheckIn], memories: [String], health: [String] = [], period: String = "the last 7 days", month: Bool = false,
                         cloud: CloudAI.Configuration?? = .none, session: URLSession = .shared, now: Date = Date()) async -> WeekOverview? {
        guard !notes.isEmpty || !checkIns.isEmpty else { return nil }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        // With only check-ins to go on, things remembered from other weeks would be told as if they happened in this one.
        let memories = notes.isEmpty ? [] : memories
        // A month is more than a mood. Last of all, where the model weighs it most.
        let prompt = Self.prompt(notes: notes, checkIns: checkIns, memories: memories, health: health, brief: cloud == nil, now: now, period: period)
            + (month ? "\n" + monthRule : "")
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

    static func prompt(notes: [VoiceNote], checkIns: [CheckIn], memories: [String], health: [String] = [], brief: Bool, now: Date,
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
        if !health.isEmpty {
            text += "\nFrom Apple Health, a line a day (mention it only where it clearly goes with how I felt):\n"
            text += health.suffix(brief ? 7 : 31).map { "- " + $0 }.joined(separator: "\n") + "\n"
        }
        return text
    }

    private static let monthRule = """
        This is a whole month. "feeling" must say what happened: name the two things that shaped it most (an event, a project, a person, \
        a trip), and let the feeling show through them. Use only what my notes and check-ins above say; if they name no such things, \
        say plainly how the month went and nothing more. Never a list of feelings. "story" goes through the month from start to end.
        """

    private static func system(_ period: String) -> String { """
        You are Afterword, a warm, calm reflection companion inside a private voice journal. You are looking \
        back over the person's voice notes and daily check-ins from \(period) to give them a short overview. \
        Name what was going on as well as how it felt. \
        You are not a therapist: never diagnose or give medical advice, and never claim certainty about their \
        feelings. Stay close to what they actually said; don't invent events or feelings. What you remember about them \
        is background: never report it as something from this time unless a note or check-in here says so. Speak to them as "you", \
        in plain, kind, everyday words. Be brief.
        """ }

    private static let format = """
        Reply with only a JSON object using exactly these keys:
        {
          "feeling": "one sentence, at most 22 words, on what was going on and how it felt, starting with \\"You\\". Say what mattered most and the one or two feelings that stood out, in a natural sentence, never a list of days or feelings; never say \\"mixed feelings\\"",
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
    @Guide(description: "One sentence, at most 22 words, on what was going on and how it felt, starting with \"You\". Say what mattered most and the one or two feelings that stood out, in a natural sentence, never a list of days or feelings; never say \"mixed feelings\".")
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
    /// Every card's height, which grows with the text size so four lines always fit.
    @ScaledMetric(relativeTo: .title3) private var height = WeekCard.height
    @State private var selection: String = ""

    var body: some View {
        let height = min(height, WeekCard.height * 2)
        let weeks = library.recentWeeks
        Section {
            TabView(selection: Binding(get: { selection.isEmpty ? (weeks.last?.id ?? "") : selection }, set: { selection = $0 })) {
                ForEach(weeks) { week in
                    WeekCard(period: week) { onOpen(week) }
                        .frame(height: height)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .tag(week.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: weeks.count > 1 ? .always : .never))
            .indexViewStyle(.page(backgroundDisplayMode: .never))
            // Rebuilt when it goes from one week to several (as the library finishes loading), so the dots appear.
            .id(weeks.count > 1)
            // Room under the card for the page dots, so they sit clear of it.
            .frame(height: height + (weeks.count > 1 ? 34 : 0))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }
}

/// One week on Home: its dates, the story in a sentence, and the way into the details.
struct WeekCard: View {
    /// Every week's card is this tall, however much it says: four lines of the reflection fit.
    static let height: CGFloat = 164
    let period: Period
    var open: () -> Void
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let overview = library.periodOverviews[period.id]
        let loading = library.periodsLoading.contains(period.id)
        let found = library.entries(in: period)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(period.isCurrent ? "This week" : "Week of \(period.title)", ai: true)
                Spacer()
                if loading && overview == nil { ProgressView().controlSize(.small) }
                else if overview != nil { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink3).accessibilityHidden(true) }
            }
            if let overview {
                Text(WeekOverview.fit(overview.feeling))
                    .font(Font.system(.title3, design: .serif))
                    .lineLimit(4)
                    .minimumScaleFactor(0.8)
            } else if loading {
                Text("Looking back over this week…").font(Font.system(.title3, design: .serif)).foregroundStyle(.secondary)
            } else if found.notes.isEmpty && found.checkIns.isEmpty {
                Text("Nothing yet this week. Record a thought or check in.").font(Font.system(.title3, design: .serif)).foregroundStyle(.secondary)
            } else if found.checkIns.isEmpty, !found.notes.contains(where: { $0.hasWords || $0.status == .queued || $0.status == .processing }) {
                // Only recordings nobody could make out: there won't be a summary, so don't promise one.
                Text(period.isCurrent ? "No words to look back on yet this week." : "No words to look back on from that week.")
                    .font(Font.system(.title3, design: .serif)).foregroundStyle(.secondary)
            } else {
                Text("Afterword AI will look back once \(period.isCurrent ? "this" : "that") week\u{2019}s notes are read.").font(Font.system(.title3, design: .serif)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(18)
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
        .accessibilityHint(overview != nil ? "Opens the week in detail" : "")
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
    @State private var reading = false
    var embedded = false

    var body: some View {
        if embedded { content } else { NavigationStack { content.navigationDestination(for: UUID.self) { NoteDetailView(id: $0) } } }
    }

    private var content: some View {
        let found = library.entries(in: period)
        let mix = library.feelingMix(in: period)
        let overview = library.periodOverviews[period.id]
        return CardList(top: 0) {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(period.spokenTitle).font(Theme.Fonts.title)
                    Text(PeriodDetailView.counts(found)).font(.subheadline).foregroundStyle(.secondary)
                    if !mix.isEmpty {
                        AreaStrip(shares: FeelingArea.shares(of: mix)).padding(.top, 6)
                        (Text("Mostly ").foregroundColor(Theme.ink) + FeelingWords.text(FeelingArea.leading(mix), separator: ", "))
                            .font(.subheadline.weight(.medium))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 14).padding(.bottom, 14).padding(.horizontal, 2)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section { summary(overview, isEmpty: found.notes.isEmpty && found.checkIns.isEmpty) }
            if let overview, !overview.helped.isEmpty || !overview.weighing.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        if !overview.helped.isEmpty { TopicGroup(title: "Helped", kind: .helped, items: overview.helped) }
                        if !overview.weighing.isEmpty { TopicGroup(title: "Weighed on you", kind: .weighed, items: overview.weighing) }
                    }
                    .padding(.vertical, 6)
                }
            }
            dayByDay(found)
            if let questions = overview?.questions, !questions.isEmpty {
                Section {
                    ForEach(questions, id: \.self) { question in
                        Button { dismiss(); onQuestion(question) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(question).font(Theme.Fonts.question).uncutItalics().foregroundStyle(.primary).multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Image(systemName: "mic").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Starts a voice note answering this question")
                    }
                } header: { SectionLabel("Answer out loud") }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .edgeFades()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embedded { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .sheet(item: $editing) { CheckInView(editing: $0) }
        .task(id: "\(period.id)|\(library.periodsLoading.isEmpty)") { await library.refreshOverview(for: period) }
    }

    /// The look-back in a box that keeps its size until you ask for all of it.
    private func summary(_ overview: WeekOverview?, isEmpty: Bool) -> some View {
        let loading = library.periodsLoading.contains(period.id)
        let font = Font.system(.title3, design: .serif)
        return VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                Text("\n\n\n").font(font).hidden()
                if let overview {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(overview.feeling).font(font).lineLimit(reading ? nil : 4).fixedSize(horizontal: false, vertical: true)
                        if reading, let story = overview.story {
                            Text(story).font(.system(.headline, design: .serif, weight: .regular)).foregroundStyle(Theme.ink2)
                                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else if loading {
                    HStack(spacing: 10) { ProgressView(); Text("Looking back…").foregroundStyle(.secondary) }
                } else if isEmpty {
                    Text("Nothing recorded then.").foregroundStyle(.secondary)
                } else {
                    Button("Look back over this \(period.scope.rawValue)") { Task { await library.refreshOverview(for: period, force: true) } }
                        .foregroundStyle(Theme.accent)
                }
            }
            if overview != nil {
                HStack {
                    Button(reading ? "Show less" : "Read all") { withAnimation(.snappy) { reading.toggle() } }.fontWeight(.semibold)
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                    else if reading {
                        Button { Task { await library.refreshOverview(for: period, force: true) } } label: {
                            HStack(spacing: 5) { Image(systemName: "arrow.clockwise"); Text("Rewrite") }
                        }
                    }
                }
                .font(.subheadline).foregroundStyle(Theme.accent).buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 6)
    }

    private struct Line: Identifiable {
        var id: UUID, date: Date, firstOfDay = false
        var note: VoiceNote?, checkIn: CheckIn?
    }

    /// Everything recorded, one line each, with the day named once.
    private func lines(_ found: (notes: [VoiceNote], checkIns: [CheckIn])) -> [Line] {
        var lines = found.notes.map { Line(id: $0.id, date: $0.recordedAt, note: $0) }
        lines += found.checkIns.map { Line(id: $0.id, date: $0.date, checkIn: $0) }
        lines.sort { $0.date < $1.date }
        for i in lines.indices { lines[i].firstOfDay = i == 0 || !Calendar.current.isDate(lines[i].date, inSameDayAs: lines[i - 1].date) }
        return lines
    }

    @ViewBuilder private func dayByDay(_ found: (notes: [VoiceNote], checkIns: [CheckIn])) -> some View {
        let lines = lines(found)
        if !lines.isEmpty {
            Section {
                ForEach(lines) { line in
                    if let note = line.note {
                        NavigationLink(value: note.id) {
                            row(line, bar: FeelingBar(mix: note.insight?.mix ?? [], fallback: note.mood == .unassigned ? Theme.line : note.mood.color),
                                text: Text(note.title))
                        }
                    } else if let checkIn = line.checkIn {
                        Button { editing = checkIn } label: {
                            row(line, bar: FeelingBar(mix: (checkIn.emotions ?? []).map { FeelingShare(feeling: $0, share: 1 / Double(checkIn.emotions?.count ?? 1)) },
                                                      fallback: checkIn.area?.color ?? checkIn.mood.color),
                                text: Text("Checked in ").foregroundColor(Theme.ink2) + (checkIn.coloredFeelingText ?? Text("")))
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: { SectionLabel("Day by day") }
        }
    }

    private func row(_ line: Line, bar: FeelingBar, text: Text) -> some View {
        HStack(spacing: 12) {
            Text(line.firstOfDay ? line.date.formatted(period.scope == .week ? .dateTime.weekday(.abbreviated) : .dateTime.month(.abbreviated).day()) : "")
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                .frame(minWidth: period.scope == .week ? 34 : 48, alignment: .leading)
            bar.frame(height: 26)
            text.font(.subheadline).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    static func counts(_ found: (notes: [VoiceNote], checkIns: [CheckIn])) -> String {
        var parts: [String] = []
        if !found.notes.isEmpty { parts.append("\(found.notes.count) \(found.notes.count == 1 ? "note" : "notes")") }
        if !found.checkIns.isEmpty { parts.append("\(found.checkIns.count) \(found.checkIns.count == 1 ? "check-in" : "check-ins")") }
        return parts.isEmpty ? "Nothing recorded" : parts.joined(separator: ", ")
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
            // A little slack: the width we get back is rounded to whole pixels, which could push the last one to a row
            // there was no height for.
            if var last = rows.last, last.width + spacing + size.width <= width + 1 {
                last.indices.append(index); last.width += spacing + size.width; last.height = max(last.height, size.height)
                rows[rows.count - 1] = last
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
    }
}
