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
        return (notes.filter { $0.recordedAt >= start && $0.recordedAt <= now && !$0.transcript.isEmpty }
                    .sorted { $0.recordedAt < $1.recordedAt },
                checkIns.filter { $0.date >= start && $0.date <= now }.sorted { $0.date < $1.date })
    }

    /// Changes whenever a note or check-in in the window is added, edited, re-reflected or removed.
    static func fingerprint(notes: [VoiceNote], checkIns: [CheckIn]) -> String {
        let parts = notes.map { "\($0.id)|\($0.mood.rawValue)|\($0.transcript.count)|\($0.insight?.generatedAt.timeIntervalSince1970 ?? 0)" }
            + checkIns.map { "\($0.id)|\($0.mood.rawValue)|\($0.ratings.count)|\($0.note.count)" }
        return "v3-" + String(parts.joined(separator: ";").hashValue, radix: 36) + "-\(parts.count)"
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
                .chat(system: system + "\n\n" + format, user: prompt, json: true, maxTokens: 1_500),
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

/// The overview card at the top of the home screen: the gist in serif and what helped or weighed as chips.
/// Tapping it opens the week in detail.
struct WeekOverviewCard: View {
    let overview: WeekOverview?
    let loading: Bool
    var onOpen: () -> Void
    var onRefresh: () -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionLabel("This week", ai: true)
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                    else if overview != nil {
                        Button(action: onRefresh) { Image(systemName: "arrow.clockwise").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent) }
                            .buttonStyle(.borderless).tint(Theme.accent)
                            .accessibilityLabel("Refresh week overview")
                    }
                }
                if let overview {
                    Text(WeekOverview.fit(overview.feeling))
                        .font(Theme.Fonts.reflection)
                        .fixedSize(horizontal: false, vertical: true)
                    if !overview.helped.isEmpty { TopicGroup(title: "Helped", symbol: "plus", items: Array(overview.helped.prefix(2))) }
                    if !overview.weighing.isEmpty { TopicGroup(title: "Weighed on you", symbol: "minus", items: Array(overview.weighing.prefix(2))) }
                    HStack(spacing: 4) {
                        Text("Your week in detail").font(.subheadline.weight(.medium))
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 2)
                } else if loading {
                    Text("Looking back over your week…").font(Theme.Fonts.reflection).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture { if overview != nil { onOpen() } }
            .accessibilityAddTraits(overview != nil ? .isButton : [])
            .accessibilityHint(overview != nil ? "Opens your week in detail" : "")
        }
    }
}

/// The week in full: the longer read, everything that helped or weighed, questions to answer out loud,
/// how the week felt, and the notes it came from.
struct WeekDetailView: View {
    var onQuestion: (String) -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    private var start: Date { Date().addingTimeInterval(-7 * 86_400) }
    private var weekNotes: [VoiceNote] { library.notes.filter { $0.recordedAt >= start }.sorted { $0.recordedAt > $1.recordedAt } }
    private var mix: [FeelingShare] {
        var totals: [String: Double] = [:]
        for note in weekNotes { for part in note.insight?.mix ?? [] { totals[part.feeling.lowercased(), default: 0] += part.share } }
        for checkIn in library.checkIns where checkIn.date >= start {
            let words = checkIn.emotions ?? []
            for word in words { totals[word.lowercased(), default: 0] += 1 / Double(words.count) }
        }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return totals.map { FeelingShare(feeling: $0.key, share: $0.value / sum) }
            .sorted { $0.share != $1.share ? $0.share > $1.share : $0.feeling < $1.feeling }
    }

    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("The last 7 days")
                        if let overview = library.weekOverview {
                            Text(overview.feeling).font(Theme.Fonts.title).fixedSize(horizontal: false, vertical: true)
                        }
                        if !mix.isEmpty {
                            FeelingStrip(mix: mix).padding(.top, 4)
                            FeelingWords(mix: Array(mix.prefix(4)), showPercent: true).font(.subheadline.weight(.medium))
                        }
                    }
                    .padding(.top, 12).padding(.bottom, 8).padding(.horizontal, 6)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                if let overview = library.weekOverview {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            if let story = overview.story {
                                Text(story).font(.system(size: 19, design: .serif)).fixedSize(horizontal: false, vertical: true)
                            } else if library.overviewLoading {
                                HStack(spacing: 10) { ProgressView(); Text("Writing a fuller look…").foregroundStyle(.secondary) }
                            } else {
                                Button("Write a fuller look at the week") { Task { await library.refreshWeekOverview(force: true) } }
                            }
                            if !overview.helped.isEmpty { TopicGroup(title: "Helped", symbol: "plus", items: overview.helped) }
                            if !overview.weighing.isEmpty { TopicGroup(title: "Weighed on you", symbol: "minus", items: overview.weighing) }
                        }
                        .padding(.vertical, 8)
                    } header: { SectionLabel("Afterword", ai: true) }
                    if !overview.questions.isEmpty {
                        Section {
                            ForEach(overview.questions, id: \.self) { question in
                                Button { dismiss(); onQuestion(question) } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(question).font(Theme.Fonts.question)
                                            .foregroundStyle(.primary).multilineTextAlignment(.leading)
                                        Spacer(minLength: 4)
                                        Image(systemName: "mic.fill").font(.caption).foregroundStyle(Theme.onFill)
                                            .padding(8).background(Theme.accentFill, in: Circle())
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
                }
                if !weekNotes.isEmpty {
                    Section {
                        ForEach(weekNotes) { note in NavigationLink(value: note.id) { NoteRow(note: note) } }
                    } header: { SectionLabel("Notes this week") }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(24)
            .edgeFades()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await library.refreshWeekOverview(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(library.overviewLoading).accessibilityLabel("Rewrite")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) }
            }
        }
    }
}

/// What helped, or what weighed on you: a small label and neutral chips. Topics aren't feelings, so no mood colours.
struct TopicGroup: View {
    let title: String
    let symbol: String
    let items: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(title)
            WrapLayout(spacing: 8) {
                ForEach(items, id: \.self) { text in
                    NeutralChip(text: text.prefix(1).uppercased() + text.dropFirst(), symbol: symbol).fixedSize()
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
