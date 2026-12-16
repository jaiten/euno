import Foundation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Afterword's look back over the last 7 days, shown at the top of the home screen.
struct WeekOverview: Codable, Equatable {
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
        return String(parts.joined(separator: ";").hashValue, radix: 36) + "-\(parts.count)"
    }

    /// Whether `existing` should be rewritten for the current window.
    static func needsRefresh(_ existing: WeekOverview?, fingerprint: String, now: Date = Date()) -> Bool {
        guard let existing else { return true }
        return existing.fingerprint != fingerprint || now.timeIntervalSince(existing.generatedAt) > freshFor
    }

    // MARK: Writing it

    /// Asks Apple's on-device model, or the cloud model, for the overview. Nil if neither can.
    static func generate(notes: [VoiceNote], checkIns: [CheckIn], memories: [String],
                         cloud: CloudAI.Configuration?? = .none, session: URLSession = .shared, now: Date = Date()) async -> WeekOverview? {
        guard !notes.isEmpty || !checkIns.isEmpty else { return nil }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        let prompt = Self.prompt(notes: notes, checkIns: checkIns, memories: memories, brief: cloud == nil, now: now)
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true,
           let result = try? await LanguageModelSession(instructions: system).respond(to: prompt, generating: GeneratedWeek.self).content {
            return WeekOverview(feeling: result.feeling, helped: clean(result.helped), weighing: clean(result.weighing),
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
        return WeekOverview(feeling: feeling, helped: list("helped"), weighing: list("weighing"), questions: list("questions"), model: model)
    }

    private static func clean(_ items: [String]) -> [String] {
        Array(items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*"))) }
            .filter { !$0.isEmpty }.prefix(3))
    }

    static func prompt(notes: [VoiceNote], checkIns: [CheckIn], memories: [String], brief: Bool, now: Date) -> String {
        var text = CompanionContext(memories: Array(memories.suffix(brief ? 20 : 50))).prompt
        if !notes.isEmpty {
            text += "My voice notes from the last 7 days, oldest first:\n"
            text += notes.suffix(brief ? 10 : 30).map { note in
                let day = note.recordedAt.formatted(.dateTime.weekday(.wide).hour())
                let mood = note.mood != .unassigned ? note.mood.rawValue
                    : (note.insight?.suggestedMood?.rawValue).map { "maybe \($0)" } ?? "no mood"
                let feelings = note.insight?.feelings.isEmpty == false ? " (feelings: \(note.insight!.feelings.joined(separator: ", ")))" : ""
                let gist = note.insight?.isDeep == true ? note.insight!.summary : String(note.transcript.prefix(brief ? 300 : 1_200))
                return "- \(day), \(mood)\(feelings): \(gist)"
            }.joined(separator: "\n") + "\n\n"
        }
        if !checkIns.isEmpty {
            text += "My daily check-ins (ratings out of 5; for stress, higher is harder):\n"
            text += checkIns.suffix(14).map { "- " + $0.line(relativeTo: now) }.joined(separator: "\n") + "\n"
        }
        return text
    }

    private static let system = """
        You are Afterword, a warm, calm reflection companion inside a private voice journal. You are looking \
        back over the person's last 7 days of voice notes and daily check-ins to give them a short overview. \
        You are not a therapist: never diagnose or give medical advice, and never claim certainty about their \
        feelings. Stay close to what they actually said; don't invent events or feelings. Speak to them as "you", \
        in plain, kind, everyday words. Be brief.
        """

    private static let format = """
        Reply with only a JSON object using exactly these keys:
        {
          "feeling": "2 or 3 sentences on how the week seems to have felt overall and how it shifted, starting with \\"You\\"",
          "helped": ["up to 3 short things that seemed to help them, in their terms, e.g. \\"Walks after work\\""],
          "weighing": ["up to 3 short things that kept coming up or weighed on them"],
          "questions": ["2 or 3 short, open, kind questions for them to reflect on this week, grounded in what they said"]
        }
        Leave a list empty rather than guessing.
        """
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
struct GeneratedWeek {
    @Guide(description: "Two or three sentences on how the week seems to have felt overall and how it shifted, starting with \"You\".")
    var feeling: String
    @Guide(description: "Up to three short things that seemed to help, e.g. \"Walks after work\". Empty if none are clear.", .maximumCount(3))
    var helped: [String]
    @Guide(description: "Up to three short things that kept coming up or weighed on them. Empty if none.", .maximumCount(3))
    var weighing: [String]
    @Guide(description: "Two or three short, open, kind questions to reflect on, grounded in what they said.", .maximumCount(3))
    var questions: [String]
}
#endif

/// The overview card at the top of the home screen.
struct WeekOverviewCard: View {
    let overview: WeekOverview?
    let loading: Bool
    var onQuestion: (String) -> Void
    var onRefresh: () -> Void

    var body: some View {
        Section {
            if let overview {
                VStack(alignment: .leading, spacing: 14) {
                    Text(overview.feeling)
                    if !overview.helped.isEmpty { list("What helped", overview.helped, symbol: "leaf.fill", color: .teal) }
                    if !overview.weighing.isEmpty { list("On your mind", overview.weighing, symbol: "cloud.fill", color: .indigo) }
                }
                .padding(.vertical, 6)
                ForEach(overview.questions, id: \.self) { question in
                    Button { onQuestion(question) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "bubble.left").foregroundStyle(.tint)
                            Text(question).font(.subheadline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Image(systemName: "mic.fill").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityHint("Starts a voice note answering this question")
                }
            } else if loading {
                HStack(spacing: 10) { ProgressView(); Text("Looking back over your week…").foregroundStyle(.secondary) }
            }
        } header: {
            HStack {
                Label("Your week", systemImage: "sparkles")
                Spacer()
                if overview != nil {
                    if loading { ProgressView().controlSize(.small) }
                    else {
                        Button(action: onRefresh) { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh week overview")
                    }
                }
            }
        } footer: {
            if overview != nil { Text("Tap a question to answer it in a voice note. \(Companion.disclaimer)") }
        }
    }

    private func list(_ title: String, _ items: [String], symbol: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(items, id: \.self) { item in
                Label { Text(item).font(.subheadline) } icon: { Image(systemName: symbol).foregroundStyle(color).imageScale(.small) }
            }
        }
    }
}
