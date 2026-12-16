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
        return "v2-" + String(parts.joined(separator: ";").hashValue, radix: 36) + "-\(parts.count)"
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
                                questions: clean(result.questions), model: "Apple Intelligence")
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
        return WeekOverview(feeling: WeekOverview.fit(feeling), helped: list("helped"), weighing: list("weighing"), questions: list("questions"), model: model)
    }

    private static func clean(_ items: [String]) -> [String] {
        Array(items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*"))) }
            .filter { !$0.isEmpty }.prefix(2))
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
          "helped": ["up to 2 things that seemed to help, 1 to 3 words each, e.g. \\"Evening walks\\""],
          "weighing": ["up to 2 things that weighed on them, 1 to 3 words each"],
          "questions": ["2 short, open, kind questions (under 10 words each) grounded in what they said"]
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
    @Guide(description: "Up to two things that seemed to help, 1 to 3 words each, e.g. \"Evening walks\". Empty if none are clear.", .maximumCount(2))
    var helped: [String]
    @Guide(description: "Up to two things that weighed on them, 1 to 3 words each. Empty if none.", .maximumCount(2))
    var weighing: [String]
    @Guide(description: "Two short, open, kind questions, under 10 words each, grounded in what they said.", .maximumCount(2))
    var questions: [String]
}
#endif

/// The overview card at the top of the home screen: a soft wash of the week's main mood, the gist in serif,
/// what helped and what weighed as chips, and questions folded away until you want them.
struct WeekOverviewCard: View {
    let overview: WeekOverview?
    let loading: Bool
    var tint: Color = .accentColor
    var onQuestion: (String) -> Void
    var onRefresh: () -> Void
    @State private var showQuestions = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("THIS WEEK", systemImage: "sparkles")
                        .font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(tint)
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                    else if overview != nil {
                        Button(action: onRefresh) { Image(systemName: "arrow.clockwise").font(.footnote.weight(.semibold)) }
                            .buttonStyle(.borderless).tint(.secondary)
                            .accessibilityLabel("Refresh week overview")
                    }
                }
                if let overview {
                    Text(WeekOverview.fit(overview.feeling))
                        .font(.system(.title3, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                    if !overview.helped.isEmpty || !overview.weighing.isEmpty {
                        FlowChips(items: overview.helped.map { ($0, "leaf.fill", Theme.ember) }
                                  + overview.weighing.map { ($0, "cloud.fill", Theme.Palette.dusk) })
                    }
                    if !overview.questions.isEmpty {
                        Divider().padding(.top, 2)
                        Button { withAnimation(.snappy) { showQuestions.toggle() } } label: {
                            HStack {
                                Text(overview.questions.count == 1 ? "A question to sit with" : "\(overview.questions.count) questions to sit with")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                                    .rotationEffect(.degrees(showQuestions ? 180 : 0))
                            }
                            .foregroundStyle(tint)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(showQuestions ? "Hides the questions" : "Shows questions you can answer out loud")
                        if showQuestions {
                            ForEach(overview.questions, id: \.self) { question in
                                Button { onQuestion(question) } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(question).font(.system(.body, design: .serif)).italic()
                                            .foregroundStyle(.primary).multilineTextAlignment(.leading)
                                        Spacer(minLength: 4)
                                        Image(systemName: "mic.fill").font(.caption).foregroundStyle(tint)
                                            .padding(7).background(tint.opacity(0.14), in: Circle())
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Starts a voice note answering this question")
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }
                } else if loading {
                    Text("Looking back over your week…").font(.system(.title3, design: .serif)).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)
            .listRowBackground(
                LinearGradient(colors: [tint.opacity(0.22), Theme.card, Theme.card],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            )
        }
    }
}

/// What helped (leaf) and what weighed on you (cloud), as small chips that wrap onto new lines.
private struct FlowChips: View {
    let items: [(String, String, Color)]
    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(items, id: \.0) { text, symbol, color in
                HStack(spacing: 4) {
                    Image(systemName: symbol).imageScale(.small)
                    Text(text.prefix(1).uppercased() + text.dropFirst()).lineLimit(1)
                }
                .font(.caption.weight(.medium)).foregroundStyle(color)
                .fixedSize()
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(color.opacity(0.12), in: Capsule())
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
